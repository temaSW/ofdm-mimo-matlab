function output = runNativeStream(cfg,options)
%RUNNATIVESTREAM Bounded asynchronous IIO transport with fixed or adaptive PHY.
% Build/load is explicit here, never in setup. Simulation uses a native IQ mock.
arguments
    cfg (1,1) struct
    options.OnUpdate = []
    options.BeforeStart = []
    options.ShouldStop = []
    options.UpdateRateHz (1,1) double {mustBePositive,mustBeFinite,mustBeLessThanOrEqual(options.UpdateRateHz,30)} = 10
    options.Profile = []
end
startupClock = tic;
startup = struct();
assert((isempty(options.OnUpdate) || isa(options.OnUpdate,'function_handle')) && ...
    (isempty(options.ShouldStop) || isa(options.ShouldStop,'function_handle')) && ...
    (isempty(options.BeforeStart) || isa(options.BeforeStart,'function_handle')), ...
    'sdr:NativeCallbacks','Callbacks must be function handles.');
assert(isfield(cfg,'Mode') && isscalar(string(cfg.Mode)) && ...
    any(string(cfg.Mode)==["simulation","pluto"]),'sdr:NativeMode', ...
    'Select simulation or explicit pluto mode before native transport access.');
assert(~isfield(cfg,'MIMO') || ~isfield(cfg.MIMO,'NumStreams') || cfg.MIMO.NumStreams==1, ...
    'sdr:NativeMIMOProtocol', ...
    'Streaming MIMO PHY is not integrated yet; use the explicit multichannel IQ transport API.');
seconds = setting(cfg,'StreamSeconds',10);
blockSamples = setting(cfg,'StreamBlockSamples',131072);
direction = string(setting(cfg,'StreamDirection',"both"));
traffic = string(setting(cfg,'StreamTraffic',"adaptive"));
processing = string(setting(cfg,'StreamRxProcessing',"inline"));
rxCapacity = setting(cfg,'StreamRxQueueBlocks',8);
txCapacity = setting(cfg,'StreamTxQueueBlocks',4);
validateattributes(seconds,{'numeric'},{'scalar','positive','finite','<=',3600});
validateattributes(blockSamples,{'numeric'},{'scalar','integer','>=',8192,'<=',1048576,'even'});
diagnosticCapture = setting(cfg,'StreamDiagnosticCapture',false);
validateattributes(diagnosticCapture,{'logical'},{'scalar'});
if diagnosticCapture
    % Four retained blocks plus the rolling predecessor; concatenation at return
    % can temporarily hold a second four-block copy, still below the sample cap.
    assert(9*blockSamples<=4e6,'sdr:NativeDiagnosticSize', ...
        'Diagnostic capture needs blockSamples <= floor(4e6/9).');
end
diagnosticBlocks = {}; diagnosticIndices = []; diagnosticTimes = [];
diagnosticGaps = false(1,0); diagnosticBestPower = -Inf; diagnosticFollowing = 0;
diagnosticPrevious = []; diagnosticPreviousIndex = []; diagnosticPreviousTime = [];
diagnosticPreviousGap = false;
assert(any(direction==["both","tx","rx"]) && any(traffic==["fixed","adaptive"]) && ...
    any(processing==["inline","deferred"]),'sdr:NativeOptions','Invalid direction, traffic or RX mode.');
assert(traffic~="adaptive" || (direction=="both" && processing=="inline"), ...
    'sdr:NativeAdaptiveOptions','Adaptive traffic needs both directions and inline PHY.');
assert(~isfield(cfg,'StreamWaveformFile') || strlength(string(cfg.StreamWaveformFile))==0, ...
    'sdr:NativeNewData','Native new-data experiment must not repeat an IQ file.');
if ~isfield(cfg,'Adaptive')
    defaults = sdr.ofdm.adaptiveConfig(); cfg.Adaptive = defaults.Adaptive;
