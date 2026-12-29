function mimoStreamIOProcess(jobDirectory)
%MIMOSTREAMIOPROCESS Own native I/O while PHY executes in another process.
% config.mat: cfg (native), Mode, optional DurationSeconds, GraceSeconds,
% StartTimeoutSeconds and ParentPID. No context is opened before the go file.
output = struct('NativeStarted',false,'TxStopped',true,'HardwareUsed',false, ...
    'NativeStats',struct(),'Build',struct(),'MailboxStats',struct(), ...
    'FaultDiagnostics',struct(),'FaultDiagnosticsCaptureError',"", ...
    'USBTrace',struct(),'USBTraceCaptureError',"", ...
    'NativeRxIndexGaps',0,'IPCDrops',0,'PendingTX',0,'NativeTXUncompleted',0, ...
    'ForwardedRXBlocks',0,'GoObserved',false,'StopReason',"",'Service',struct(),'USBDebugEnabled',false, ...
    'MockAirUsed',false,'MockAirDrops',0,'MockAirTXBlocks',0, ...
    'MockAirRXBlocks',0,'MockAirEmptyReads',0);
result = struct('Error',"",'output',output);
resources = containers.Map('KeyType','char','ValueType','any');
resources('TX') = []; resources('RX') = []; resources('Control') = [];
resources('AirTX') = []; resources('AirRX') = [];
resources('Active') = false; resources('PreviousPath') = getenv('PATH');
resources('PreviousUSBDebug') = getenv('LIBUSB_DEBUG');
resources('TraceActive') = false;
cleanup = onCleanup(@()releaseResources(resources));
tx = []; rx = []; pending = []; hasPending = false;
airTX = []; airRX = []; airDrops = 0; airWritten = 0; airRead = 0; airEmpty = 0;
forwarded = 0; dropped = 0; gaps = 0; lastIndex = 0;
service = struct('Iterations',0,'RXBlocks',0,'TXBlocks',0, ...
    'MaxIterationSeconds',0,'MaxRXTransferSeconds',0,'MaxTXServiceSeconds',0, ...
    'MaxStatusGapSeconds',0,'ElapsedSeconds',0,'TailBlocks',0,'TailSeconds',0);
