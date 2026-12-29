function startup = muFastUSBTraceStart(native)
%MUFASTUSBTRACESTART Reuse the bounded MIMO sink; verify logging before RF.
validateattributes(native.Mock,{'double'},{'scalar','finite','integer','>=',0,'<=',1});
if ~native.Mock
    assert(strcmp(getenv('LIBUSB_DEBUG'),'4'),'sdr:ofdm:MUFastUSBEnvironment', ...
        'Start a fresh MATLAB process with LIBUSB_DEBUG=4 before launching diagnostic MU-fast RF.');
end
sdr.buildNativeTransport(Component="nativeUSBTrace");
capabilities=sdr.nativeTransport('capabilities'); %#ok<NASGU> Load DLL only.
resources=containers.Map({'TraceActive'},{false});
cleanup=onCleanup(@()abort(resources));
before=double(System.Diagnostics.Stopwatch.GetTimestamp());
sdr.nativeUSBTrace('start',native.Mock); resources('TraceActive')=true;
after=double(System.Diagnostics.Stopwatch.GetTimestamp());
probe=struct();
if ~native.Mock
    % A late MATLAB setenv may not reach MinGW CRT. Prove actual activation
    % with the existing read-only probe, without starting TX/RX buffers.
    probe=sdr.nativeTransport('probeUSB',char(native.URI),char(native.Serial));
    assert(strcmpi(probe.Serial,native.Serial),'sdr:ofdm:MUFastUSBProbe','USB trace probe serial mismatch.');
end
report=sdr.nativeUSBTrace('snapshot');
rawCompletion=any(isfinite([report.Entries.WindowsErrorCode]));
assert(native.Mock || (report.CallbackInstalled && report.LogActivationVerified && rawCompletion), ...
    'sdr:ofdm:MUFastUSBActivation', ...
    'USB logging is inactive; set LIBUSB_DEBUG=4 before creating the MATLAB process. No RF started.');
startup=struct('Mock',logical(native.Mock),'ProcessID',feature('getpid'), ...
    'CallbackInstalled',logical(report.CallbackInstalled), ...
    'LogActivationVerified',logical(report.LogActivationVerified), ...
    'ObservedMessages',report.ObservedMessages,'BeforeTick',before,'AfterTick',after, ...
    'ClockFrequencyHz',double(System.Diagnostics.Stopwatch.Frequency),'Probe',probe, ...
    'RawCompletionObserved',rawCompletion);
resources('TraceActive')=false; %#ok<NASGU> Disarm the captured handle.
clear cleanup;
end

function abort(resources)
if resources('TraceActive'), sdr.nativeUSBTrace('stop'); end
end