end
ratePlan = sdr.plutoRatePlan(cfg.Radio);
factor = ratePlan.HostOversamplingFactor;
assert(any(factor==[1 2 4]) && mod(blockSamples,factor)==0,'sdr:NativeRate','Invalid rate conversion.');
assert(cfg.SampleRateHz==ratePlan.LogicalSampleRateHz,'sdr:NativeLogicalRate', ...
    'OFDM and radio logical sample rates must match.');
startup.ValidationSeconds = toc(startupClock);
phaseClock = tic;
warmup = struct('Enabled',false,'HardwareUsed',false,'Seconds',0);
preview = struct([]);
guiPreparationSeconds = 0;
warmupEnabled = setting(cfg,'StreamWarmup',true);
validateattributes(warmupEnabled,{'logical'},{'scalar'});
role = string(setting(cfg,'StreamRole',"self"));
assert(any(role==["self","sender","receiver"]),'sdr:NativeRole','Invalid stream role.');
if traffic=="adaptive" && warmupEnabled
    [warmup,preview] = sdr.ofdm.warmStreamPHY(cfg,blockSamples);
end
startup.PHYWarmupSeconds = toc(phaseClock);
phaseClock = tic;
profile = options.Profile;
if isempty(profile), profile = sdr.PerformanceProfile(); end
if traffic=="adaptive"
    stream = sdr.ofdm.AdaptiveStream(cfg,blockSamples,profile);
else
    cfg.ModulationOrder = 64;
    stream = sdr.ofdm.FixedFrameStream(cfg,blockSamples);
    profile = stream.Profile;
end
firstBlock = [];
firstBlockSeconds = 0;
if traffic=="fixed" && direction~="rx"
    prepareTimer = tic;
    firstBlock = stream.nextBlock();
    firstBlockSeconds = toc(prepareTimer);
end
limit = setting(cfg,'StreamDeferredBlocks',64);
validateattributes(limit,{'numeric'},{'scalar','integer','>=',1,'<=',256});
if processing~="deferred", limit = 1; end
assert(limit*blockSamples<=2^24,'sdr:NativeDeferredSize','Deferred storage exceeds sample cap.');
pending = cell(1,limit); metas = cell(1,limit); stored = 0; write = 1;
readLogCapacity = ceil(seconds*cfg.SampleRateHz*factor/blockSamples)+16;
assert(readLogCapacity<=1000000,'sdr:NativeLogSize', ...
    'Read log exceeds one million blocks. Reduce duration/rate or increase block size.');
logs = repmat(struct('Index',0,'ElapsedSeconds',0,'ReadSeconds',0),1,readLogCapacity);
readCount = 0; readSamples = 0; lastIndex = 0; maxAge = 0;
rxLevels = struct('Samples',0,'SumSquaredMagnitude',0,'MaxBlockRMS',0, ...
    'PeakMagnitude',0,'PeakComponent',0,'PeakBlockIndex',NaN,'PeakElapsedSeconds',NaN);
startup.StatePreparationSeconds = toc(phaseClock);
phaseClock = tic;
build = sdr.buildNativeTransport();
startup.NativeBuildSeconds = toc(phaseClock);
phaseClock = tic;
previousPath = getenv('PATH'); restorePath = onCleanup(@()setenv('PATH',previousPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(previousPath)],string(pathsep))));
serial = erase(string(cfg.Radio.RadioID),"sn:");
if string(cfg.Mode)=="pluto"
    assert(startsWith(string(cfg.Radio.RadioID),"sn:"),'sdr:NativeSerial', ...
        'Native hardware access requires an explicit Pluto serial.');
end
native = struct('BlockSamples',blockSamples,'SampleRateHz',cfg.SampleRateHz*factor, ...
    'PeakAmplitude',cfg.Radio.PeakAmplitude,'MaxSeconds',seconds, ...
    'RxCapacity',rxCapacity,'TxCapacity',txCapacity,'Mock',double(string(cfg.Mode)=="simulation"), ...
    'Direction',char(direction),'URI','','Serial',char(serial), ...
    'Connection',char(cfg.Radio.Connection),'TxGainDb',cfg.Radio.TxGainDb, ...
    'RxGainDb',cfg.Radio.RxGainDb,'RxGainSource',char(ratePlan.RxGainSource), ...
    'RFBandwidthHz',ratePlan.RFBandwidthHz,'CenterFrequencyHz',cfg.Radio.CenterFrequencyHz);