grace = 2;
status = struct(); liveClock = tic; liveState = "ready"; clock = [];
try
    saved = load(fullfile(jobDirectory,'config.mat'));
    [cfg,mode,duration,grace,startTimeout,parentPID] = validateJob(saved);
    if mode=="pluto" && isfield(cfg,'FaultDiagnostics') && cfg.FaultDiagnostics.Enabled
        % Scoped to this IO host and restored on cleanup; no firmware/RF changes.
        assert(strcmp(getenv('LIBUSB_DEBUG'),'4'),'sdr:ofdm:USBTraceEnvironment', ...
            'USB debug environment must be supplied before the IO host starts.');
        result.output.USBDebugEnabled = true;
    end
    tx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'tx.bin'),cfg,"tx",Role="consumer");
    resources('TX') = tx;
    rx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'rx.bin'),cfg,"rx",Role="producer");
    resources('RX') = rx;
    control = sdr.ofdm.ViewerControl(fullfile(jobDirectory,'control.bin'));
    resources('Control') = control;
    if isfield(saved,'MockAirOutgoingFile')
        airCfg = cfg;
        airCfg.TxCapacity = option(saved,'MockAirCapacity',8);
        airCfg.RxCapacity = airCfg.TxCapacity;
        airTX = sdr.ofdm.NativeIQMailbox(string(saved.MockAirOutgoingFile),airCfg,"tx",Role="producer");
        resources('AirTX') = airTX;
        airRX = sdr.ofdm.NativeIQMailbox(string(saved.MockAirIncomingFile),airCfg,"rx",Role="consumer");
        resources('AirRX') = airRX;
        result.output.MockAirUsed = true;
    end
    build = sdr.buildNativeTransport(); result.output.Build = build;
    setenv('PATH',char(strjoin([build.RuntimeDirectories,string(resources('PreviousPath'))],string(pathsep))));
    capabilities = sdr.nativeTransport('capabilities');
    assert(capabilities.ChannelSchemaVersion==2 ...
        && capabilities.MaxChannelsPerDirection>=max(numel(tx.Channels),numel(rx.Channels)) ...
        && string(capabilities.IQLayout)=="samples-by-channel", ...
        'sdr:ofdm:MIMOStreamSchema','Loaded native MEX lacks the requested channel schema.');
    if isfield(cfg,'FaultDiagnostics') && cfg.FaultDiagnostics.Enabled
        sdr.buildNativeTransport(Component="nativeUSBTrace");
        sdr.nativeUSBTrace('start',double(cfg.Mock));
        resources('TraceActive') = true;
    end
    sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'io-ready.mat'), ...
        struct('PID',feature('getpid'),'UTC',utcNow(),'Mode',mode, ...
        'ChannelSchemaVersion',2,'TX',tx.stats(),'RX',rx.stats(),'Build',build));
    publishLive(0,true);
    waitClock = tic; parentClock = tic; alive = parentAlive(parentPID);
    while true
        command = control.read();
        if command.Stop || isfile(fullfile(jobDirectory,'stop')) || ~alive
            result.output.StopReason = "StoppedBeforeGo"; break;
        end
        assert(toc(waitClock)<startTimeout,'sdr:ofdm:MIMOStreamStartTimeout', ...
            'Timed out waiting for all workers before native start.');
        if isfile(fullfile(jobDirectory,'go'))
            % Recheck immediately before opening a native/radio context.
            command = control.read(); alive = parentAlive(parentPID);
            if command.Stop || isfile(fullfile(jobDirectory,'stop')) || ~alive
                result.output.StopReason = "StoppedBeforeGo"; break;
            end
            result.output.GoObserved = true;
            sdr.nativeTransport('start',cfg); resources('Active') = true;
            result.output.NativeStarted = true; result.output.TxStopped = false;
            result.output.HardwareUsed = mode=="pluto";
            sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'io-started.mat'), ...
                struct('PID',feature('getpid'),'UTC',utcNow(),'Mode',mode, ...
                'HardwareUsed',mode=="pluto",'MaxSeconds',cfg.MaxSeconds));
            break;
        end
        if toc(parentClock)>=1, alive = parentAlive(parentPID); parentClock = tic; end
        pause(0.005);
    end
    if resources('Active')
        txEnabled = any(string(cfg.Direction)==["both","tx"]);
        clock = tic; lastStats = -Inf; parentClock = tic;
        liveState = "running";
        while toc(clock)<duration+grace
            iteration = tic; command = control.read();
            if command.Stop || isfile(fullfile(jobDirectory,'stop'))
                result.output.StopReason = "StopRequested"; break;
            end
            if toc(parentClock)>=1
                alive = parentAlive(parentPID); parentClock = tic;
                if ~alive, result.output.StopReason = "ParentExited"; break; end
            end
            worked = false;
            % Bound each drain so TX/control/status cannot starve under RX load.
            for k = 1:cfg.RxCapacity
                if ~transferRX(), break; end
                worked = true;
            end
            if txEnabled
                txClock = tic;
                if ~hasPending
                    [pending,~] = tx.read(); hasPending = ~isempty(pending);
                end
                if hasPending && sdr.nativeTransport('enqueue',pending)
                    if ~isempty(airTX)
                        % Match the native s16 TX / signed 12-bit RX conversion.
                        airIQ = complex(round(round(real(pending)*32767)/16)/2048, ...
                            round(round(imag(pending)*32767)/16)/2048);
                        if airTX.write(airIQ), airWritten = airWritten+1;
                        else, airDrops = airDrops+1; end
                    end
                    hasPending = false; pending = []; worked = true;
                    service.TXBlocks = service.TXBlocks+1;
                end
                service.MaxTXServiceSeconds = max(service.MaxTXServiceSeconds,toc(txClock));
            end
            now = toc(clock);
            if now-lastStats>=0.02
                if isfinite(lastStats)
                    service.MaxStatusGapSeconds = max(service.MaxStatusGapSeconds,now-lastStats);
                end
                status = sdr.nativeTransport('stats'); lastStats = now;
                assert(isempty(status.Error),'sdr:ofdm:MIMOStreamNative','Native I/O failed: %s',status.Error);
                if ~status.Running, result.output.StopReason = "NativeFinished"; break; end
            end
            service.Iterations = service.Iterations+1;
            service.MaxIterationSeconds = max(service.MaxIterationSeconds,toc(iteration));
            publishLive(toc(clock),false);
            if ~worked, pause(0.001); end
        end
        service.ElapsedSeconds = toc(clock);
        if strlength(result.output.StopReason)==0, result.output.StopReason = "NativeMaxSeconds"; end
        finishNative();
    end
