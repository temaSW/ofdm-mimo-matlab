function nativeIQProcess(jobDirectory)
%NATIVEIQPROCESS Mock-only native owner for versioned multichannel sample IPC.
% The mock restriction is checked before building/loading MEX or opening contexts.
result = struct('Error',"",'output',struct('HardwareUsed',false,'NativeStarted',false, ...
    'TxStopped',true,'NativeStatistics',struct(),'TXMailbox',struct(),'RXMailbox',struct(), ...
    'PendingTXBlocksAtStop',0,'UnsubmittedTXBlocksAtStop',0,'RXDroppedBlocks',0, ...
    'ForwardedRXBlocks',0,'UncompletedNativeTXBlocks',0,'NativeBuild',struct()));
tx = []; rx = []; nativeStarted = false;
previousPath = getenv('PATH');
resources = containers.Map('KeyType','char','ValueType','any');
resources('TX') = []; resources('RX') = []; resources('Control') = [];
resources('NativeStarted') = false; resources('PreviousPath') = previousPath;
cleanup = onCleanup(@()disposeResources(resources));
pending = []; hasPending = false; dropped = 0; forwarded = 0;
try
    saved = load(fullfile(jobDirectory,'config.mat'),'cfg'); cfg = saved.cfg;
    assert(isfield(cfg,'Mock') && isa(cfg.Mock,'double') && isscalar(cfg.Mock) && cfg.Mock==1, ...
        'sdr:ofdm:IQProcessMockOnly','IQ IPC worker permits only explicit numeric Mock=1.');
    tx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'tx.bin'),cfg,"tx",Role="consumer");
    resources('TX') = tx;
    rx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'rx.bin'),cfg,"rx",Role="producer");
    resources('RX') = rx;
    control = sdr.ofdm.ViewerControl(fullfile(jobDirectory,'control.bin'));
    resources('Control') = control;
    build = sdr.buildNativeTransport();
    result.output.NativeBuild = build;
    setenv('PATH',char(strjoin([build.RuntimeDirectories,string(previousPath)],string(pathsep))));
    capabilities = sdr.nativeTransport('capabilities');
    assert(capabilities.ChannelSchemaVersion==2 ...
        && capabilities.MaxChannelsPerDirection>=max(numel(tx.Channels),numel(rx.Channels)), ...
        'sdr:ofdm:IQProcessNativeSchema','Loaded native MEX cannot serve this channel schema.');
    sdr.nativeTransport('start',cfg); nativeStarted = true;
    resources('NativeStarted') = true;
    result.output.NativeStarted = true; result.output.TxStopped = false;
    sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'iq-ready.mat'), ...
        struct('PID',feature('getpid'),'ChannelSchemaVersion',2,'TX',tx.stats(),'RX',rx.stats()));
    txEnabled = any(string(cfg.Direction)==["both","tx"]);
    clock = tic; lastStats = -Inf;
    while toc(clock)<cfg.MaxSeconds+2
        command = control.read();
        if command.Stop, break; end
        if txEnabled
            if ~hasPending
                [pending,~] = tx.read(); hasPending = ~isempty(pending);
            end
            if hasPending
                if sdr.nativeTransport('enqueue',pending), hasPending = false; pending = []; end
            end
        end
        transferRX();
        if toc(clock)-lastStats>=0.02
            status = sdr.nativeTransport('stats'); lastStats = toc(clock);
            assert(isempty(status.Error),'sdr:ofdm:IQProcessNative','Native worker failed: %s',status.Error);
            if ~status.Running, break; end
        end
        pause(0.001);
    end
    sdr.nativeTransport('quiesce');
    while transferRX(), end
    result.output.NativeStatistics = sdr.nativeTransport('stop'); nativeStarted = false;
    resources('NativeStarted') = false;
    result.output.TxStopped = true;
catch exception
    result.Error = string(getReport(exception,'extended','hyperlinks','off'));
    if nativeStarted
        try
            result.output.NativeStatistics = sdr.nativeTransport('stop');
            nativeStarted = false; result.output.TxStopped = true;
        catch
            % A rejected MEX operation may already have shut down the session.
            nativeStarted = false; result.output.TxStopped = true;
        end
    end
end
resources('NativeStarted') = nativeStarted;
result.output.PendingTXBlocksAtStop = double(hasPending);
if ~isempty(tx)
    txStatus = tx.stats(); result.output.TXMailbox = txStatus;
    result.output.UnsubmittedTXBlocksAtStop = txStatus.Depth+double(hasPending);
end
if ~isempty(rx), result.output.RXMailbox = rx.stats(); end
result.output.RXDroppedBlocks = dropped;
result.output.ForwardedRXBlocks = forwarded;
if isfield(result.output.NativeStatistics,'EnqueuedBlocks')
    result.output.UncompletedNativeTXBlocks = max(0, ...
        result.output.NativeStatistics.EnqueuedBlocks-result.output.NativeStatistics.CompletedDataBlocks);
end
sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'result.mat'),result);
disposeResources(resources);
clear cleanup;

    function yes = transferRX()
        [iq,meta] = sdr.nativeTransport('read'); yes = ~isempty(iq);
        if yes
            if rx.write(iq,meta), forwarded = forwarded+1;
            else, dropped = dropped+1; end
        end
    end
end

function disposeResources(resources)
% A stable handle container avoids cleanup callbacks into destroyed workspaces.
if resources('NativeStarted')
    try
        sdr.nativeTransport('stop');
    catch
        % A native error may have already released the session.
    end
    resources('NativeStarted') = false;
end
for key = {'TX','RX','Control'}
    value = resources(key{1});
    if ~isempty(value), value.close(); resources(key{1}) = []; end
end
setenv('PATH',resources('PreviousPath'));
end