for name = ["TxFrequencyHz","RxFrequencyHz"]
    if isfield(cfg.Radio,name), native.(name) = cfg.Radio.(name); end
end
if isfield(cfg.Radio,'NativeURI'), native.URI = char(cfg.Radio.NativeURI); end
if ratePlan.HardwareFIREnabled
    fir = sdr.plutoFIR(ratePlan.OversamplingFactor);
    native.FIRConfig = fir.Config;
    native.FIRFactor = fir.Factor;
end
startup.NativeConfigurationSeconds = toc(phaseClock);
phaseClock = tic;
if ~isempty(options.BeforeStart)
    prepareGUI = tic;
    options.BeforeStart(preview);
    guiPreparationSeconds = toc(prepareGUI);
end
if ~isempty(options.OnUpdate), drawnow; end
startup.ViewerPreparationSeconds = toc(phaseClock);
phaseClock = tic;
% A pair barrier coordinates process readiness only; no link information crosses it.
if isfield(cfg,'StreamReadyFile') && isfield(cfg,'StreamStartFile')
    ready = fopen(cfg.StreamReadyFile,'w');
    assert(ready>=0,'sdr:FDDReady','Cannot publish FDD readiness.');
    fclose(ready);
    readyClock = tic;
    while ~isfile(cfg.StreamStartFile) && ~requestedStop(options.ShouldStop)
        assert(toc(readyClock)<180,'sdr:FDDStartTimeout','Timed out waiting for the other FDD node.');
        pause(0.05);
    end
end
startup.PairBarrierSeconds = toc(phaseClock);
if requestedStop(options.ShouldStop)
    output = struct('Succeeded',true,'StopReason',"requested-before-start", ...
        'hardware',struct('TxStopped',true,'HardwareUsed',false), ...
        'metrics',stream.metrics(eps),'performance',profile.snapshot());
    if diagnosticCapture
        output.RXDiagnostic = makeRXDiagnostic(diagnosticBlocks,diagnosticIndices, ...
            diagnosticTimes,diagnosticGaps,cfg.SampleRateHz*factor);
    end
    return;
end
cleanup = onCleanup(@stopSafely);
phaseClock = tic;
sdr.nativeTransport('start',native);
startup.NativeStartSeconds = toc(phaseClock);
startup.TotalBeforeLiveSeconds = toc(startupClock);
clock = tic;
lastUpdate = -Inf;
stoppedByRequest = false;
if ~isempty(firstBlock)
    accepted = sdr.nativeTransport('enqueue',firstBlock);
    assert(accepted,'sdr:NativeQueue','TX queue rejected initial new-data block.');
end
statsPeriod = 0;
if traffic=="adaptive", statsPeriod = 0.02; end
lastStatsTime = -Inf;
service = struct('QueueCapacitySeconds',rxCapacity*blockSamples/native.SampleRateHz, ...
    'BlockSeconds',blockSamples/native.SampleRateHz,'Iterations',0,'StatsCalls',0, ...
    'ViewerUpdates',0,'ViewerDeferrals',0,'ReadIndexGapBlocks',0, ...
    'MaxLoopSeconds',0,'MaxControlSeconds',0,'MaxStatsSeconds',0,'MaxReadSeconds',0, ...
    'MaxRXProcessingSeconds',0,'MaxTXServiceSeconds',0,'MaxViewerSeconds',0, ...
    'MaxIdleYieldSeconds',0,'MaxUnattributedSeconds',0,'OverBudgetIterations',0);