catch exception
    result.Error = string(getReport(exception,'extended','hyperlinks','off'));
    result.output.StopReason = "Error";
    if ~isempty(clock), service.ElapsedSeconds = toc(clock); end
    if resources('Active')
        try
            finishNative();
        catch
            % Any rejected native command may have already released its session.
            try
                result.output.NativeStats = sdr.nativeTransport('stop');
            catch
                % The MEX exception path also shuts down its native session.
            end
            resources('Active') = false; result.output.TxStopped = true;
        end
    end
end
if resources('TraceActive') && ~resources('Active'), finishTrace(); end
result.output.PendingTX = double(hasPending);
result.output.IPCDrops = dropped; result.output.NativeRxIndexGaps = gaps;
result.output.ForwardedRXBlocks = forwarded; result.output.Service = service;
result.output.MockAirDrops = airDrops; result.output.MockAirTXBlocks = airWritten;
result.output.MockAirRXBlocks = airRead; result.output.MockAirEmptyReads = airEmpty;
if ~isempty(tx), result.output.MailboxStats.TX = tx.stats(); end
if ~isempty(rx), result.output.MailboxStats.RX = rx.stats(); end
if ~isempty(airTX), result.output.MailboxStats.MockAirTX = airTX.stats(); end
if ~isempty(airRX), result.output.MailboxStats.MockAirRX = airRX.stats(); end
stats = result.output.NativeStats;
if isfield(stats,'EnqueuedBlocks') && isfield(stats,'CompletedDataBlocks')
    result.output.NativeTXUncompleted = max(0,stats.EnqueuedBlocks-stats.CompletedDataBlocks);
end
% Explicit aliases keep result readers compatible with existing native workers.
result.output.NativeStatistics = result.output.NativeStats;
result.output.NativeBuild = result.output.Build;
liveState = "stopped";
if strlength(result.Error)>0, liveState = "error"; end
publishLive(service.ElapsedSeconds,true);
sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'io-result.mat'),result);
releaseResources(resources); clear cleanup;

    function publishLive(elapsedSeconds,force)
        if ~force && toc(liveClock)<0.2, return; end
        liveClock = tic;
        native = status;
        if ~isempty(fieldnames(result.output.NativeStats)), native = result.output.NativeStats; end
        currentService = service; currentService.ElapsedSeconds = elapsedSeconds;
        snapshot = struct('SchemaVersion',1,'UTC',utcNow(),'State',liveState, ...
            'Error',result.Error,'NativeStarted',result.output.NativeStarted, ...
            'TxStopped',result.output.TxStopped,'HardwareUsed',result.output.HardwareUsed, ...
            'NativeStats',native,'MailboxStats',struct(), ...
            'IPCDrops',dropped,'PendingTX',double(hasPending),'NativeTXUncompleted',0, ...
            'NativeRxIndexGaps',gaps,'ForwardedRXBlocks',forwarded,'Service',currentService);
        if isfield(native,'EnqueuedBlocks') && isfield(native,'CompletedDataBlocks')
            snapshot.NativeTXUncompleted = max(0,native.EnqueuedBlocks-native.CompletedDataBlocks);
        end
        % Reuse the most recent normal native status poll; never query the
        % native session or copy IQ just to refresh the viewer.
        try
            if ~isempty(tx), snapshot.MailboxStats.TX = tx.stats(); end
            if ~isempty(rx), snapshot.MailboxStats.RX = rx.stats(); end
            sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'io-live.mat'),snapshot);
        catch
            % A transient viewer write failure must not stop the I/O service.
        end
    end
    function yes = transferRX()
        transferClock = tic;
        [iq,meta] = sdr.nativeTransport('read'); yes = ~isempty(iq);
        if yes
            if ~isempty(airRX)
                % Native RX supplies cadence/identity; the peer supplies samples.
                [peerIQ,~] = airRX.read();
                if isempty(peerIQ)
                    iq(:) = 0; airEmpty = airEmpty+1;
                else
                    iq = peerIQ; airRead = airRead+1;
                end
            end
            gap = meta.Index~=lastIndex+1;
            if gap, gaps = gaps+max(1,meta.Index-lastIndex-1); end
            lastIndex = meta.Index;
            if isfield(meta,'Discontinuity'), gap = gap || meta.Discontinuity; end
            meta.Discontinuity = gap;
            if rx.write(iq,meta), forwarded = forwarded+1;
            else, dropped = dropped+1; end
            service.RXBlocks = service.RXBlocks+1;
        end
        service.MaxRXTransferSeconds = max(service.MaxRXTransferSeconds,toc(transferClock));
    end
    function finishNative()
        if resources('TraceActive'), sdr.nativeUSBTrace('freeze'); end
        sdr.nativeTransport('quiesce');
        % Snapshot after all native threads join, before stop destroys the ring.
        % IQ is returned only for the first fault; healthy sessions keep it empty.
        try
            result.output.FaultDiagnostics = sdr.nativeTransport('fault');
            result.output.FaultDiagnostics.UTC = utcNow();
            result.output.FaultDiagnostics.NativeConfig = cfg;
        catch diagnosticException
            result.output.FaultDiagnosticsCaptureError = string(getReport( ...
                diagnosticException,'extended','hyperlinks','off'));
        end
        tailClock = tic; before = service.RXBlocks;
        while toc(tailClock)<min(3,max(0.05,grace))
            if ~transferRX(), break; end
        end
        service.TailBlocks = service.RXBlocks-before; service.TailSeconds = toc(tailClock);
        result.output.NativeStats = sdr.nativeTransport('stop');
        resources('Active') = false; result.output.TxStopped = true;
        finishTrace();
    end
    function finishTrace()
        if ~resources('TraceActive'), return; end
        try
            sdr.nativeUSBTrace('freeze');
            result.output.USBTrace = sdr.nativeUSBTrace('stop');
            resources('TraceActive') = false;
            result.output.USBTrace.UTC = utcNow();
        catch traceException
            result.output.USBTraceCaptureError = string(getReport(traceException,'extended','hyperlinks','off'));
        end
    end
