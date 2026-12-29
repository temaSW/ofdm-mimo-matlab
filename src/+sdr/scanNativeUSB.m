function radios = scanNativeUSB(options)
%SCANNATIVEUSB Read-only USB discovery without external command-line tools.
arguments
    options.AllowEmpty (1,1) logical = false
end
build = sdr.buildNativeTransport();
previousPath = getenv('PATH');
cleanup = onCleanup(@()setenv('PATH',previousPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(previousPath)],string(pathsep))));
inventory = sdr.nativeTransport('scanUSB');
radios = struct('Serial',{},'URI',{},'ScanExitCode',{});
for k = 1:numel(inventory)
    serial = regexp(inventory(k).Description,'serial=([0-9a-fA-F]+)(?:\s|$)','tokens','once');
    if isempty(serial) || ~startsWith(string(inventory(k).URI),"usb:"), continue; end
    radios(end+1) = struct('Serial',string(serial{1}),'URI',string(inventory(k).URI),'ScanExitCode',0); %#ok<AGROW>
end
assert(options.AllowEmpty || ~isempty(radios),'sdr:NativeUSBScan', ...
    'No USB SDR with a hexadecimal serial was discovered on this PC. Check the USB driver and connection.');
end