while toc(clock)<seconds
    loopTimer = tic;
    accounted = 0;
    phaseTimer = tic; stopRequested = requestedStop(options.ShouldStop);
    accounted = accounted+recordService('Control',phaseTimer);
    if stopRequested, stoppedByRequest = true; break; end
    if toc(clock)-lastStatsTime>=statsPeriod
        phaseTimer = tic; status = sdr.nativeTransport('stats');
        accounted = accounted+recordService('Stats',phaseTimer);
        lastStatsTime = toc(clock); service.StatsCalls = service.StatsCalls+1;
    end
    if ~isempty(status.Error), break; end
    if ~status.Running, break; end
    phaseTimer = tic;
    [iq,meta] = sdr.nativeTransport('read');
    accounted = accounted+recordService('Read',phaseTimer);
    if ~isempty(iq)
        phaseTimer = tic;
        acceptBlock(iq,meta,status.ElapsedSeconds+toc(clock)-lastStatsTime);
        accounted = accounted+recordService('RXProcessing',phaseTimer);
    end
    phaseTimer = tic;
    if direction~="rx"
        if traffic=="adaptive"
            stream.advance(toc(clock));
            block = [];
            if status.TxQueueDepth<2, block = stream.nextBlock(toc(clock)); end
        elseif status.TxQueueDepth<2
            timer = tic; block = stream.nextBlock(); profile.stop('NativeTxGeneration',timer);
        else
            block = [];
        end
        if ~isempty(block)
            accepted = sdr.nativeTransport('enqueue',block);
            if accepted
                % Reserve cached slots until the next stats refresh, including FB bursts.
                status.TxQueueDepth = status.TxQueueDepth+1;
            end
            if ~accepted
                % A background guard may stop transport between status polls.
                phaseStats = tic; status = sdr.nativeTransport('stats');
                accounted = accounted+recordService('Stats',phaseStats);
                lastStatsTime = toc(clock); service.StatsCalls = service.StatsCalls+1;
                if ~isempty(status.Error) || ~status.Running, break; end
            end
            assert(accepted,'sdr:NativeQueue','TX queue rejected a new-data block.');
        end
    end
    accounted = accounted+recordService('TXService',phaseTimer);
    if ~isempty(options.OnUpdate) && toc(clock)-lastUpdate>=1/options.UpdateRateHz
        % Refresh occupancy after PHY work; stale pre-read stats can miss a burst.
        phaseTimer = tic; status = sdr.nativeTransport('stats');
        accounted = accounted+recordService('Stats',phaseTimer);
        lastStatsTime = toc(clock); service.StatsCalls = service.StatsCalls+1;
        if traffic=="adaptive" && processing=="inline" && status.RxQueueDepth>1
            service.ViewerDeferrals = service.ViewerDeferrals+1;
        else
            guiTimer = tic;
            snapshot = struct('Hardware',status,'Metrics',stream.metrics(toc(clock)), ...
                'ElapsedSeconds',toc(clock),'ReadCount',readCount);
            if traffic=="adaptive"
                snapshot.Diagnostics = stream.Diagnostics;
                snapshot.Link = struct('MCS',stream.CurrentMCS,'Stage',stream.Stage, ...
                    'Sequence',stream.Sequence,'FeedbackAccepted',stream.FeedbackAccepted);
            end
            options.OnUpdate(snapshot);
            profile.stop('NativeViewerUpdate',guiTimer);
            accounted = accounted+recordService('Viewer',guiTimer);
            service.ViewerUpdates = service.ViewerUpdates+1;
            lastUpdate = toc(clock);
        end
    end
    if isempty(iq)
        yieldTimer = tic;
        pause(0.001);
        if ~isempty(options.OnUpdate), profile.stop('GUIEventPump',yieldTimer); end
        accounted = accounted+recordService('IdleYield',yieldTimer);
    end
    elapsed = toc(loopTimer);
    service.Iterations = service.Iterations+1;
    service.MaxLoopSeconds = max(service.MaxLoopSeconds,elapsed);
    service.MaxUnattributedSeconds = max(service.MaxUnattributedSeconds,max(0,elapsed-accounted));
    service.OverBudgetIterations = service.OverBudgetIterations+double(elapsed>service.QueueCapacitySeconds);
    if ~isempty(options.OnUpdate), profile.add('GUIServiceLoop',elapsed); end
