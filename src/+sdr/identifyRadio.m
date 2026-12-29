function report = identifyRadio(radioID,options)
%IDENTIFYRADIO Blink the Linux user LED through its verified USB console.
% No IIO context, TX/RX, firmware, network or persistent settings are used.
% Windows PnP binds the hexadecimal USB serial to its current COM port.
arguments
    radioID (1,1) string
    options.Seconds (1,1) double = 5
    options.Password (1,1) string = string(getenv('SDR_CONSOLE_PASSWORD'))
    options.Preview (1,1) logical = false
end
serial = erase(radioID,"sn:");
assert(~isempty(regexp(char(serial),'^[0-9a-fA-F]+$','once')), ...
    'sdr:RadioIndicatorID','Use a hexadecimal serial or sn:<serial>.');
assert(isfinite(options.Seconds) && isreal(options.Seconds) ...
    && options.Seconds==fix(options.Seconds) && options.Seconds>=1 && options.Seconds<=30, ...
    'sdr:RadioIndicatorDuration','LED indication must last an integer 1 to 30 seconds.');
assert((options.Preview || strlength(options.Password)>0) && ...
    ~any(contains(options.Password,[string(newline),string(char(13))])), ...
    'sdr:RadioIndicatorPassword','Supply Password or set SDR_CONSOLE_PASSWORD for LED identification.');
assert(ispc,'sdr:RadioIndicatorPlatform','USB console discovery currently requires Windows.');
% Only a validated hex serial is inserted in this read-only PowerShell query.
query = "$ErrorActionPreference='Stop'; $indicatorPorts=@(); " + ...
    "$suffix=[string][char]92+'"+serial+"'; " + ...
    "foreach($p in Get-CimInstance Win32_SerialPort) { " + ...
    "$parent=(Get-PnpDeviceProperty -InstanceId $p.PNPDeviceID " + ...
    "-KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue).Data; " + ...
    "if($parent -and $parent.EndsWith($suffix,[System.StringComparison]::OrdinalIgnoreCase)) { $indicatorPorts+=$p.DeviceID } }; " + ...
    "$indicatorPorts | ForEach-Object { Write-Output $_ }";
[status,text] = system(char("powershell.exe -NoProfile -NonInteractive -Command "+ ...
    string(char(34))+query+string(char(34))));
assert(status==0,'sdr:RadioIndicatorPnP','Windows USB console enumeration failed.');
ports = regexp(text,'(?m)^COM[0-9]+\r?$','match');
assert(isscalar(ports),'sdr:RadioIndicatorConsole', ...
    'Expected one USB console for serial %s; found %d. Close other serial tools and check USB.',serial,numel(ports));
portName = string(strtrim(ports{1}));
report = struct('Serial',serial,'ConsolePort',portName,'Seconds',options.Seconds, ...
    'PreviousTrigger',"",'RestoredTrigger',"",'BlinkStarted',false, ...
    'Restored',false,'HardwareTXRXStarted',false,'Preview',options.Preview, ...
    'LEDPath',"/sys/class/leds/led0:green",'Pattern',"one-second-on-off", ...
    'ObservedBrightness',zeros(0,1),'BrightnessReadbackVerified',false, ...
    'GPIOSamples',strings(0,1),'ConsoleReply',"", ...
    'UTC',datetime('now','TimeZone','UTC'));
if options.Preview, return; end
console = System.IO.Ports.SerialPort(char(portName),115200);
cleanup = onCleanup(@()closeConsole(console));
console.ReadTimeout = 1000; console.WriteTimeout = 1000;
console.DtrEnable = false; console.RtsEnable = false;
console.Open();
pause(.15); console.DiscardInBuffer();
console.Write(char(13));
[~,prompt] = waitForPrompt(console,3);
if prompt=="continuation"
    % Recover an incomplete earlier console command, without resetting the SDR.
    console.Write([char(3) char(13)]);
    [~,prompt] = waitForPrompt(console,3);
end
if prompt=="login"
    console.Write(['root' char(13)]);
    [~,prompt] = waitForPrompt(console,3);
end
if prompt=="password"
    console.Write([char(options.Password) char(13)]);
    [~,prompt] = waitForPrompt(console,3);
end
assert(prompt=="shell",'sdr:RadioIndicatorLogin', ...
    'USB console %s for %s is not at a shell prompt (%s); no LED command sent.', ...
    portName,serial,prompt);
% The device owns restoration; short here-document lines avoid tty truncation.
console.Write(sdr.radioIndicatorScript(options.Seconds));
reply = waitForIndicator(console,options.Seconds+8);
report.ConsoleReply = string(reply);
previous = regexp(reply,'(?m)^SDRLED_PREVIOUS:([^\r\n]+)','tokens','once');
restored = regexp(reply,'(?m)^SDRLED_RESTORED:([^\r\n]+)','tokens','once');
report.BlinkStarted = ~isempty(regexp(reply,'(?m)^SDRLED_STARTED\r?$','once'));
if ~isempty(previous), report.PreviousTrigger = string(previous{1}); end
if ~isempty(restored), report.RestoredTrigger = string(restored{1}); end
report.Restored = strlength(report.PreviousTrigger)>0 && report.PreviousTrigger==report.RestoredTrigger;
levels = regexp(reply,'(?m)^SDRLED_LEVEL:([0-9]+)\r?$','tokens');
report.ObservedBrightness = cellfun(@(x)str2double(x{1}),levels).';
report.BrightnessReadbackVerified = any(report.ObservedBrightness==0) && any(report.ObservedBrightness>0);
gpio = regexp(reply,'(?m)^SDRLED_GPIO:([^\r\n]*)','tokens');
report.GPIOSamples = string(cellfun(@(x)x{1},gpio,'UniformOutput',false)).';
assert(report.BlinkStarted && report.Restored && report.BrightnessReadbackVerified,'sdr:RadioIndicatorLED', ...
    'LED for serial %s was not confirmed (started=%d, restored=%d, levels=%s). No TX/RX requested.', ...
    serial,report.BlinkStarted,report.Restored,mat2str(report.ObservedBrightness));
end

function reply = waitForIndicator(console,seconds)
% A stale shell prompt or echoed command must not terminate LED capture.
reply = ''; clock = tic;
while toc(clock)<seconds
    if console.BytesToRead>0, reply = [reply char(console.ReadExisting())]; end %#ok<AGROW>
    if ~isempty(regexp(reply,'(?m)^SDRLED_(RESTORED:[^\r\n]+|ERROR)\r?$','once')), return; end
    pause(.05);
end
end

function [reply,prompt] = waitForPrompt(console,seconds)
reply = ''; prompt = "timeout"; clock = tic;
while toc(clock)<seconds
    if console.BytesToRead>0, reply = [reply char(console.ReadExisting())]; end %#ok<AGROW>
    current = sdr.radioConsolePrompt(reply);
    if current~="pending", prompt = current; return; end
    pause(.05);
end
end

function closeConsole(console)
try
    if console.IsOpen, console.Close(); end
    console.Dispose();
catch
    % The device-side bounded subshell owns trigger restoration.
end
end