end

function [cfg,mode,duration,grace,timeout,parentPID] = validateJob(saved)
id = 'sdr:ofdm:MIMOStreamConfig';
assert(all(isfield(saved,{'cfg','Mode'})),id,'Job requires explicit cfg and Mode.');
cfg = saved.cfg; mode = string(saved.Mode);
assert(isstruct(cfg) && isscalar(cfg) && isscalar(mode) && any(mode==["simulation","pluto"]), ...
    id,'Select simulation or pluto with a scalar native configuration.');
assert(isfield(cfg,'Mock') && isa(cfg.Mock,'double') && isreal(cfg.Mock) ...
    && isscalar(cfg.Mock) && cfg.Mock==double(mode=="simulation"),id,'Mode and native Mock disagree.');
required = {'Direction','BlockSamples','SampleRateHz','TxCapacity','RxCapacity','TxChannels','RxChannels'};
assert(all(isfield(cfg,required)),id,'Native multichannel configuration is incomplete.');
assert(isscalar(string(cfg.Direction)) && any(string(cfg.Direction)==["both","tx","rx"]),id,'Invalid direction.');
assert(isfield(cfg,'ChannelSchemaVersion') && isequal(cfg.ChannelSchemaVersion,2),id,'Explicit schema version 2 is required.');
validateattributes(cfg.BlockSamples,{'double'},{'scalar','real','finite','integer','>=',8192,'<=',1048576});
assert(mod(cfg.BlockSamples,2)==0,id,'Native block sample count must be even.');
validateattributes(cfg.SampleRateHz,{'double'},{'scalar','real','finite','>=',65105,'<=',61440000});
validateattributes(cfg.TxCapacity,{'double'},{'scalar','real','finite','integer','>=',1,'<=',16});
validateattributes(cfg.RxCapacity,{'double'},{'scalar','real','finite','integer','>=',1,'<=',64});
assert(isfield(cfg,'PeakAmplitude'),id,'An explicit TX peak guard is required.');
validateattributes(cfg.PeakAmplitude,{'double'},{'vector','real','finite','positive','<=',0.8});
assert(isscalar(cfg.PeakAmplitude) || numel(cfg.PeakAmplitude)==numel(cfg.TxChannels), ...
    id,'TX peak guard must be scalar or one value per TX channel.');
assert((cfg.TxCapacity*numel(cfg.TxChannels)+cfg.RxCapacity*numel(cfg.RxChannels)) ...
    *cfg.BlockSamples<=16777216,id,'Native queue channel-sample cap exceeded.');