end
% Native threads must stop before deferred PHY, serialization or returning.
hardware = sdr.nativeTransport('quiesce');
liveSeconds = toc(clock);
status = hardware;
tailAtStop = hardware.RxQueueDepth;
drainTimer = tic; drained = 0;
for k = 1:rxCapacity
    [iq,meta] = sdr.nativeTransport('read');
    if isempty(iq), break; end
    acceptBlock(iq,meta,hardware.ElapsedSeconds+toc(drainTimer));
    drained = drained+1;
end
drainSeconds = toc(drainTimer);
hardware = sdr.nativeTransport('stop'); clear cleanup;
hardware.TailBlocksAtQuiesce = tailAtStop;
hardware.StopDrainBlocks = drained;
hardware.StopDrainSeconds = drainSeconds;
service.RXBlocksProcessed = readCount;
output.Succeeded = isempty(hardware.Error);
output.StopReason = "time-limit";
if stoppedByRequest, output.StopReason = "requested"; end
if ~output.Succeeded, output.StopReason = string(hardware.Error); end
hardware.TxStopped = true; hardware.HardwareUsed = string(cfg.Mode)=="pluto";
hardware.RxGainDbIsFixed = ratePlan.RxGainDbIsFixed;
hardware.AppliedRxGainDbDefinition = "Startup hardwaregain readback; in AGC mode gain changes during reception and this is not a fixed or per-frame gain.";
hardware.ReadLog = logs(1:readCount); hardware.HardwareSampleRateHz = cfg.SampleRateHz*factor;
hardware.ValidSamples = hardware.ReadBlocks*blockSamples;
hardware.HostServicedSamples = readSamples;
hardware.MaxHostQueueAgeSeconds = maxAge;
hardware.ValidIQDurationSeconds = hardware.ValidSamples/(cfg.SampleRateHz*factor);
hardware.HostIQDurationSeconds = readSamples/(cfg.SampleRateHz*factor);
hardware.StreamContinuityProven = false;
hardware.UnderflowDefinition = "Latched ADI DMA status bit, sampled approximately once per second; counts flagged polling intervals, not samples/calls. IdleBlocks are intentional zero-idle, not hardware underflows.";
decodeTimer = tic;
if processing=="deferred"
    retained = min(stored,limit); oldest = 1;
    if stored>limit, oldest = write; end
    for k = 1:retained
        index = mod(oldest+k-2,limit)+1; meta = metas{index};
        meta.SubmittedSamples = hardware.CompletedDataBlocks*blockSamples;
        if k==1 && stored>limit, meta.Discontinuity = true; end
        stream.accept(pending{index},meta);
    end
end
decodeSeconds = toc(decodeTimer);
if traffic=="fixed"
    stream.accept(complex(zeros(0,1)),struct('SubmittedSamples', ...
        hardware.CompletedDataBlocks*blockSamples,'Discontinuity',false));
end
output.metrics = stream.metrics(toc(clock));
output.metrics.NativeLiveSeconds = liveSeconds;
output.metrics.DeferredDroppedBlocks = max(0,stored-limit);
output.metrics.ReceptionStatisticsComplete = processing=="inline" && hardware.RxDroppedBlocks==0 && hardware.RxQueueDepth==0;
if processing=="deferred"
    output.metrics.ReceptionStatisticsComplete = stored<=limit && hardware.RxDroppedBlocks==0 && hardware.RxQueueDepth==0;
end
hardwareLoss = hardware.HardwareUsed && ...
    (~hardware.HardwareOverflowAvailable || hardware.RxOverflowIntervals>0 || ...
    ~hardware.FinalRxFlagAvailable || hardware.FinalRxOverflow);
output.metrics.ReceptionStatisticsComplete = output.metrics.ReceptionStatisticsComplete && ...
    ~hardwareLoss && output.Succeeded;
