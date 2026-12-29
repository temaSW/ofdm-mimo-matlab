function sessionProcessHost(hostDirectory)
%SESSIONPROCESSHOST Bounded idle MATLAB process; no radio between requests.
saved = load(fullfile(hostDirectory,'host.mat'),'kind','index','parentPID');
worker = [];
if saved.kind=="fdd"
    worker = sdr.ofdm.SessionProcess("native");
elseif saved.kind=="mufastlive"
    % Objects are inert; only submitted jobs launch an owner host.
    worker = {sdr.ofdm.SessionProcess("mufast"), ...
        sdr.ofdm.SessionProcess("mufast",1),sdr.ofdm.SessionProcess("mufast",2), ...
        sdr.ofdm.SessionProcess("mufastnode",1),sdr.ofdm.SessionProcess("mufastnode",2), ...
        sdr.ofdm.SessionProcess("mufastnode",3)};
end
cleanup = onCleanup(@()closeWorker(worker));
idleClock = tic; parentClock = tic;
while ~isfile(fullfile(hostDirectory,'shutdown')) && toc(idleClock)<300
    if toc(parentClock)>1
        try
            parent = System.Diagnostics.Process.GetProcessById(saved.parentPID);
            alive = ~parent.HasExited; parent.Dispose();
        catch
            alive = false;
        end
        if ~alive, break; end
        parentClock = tic;
    end
    path = fullfile(hostDirectory,'request.mat');
    request = sdr.ofdm.viewerMailbox("read",path);
    if isempty(request), pause(0.02); continue; end
    delete(path);
    directory = request.Directory;
    sdr.ofdm.viewerMailbox("write",fullfile(directory,sprintf('host-entered-%s-%d.mat',saved.kind,saved.index)), ...
        struct('PID',feature('getpid'),'USBDebugEnvironment',string(getenv('LIBUSB_DEBUG'))));
    result = struct('Error',"");
    try
        if saved.kind=="native"
            sdr.ofdm.nativeViewerProcess(directory);
        elseif saved.kind=="rsmabs"
            sdr.ofdm.RSMABSWorkers.run(directory,saved.index,saved.parentPID);
        elseif saved.kind=="rsmadecode"
            sdr.ofdm.RSMAUEDecoder.run(directory,saved.index,saved.parentPID);
        elseif saved.kind=="rsmaspeed"
            if saved.index==3
                sdr.ofdm.rsmaSpeedLiveProcess(directory);
            elseif saved.index==0
                sdr.ofdm.rsmaSpeedUL(directory);
            else
                sdr.ofdm.rsmaSpeedOwner(directory,saved.index);
            end
        elseif saved.kind=="rsmafdmabs"
            sdr.ofdm.rsmaFDMAMonitor(directory);
        elseif saved.kind=="rsmafdma"
            sdr.ofdm.rsmaFDMAWorker(directory,saved.index);
        elseif saved.kind=="iq"
            sdr.ofdm.nativeIQProcess(directory);
        elseif saved.kind=="radio"
            sdr.ofdm.mimoRadioNodeProcess(directory);
        elseif saved.kind=="mufast"
            sdr.ofdm.muFastUEProcess(directory);
        elseif saved.kind=="mufastlive"
            sdr.ofdm.muFastLiveProcess(directory,worker);
        elseif saved.kind=="mufastnode"
            sdr.ofdm.muFastRadioNodeProcess(directory);
        elseif saved.kind=="mufasttelemetry"
            sdr.ofdm.muFastTelemetryProcess(directory);
        elseif saved.kind=="mufastphy"
            sdr.ofdm.muFastPHYProcess(directory);
        elseif saved.kind=="burst"
            if isfile(fullfile(directory,'probe-job.mat'))
                sdr.ofdm.rsmaProbeRX(directory);
            elseif isfile(fullfile(directory,'rsma-job.mat'))
                sdr.ofdm.rsmaRadioReceiveProcess(directory);
            else
                sdr.ofdm.muBurstReceiveProcess(directory);
            end
        elseif saved.kind=="mimoio"
            if isfile(fullfile(directory,'transport-job.mat'))
                sdr.ofdm.muTransportProcess(directory);
            elseif isfile(fullfile(directory,'availability-job.mat'))
                sdr.ofdm.mimoAvailabilityProcess(directory);
            else
                sdr.ofdm.mimoStreamIOProcess(directory);
            end
        elseif saved.kind=="mimophy"
            sdr.ofdm.mimoStreamPHYProcess(directory);
        elseif saved.kind=="fdd"
            sdr.ofdm.fddNodeProcess(directory,saved.index,worker);
        else
            error('sdr:ofdm:SessionKind','Unknown MATLAB host kind.');
        end
    catch exception
        result.Error = string(getReport(exception,'extended','hyperlinks','off'));
    end
    sdr.ofdm.viewerMailbox("write",fullfile(directory,sprintf('host-done-%s-%d.mat',saved.kind,saved.index)),result);
    idleClock = tic;
end
end
function closeWorker(worker)
if iscell(worker)
    for index=1:numel(worker), delete(worker{index}); end
    return;
end
if ~isempty(worker), delete(worker); end
end