grace = option(saved,'GraceSeconds',2); timeout = option(saved,'StartTimeoutSeconds',180);
validateattributes(grace,{'double'},{'scalar','real','finite','>=',0,'<=',3});
validateattributes(timeout,{'double'},{'scalar','real','finite','positive','<=',600});
if isfield(saved,'DurationSeconds'), duration = saved.DurationSeconds;
else
    assert(isfield(cfg,'MaxSeconds'),id,'DurationSeconds or native MaxSeconds is required.');
    duration = cfg.MaxSeconds-grace;
end
validateattributes(duration,{'double'},{'scalar','real','finite','positive','<=',3600-grace});
cfg.MaxSeconds = duration+grace;
parentPID = option(saved,'ParentPID',0);
validateattributes(parentPID,{'double'},{'scalar','real','finite','integer','nonnegative','<=',double(intmax('int32'))});
airFields = {'MockAirOutgoingFile','MockAirIncomingFile','MockAirCapacity'};
hasAir = any(isfield(saved,airFields));
assert(~(hasAir || any(isfield(cfg,airFields))) || mode=="simulation", ...
    id,'Mock air relay is forbidden in hardware mode.');
if hasAir
    assert(all(isfield(saved,airFields(1:2))),id,'Mock air relay requires both file paths.');
    outgoing = string(saved.MockAirOutgoingFile); incoming = string(saved.MockAirIncomingFile);
    assert(isscalar(outgoing) && isscalar(incoming) && strlength(outgoing)>0 ...
        && strlength(incoming)>0 && outgoing~=incoming,id,'Invalid mock air relay paths.');
    validateattributes(option(saved,'MockAirCapacity',8),{'double'}, ...
        {'scalar','real','finite','integer','>=',1,'<=',64});
end
if mode=="pluto"
    assert(isfield(cfg,'Connection') && any(strcmp(cfg.Connection,{'antennas','cable'})) ...
        && isfield(cfg,'Serial') && strlength(string(cfg.Serial))>0,id, ...
        'Streaming RF requires an explicit antenna/cable connection and device serial.');
    assert(all(isfield(cfg,{'TxGainDb','RxGainDb'})),id,'Explicit TX and RX gains are required.');
    validateattributes(cfg.TxGainDb,{'double'},{'vector','real','finite','>=',-89.75,'<=',0});
    validateattributes(cfg.RxGainDb,{'double'},{'vector','real','finite','>=',0,'<=',73});
    if strcmp(cfg.Connection,'cable')
        assert(all(cfg.TxGainDb<=-40) && all(cfg.PeakAmplitude<=0.2),id, ...
            'Direct cable requires TX gain <= -40 dB and peak <= 0.2.');
    end
    assert((isscalar(cfg.TxGainDb) || numel(cfg.TxGainDb)==numel(cfg.TxChannels)) ...
        && (isscalar(cfg.RxGainDb) || numel(cfg.RxGainDb)==numel(cfg.RxChannels)),id, ...
        'Gain vectors must match physical channel counts.');
    assert(~any(isfield(cfg,{'MockTxStrideBytes','MockTxOffsets','MockRxStrideBytes', ...
        'MockRxOffsets','MockRxGainLinear','MockFault'})),id,'Mock controls cannot configure RF.');
end
end
function value = option(saved,name,fallback)
value = fallback;
if isfield(saved,name), value = saved.(name); end
end
function alive = parentAlive(pid)
alive = true;
if pid==0, return; end
try
    parent = System.Diagnostics.Process.GetProcessById(pid);
    alive = ~parent.HasExited; parent.Dispose();
catch
    alive = false;
end
end
function value = utcNow()
value = string(datetime('now','TimeZone','UTC','Format',"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"));
end
function releaseResources(resources)
% Cleanup captures only a stable handle container, never a nested workspace.
if resources('Active')
    try
        sdr.nativeTransport('stop');
    catch
        % Keep cleanup idempotent after an earlier MEX shutdown.
    end
    resources('Active') = false;
end
if resources('TraceActive')
    try
        sdr.nativeUSBTrace('stop');
    catch
    end
    resources('TraceActive') = false;
end
for key = {'TX','RX','Control','AirTX','AirRX'}
    value = resources(key{1});
    if ~isempty(value), value.close(); resources(key{1}) = []; end
end
setenv('PATH',resources('PreviousPath'));
setenv('LIBUSB_DEBUG',resources('PreviousUSBDebug'));
end