output.metrics.DeferredDecodeSeconds = decodeSeconds;
output.metrics.UnprocessedTailBlocks = hardware.RxQueueDepth;
if direction~="both"
    output.metrics.PER = NaN; output.metrics.PERAvailable = false;
end
output.metrics.TransportServicedIQPerLiveSecond = hardware.ValidIQDurationSeconds/liveSeconds;
if ~output.metrics.ReceptionStatisticsComplete && isfield(output.metrics,'PER')
    output.metrics.PER = NaN; output.metrics.PERAvailable = false;
end
output.hardware = hardware; output.performance = profile.snapshot();
output.ServiceStatistics = service;
rxLevels.RMSAllServicedSamples = sqrt(rxLevels.SumSquaredMagnitude/max(1,rxLevels.Samples));
rxLevels.Definition = "Normalized native ADC I/Q; RMS includes idle and interference, not dBm.";
output.RXLevels = rxLevels;
if diagnosticCapture
    output.RXDiagnostic = makeRXDiagnostic(diagnosticBlocks,diagnosticIndices, ...
        diagnosticTimes,diagnosticGaps,cfg.SampleRateHz*factor);
end
output.TransportBackend = "native-libiio-0.21"; output.NativeBuild = build;
output.Startup = startup;
output.SetupWarmup = warmup; output.FirstBlockPreparationSeconds = firstBlockSeconds;
output.GUIPreparationSeconds = guiPreparationSeconds;
output.LogicalSampleRateHz = cfg.SampleRateHz; output.HardwareSampleRateHz = cfg.SampleRateHz*factor;
output.RadioRatePlan = ratePlan;
if ratePlan.HardwareFIREnabled, output.HardwareFIRProfile = fir; end
output.AdaptiveEnabled = traffic=="adaptive"; output.CodingEnabled = false;
output.MeasurementKind = string(cfg.Mode); output.GUIEnabled = ~isempty(options.OnUpdate);
output.ReceiverProcessing = processing; output.Direction = direction;
if traffic=="adaptive"
    output.LinkTimeline = stream.timingLog();
    output.history = stream.History; output.diagnostics = stream.Diagnostics;
    output.link = struct('MCS',stream.CurrentMCS,'Stage',stream.Stage, ...
        'Sequence',stream.Sequence,'FeedbackAccepted',stream.FeedbackAccepted);
else
    output.frames = stream.Records;
end
output.Note = "New payload and sequence; one enqueue per packet, independent native TX/RX workers. Zero-idle fills unused TX time. One-radio self-reception, not two physical nodes or hard-real-time proof. No FEC.";
output.StreamRole = role;
if role~="self"
    output.Note = "Distributed FDD endpoint; payload and feedback cross separate RF channels. No FEC or hard-real-time guarantee.";
