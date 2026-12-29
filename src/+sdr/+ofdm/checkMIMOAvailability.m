function report = checkMIMOAvailability(worker,directory,serial,initialURI,options)
%CHECKMIMOAVAILABILITY Reuse an idle IO host with a bounded read-only request.
% Caller owns directory cleanup and must confirm all local TX/RX have stopped.
arguments
    worker (1,1) sdr.ofdm.SessionProcess
    directory (1,1) string
    serial (1,1) string
    initialURI (1,1) string
    options.Mode (1,1) string {mustBeMember(options.Mode,["simulation","pluto"])} = "pluto"
    options.TimeoutSeconds (1,1) double {mustBePositive,mustBeFinite} = 8
    options.OnWait (1,1) function_handle = @()drawnow
end
assert(worker.finished() && ~isempty(worker.Process) && ~worker.Process.HasExited, ...
    'sdr:ofdm:AvailabilityHost','No stopped, reusable IO host is available.');
% The entry marker identifies the owned MATLAB host, rather than its launcher.
entry = sdr.ofdm.viewerMailbox("read",fullfile(worker.ActiveDirectory,worker.marker('host-entered')));
assert(~isempty(entry) && isfield(entry,'PID'),'sdr:ofdm:AvailabilityHost','Missing owned host identity.');
Serial = serial; InitialURI = initialURI; Mode = options.Mode;
save(fullfile(directory,'availability-job.mat'),'Serial','InitialURI','Mode','-v7');
worker.submit(directory);
clock = tic;
while ~worker.finished() && toc(clock)<options.TimeoutSeconds
    options.OnWait(); pause(0.02);
end
if ~worker.finished()
    % This host is idle after RF shutdown and now owns only a read-only probe.
    try
        host = System.Diagnostics.Process.GetProcessById(entry.PID);
        guard = onCleanup(@()host.Dispose());
        host.Kill(); host.WaitForExit(2000);
    catch exception
        error('sdr:ofdm:AvailabilityTermination','Could not terminate timed-out probe host: %s',exception.message);
    end
    if ~worker.Process.HasExited
        worker.Process.Kill(); worker.Process.WaitForExit(2000);
    end
    report = struct('Serial',erase(serial,"sn:"),'InitialURI',initialURI, ...
        'CurrentURI',"",'Status',"probe-timeout",'USBFound',NaN,'IIOResponding',NaN, ...
        'CheckedUTC',string(datetime('now','TimeZone','UTC')), ...
        'TimeoutSeconds',options.TimeoutSeconds,'HardwareTXRXStarted',false);
    return;
end
worker.check();
report = sdr.ofdm.viewerMailbox("read",fullfile(directory,'availability-result.mat'));
assert(~isempty(report),'sdr:ofdm:AvailabilityResult','Availability host returned no report.');
end