end
clear restorePath;
    function elapsed = recordService(name,phaseClock)
        elapsed = toc(phaseClock);
        field = ['Max' name 'Seconds'];
        service.(field) = max(service.(field),elapsed);
        profile.add(['NativeService' name],elapsed);
    end
    function acceptBlock(blockIQ,blockMeta,nativeElapsed)
        readCount = readCount+1;
        assert(readCount<=numel(logs),'sdr:NativeLogLimit','Read log cap exceeded.');
        assert(size(blockIQ,2)==1,'sdr:NativeMIMOProtocol', ...
            'The current streaming PHY accepts one complex RX column.');
        logs(readCount) = struct('Index',blockMeta.Index, ...
            'ElapsedSeconds',blockMeta.ElapsedSeconds,'ReadSeconds',blockMeta.ReadSeconds);
        readSamples = readSamples+size(blockIQ,1);
        power = real(blockIQ).^2+imag(blockIQ).^2;
        rxLevels.Samples = rxLevels.Samples+numel(blockIQ);
        rxLevels.SumSquaredMagnitude = rxLevels.SumSquaredMagnitude+sum(power);
        rxLevels.MaxBlockRMS = max(rxLevels.MaxBlockRMS,sqrt(mean(power)));
        rxLevels.PeakMagnitude = max(rxLevels.PeakMagnitude,sqrt(max(power)));
        peak = max([abs(real(blockIQ));abs(imag(blockIQ))]);
        if peak>rxLevels.PeakComponent
            rxLevels.PeakComponent = peak;
            rxLevels.PeakBlockIndex = blockMeta.Index;
            rxLevels.PeakElapsedSeconds = blockMeta.ElapsedSeconds;
        end
        maxAge = max(maxAge,max(0,nativeElapsed-blockMeta.ElapsedSeconds));
        gap = blockMeta.Index~=lastIndex+1;
        service.ReadIndexGapBlocks = service.ReadIndexGapBlocks+max(0,blockMeta.Index-lastIndex-1);
        lastIndex = blockMeta.Index;
        if diagnosticCapture
            currentPower = mean(abs(blockIQ).^2);
            if currentPower>diagnosticBestPower
                diagnosticBestPower = currentPower;
                diagnosticBlocks = {blockIQ}; diagnosticIndices = blockMeta.Index;
                diagnosticTimes = blockMeta.ElapsedSeconds; diagnosticGaps = gap;
                if ~isempty(diagnosticPrevious)
                    diagnosticBlocks = [{diagnosticPrevious},diagnosticBlocks]; % At most four blocks.
                    diagnosticIndices = [diagnosticPreviousIndex,diagnosticIndices];
                    diagnosticTimes = [diagnosticPreviousTime,diagnosticTimes];
                    diagnosticGaps = [diagnosticPreviousGap,diagnosticGaps];
                end
                diagnosticFollowing = 2;
            elseif diagnosticFollowing>0
                diagnosticBlocks{end+1} = blockIQ; % At most two following blocks.
                diagnosticIndices(end+1) = blockMeta.Index;
                diagnosticTimes(end+1) = blockMeta.ElapsedSeconds;
                diagnosticGaps(end+1) = gap;
                diagnosticFollowing = diagnosticFollowing-1;
            end
            diagnosticPrevious = blockIQ; diagnosticPreviousIndex = blockMeta.Index;
            diagnosticPreviousTime = blockMeta.ElapsedSeconds; diagnosticPreviousGap = gap;
        end
        if processing=="deferred"
            pending{write} = blockIQ; metas{write} = struct('SubmittedSamples',readSamples,'Discontinuity',gap);
            write = mod(write,limit)+1; stored = stored+1;
        elseif traffic=="adaptive"
            stream.accept(blockIQ,gap,toc(clock));
        else
            stream.accept(blockIQ,struct('SubmittedSamples',status.CompletedDataBlocks*blockSamples,'Discontinuity',gap));
        end
    end
end
function value = setting(cfg,name,fallback)
value = fallback;
if isfield(cfg,name), value = cfg.(name); end
end
function stopSafely()
try
    sdr.nativeTransport('stop');
catch exception
    if ~contains(exception.message,'Transport is not active')
        warning('sdr:NativeStop','Cleanup: %s',exception.message);
    end
end
end

function stopped = requestedStop(callback)
stopped = ~isempty(callback) && callback();
end

function diagnostic = makeRXDiagnostic(blocks,indices,times,gaps,sampleRateHz)
iq = complex(zeros(0,1)); startIndex = NaN; peak = NaN; rmsAmplitude = NaN;
if ~isempty(blocks)
    iq = vertcat(blocks{:});
    startIndex = indices(1);
    peak = max(abs(iq)); rmsAmplitude = sqrt(mean(abs(iq).^2));
end
diagnostic = struct('IQ',iq,'StartBlockIndex',startIndex,'BlockIndices',indices, ...
    'Consecutive',~isempty(indices) && all(diff(indices)==1) && ~any(gaps(2:end)), ...
    'SampleRateHz',sampleRateHz,'PeakAmplitude',peak,'RMSAmplitude',rmsAmplitude, ...
    'BlockElapsedSeconds',times,'Discontinuities',gaps);
end
