function output = muFastRadioLoop(cfg,native,role,directory,readiness,ownerID,stopDirectory,stopFile,parallelEngine,parallelTelemetry,bsWorkers)
%MUFASTRADIOLOOP One persistent native session; no IQ files in CSI/DATA loop.
computeGuard=sdr.ofdm.muFastComputeGuard(cfg); %#ok<NASGU>
if nargin<5, readiness=[]; end
if nargin<6, ownerID=""; end
if nargin<7, stopDirectory=directory; end
if nargin<8, stopFile=""; end
if nargin<9, parallelEngine=[]; end
if nargin<10, parallelTelemetry=[]; end
if nargin<11, bsWorkers=[]; end
independent=role=="bs" && isfield(cfg.Fast,'IndependentBS');
assert(independent==~isempty(bsWorkers),'sdr:ofdm:BSWorker','Independent BS needs dedicated workers.');
stopPaths=unique([string(fullfile(directory,'stop')),string(fullfile(stopDirectory,'stop')),string(stopFile)],'stable');
stopPaths=stopPaths(strlength(stopPaths)>0);
if cancelled()
    output=notStarted("Cancelled before readiness.",readiness); return;
end
continuous=isfield(cfg.Fast,'ContinuousUE');
mockIQ=isfield(cfg.Fast,'MockIQ');
assert(~mockIQ || (continuous && native.Mock && cfg.Mode=="simulation" && cfg.Fast.UseNativeMock), ...
    'sdr:ofdm:MockIQ','Synthetic IQ must never enter hardware.');
nodes = sdr.ofdm.muFastNodes(cfg);
ulSettings=sdr.ofdm.muFastULConfig(cfg); ulControl=[];
liveLimits=sdr.ofdm.muFastLimits(cfg); lastLive=-Inf;
rsmaClock=[]; lastService=NaN; lastReadTick=NaN;
native.TxKernelBuffers=liveLimits.TxKernelBuffers;
traceEnqueue=isfield(native,'TxEnqueueTraceCapacity');
if traceEnqueue
    capabilities=sdr.nativeTransport('capabilities');
    assert(isfield(capabilities,'SupportsTxEnqueueTrace') && capabilities.SupportsTxEnqueueTrace==1, ...
        'sdr:ofdm:MUFastNativeVersion','BS enqueue tracing requires an updated nativeTransport MEX.');
end
if isfield(cfg.Fast,'SerializedIO'), native.SerializedIO=double(cfg.Fast.SerializedIO); end
if isfield(native,'SerializedIO') && native.SerializedIO==1
    capabilities=sdr.nativeTransport('capabilities');
    assert(isfield(capabilities,'SupportsSerializedIO') && capabilities.SupportsSerializedIO==1, ...
        'sdr:ofdm:MUFastNativeVersion','SerializedIO requires an updated nativeTransport MEX in this worker.');
end
sessionWindow=struct(); windowPath=fullfile(stopDirectory,'live-window.mat');
feedbackPlan = sdr.ofdm.muFastFeedbackPlan(cfg);
feedbackCopies=sdr.ofdm.muFastFeedbackCopies(cfg);
steady=sdr.ofdm.muFastSteadySchedule(cfg);
recoveryTest=steady.Enabled && steady.Mode=="recovery";
attempt=0; attemptActive=false; attemptTick=NaN; anchorTick=NaN;
activeSequence=cfg.Fast.Sequence; preparedEngines={};
attemptCaptures=zeros(1,3); anchorPath=fullfile(stopDirectory,'steady-anchor.txt');
sharedControl=steady.Enabled || sdr.ofdm.muFastRecoveryEnabled(cfg) ...
    || nodes.Topology=="independent" || string(stopDirectory)~=string(directory);
if role=="bs", ownerID=nodes.BSOwnerID;
elseif strlength(ownerID)==0
    assert(nodes.Topology=="paired",'sdr:ofdm:MUFastTopology','A scalar UE requires explicit OwnerID.');
    ownerID=nodes.UEs(1).OwnerID;
end
owner=nodes.Devices([nodes.Devices.OwnerID]==string(ownerID));
assert(isscalar(owner) && owner.Role==string(role),'sdr:ofdm:MUFastOwner','Owner/role mismatch.');
if nodes.Topology=="independent"
    assert((cfg.Mode=="simulation" && cfg.Fast.UseNativeMock && isfield(native,'Mock') && native.Mock==1) || ulSettings.Enabled, ...
        'sdr:ofdm:MUFastTopology','Independent native owners are mock-only until RF timing qualification.');
    assert(isfield(native,'Serial') && strcmpi(string(native.Serial),erase(owner.RadioID,"sn:")), ...
        'sdr:ofdm:MUFastOwner','Native serial must match its configured owner.');
end
scalarUE=role=="ue" && isscalar(owner.UEIDs);
if ulSettings.Enabled
    user=0; if scalarUE, user=owner.UEIDs; end
    ulControl=sdr.ofdm.MUFastULControl(cfg,stopDirectory,ownerID,user);
    ulResources=containers.Map({'Control'},{ulControl});
    ulCleanup=onCleanup(@()closeULResources(ulResources));
    if scalarUE
        assert(isfield(native,'TXPermitMode') && native.TXPermitMode==1 ...
            && native.TXPermitMaxBlocks==1+double(sdr.ofdm.rsmaFDMAEnabled(cfg)), ...
            'sdr:ofdm:MUULNative','Independent UE requires native generation gating.');
    end
end
parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
ioSettings=sdr.ofdm.muFastIOProfileConfig(cfg);
assert(~ioSettings.Enabled || ~steady.Enabled,'sdr:ofdm:MUFastIOProfileConfig', ...
    'I/O profiling does not support independent steady diagnostic attempts.');
ioProfile=[]; ackCapture=[]; captureSequenceActive=NaN; captureCycleActive=NaN;
mailboxStageTicks=zeros(1,2);
pendingUser=0; pendingSequence=0;
loopProfileOpen=false;
parallelUE=parallelSettings.Enabled && role=="ue" && ~scalarUE;
sharedControl=sharedControl || parallelSettings.Enabled;
parallelPrepared=false;
rxDrainLimit=1;
if parallelUE, rxDrainLimit=8; end % Preserve the legacy parallel-owner default.
if ~isempty(liveLimits.RXDrainBlocks), rxDrainLimit=liveLimits.RXDrainBlocks; end
backlog=struct('Enabled',false,'HighWaterBlocks',24,'KeepBlocks',4);
if isfield(cfg.Fast,'RXBacklog'), backlog=cfg.Fast.RXBacklog; end
validateattributes(backlog.Enabled,{'logical'},{'scalar'});
validateattributes(backlog.HighWaterBlocks,{'double'},{'scalar','integer','>=',2,'<=',64});
validateattributes(backlog.KeepBlocks,{'double'},{'scalar','integer','>=',1,'<',backlog.HighWaterBlocks});
discardEnabled=backlog.Enabled && role=="ue" && sdr.ofdm.muFastRecoveryEnabled(cfg);
fresh=false;
if ~isempty(readiness)
    age=seconds(datetime('now','TimeZone','UTC')-readiness.FinishedUTC);
    fresh=readiness.Ready && ~readiness.Injected && readiness.ProcessID==feature('getpid') ...
        && isequaln(readiness.Configuration,cfg) ...
        && isequal(readiness.SessionToken,cfg.Fast.SessionToken) && readiness.Sequence==cfg.Fast.Sequence ...
        && age>=0 && age<=15;
end
if ~fresh, readiness=sdr.ofdm.muFastReadiness(cfg); end
if ~readiness.Ready
    output=notStarted(readiness.Error,readiness);
    return;
end
if cancelled()
    output=notStarted("Cancelled after readiness.",readiness); return;
end
assert(isfield(native,'Mock') && native.Mock==double(cfg.Mode=="simulation"), ...
    'sdr:ofdm:MUFastMode','Mode and native Mock must agree.');
assert(~liveLimits.Enabled || native.MaxSeconds>=liveLimits.NativeMaxSeconds, ...
    'sdr:ofdm:MUFastWindow','Native watchdog must cover startup, common window and shutdown.');
assert(isequal(native.RxChannels,owner.RXChannels) && isequal(native.TxChannels,owner.TXChannels), ...
    'sdr:ofdm:MUFastOwner','Native physical channels must match the transport owner.');
sdr.ofdm.muFastCheckTXKernel(native.TxKernelBuffers);
sdr.ofdm.muFastCheckRXClipping(cfg);
[~,native]=sdr.ofdm.muFastRXClipping(cfg,native);
users=nodes.UEs(ismember([nodes.UEs.UEID],owner.UEIDs));
[~,rxOrder]=ismember([users.RXChannel],native.RxChannels);
[~,txOrder]=ismember([users.TXChannel],native.TxChannels);
diagnostic=struct('Enabled',false,'TailSeconds',.15,'MaxTailBlocks',64,'MaxCaptureBlocks',256);
if isfield(cfg.Fast,'Diagnostic'), diagnostic=cfg.Fast.Diagnostic; end
validateattributes(diagnostic.Enabled,{'logical'},{'scalar'});
validateattributes(diagnostic.TailSeconds,{'double'},{'scalar','finite','>=',0,'<=',.15});
validateattributes(diagnostic.MaxTailBlocks,{'double'},{'scalar','integer','>=',1,'<=',64});
validateattributes(diagnostic.MaxCaptureBlocks,{'double'},{'scalar','integer','>=',8,'<=',256});
diagEnabled=diagnostic.Enabled; trace=[]; captures={}; captureCount=0; deadlineSeen=false;
usbTraceEnabled=sdr.ofdm.muFastUSBTraceEnabled(cfg);
mockLiveDelay=struct('Stage',"",'Seconds',0); mockDelayUsed=false;
if isfield(cfg.Fast,'MockLiveDelay')
    mockLiveDelay=cfg.Fast.MockLiveDelay;
    assert(cfg.Mode=="simulation" && cfg.Fast.UseNativeMock && native.Mock==1 && diagEnabled, ...
        'sdr:ofdm:MUFastMockDelay','Live delay injection requires explicit diagnostic native mock.');
    assert(isscalar(mockLiveDelay) && any(string(mockLiveDelay.Stage)==["snapshot","save","movefile"]), ...
        'sdr:ofdm:MUFastMockDelay','Select snapshot, save or movefile.');
    validateattributes(mockLiveDelay.Seconds,{'double'},{'scalar','finite','>=',0,'<=',.5});
end
sequenceCapture=[]; tailCapacity=diagnostic.MaxCaptureBlocks; nextCaptureCycle=1;
captureSettings=struct('Enabled',true,'PreBlocks',2,'PostBlocks',24,'MaxWindows',32,'Cycles',[]);
if isfield(diagnostic,'SequenceCapture'), captureSettings=diagnostic.SequenceCapture; end
if diagEnabled && liveLimits.Enabled && captureSettings.Enabled
    if ~isempty(captureSettings.Cycles)
        validateattributes(captureSettings.Cycles,{'double'},{'vector','integer','finite','positive','<=',cfg.Fast.MaxCycles});
    end
    tailCapacity=max(1,floor(diagnostic.MaxCaptureBlocks/4));
    sequenceCapture=sdr.ofdm.MUFastCapture(diagnostic.MaxCaptureBlocks-tailCapacity, ...
        captureSettings.PreBlocks,captureSettings.PostBlocks,captureSettings.MaxWindows);
end
brackets=struct('BeforeTick',{},'AfterTick',{},'NativeElapsedSeconds',{}); completed=0;
if diagEnabled
    trace=sdr.ofdm.MUFastTrace(role); captures=cell(1,tailCapacity);
    trace.record('TraceReady','preparation',0,cfg.Fast.Sequence,0,0);
end
clock = tic;
profileEnabled = isfield(cfg.Fast,'ProfilePHY') && cfg.Fast.ProfilePHY;
profileMatlabEnabled = profileEnabled && isfield(cfg.Fast,'ProfileMATLAB') && cfg.Fast.ProfileMATLAB;
stageProfile = [];
if profileEnabled, stageProfile = sdr.ofdm.PHYStageProfile(role); end
profileStarted = false; profileActive = false;
profileCapture = struct('InputCaptured',false,'Triggered',false,'StartStep',NaN,'StartSeconds',NaN, ...
    'EndSeconds',NaN,'TriggerSeconds',0,'Error',"");
if profileMatlabEnabled
    status = profile('status');
    assert(strcmp(status.ProfilerStatus,'off'),'sdr:ofdm:MUFastProfile','An existing profiler session must be stopped first.');
end
engine = createEngine();
if steady.Enabled && ~recoveryTest
    preparedEngines=cell(1,3);
    for preparedIndex=1:3, preparedEngines{preparedIndex}=createEngine(preparedIndex); end
end
% Warm the exact role/callback/4096-buffer path before starting any I/O.
warmClock = tic;
n = (0:4095).'; idle = [.01*ones(4096,1) .01*exp(1j*2*pi*5000/cfg.SampleRateHz*n)];
if scalarUE, idle=idle(:,1); end
engine.push(idle,toc(clock)); engine.push(complex(zeros(size(idle))),toc(clock));
exchangeWarmup=struct(); exchangeLiveSnapshot=struct();
exchangeSettings=sdr.ofdm.muFastExchangeCaptureConfig(cfg);
if scalarUE && exchangeSettings.Enabled
    % A separate pure-IQ engine warms successful metadata mapping before RX.
    [exchangeWarmup,~,exchangeLiveSnapshot]=sdr.ofdm.muFastWarmExchangeCapture(cfg,owner.UEIDs);
    exchangeWarmup=rmfield(exchangeWarmup,'ModelBSRecord');
end
warmSeconds = toc(warmClock);
ioWarmSeconds=0;
if ioSettings.Enabled
    ioWarmClock=tic;
    ioProfile=sdr.ofdm.MUFastIOProfile(ioSettings,role);
    ioProfile.context('preparation',0,cfg.Fast.Sequence,0);
    for stageID=1:13, tick=ioProfile.nowTick(); ioProfile.finish(stageID,tick); end
    % Exercise slow read-gap/index-gap bookkeeping before RX is active.
    % Synthetic timestamps and counters are discarded by reset() below.
    tick=ioProfile.nowTick(); frequency=ioProfile.FrequencyHz;
    warmGap=(max(ioSettings.ServiceGapSeconds,.02)+.001)*frequency;
    ioProfile.finish(1,tick-(max(ioSettings.SlowSeconds,.002)+.001)*frequency);
    ioProfile.read(1,0,true,tick-2*warmGap,tick-2*warmGap+1,0,0);
    ioProfile.read(3,.1,true,tick-warmGap,tick-warmGap+1,32,1);
    ioProfile.read(0,0,false,tick,tick,0,1);
    ioProfile.read(4,.1,true,tick+1,tick+1,0,1);
    ioProfile.record('Warmup',0); ioProfile.snapshot();
    if role=="bs"
        tones=numel(cfg.ActiveCarriers);
        [wave,control]=sdr.ofdm.muFastFeedbackPair(cfg,{ones(tones,2),ones(tones,2)}, ...
            cfg.Fast.Sequence,cfg.Fast.SessionToken,[false false]);
        reports=repmat(struct('Valid',false,'Channel',[],'ACK',false,'DetectionRX',0,'ControlBits',false(0,1)),1,2);
        sdr.ofdm.muFastFeedbackReceive(wave,control,cfg,cfg.Fast.Sequence,cfg.Fast.SessionToken,reports,[],[],[],0,ioProfile);
        ackCapture=sdr.ofdm.MUFastACKCapture(ioSettings);
        ackCapture.start(cfg.Fast.Sequence,1,qpc());
        ackCapture.append(struct('IQ',complex(zeros(4096,2)), ...
            'Meta',struct('Index',1),'ReadTick',qpc()));
        ackCapture.finish(cfg.Fast.Sequence,"Complete",qpc(),[false false]); ackCapture.snapshot();
        ackCapture=sdr.ofdm.MUFastACKCapture(ioSettings);
    end
    ioProfile.reset(); ioWarmSeconds=toc(ioWarmClock);
end
if ~isempty(ulControl) && ~isempty(ioProfile), ulControl.setObserver(@timingEvent); end
parallelPrepared=parallelUE;
engine = createEngine();
if independent, engine.attachWorkers(bsWorkers); end
localLink=[];
if continuous, localLink=sdr.ofdm.RSMAOwnerLink(stopDirectory,cfg,user); end
asyncData=role=="ue" && isfield(cfg.Fast,'AsyncUEData') && cfg.Fast.AsyncUEData;
if asyncData
    decoder=sdr.ofdm.RSMAUEDecoder(directory,cfg,user,false);
    decoder.prime(cfg);
    if isfield(cfg.Fast,'DecodersPerUE')
        second=sdr.ofdm.RSMAUEDecoder(string(directory)+"-lane2",cfg,user,false);
        second.prime(cfg);
        engine.attachDecoder(decoder,second);
    else
        engine.attachDecoder(decoder);
    end
end
if isfield(cfg,'RSMA') && ~isempty(engine.QPC)
    rsmaClock=engine.QPC;
    ulControl.setQPC(rsmaClock);
end
feedbackBlocks=1+double(role=="ue" && sdr.ofdm.rsmaFDMAEnabled(cfg));
fdmaBS=role=="bs" && ~isempty(ulControl) && sdr.ofdm.rsmaFDMAEnabled(cfg);
pipelineBS=fdmaBS && isfield(cfg.Fast,'PipelineDepth');
if pipelineBS && isfield(cfg.Fast,'ShortPipelineRX') && cfg.Fast.ShortPipelineRX
    % One FDMA decode per pass. More frequent polling can slow catch-up.
    rxDrainLimit=min(rxDrainLimit,2);
end
watchFDMA=~native.Mock && sdr.ofdm.rsmaFDMAEnabled(cfg);
flagBaseline=[];
recordUL=fdmaBS && isfield(cfg.Fast,'CaptureFDMAUL') && cfg.Fast.CaptureFDMAUL;
ulRing=[]; ringAnchor=NaN; lastGrants=[NaN NaN];
if fdmaBS && isfield(cfg.Fast,'RingFDMAUL') && cfg.Fast.RingFDMAUL
    sdr.ofdm.rsmaLiveValidate(cfg);
    ulRing=sdr.ofdm.RSMAULRing(cfg.Fast.MaxSeconds,cfg.Fast.MaxCycles);
end
ulCount=0; ulCapacity=0; ulIQ={}; ulRows=[]; recordingUL=false;
if recordUL
    sdr.ofdm.rsmaLiveValidate(cfg);
    ulCapacity=ceil(cfg.Fast.MaxSeconds*cfg.SampleRateHz/cfg.Fast.BlockSamples)+64;
    ulIQ=cell(ulCapacity,1); ulRows=zeros(ulCapacity,3);
end
parallelCleanup=onCleanup(@()closeParallel(engine));
telemetry=parallelTelemetry;
if parallelUE && sdr.ofdm.muFastAsyncTelemetryEnabled(cfg)
    assert(parallelSettings.OptimizedIO && ~steady.Enabled && ~diagEnabled && ~ioSettings.Enabled, ...
        'sdr:ofdm:MUAsyncTelemetry','Async telemetry requires optimized live UE without diagnostic profiling.');
    if isempty(telemetry), telemetry=sdr.ofdm.MUFastTelemetry(cfg,engine.Directory); end
    telemetry.check();
end
telemetryCleanup=onCleanup(@()closeTelemetry(telemetry));
% Process startup is preparation, never part of the bounded native session.
if parallelUE, clock=tic; end
bsView=[]; ueView=[];
if fdmaBS && liveLimits.Enabled && strlength(string(cfg.Fast.Live.Directory))>0 && ...
        isfile(fullfile(cfg.Fast.Live.Directory,'live-bs.bin'))
    bsView=sdr.ofdm.RSMABSLiveView(cfg.Fast.Live.Directory,false);
elseif scalarUE && liveLimits.Enabled && sdr.ofdm.rsmaFDMAEnabled(cfg) && ...
        strlength(string(cfg.Fast.Live.Directory))>0 && ...
        isfile(fullfile(cfg.Fast.Live.Directory,"live-ue"+owner.UEIDs+".bin"))
    ueView=sdr.ofdm.RSMAUELiveView(cfg.Fast.Live.Directory,owner.UEIDs,false,cfg.NumDataSymbols);
end
% Continuous owners only publish into the viewer's preallocated maps.
publishDuringRun=liveLimits.Enabled && (~continuous || ~isempty(bsView) || ~isempty(ueView));
boundaryWarmSeconds=0; livePublicationWarmup=struct('Enabled',false);
if liveLimits.Enabled
    boundaryWarmClock=tic;
    warmWindow=sdr.ofdm.muFastSessionWindow(cfg,qpc());
    sdr.ofdm.muFastSessionWindow(cfg,qpc(),warmWindow);
    engine.liveSnapshot(0); % Resolve the empty live view before native start.
    if nodes.Topology=="independent" && isempty(telemetry) && isempty(ueView) && strlength(string(cfg.Fast.Live.Directory))>0
        if scalarUE && ~isempty(fieldnames(exchangeLiveSnapshot))
            warmSnapshot=exchangeLiveSnapshot;
        else
            [~,warmSnapshots]=sdr.ofdm.muFastWarmPHY(cfg);
            if role=="bs", warmSnapshot=warmSnapshots.BS; else, warmSnapshot=warmSnapshots.UE; end
        end
        warmSnapshot.Stats=struct('ElapsedSeconds',0); warmSnapshot.OwnerID=owner.OwnerID;
        livePublicationWarmup=sdr.ofdm.muFastWarmLivePublication(cfg,warmSnapshot);
    end
    boundaryWarmSeconds=toc(boundaryWarmClock);
end
output = struct('Error',"",'NativeStarted',false,'NativeStartCount',0, ...
    'OwnerID',owner.OwnerID,'UEIDs',owner.UEIDs,'ProcessID',feature('getpid'), ...
    'FeedbackPlan',feedbackPlan,'FeedbackSlotTimingEnforced',false, ...
    'Readiness',readiness,'PreNativeWarmSeconds',warmSeconds,'Stats',struct(),'RequestedNativeProfile',native,'Engine',struct(),'Ring',{cell(1,8)},'Fault',struct(), ...
    'RXGaps',0,'PHYSeconds',0,'MaxPHYSeconds',0,'EnqueuedBlocks',0,'DataTXRecords',struct([]));
output.TXStatistics=sdr.ofdm.muFastTXStatistics();
output.PreNativeIOProfileWarmSeconds=ioWarmSeconds;
output.USBTraceEnabled=usbTraceEnabled; output.USBTrace=struct();
output.SessionWindow=struct();
pauseStudy=isfield(cfg.Fast,'RSMAPausePreviousTick');
if pauseStudy
    assert(liveLimits.Enabled && isfield(cfg,'RSMA') && sdr.ofdm.muFastEmbeddedCSI(cfg), ...
        'sdr:ofdm:RSMAPause','The pause study requires embedded RSMA Live.');
    priorTick=cfg.Fast.RSMAPausePreviousTick;
    validateattributes(priorTick,{'double'},{'scalar','integer','nonnegative','finite'});
    output.PauseStudy=struct('DataTicks',zeros(0,2),'Counters',zeros(0,4), ...
        'GapSeconds',NaN,'AfterSequence',NaN);
    nextCounter=0;
end
output.RXBarrier=struct('Armed',false,'Arm',struct(),'Ready',struct(),'ReadyReports',{{}});
output.PreNativeBoundaryWarmSeconds=boundaryWarmSeconds;
output.LivePublicationWarmup=livePublicationWarmup;
output.LiveDeferredForRX=0;
output.ComputationalThreads=maxNumCompThreads;
output.RXDrainBlocks=rxDrainLimit; output.MaxRXDrainReads=0;
if ~isempty(fieldnames(exchangeWarmup)), output.ExchangeCaptureWarmup=exchangeWarmup; end
output.FeedbackCopies=feedbackCopies;
output.EmbeddedCSI=sdr.ofdm.muFastEmbeddedCSI(cfg);
output.FeedbackAudit=[];
if parallelUE
    output.PHYSecondsSemantics="Owner IQ dispatch only; DSP timing is in ParallelUE.Workers.";
end
output.StartupWait=struct('MailboxChecks',0,'StatsPolls',0,'RXBlocks',0,'EmptyReads',0,'IdlePauses',0,'DiscardedBlocks',0);
output.RXSkippedBlocks=0;
output.LiveSnapshot=struct(); output.LivePublishError="";
output.LivePublication=struct('Attempts',0,'Published',0,'Skipped',0,'LastError',"", ...
    'LastSkipTick',NaN,'LastPublishedTick',NaN);
if ~isempty(ueView), output.LivePublication.DuringFence=0; end
output.RXFailure=struct(); output.LastRXRead=struct(); output.LoopExceptionTick=NaN;
output.RXLostBlocks=0; output.RXNativeDropsObserved=0;
output.RXResyncEvents=struct('Stage',{},'ExpectedIndex',{},'ActualIndex',{},'LostBlocks',{}, ...
    'NativeDroppedBlocks',{},'QueueDepth',{},'Tick',{});
output.RXReadTiming=struct('Enabled',diagEnabled,'Calls',0,'DataCalls',0,'EmptyCalls',0,'TotalSeconds',0,'MaxSeconds',0);
output.RXDiscardEvents=struct('FirstIndex',{},'LastIndex',{},'Blocks',{},'BeforeEpoch',{},'AfterEpoch',{});
output.USBTraceCaptureError=""; output.USBTraceStartup=struct();
if steady.Enabled
    output.Steady=struct('Plan',steady,'AnchorTick',NaN,'Finished',false,'Attempts',{cell(1,3)});
end
if profileEnabled, stageProfile.reset(); end
active = false; usbActive=false; usbFrozen=false; usbFreezeReason=""; %#ok<NASGU> Preserve false if native start throws.
resources=containers.Map({'TraceActive'},{false});
cleanup = onCleanup(@()cleanupNativeAndTrace(resources));
last = 0; ring = 0; pending = []; pendingKind = ''; lastStats = -Inf; pendingEpoch=0;
status=struct();
recoverRX=sdr.ofdm.muFastRecoveryEnabled(cfg); accountedDrops=0;
if ulSettings.Enabled && ulSettings.StrictRXContinuity, recoverRX=false; end
discardFirstIndex=0; lastBoundaryStatsTick=-Inf;
% Keep the diagnostic ring independent of the BS service backlog.
splitBS=fdmaBS && liveLimits.Enabled;
staged=0; bsRX=[];
if splitBS, bsRX=sdr.ofdm.RSMABSRX(rxDrainLimit,continuous); end
% Queue history uses existing status polls only. Stage 0/1/2 = warm/live/stop.
queueAudit=(scalarUE || fdmaBS) && liveLimits.Enabled && sdr.ofdm.rsmaFDMAEnabled(cfg);
queueRows=[]; queueCount=0; queueStage=0; queueLost=0;
queueRead=0; queuePoll=0; queueLastRead=NaN; queueGap=0; queueGUI=0; queuePush=0;
if queueAudit, queueRows=zeros(1024+ceil(160*cfg.Fast.MaxSeconds),14); end
try
    if cancelled()
        output.Error="Cancelled before native start."; output.Engine=engine.snapshot(); return;
    end
    if usbTraceEnabled
        output.USBTraceStartup=sdr.ofdm.muFastUSBTraceStart(native); usbActive=true;
        resources('TraceActive')=true;
        % Activation/probe can take time. Cancellation still wins before RF.
        if cancelled()
            output.Error="Cancelled before native start."; output.Engine=engine.snapshot();
            finishUSBTrace(); clear cleanup; return;
        end
    end
    if parallelUE, engine.poll(toc(clock),true); end % Readiness/liveness immediately before native start.
    event('NativeStartBegin',0);
    sdr.nativeTransport('start',native); active = true;
    event('NativeStarted',0);
    output.NativeStarted = true; output.NativeStartCount = 1;
    output.NativeStartReturnTick=double(System.Diagnostics.Stopwatch.GetTimestamp());
    if ulSettings.Enabled && ~native.Mock
        status=sdr.nativeTransport('stats');
        if isfield(cfg,'RSMA')
            sdr.ofdm.rsmaRadioIdentity(status,native);
            assert(string(status.Model)=="Analog Devices ANTSDR Rev.C (Z7020-AD9361)",'sdr:ofdm:RSMAIdentity','Expected ANTSDR E316.');
        end
        assert(contains(string(status.Model),"ANTSDR") && string(status.Firmware)=="v0.38-dirty" ...
            && strcmpi(string(status.Serial),erase(owner.RadioID,"sn:")), ...
            'sdr:ofdm:MUULIdentity','Unexpected physical owner model, firmware or serial.');
    end
    if ~native.Mock && native.LowLatencyMode
        status=sdr.nativeTransport('stats');
        assert(isempty(status.Error) && status.Running && status.TXPrimed, ...
            'sdr:ofdm:MUFastNative','Native startup did not become ready: %s',status.Error);
    end
    if role=="ue"
        sdr.ofdm.viewerMailbox("write",fullfile(directory,'started.mat'),struct('Started',true));
    end
    if liveLimits.Enabled
        startupClock=tic; arm=struct(); armPath=fullfile(stopDirectory,'live-arm.mat');
        if role=="bs"
            assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Cancelled before common window.');
            arm=sdr.ofdm.muFastSessionWindow(cfg,qpc());
            output.RXBarrier.Armed=true; output.RXBarrier.Arm=arm;
            sdr.ofdm.viewerMailbox('write',armPath,arm);
            peers=nodes.Devices([nodes.Devices.Role]=="ue");
            reports=cell(1,numel(peers)); lastReadyPoll=-Inf; localEmpty=false;
            while ~cancelled() && toc(startupClock)<liveLimits.StartupSeconds
                if toc(startupClock)-lastReadyPoll>=.01
                    lastReadyPoll=toc(startupClock);
                    for peer=1:numel(peers)
                        if ~isempty(reports{peer}), continue; end
                        message=sdr.ofdm.viewerMailbox('read',readyPath(peers(peer).OwnerID));
                        if ~isempty(message)
                            reports{peer}=sdr.ofdm.muFastRXBarrierReady(cfg,arm,peers(peer).OwnerID,message);
                        end
                    end
                end
                localEmpty=~drainWaitingRX(false,true);
                if all(~cellfun(@isempty,reports)) && localEmpty, break; end
                if localEmpty, pause(.001); end
            end
            assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Cancelled before all UE RX ready.');
            assert(all(~cellfun(@isempty,reports)) && localEmpty, ...
                'sdr:ofdm:MUFastRXBarrier','UE RX readiness barrier timed out.');
            output.RXBarrier.ReadyReports=reports;
            sdr.ofdm.viewerMailbox('write',fullfile(stopDirectory,'live-rx-release.mat'),arm);
            reports=cell(1,numel(peers)); lastReadyPoll=-Inf; localEmpty=false;
            while ~cancelled() && toc(startupClock)<liveLimits.StartupSeconds
                if toc(startupClock)-lastReadyPoll>=.01
                    lastReadyPoll=toc(startupClock);
                    for peer=1:numel(peers)
                        if ~isempty(reports{peer}), continue; end
                        message=sdr.ofdm.viewerMailbox('read',readyPath(peers(peer).OwnerID,true));
                        if ~isempty(message)
                            reports{peer}=sdr.ofdm.muFastRXBarrierReady(cfg,arm,peers(peer).OwnerID,message);
                        end
                    end
                end
                localEmpty=~drainWaitingRX(false,true);
                if all(~cellfun(@isempty,reports)) && localEmpty, break; end
                if localEmpty, pause(.001); end
            end
            assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Cancelled before all UE PHY ready.');
            assert(all(~cellfun(@isempty,reports)) && localEmpty, ...
                'sdr:ofdm:MUFastRXBarrier','UE PHY readiness barrier timed out.');
            output.RXBarrier.PHYReadyReports=reports;
            sessionWindow=sdr.ofdm.muFastSessionWindow(cfg,qpc());
            sessionWindow.ArmTick=arm.StartTick;
            sdr.ofdm.viewerMailbox('write',windowPath,sessionWindow);
        else
            lastArmCheck=-Inf;
            while ~cancelled() && toc(startupClock)<liveLimits.StartupSeconds
                if toc(startupClock)-lastArmCheck>=.01
                    lastArmCheck=toc(startupClock);
                    message=sdr.ofdm.viewerMailbox('read',armPath);
                    if ~isempty(message)
                        arm=sdr.ofdm.muFastSessionWindow(cfg,qpc(),message);
                    end
                end
                empty=~drainWaitingRX(false,true);
                if ~isempty(fieldnames(arm)) && empty, break; end
                if empty
                    output.StartupWait.IdlePauses=output.StartupWait.IdlePauses+1; pause(.001);
                end
            end
            assert(cancelled() || ~isempty(fieldnames(arm)), ...
                'sdr:ofdm:MUFastRXBarrier','BS did not arm the RX readiness barrier.');
            if ~cancelled()
                assert(empty,'sdr:ofdm:MUFastRXBarrier','Startup RX did not drain before readiness deadline.');
                assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Stopped before RX ready acknowledgement.');
                report=struct('OwnerID',owner.OwnerID,'UEIDs',owner.UEIDs,'ProcessID',feature('getpid'), ...
                    'SessionToken',cfg.Fast.SessionToken,'Sequence',cfg.Fast.Sequence, ...
                    'ArmTick',arm.StartTick,'LastDiscardedIndex',last,'Tick',qpc(),'QueueEmpty',true);
                sdr.ofdm.muFastRXBarrierReady(cfg,arm,owner.OwnerID,report);
                output.RXBarrier.Armed=true; output.RXBarrier.Arm=arm; output.RXBarrier.Ready=report;
                sdr.ofdm.viewerMailbox('write',readyPath(owner.OwnerID),report);
                event('RXReady',last);
            end
            released=false; lastReleaseCheck=-Inf;
            while ~cancelled() && toc(startupClock)<liveLimits.StartupSeconds
                if toc(startupClock)-lastReleaseCheck>=.01
                    lastReleaseCheck=toc(startupClock);
                    message=sdr.ofdm.viewerMailbox('read',fullfile(stopDirectory,'live-rx-release.mat'));
                    if ~isempty(message)
                        message=sdr.ofdm.muFastSessionWindow(cfg,qpc(),message);
                        assert(message.StartTick==arm.StartTick,'sdr:ofdm:MUFastRXBarrier', ...
                            'RX release belongs to another arm.');
                        released=true;
                    end
                end
                empty=~drainWaitingRX(false,true);
                if released && empty, break; end
                if empty, pause(.001); end
            end
            assert(cancelled() || (released && empty),'sdr:ofdm:MUFastRXBarrier', ...
                'Common RX release did not arrive before startup deadline.');
            if ~cancelled()
                report.LastDiscardedIndex=last; report.Tick=qpc();
                output.RXBarrier.PHYReady=report;
                sdr.ofdm.viewerMailbox('write',readyPath(owner.OwnerID,true),report);
                event('PHYReady',last);
            end
            lastWindowCheck=-Inf;
            while ~cancelled() && toc(startupClock)<liveLimits.StartupSeconds
                if toc(startupClock)-lastWindowCheck>=.01
                    lastWindowCheck=toc(startupClock);
                    output.StartupWait.MailboxChecks=output.StartupWait.MailboxChecks+1;
                    message=sdr.ofdm.viewerMailbox('read',windowPath);
                    if ~isempty(message)
                        sessionWindow=sdr.ofdm.muFastSessionWindow(cfg,qpc(),message);
                        assert(isfield(sessionWindow,'ArmTick') && sessionWindow.ArmTick==arm.StartTick, ...
                            'sdr:ofdm:MUFastRXBarrier','Committed window does not match RX ready arm.');
                        break;
                    end
                end
                if ~drainWaitingRX(true) && ~cancelled()
                    output.StartupWait.IdlePauses=output.StartupWait.IdlePauses+1;
                    pause(.001);
                end
            end
            assert(cancelled() || ~isempty(fieldnames(sessionWindow)), ...
                'sdr:ofdm:MUFastWindow','BS did not publish the common window before startup timeout.');
        end
        output.SessionWindow=sessionWindow;
        if continuous && ~isempty(fieldnames(sessionWindow))
            timing=sdr.nativeTransport('stats');
            localLink.begin(sessionWindow,timing.ReadBlocks,qpc());
            if scalarUE, localLink.notify(timing,last,engine.queuedRX(),qpc(),0,0,0); end
            % The first DATA must also wait for fresh UE pressure samples.
            if independent, engine.paceDATA(Inf); end
        end
        % Keep the timer captured by engine callbacks; Live duration uses QPC.
        lastStats=-Inf;
        if ~isempty(fieldnames(sessionWindow)), event('CommonWindowReady',0); end
    end
    if steady.Enabled && role=="bs"
        anchorTick=double(System.Diagnostics.Stopwatch.GetTimestamp());
        anchorPending=string(anchorPath)+".pending";
        fid=fopen(anchorPending,'w'); assert(fid>=0,'sdr:ofdm:MUFastFile','Cannot write steady anchor.');
        fprintf(fid,'%.0f\nREADY\n',anchorTick); fclose(fid);
        [published,message]=movefile(anchorPending,anchorPath);
        assert(published,'sdr:ofdm:MUFastFile','Cannot publish steady anchor: %s',message);
    elseif ~steady.Enabled
        if ~isempty(ioProfile), ioProfile.reset(); end
        if ~isempty(ioProfile), beginTick=ioProfile.nowTick(); ioProfile.record('EngineBeginBegin',0); end
        if watchFDMA
            initial=sdr.nativeTransport('stats');
            flagBaseline=[initial.RxOverflowIntervals initial.TxUnderflowIntervals];
            output.FDMAFlagBaseline=flagBaseline;
        end
        recordingUL=recordUL;
        if ~isempty(ulRing)
            beforeRing=qpc();
            ringStats=sdr.nativeTransport('stats');
            ringAnchor=(beforeRing+qpc())/2-ringStats.ElapsedSeconds*rsmaClock.FrequencyHz;
        end
        engine.begin(toc(clock));
        if ~isempty(ioProfile)
            ioProfile.record('EngineBeginEnd',(ioProfile.nowTick()-beginTick)/ioProfile.FrequencyHz);
        end
    end
    queueStage=1;
    while withinLifetime()
        if ~isempty(rsmaClock)
            serviceNow=qpc();
            if serviceNow-lastService>.008*rsmaClock.FrequencyHz
                rsmaClock.mark('LoopGap',0,user,0,(serviceNow-lastService)/rsmaClock.FrequencyHz,serviceNow);
            end
            lastService=serviceNow;
        end
        if ~isempty(ioProfile)
            profileContext(); loopTick=ioProfile.nowTick(); loopProfileOpen=true;
        end
        if ~isempty(ulControl)
            if ~isempty(ioProfile), ulStepTick=ioProfile.nowTick(); ioProfile.record('ULStepBegin',0); end
            ulControl.step(toc(clock));
            if pipelineBS
                % This cached count predates step(), hence also any new grant.
                engine.observePermits(ulControl.FDMAPermits,ulControl.FDMADrained,status.ReadBlocks);
            end
            if ~isempty(ulRing) && any(isfinite(ulControl.FDMAPermits) & ulControl.FDMAPermits~=lastGrants)
                lastGrants=ulControl.FDMAPermits;
                ulRing.permit(lastGrants,(qpc()-ringAnchor)/rsmaClock.FrequencyHz);
            end
            if ~isempty(rsmaClock), rsmaClock.slow('SlowULStep',serviceNow); end
            if ~isempty(ioProfile)
                ioProfile.record('ULStepEnd',(ioProfile.nowTick()-ulStepTick)/ioProfile.FrequencyHz);
            end
        end
        if toc(clock)-lastStats>=.01
            status = pollStatus(); lastStats = toc(clock);
            assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
            observeRXDrops('main');
            if pauseStudy && lastStats>=nextCounter
                % Host tick, last RX block index, admitted and completed useful TX blocks.
                output.PauseStudy.Counters(end+1,:)=[qpc() double(last) output.EnqueuedBlocks double(status.CompletedDataBlocks)];
                nextCounter=lastStats+.5;
            end
            if cancelled(), break; end
        end
        if steady.Enabled
            if ~isfinite(anchorTick) && isfile(anchorPath)
                token=regexp(fileread(anchorPath),'^([0-9]+)\s+READY\s*$','tokens','once');
                if ~isempty(token)
                    value=str2double(token{1});
                    if isfinite(value) && value>0, anchorTick=value; end
                end
            end
            if isfinite(anchorTick)
                steadyElapsed=(double(System.Diagnostics.Stopwatch.GetTimestamp())-anchorTick) ...
                    /double(System.Diagnostics.Stopwatch.Frequency);
                output.Steady.AnchorTick=anchorTick;
                scheduled=find(steadyElapsed>=steady.OffsetsSeconds,1,'last');
                if isempty(scheduled), scheduled=0; end
                finished=steadyElapsed>=steady.EndSeconds;
                if finished
                    finishAttempt(); output.Steady.Finished=true; break;
                end
                if scheduled>attempt
                    finishAttempt();
                    assert(isempty(pending),'sdr:ofdm:MUFastSteadyPending','Prior attempt still has pending TX.');
                    attempt=scheduled;
                    if recoveryTest
                        if attempt==1, engine.begin(toc(clock)); end
                    else
                        activeSequence=cfg.Fast.Sequence+2*(attempt-1);
                        engine=preparedEngines{attempt}; engine.begin(toc(clock));
                    end
                    attemptActive=true; attemptTick=double(System.Diagnostics.Stopwatch.GetTimestamp());
                    event('AttemptBegin',attempt);
                end
            end
        end
        if ~isempty(pending) && pendingEpoch~=engine.ProtocolEpoch
            if ~isempty(ulControl) && scalarUE, ulControl.cancel(); end
            event('StaleTXDiscarded',size(pending,1)/native.BlockSamples); pending=[];
        end
        if isempty(pending) && (isempty(ulControl) || ~scalarUE || ~ulControl.busy()) ...
                && (~steady.Enabled || (recoveryTest && attempt>0) || attemptActive)
            if diagEnabled, takeTXTick=trace.nowTick(); end
            if ~isempty(ioProfile), stageTick=ioProfile.nowTick(); end
            [pending,packet] = engine.takeTX();
            if ~isempty(ioProfile)
                ioProfile.finish(3,stageTick);
                if ~isempty(pending) && role=="ue"
                    pendingUser=0;
                    if isfield(packet,'UserID'), pendingUser=packet.UserID; end
                    pendingSequence=packet.Sequence;
                    ioProfile.feedback('TXReady',profileContext(),0,pendingUser,pendingSequence,size(pending,1));
                    if isfield(packet,'PHYReadyElapsedSeconds')
                        ioProfile.feedback('PHYReadyElapsedSeconds',profileContext(),0,pendingUser,pendingSequence,packet.PHYReadyElapsedSeconds);
                    end
                end
            end
            if diagEnabled && ~isempty(pending)
                event('TakeTXSeconds',(trace.nowTick()-takeTXTick)/trace.ClockFrequencyHz);
            end
            pendingEpoch=engine.ProtocolEpoch;
            if scalarUE && ~isempty(ulControl) && ~isempty(pending)
                pending=pending(packet.SlotOffsetSamples+(1:packet.FrameSamples),:);
                pending(end+1:ceil(packet.FrameSamples/native.BlockSamples)*native.BlockSamples,:)=0;
                if ~isempty(ioProfile), ulReadyTick=ioProfile.nowTick(); ioProfile.record('ULReadyBegin',packet.UserID); end
                ulControl.ready(packet);
                if ~isempty(ioProfile)
                    ioProfile.record('ULReadyEnd',(ioProfile.nowTick()-ulReadyTick)/ioProfile.FrequencyHz);
                end
            end
            if role=="ue" && ~isempty(pending), pendingKind = char(packet.Kind); end
            if role=="ue" && ~isempty(pending)
                event('FeedbackRouteBegin',size(pending,1));
                routed = complex(zeros(size(pending,1),numel(native.TxChannels))); routed(:,txOrder) = pending;
                pending = routed;
                event('FeedbackRouteEnd',size(pending,1));
            end
            if ~isempty(pending)
                lastActive = find(any(abs(pending)>0,2),1,'last');
                pending = pending(1:ceil(lastActive/native.BlockSamples)*native.BlockSamples,:);
                if role=="ue" && feedbackCopies>1
                    pending=repmat(pending,feedbackCopies,1);
                    event('FeedbackCopies',feedbackCopies);
                end
            end
        end
        if steady.Enabled && attemptActive && engine.Done && isempty(pending)
            finishAttempt();
        end
        if scalarUE && ~isempty(ulControl) && ~isempty(pending) && ~ulControl.busy()
            % Every repeated frame uses a fresh generation after the previous
            % native fence and measured tail guard. Never widen the permit.
            ulControl.ready(packet);
        end
        room=true;
        if independent && ~isempty(pending)
            % Native enqueue is per block. Reserve an entire DATA atomically
            % with respect to the sole host producer, without blocking RX.
            status=pollStatus(); lastStats=toc(clock);
            assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
            observeRXDrops('admission');
            room=status.TxQueueDepth+6<=native.TxCapacity && ...
                qpc()<sessionWindow.EndTick-.12*sessionWindow.FrequencyHz;
        end
        if role=="ue" && ~isempty(pending) ...
                && (isempty(ulControl) || (ulControl.Granted && ~ulControl.WaitingFence))
            [pending,halted] = sdr.ofdm.muFastEnqueueFeedback(pending,native.BlockSamples*feedbackBlocks, ...
                @feedbackAdmission,@enqueueFeedbackBlock,@feedbackAccepted);
            if halted, break; end
            if isempty(pending) && isfield(cfg,'RSMA') && sdr.ofdm.rsmaFDMAEnabled(cfg)
                engine.reportSubmitted(toc(clock));
            end
        elseif role=="bs" && ~isempty(pending) && room
            if cancelled() || ~withinLifetime(), break; end
            longDATA=pipelineBS && cfg.NumDataSymbols==256;
            if role=="bs" && engine.Phase=="ack"
                admission=toc(clock);
                age=admission+cfg.Fast.TXLeadSeconds-engine.SentAt;
                bootstrap=isfield(cfg,'RSMA') && engine.Current.Bootstrap;
                if isfield(cfg,'RSMA') && ~bootstrap && (longDATA || size(pending,1)==native.BlockSamples) && engine.expiresAtEnqueue(admission)
                    engine.discardStaleDATA(admission);
                    pending=[];
                    continue
                end
                assert(bootstrap || age<=cfg.MU.MaxCSIAgeSeconds, ...
                    'sdr:ofdm:MUFastStaleCSI','DATA queue admission exceeded CSI deadline.');
            end
            assert(output.EnqueuedBlocks<cfg.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX block budget exceeded before enqueue.');
            if ~isempty(ioProfile), stageTick=ioProfile.nowTick(); end
            dataBlocks=1;
            if longDATA
                % Submit all six blocks back-to-back before servicing RX.
                dataBlocks=size(pending,1)/native.BlockSamples;
                assert(dataBlocks==6 && native.TxCapacity>=dataBlocks && ...
                    output.EnqueuedBlocks+dataBlocks<=cfg.Fast.MaxTXBlocks, ...
                    'sdr:ofdm:MUFastBudget','Insufficient budget for long DATA.');
            end
            for dataBlock=1:dataBlocks
                startRow=(dataBlock-1)*native.BlockSamples;
                if traceEnqueue && longDATA
                    % Timestamp before MATLAB extracts the block. The MEX records queue admission.
                    enqueueTag=[double(engine.Current.Sequence) dataBlock qpc()];
                    accepted=sdr.nativeTransport('enqueue',pending(startRow+(1:native.BlockSamples),:),enqueueTag);
                else
                    accepted=sdr.nativeTransport('enqueue',pending(startRow+(1:native.BlockSamples),:));
                end
                if ~accepted && dataBlock==1, break; end
                assert(accepted,'sdr:ofdm:RSMAEnqueue','Partial long DATA submission.');
            end
            if accepted && mockIQ, mockWave=pending; end
            if accepted && ~isempty(rsmaClock)
                rsmaClock.mark('DataEnqueue',engine.Current.Sequence);
            end
            if ~isempty(ioProfile), ioProfile.finish(4,stageTick); end
            if accepted
                output.EnqueuedBlocks = output.EnqueuedBlocks+dataBlocks; pending(1:dataBlocks*native.BlockSamples,:) = [];
                if pauseStudy
                    tickNow=qpc();
                    output.PauseStudy.DataTicks(end+1,:)=[tickNow engine.Current.Sequence];
                    if priorTick>0 && isnan(output.PauseStudy.AfterSequence)
                        % Match the last-to-first enqueue interval across the full restart.
                        hz=sessionWindow.FrequencyHz;
                        gap=(output.PauseStudy.DataTicks(1,1)-priorTick)/hz;
                        flank=(sessionWindow.DurationSeconds-gap)/2;
                        assert(gap>cfg.MU.MaxCSIAgeSeconds && flank>=10, ...
                            'sdr:ofdm:RSMAPause','Restart gap is outside the measurement window.');
                        if tickNow-sessionWindow.StartTick>=flank*hz
                            output.PauseStudy.GapSeconds=gap;
                            output.PauseStudy.AfterSequence=engine.Current.Sequence;
                            engine.deferNextCycle(toc(clock)+gap);
                        end
                    end
                end
                kind='ACK';
                if role=="bs" && engine.Phase=="csi"
                    kind='Pilot';
                elseif role=="bs"
                    kind='DATA';
                elseif role=="ue"
                    kind=pendingKind;
                end
                event([kind 'Enqueue'],output.EnqueuedBlocks);
                if role=="bs" && engine.Phase=="ack" && isempty(pending)
                    age=toc(clock)-engine.SentAt+cfg.Fast.TXLeadSeconds;
                    if isfield(cfg,'RSMA')
                        engine.recordAge(toc(clock)+cfg.Fast.TXLeadSeconds);
                        age=engine.Current.Age;
                        if pipelineBS
                            assert(engine.Current.Bootstrap || age<=cfg.MU.MaxCSIAgeSeconds, ...
                                'sdr:ofdm:MUFastStaleCSI','DATA exceeded CSI deadline during submission.');
                        end
                    end
                    if mockIQ, localLink.send(mockWave); end
                    if continuous
                        % Do not copy the growing scheduler traces on every DATA.
                        snapshot=engine.liveSnapshot(NaN);
                    else
                        snapshot=engine.snapshot();
                    end
                    output.DataTXRecords=sdr.ofdm.muFastRecordDATA(output.DataTXRecords, ...
                        activeSequence+2*(engine.Cycle-1),snapshot.Selected,output.EnqueuedBlocks, ...
                        age);
                    output.TXStatistics=sdr.ofdm.muFastTXStatistics(output.TXStatistics,[],output.DataTXRecords(end));
                    if liveLimits.Enabled
                        output.DataTXRecords=output.DataTXRecords(max(1,end-liveLimits.HistoryPackets+1):end);
                    end
                end
                assert(output.EnqueuedBlocks<=cfg.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX block budget exceeded.');
            end
        end
        % Drain an already-ready ACK before closing the observation window.
        if steady.Enabled && attemptActive && isempty(pending) ...
                && steadyElapsed>=steady.OffsetsSeconds(attempt)+2
            finishAttempt();
        end
        if discardEnabled && isempty(pending) && status.RxQueueDepth>=backlog.HighWaterBlocks ...
                && engine.canDiscardRX()
            status=pollStatus(); lastStats=toc(clock);
            assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
            observeRXDrops('discard');
            if status.RxQueueDepth>=backlog.HighWaterBlocks
                beforeEpoch=engine.ProtocolEpoch; discardFirstIndex=0;
                [skipped,last]=sdr.ofdm.muFastDiscardRX(engine,status.RxQueueDepth-backlog.KeepBlocks, ...
                    toc(clock),last,@readRX,@observeDiscard,@continueDiscard,@checkDiscardIndex);
                if skipped>0 && numel(output.RXDiscardEvents)<64
                    output.RXDiscardEvents(end+1)=struct('FirstIndex',discardFirstIndex, ...
                        'LastIndex',last,'Blocks',skipped,'BeforeEpoch',beforeEpoch,'AfterEpoch',engine.ProtocolEpoch);
                end
            end
        end
        if publishDuringRun && staged==0 && toc(clock)-lastLive>=cfg.Fast.Live.UpdateSeconds ...
                && sdr.ofdm.muFastLivePublicationReady(pending,engine,ulControl,~isempty(ueView))
            % Discard/read may already have drained the cached high depth.
            % Stats is memory-only; never publish against a stale queue gate.
            status=pollStatus(); lastStats=toc(clock);
            assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
            observeRXDrops('live');
            if cancelled() || ~withinLifetime(), break; end
            if status.RxQueueDepth<=backlog.KeepBlocks
                if queueAudit, queueBegin=toc(clock); end
                publishLive(status);
                if queueAudit, queueGUI=queueGUI+toc(clock)-queueBegin; end
            else
                output.LiveDeferredForRX=output.LiveDeferredForRX+1;
            end
        end
        if ~isempty(sequenceCapture) && role=="ue"
            elapsed=(qpc()-sessionWindow.StartTick)/sessionWindow.FrequencyHz;
            while nextCaptureCycle<=cfg.Fast.MaxCycles ...
                    && elapsed>=(nextCaptureCycle-1)*cfg.Fast.CycleStartIntervalSeconds
                sequence=cfg.Fast.Sequence+2*(nextCaptureCycle-1);
                if sdr.ofdm.muFastEmbeddedCSI(cfg)
                    captureSequence('ExpectedDATA',sequence);
                else
                    captureSequence('ExpectedPilot',sequence);
                end
                nextCaptureCycle=nextCaptureCycle+1;
            end
        end
        if ~isempty(rsmaClock), serviceRXTick=qpc(); end
        if splitBS
            [drained,emptyRead]=bsRX.service(status.ReadBlocks-last,@readBS,@processRXBlock,@bsAllowed);
            staged=bsRX.depth();
        else
            [drained,emptyRead]=sdr.ofdm.muFastServiceRX(rxDrainLimit,@readRX,@consumeRXBlock, ...
                @()continueDiscard() && (~asyncData || engine.canStageRX()), ...
                @()isempty(pending) && engine.hasPendingTX() && (~continuous || ~ulControl.busy()));
        end
        output.MaxRXDrainReads=max(output.MaxRXDrainReads,drained);
        if ~isempty(rsmaClock), rsmaClock.slow('SlowRXService',serviceRXTick); end
        idleSeconds=0;
        if emptyRead && isempty(pending) && ~pipelineBS && (~asyncData || engine.canStageRX()) ...
                && ~(continuous && asyncData && drained>0)
            if ~isempty(rsmaClock), pauseTick=qpc(); end
            pause(.0005);
            if ~isempty(rsmaClock)
                idleSeconds=(qpc()-pauseTick)/rsmaClock.FrequencyHz;
                rsmaClock.slow('SlowIdle',pauseTick);
            end
        end
        if ~engine.Done && (~steady.Enabled || (recoveryTest && attempt>0) || attemptActive)
            if ~isempty(ioProfile), profileContext(); stageTick=ioProfile.nowTick(); end
            if splitBS, pollBegin=toc(clock); end
            if pipelineBS && ~independent && staged==0 && isempty(pending) && ~engine.hasPendingTX() ...
                    && toc(clock)-engine.Current.Seconds>=cfg.Fast.CycleStartIntervalSeconds ...
                    && (~emptyRead || status.RxQueueDepth>4) && toc(clock)-lastStats>=.002
                % Recheck after a batch instead of waiting on a stale depth.
                status=pollStatus(); lastStats=toc(clock);
                assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
                observeRXDrops('admission');
            end
            if asyncData
                if continuous && ~isempty(rsmaClock), beforePoll=engine.queuedRX(); end
                timer=tic;
                engine.poll(toc(clock));
                if continuous
                    % Sample after staging AND service. No read can move blocks
                    % between these two queues until this owner resumes RX.
                    left=engine.queuedRX();
                    pressure=rxPressure();
                    if isempty(rsmaClock)
                        localLink.notify(pressure,last,left,qpc());
                    else
                        localLink.notify(pressure,last,left,qpc(),beforePoll-left,toc(timer),idleSeconds);
                    end
                end
                elapsed=toc(timer);
                output.PHYSeconds=output.PHYSeconds+elapsed;
                output.MaxPHYSeconds=max(output.MaxPHYSeconds,elapsed);
                if queueAudit, queuePush=max(queuePush,elapsed); end
                if ~isempty(rsmaClock) && elapsed>.008, rsmaClock.mark('SlowUEPoll',0,user,0,elapsed); end
            elseif independent && continuous
                % Keep draining UL when the BS itself is behind. Only gate
                % the next DATA, never an admitted wave or a feedback grant.
                pressure=rxPressure();
                engine.paceDATA(localLink.pace(qpc(),pressure.RxQueueDepth+staged,bsWorkers.pendingUL()));
                engine.poll(toc(clock));
            elseif independent || ~pipelineBS || (staged==0 && status.RxQueueDepth<=4 && (emptyRead || toc(clock)-lastStats<.002))
                engine.poll(toc(clock));
            end
            if splitBS, queuePoll=queuePoll+toc(clock)-pollBegin; end
            if ~isempty(ioProfile), ioProfile.finish(6,stageTick); syncACKCapture(); end
        end
        if ~isempty(ioProfile), ioProfile.finish(10,loopTick); loopProfileOpen=false; end
        if pipelineBS && emptyRead && isempty(pending) && ~engine.hasPendingTX()
            % Avoid sleeping across the next deadline. Still yield on a
            % blocked pipeline, rather than spinning while awaiting a fence.
            remaining=engine.Current.Seconds+cfg.Fast.CycleStartIntervalSeconds-toc(clock);
            if remaining<=0 || remaining>.002, pause(.0005); end
        end
        if role=="bs" && engine.Done && ~steady.Enabled && ~liveLimits.Enabled, break; end
        % UE remains alive after final ACK enqueue until BS acknowledges by stop.
    end
    queueStage=2;
    % Parallel UE final MAT collection belongs after native stop below.
    if ~parallelUE, output.Engine = engine.snapshot(); end
    if steady.Enabled
        finishAttempt();
        if ~output.Steady.Finished && ~cancelled(), output.Error="Steady observation did not finish within native lifetime."; end
    elseif strlength(engine.Error)>0, output.Error = engine.Error;
    elseif role=="bs" && ~engine.Done && ~cancelled() && ~liveLimits.Enabled
        output.Error = "Persistent session time budget exhausted.";
    elseif role=="ue" && string(stopDirectory)~=string(directory) && ~cancelled() && ~liveLimits.Enabled
        output.Error = "Owner lifetime exhausted before common stop.";
    end
catch exception
    output.LoopExceptionTick=qpc();
    % Notify peers before diagnostic snapshots or exception formatting.
    if continuous && sharedControl, signalStop(); end
    recordRXFailure('loop',struct());
    freezeUSBTrace("LoopException");
    if strcmp(exception.identifier,'sdr:ofdm:MUFastStaleCSI')
        deadlineSeen=true; event('Deadline',toc(clock)-engine.SentAt+cfg.Fast.TXLeadSeconds);
    end
    output.Error = string(getReport(exception,'extended','hyperlinks','off'));
    if ~parallelUE, output.Engine = engine.snapshot(); end
end
if ~isempty(ioProfile) && loopProfileOpen, ioProfile.finish(10,loopTick); end
if ~isempty(ulControl), output.ULControl=ulControl.snapshot(); end
if ~isempty(ioProfile)
    syncACKCapture();
    if ~isempty(ackCapture) && isfinite(captureSequenceActive)
        state=engine.feedbackStatus();
        ackCapture.finish(captureSequenceActive,"Stop",qpc(),~state.Valid);
        captureSequenceActive=NaN;
    end
    profileContext(); ioProfile.record('ObservationEnd',0);
    output.IOProfile=ioProfile.snapshot();
    if ~isempty(ackCapture), output.IOProfile.ACKCapture=ackCapture.snapshot(); end
    % Freeze before shutdown drains/final GUI save. Final native completion
    % is still available in output.Stats; its exact RF time is not inferred.
    ioProfile=[]; ackCapture=[];
end
if steady.Enabled && role=="bs" && ~recoveryTest
    % Include prior attempts even when the active one ended by exception.
    output.Engine.History={}; output.Engine.Failures={};
    output.Engine.PacketStatistics=struct('CompletedDataCycles',0,'MUCycles',0,'AbandonedPacketCycles',0);
    output.Engine.Counters=struct('Data',[0 0],'ACK',[0 0],'NACK',[0 0],'Lost',[0 0]);
    for index=1:numel(preparedEngines)
        state=preparedEngines{index}.snapshot();
        output.Engine.History=[output.Engine.History state.History];
        output.Engine.Failures=[output.Engine.Failures state.Failures];
        for group=["PacketStatistics","Counters"]
            names=fieldnames(state.(group));
            for field=1:numel(names)
                output.Engine.(group).(names{field})=output.Engine.(group).(names{field})+state.(group).(names{field});
            end
        end
    end
end
if strlength(output.Error)>0 && sharedControl, signalStop(); end
if profileActive
    profile('off'); profileCapture.EndSeconds = toc(clock);
end
deadlineSeen=deadlineSeen || (role=="bs" && isfinite(engine.LastAgeSeconds) ...
    && engine.LastAgeSeconds>cfg.MU.MaxCSIAgeSeconds);
if active && diagEnabled && deadlineSeen
    % Freeze PHY and all new submissions. Existing CSI on the peer may finish.
    event('TailBegin',0); tailClock=tic; tailBlocks=0;
    try
        while toc(tailClock)<diagnostic.TailSeconds && tailBlocks<diagnostic.MaxTailBlocks ...
                && withinLifetime() && ~cancelled()
            if toc(clock)-lastStats>=.01
                status=pollStatus(); lastStats=toc(clock);
                assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure during RX tail: %s',status.Error);
                observeRXDrops('tail');
            end
            [iq,meta]=readRX();
            if isempty(iq), pause(.0005); continue; end
            checkRXIndex(meta,'tail');
            last=meta.Index; captureBlock(iq,meta,true,false); tailBlocks=tailBlocks+1;
        end
    catch exception
        output.Error=output.Error+" RX tail: "+string(exception.message);
    end
    event('TailEnd',tailBlocks);
end
if active && liveLimits.Enabled && role=="ue" && strlength(output.Error)==0 ...
        && ~isempty(fieldnames(sessionWindow))
    try
        % Keep RX alive until BS has stopped; no new PHY or submissions here.
        while ~cancelled() && qpc()<sessionWindow.EndTick+liveLimits.StopGraceSeconds*sessionWindow.FrequencyHz
            drainWaitingRX(); pause(.001);
        end
    catch exception
        output.Error=output.Error+" Shutdown wait: "+string(exception.message);
        signalStop();
    end
end
if active
    try
        freezeUSBTrace("BeforeQuiesce");
        event('QuiesceBegin',0);
        if liveLimits.Enabled, output.SessionWindow.QuiesceTick=qpc(); end
        sdr.nativeTransport('quiesce');
        event('Quiesced',0);
        if diagEnabled
            for drain=1:32
                [iq,meta]=readRX();
                if isempty(iq), break; end
                checkRXIndex(meta,'post-quiesce');
                last=meta.Index; captureBlock(iq,meta,deadlineSeen,true);
            end
            event('RXDrained',last);
        end
        output.Fault = sdr.nativeTransport('fault');
        output.Stats = sdr.nativeTransport('stop');
    catch exception
        output.Error = output.Error+" Finalization: "+string(exception.message);
        % A native MEX exception can already have released its context.
        try
            output.Stats = sdr.nativeTransport('stop');
        catch
            % Preserve the first error/ring; absence of final stats is explicit.
        end
    end
end
if asyncData && strlength(output.Error)==0
    try
        engine.finishDecoder(toc(clock));
        output.Engine=engine.snapshot();
    catch exception
        output.Error=string(getReport(exception,'extended','hyperlinks','off'));
    end
end
if continuous && isfield(output.SessionWindow,'QuiesceTick')
    output.OwnerLink=localLink.snapshot(output.SessionWindow.QuiesceTick);
end
if splitBS
    output.BSService=bsRX.stats();
    output.BSService.MappedView=~isempty(bsView);
    output.MaxRXDrainReads=output.BSService.MaxBatch;
end
if queueAudit && isfield(output.Stats,'MaxRxQueueDepth')
    queueStage=2; recordQueue(output.Stats);
    output.RXQueueAudit=struct('Rows',queueRows(1:queueCount,:),'Dropped',queueLost, ...
        'Columns',{{'Stage','LoopSeconds','NativeSeconds','ReadBlocks','Depth','Peak', ...
        'PHYSeconds','MaxPushSeconds','PublishSeconds','MaxReadGapSeconds','SinceReadSeconds', ...
        'ReadSeconds','PollSeconds','Staged'}});
end
if isfield(output.Stats,'CompletedDataBlocks')
    output.TXStatistics=sdr.ofdm.muFastTXStatistics(output.TXStatistics,output.Stats.CompletedDataBlocks);
end
if role=="bs" && isfield(output.Stats,'Running') && ~logical(output.Stats.Running)
    % Native stop has returned. This bounded audit is never serialized while RX is active.
    output.FeedbackAudit=engine.feedbackAudit();
end
if strlength(output.Error)>0 && sharedControl, signalStop(); end
finishUSBTrace();
if ~isempty(ulControl), ulControl.close(); end
if ~isempty(telemetry)
    telemetry.close(); output.Telemetry=telemetry.statistics();
end
if parallelUE
    engine.close(); output.Engine=engine.snapshot();
    output.ParallelUE=engine.statistics();
    if strlength(engine.Error)>0, output.Error=output.Error+engine.Error; end
end
if strlength(output.Error)>0 && sharedControl, signalStop(); end
if liveLimits.Enabled && isfield(output.Stats,'ElapsedSeconds'), publishLive(output.Stats); end
clear cleanup;
if ~isempty(rsmaClock), output.QPC=rsmaClock.snapshot(); end
if ~isempty(ulRing)
    rootDir=fileparts(fileparts(fileparts(fileparts(mfilename('fullpath')))));
    output.ULRing=ulRing.finish(fullfile(rootDir,'results'));
    output.ULRing.AnchorTick=ringAnchor;
    if strlength(output.ULRing.Error)>0
        output.Error=output.Error+" UL IQ: "+output.ULRing.Error;
    end
end
if recordUL
    kept=1:min(ulCount,ulCapacity);
    output.FDMAUL=struct('IQ',{ulIQ(kept)},'Blocks',ulRows(kept,:), ...
        'Columns',{{'Index','NativeSeconds','ReadTick'}},'Truncated',ulCount>ulCapacity);
end
if diagEnabled
    output.Diagnostics=trace.snapshot();
    output.Diagnostics.ClockBrackets=brackets;
    kept=captures(~cellfun(@isempty,captures));
    if isempty(kept), output.Diagnostics.Capture=struct([]);
    else
        indices=cellfun(@(x)x.Meta.Index,kept); [~,order]=sort(indices);
        output.Diagnostics.Capture=[kept{order}];
    end
    output.Diagnostics.CaptureDroppedBlocks=max(0,captureCount-diagnostic.MaxCaptureBlocks);
    output.Diagnostics.CaptureTotalBlocks=captureCount;
    output.Diagnostics.Settings=diagnostic;
    if ~isempty(sequenceCapture)
        saved=sequenceCapture.snapshot();
        tail=output.Diagnostics.Capture;
        output.Diagnostics.TailCaptureBlocks=numel(tail);
        output.Diagnostics.SequenceWindows=saved.Windows;
        output.Diagnostics.SequenceCapture=rmfield(saved,'Capture');
        output.Diagnostics.SequenceCapture.Settings=captureSettings;
        merged=[saved.Capture tail];
        if ~isempty(merged)
            indices=arrayfun(@(x)x.Meta.Index,merged);
            [~,positions]=unique(indices,'sorted'); merged=merged(positions);
        end
        output.Diagnostics.Capture=merged;
        output.Diagnostics.CaptureDroppedBlocks=max(0,captureCount-numel(merged));
    end
end
if profileEnabled
    output.PHYStageProfile = stageProfile.snapshot();
    if profileStarted
        try
            output.MatlabProfile = profile('info');
        catch exception
            profileCapture.Error = string(exception.message);
        end
    end
    output.ProfileCapture = profileCapture;
end
    function yes=bsAllowed(processing)
        yes=continueDiscard() && ~(isempty(pending) && engine.hasPendingTX()) && ...
            (~processing || ~continuous || bsWorkers.canSubmitUL());
    end
    function item=readBS()
        [data,tag]=readRX();
        if isempty(data), item=[]; return; end
        retainRXBlock(data,tag);
        item=output.Ring{mod(ring-1,8)+1};
    end
    function consumeRXBlock(iq,meta)
        retainRXBlock(iq,meta);
        if asyncData
            engine.stageRX(iq(:,rxOrder),meta);
        else
            processRXBlock(iq,meta);
        end
    end
    function retainRXBlock(iq,meta)
        if ~isempty(ulRing) && isfinite(ringAnchor), ulRing.push(iq,meta,qpc()); end
        if recordingUL
            ulCount=ulCount+1;
            if ulCount<=ulCapacity
                ulIQ{ulCount}=single(iq);
                ulRows(ulCount,:)=[meta.Index meta.ElapsedSeconds qpc()];
            end
        end
        if ~isempty(rsmaClock) && ~asyncData, rsmaClock.block(meta); end
        checkRXIndex(meta,'main');
        last = meta.Index; ring = ring+1;
        output.Ring{mod(ring-1,8)+1} = struct('IQ',iq,'Meta',meta);
        if diagEnabled, captureBlock(iq,meta,false,false); end
    end
    function processRXBlock(iq,meta)
        phyIQ = iq;
        if role=="ue", phyIQ = iq(:,rxOrder); end
        if ~engine.Done && (~steady.Enabled || (recoveryTest && attempt>0) || attemptActive)
            if ~isempty(ioProfile)
                profileContext(); stageTick=ioProfile.nowTick();
                if role=="bs", engine.setProfileRXIndex(meta.Index); end
            end
            if profileEnabled
                stageProfile.context(engine.Phase,engine.Cycle,meta.Index,size(iq,1));
                if role=="ue" && ~profileCapture.InputCaptured && engine.Phase=="sounding"
                    triggerClock = tic;
                    present = max(abs(iq(:)))>.01; % Diagnostic trigger only; PHY still validates LTF/CRC.
                    if present
                        candidate = [engine.Buffer;phyIQ];
                        candidate = candidate(max(1,end-16383):end,:);
                        if profileMatlabEnabled
                            profile('on','-timer','performance','-detail','builtin','-timestamp','-historysize',200000);
                            profileStarted = true; profileActive = true;
                        end
                        output.ProfileInput = candidate;
                        output.ProfileConfig = cfg;
                        profileCapture.InputCaptured = true; profileCapture.Triggered = profileStarted; profileCapture.StartStep = meta.Index;
                        profileCapture.StartSeconds = toc(clock);
                    end
                    profileCapture.TriggerSeconds = profileCapture.TriggerSeconds+toc(triggerClock);
                end
                phyGuard = stageProfile.span('Step.PHY'); %#ok<NASGU>
            end
            event('PHYBegin',0);
            timer = tic;
            % Keep draining and checking RX even before a UE can transmit.
            if fdmaBS && ~pipelineBS && ~any(ulControl.FDMAPermits==engine.Current.Sequence)
                engine.poll(toc(clock));
            elseif scalarUE || pipelineBS, engine.push(phyIQ,toc(clock),meta);
            else, engine.push(phyIQ,toc(clock)); end
            elapsed = toc(timer);
            if ~isempty(ioProfile), ioProfile.finish(5,stageTick); syncACKCapture(); end
            event('PHYEnd',elapsed);
            if profileEnabled, clear phyGuard; end
            if profileActive && (engine.Phase~="sounding" || engine.Done)
                profile('off'); profileActive = false; profileCapture.EndSeconds = toc(clock);
            end
            output.PHYSeconds = output.PHYSeconds+elapsed;
            output.MaxPHYSeconds = max(output.MaxPHYSeconds,elapsed);
            if queueAudit, queuePush=max(queuePush,elapsed); end
            if ~isempty(rsmaClock) && elapsed>.008, rsmaClock.mark('SlowPush',0,user,0,elapsed); end
        end
    end
    function event(name,value)
        if diagEnabled, trace.record(name,engine.Phase,engine.Cycle, ...
                activeSequence+2*(engine.Cycle-1),last,value); end
        if ~isempty(ioProfile)
            profileContext();
            if any(strcmp(name,{'DATAEnqueue','ACKEnqueue','CSIEnqueue','RXResync','RXDropObserved','CommonWindowReady','Quiesced'}))
                ioProfile.record(name,value);
            end
            if ~isempty(ackCapture) && strcmp(name,'DATAEnqueue') && isempty(pending)
                captureSequenceActive=activeSequence+2*(engine.Cycle-1); captureCycleActive=engine.Cycle;
                ackCapture.start(captureSequenceActive,captureCycleActive,qpc());
            end
        end
        if ~isempty(sequenceCapture) && strcmp(name,'PilotEnqueue')
            captureSequence('ExpectedCSI',activeSequence+2*(engine.Cycle-1));
        elseif ~isempty(sequenceCapture) && strcmp(name,'DATAEnqueue') && isempty(pending)
            captureSequence('ExpectedACK',activeSequence+2*(engine.Cycle-1));
        end
    end
    function captureSequence(kind,sequence)
        cycle=1+(sequence-cfg.Fast.Sequence)/2;
        if isempty(captureSettings.Cycles) || ismember(cycle,captureSettings.Cycles)
            user=0;
            if scalarUE, user=owner.UEIDs; end
            sequenceCapture.trigger(kind,sequence,user,qpc());
        end
    end
    function publishLive(status)
        if ~isempty(telemetry) && ~telemetry.Closed
            telemetry.update(status,status.ElapsedSeconds,engine.RXBlocks,engine.TXBlocks);
            engine.applyTelemetryProgress(telemetry.progress());
            lastLive=toc(clock); return;
        end
        output.LivePublication.Attempts=output.LivePublication.Attempts+1;
        if ~isempty(rsmaClock), rsmaClock.mark('LiveBegin',0,user,0,status.RxQueueDepth); end
        try
            timer=tic; timingEvent('LiveSnapshotBegin',0);
            if ~isempty(ioProfile), stageTick=ioProfile.nowTick(); end
            if isempty(bsView)
                snapshot=engine.liveSnapshot(status.ElapsedSeconds);
            else
                snapshot=engine.liveSnapshot(status.ElapsedSeconds,true);
            end
            if ~isempty(ioProfile), ioProfile.finish(7,stageTick); end
            timingEvent('LiveSnapshotEnd',toc(timer));
            snapshot.Stats=status; snapshot.OwnerID=owner.OwnerID;
            snapshot.RXSkippedBlocks=output.RXSkippedBlocks;
            snapshot.Source="native"; snapshot.HardwareUsed=logical(status.HardwareUsed);
            snapshot.LivePublication=output.LivePublication;
            output.LiveSnapshot=snapshot;
            observer=[];
            if diagEnabled || ~isempty(ioProfile) || ~isempty(rsmaClock), observer=@timingEvent; end
            if ~isempty(ueView)
                ueView.publish(snapshot);
                publication=struct('Published',true);
                if ~isempty(ulControl) && ulControl.WaitingFence
                    output.LivePublication.DuringFence=output.LivePublication.DuringFence+1;
                end
            elseif isempty(bsView)
                [output.LiveSnapshot,publication]=sdr.ofdm.muFastLivePublish(cfg,snapshot,observer);
            else
                bsView.publish(snapshot);
                publication=struct('Published',true);
            end
            if publication.Published
                output.LivePublication.Published=output.LivePublication.Published+1;
                output.LivePublication.LastPublishedTick=qpc(); output.LivePublishError="";
            else
                skipPublication(publication.Error);
            end
        catch exception
            event('LivePublishError',0);
            skipPublication(string(exception.message));
        end
        if ~isempty(rsmaClock), rsmaClock.mark('LiveEnd',0,user,0,output.LivePublication.Skipped); end
        lastLive=toc(clock);
    end
    function skipPublication(message)
        output.LivePublication.Skipped=output.LivePublication.Skipped+1;
        output.LivePublication.LastError=message;
        output.LivePublication.LastSkipTick=qpc(); output.LivePublishError=message;
        event('LivePublishSkipped',output.LivePublication.Skipped);
    end
    function value=createEngine(index)
        engineCfg=cfg;
        if nargin>0
            engineCfg.Fast.MaxCycles=1; engineCfg.Fast.Sequence=cfg.Fast.Sequence+2*(index-1);
            engineCfg.Fast.RecoverPacketLoss=false; % Independent diagnostic attempts retain their own outcome.
        end
        if isfield(engineCfg,'RSMA')
            value=sdr.ofdm.RSMAEngine(engineCfg,user);
        elseif parallelPrepared
            if isempty(parallelEngine)
                value=sdr.ofdm.MUFastParallelUE(engineCfg,NowFcn=@()toc(clock),CancelFcn=@cancelled);
            else
                assert(isa(parallelEngine,'sdr.ofdm.MUFastParallelUE') && isequaln(parallelEngine.Config,engineCfg), ...
                    'sdr:ofdm:MUParallelConfig','Prepared logical UE workers do not match this session.');
                value=parallelEngine;
            end
        elseif scalarUE
            value=sdr.ofdm.MUFastUE(engineCfg,owner.UEIDs,@()toc(clock),stageProfile,trace);
        else
            value=sdr.ofdm.MUFastState(engineCfg,role,@()toc(clock),stageProfile,trace,ioProfile);
        end
    end
    function context=profileContext()
        sequence=activeSequence+2*(engine.Cycle-1);
        if role=="bs" && engine.Phase=="ack", sequence=sequence+32768; end
        context=struct('Phase',engine.Phase,'Cycle',engine.Cycle,'Sequence',sequence,'RXIndex',last);
        ioProfile.context(context.Phase,context.Cycle,context.Sequence,context.RXIndex);
    end
    function syncACKCapture()
        if isempty(ackCapture) || ~isfinite(captureSequenceActive), return; end
        if engine.Cycle==captureCycleActive && ~engine.Done, return; end
        outcome="Complete"; missing=[false false];
        if ~isempty(engine.Failures) && engine.Failures{end}.Sequence==captureSequenceActive
            outcome="Timeout"; missing=~[engine.Failures{end}.PartialReports.Valid];
        elseif strlength(engine.Error)>0
            outcome="Stop"; state=engine.feedbackStatus(); missing=~state.Valid;
        end
        ackCapture.finish(captureSequenceActive,outcome,qpc(),missing);
        captureSequenceActive=NaN; captureCycleActive=NaN;
    end
    function finishAttempt()
        if ~attemptActive, return; end
        snapshot=engine.snapshot();
        assert(strlength(engine.Error)==0 || startsWith(engine.Error,"Packet stage timeout:"), ...
            'sdr:ofdm:MUFastSteadyProtocol','Unexpected attempt error: %s',engine.Error);
        event('AttemptEnd',attempt);
        outcome=engine.Error;
        if strlength(outcome)==0
            if engine.Done, outcome="Protocol complete";
            else, outcome="Observation window ended before protocol completion"; end
        end
        if recoveryTest, outcome="Cumulative recovery state; inspect sequence-specific History/Failures"; end
        output.Steady.Attempts{attempt}=struct('Index',attempt,'Sequence',cfg.Fast.Sequence+2*(attempt-1), ...
            'BeginTick',attemptTick,'EndTick',double(System.Diagnostics.Stopwatch.GetTimestamp()), ...
            'StartedAfterAnchorSeconds',(attemptTick-anchorTick)/double(System.Diagnostics.Stopwatch.Frequency), ...
            'Engine',snapshot,'Outcome',outcome,'NativeEnqueuedAtEnd',output.EnqueuedBlocks);
        attemptActive=false;
    end
    function yes=cancelled()
        % Paths are fixed; still inspect every stop marker on every admission.
        yes=any(isfile(stopPaths));
    end
    function signalStop()
        fid=fopen(fullfile(stopDirectory,'stop'),'w');
        if fid>=0, fclose(fid); end
    end
    function captureBlock(values,metadata,afterDeadline,afterQuiesce,skippedPHY)
        if nargin<5, skippedPHY=false; end
        if steady.Enabled
            if attempt==0 || attemptCaptures(attempt)>=steady.CaptureBlocksPerAttempt, return; end
            attemptCaptures(attempt)=attemptCaptures(attempt)+1;
        end
        captureCount=captureCount+1;
        row=struct( ...
            'IQ',values,'Meta',metadata,'ReadTick',trace.nowTick(), ...
            'AfterDeadline',afterDeadline,'AfterQuiesce',afterQuiesce,'SkippedPHY',skippedPHY);
        captures{mod(captureCount-1,tailCapacity)+1}=row;
        if ~isempty(sequenceCapture), sequenceCapture.append(row); end
    end
    function [values,metadata]=readRX()
        if ~isempty(rsmaClock) && (pipelineBS || rsmaClock.TraceLDPC) && queueStage==1
            readTick=qpc();
            if readTick-lastReadTick>.008*rsmaClock.FrequencyHz
                seq=0;
                if ~isempty(engine.Current), seq=engine.Current.Sequence; end
                rsmaClock.mark('RXReadGap',seq,rsmaClock.User,0, ...
                    (readTick-lastReadTick)/rsmaClock.FrequencyHz,readTick);
            end
            lastReadTick=readTick;
        end
        if queueAudit
            readAt=toc(clock);
            if isfinite(queueLastRead), queueGap=max(queueGap,readAt-queueLastRead); end
            queueLastRead=readAt;
        end
        if ~diagEnabled && isempty(ioProfile)
            [values,metadata]=sdr.nativeTransport('read');
            if mockIQ && queueStage==1 && ~isempty(values)
                values=localLink.receive(metadata.Index);
            end
            if queueAudit, queueRead=queueRead+toc(clock)-readAt; end
            return;
        end
        before=qpc();
        if diagEnabled
            output.LastRXRead=struct('BeforeTick',before,'AfterTick',NaN,'LastGoodIndex',last, ...
                'ExpectedIndex',last+1,'ActualIndex',NaN,'HasData',false,'Meta',struct());
        end
        [values,metadata]=sdr.nativeTransport('read');
        if queueAudit, queueRead=queueRead+toc(clock)-readAt; end
        after=qpc(); elapsed=(after-before)/double(System.Diagnostics.Stopwatch.Frequency);
        hasData=~isempty(values); readIndex=0;
        if hasData, readIndex=metadata.Index; end
        if ~isempty(ioProfile)
            ioProfile.finish(1,before);
            nativeElapsed=NaN; depth=NaN; drops=NaN;
            if hasData, nativeElapsed=metadata.ElapsedSeconds; end
            if isfield(status,'RxQueueDepth'), depth=status.RxQueueDepth; end
            if isfield(status,'RxDroppedBlocks'), drops=status.RxDroppedBlocks; end
            ioProfile.read(readIndex,nativeElapsed,hasData,before,after,depth,drops);
            if ~isempty(ackCapture) && hasData
                ackCapture.append(struct('IQ',values,'Meta',metadata,'ReadTick',after));
            end
        end
        if ~diagEnabled, return; end
        output.LastRXRead.AfterTick=after; output.LastRXRead.HasData=hasData;
        output.LastRXRead.ActualIndex=readIndex; output.LastRXRead.Meta=metadata;
        output.RXReadTiming.Calls=output.RXReadTiming.Calls+1;
        output.RXReadTiming.DataCalls=output.RXReadTiming.DataCalls+double(hasData);
        output.RXReadTiming.EmptyCalls=output.RXReadTiming.EmptyCalls+double(~hasData);
        output.RXReadTiming.TotalSeconds=output.RXReadTiming.TotalSeconds+elapsed;
        output.RXReadTiming.MaxSeconds=max(output.RXReadTiming.MaxSeconds,elapsed);
        if hasData || elapsed>=.001
            trace.record('RXReadEnd',engine.Phase,engine.Cycle, ...
                activeSequence+2*(engine.Cycle-1),readIndex,elapsed);
        end
    end
    function checkRXIndex(metadata,stage)
        if metadata.Index~=last+1
            status=pollStatus(); lastStats=toc(clock);
            if ~isempty(status.Error)
                recordRXFailure(stage,metadata);
                error('sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
            end
            try
                missing=sdr.ofdm.muFastRXGap(last,metadata.Index,status.RxDroppedBlocks,accountedDrops,recoverRX);
            catch
                recordRXFailure(stage,metadata);
                error('sdr:ofdm:MUFastGap','RX block index discontinuity (%s): expected %d, got %d.', ...
                    stage,last+1,metadata.Index);
            end
            observeRXDrops(stage);
            engine.resyncRX(); accountedDrops=accountedDrops+missing;
            output.RXGaps=output.RXGaps+1; output.RXLostBlocks=output.RXLostBlocks+missing;
            if numel(output.RXResyncEvents)<64
                output.RXResyncEvents(end+1)=struct('Stage',string(stage),'ExpectedIndex',last+1, ...
                    'ActualIndex',metadata.Index,'LostBlocks',missing, ...
                    'NativeDroppedBlocks',status.RxDroppedBlocks,'QueueDepth',status.RxQueueDepth,'Tick',qpc());
            end
            event('RXResync',missing);
        end
    end
    function rx=rxPressure()
        % Do not move the periodic watchdog or cancellation deadline.
        rx=sdr.nativeTransport('stats');
        if rx.RxDroppedBlocks>0 || ~rx.Running || ~isempty(rx.Error)
            status=rx;
            observeRXDrops('pressure');
            error('sdr:ofdm:MUFastNative','Native failure: %s',rx.Error);
        end
    end
    function observeRXDrops(stage)
        drops=status.RxDroppedBlocks;
        assert(drops>=output.RXNativeDropsObserved,'sdr:ofdm:MUFastGap','Native RX drop counter regressed.');
        if drops==output.RXNativeDropsObserved, return; end
        if ~recoverRX
            recordRXFailure(stage,struct());
            error('sdr:ofdm:MUFastGap','Native RX queue dropped samples.');
        end
        delta=drops-output.RXNativeDropsObserved; output.RXNativeDropsObserved=drops;
        event('RXDropObserved',delta);
    end
    function recordRXFailure(stage,metadata)
        if ~isempty(fieldnames(output.RXFailure)), return; end
        failure=struct('Tick',qpc(),'Stage',string(stage),'LastGoodIndex',last, ...
            'ExpectedIndex',last+1,'ActualIndex',NaN,'Meta',metadata, ...
            'LastRead',output.LastRXRead,'CachedStats',status, ...
            'StatsBeforeTick',NaN,'StatsAfterTick',NaN,'Stats',struct(),'StatsError',"");
        if isfield(metadata,'Index'), failure.ActualIndex=metadata.Index; end
        failure.StatsBeforeTick=qpc();
        try
            failure.Stats=sdr.nativeTransport('stats');
        catch statsException
            failure.StatsError=string(statsException.message);
        end
        failure.StatsAfterTick=qpc(); output.RXFailure=failure;
        event('RXFailure',failure.ActualIndex);
    end
    function timingEvent(name,value)
        if ~isempty(rsmaClock), rsmaClock.mark(name,0,user,0,value); end
        if ~isempty(ioProfile)
            switch string(name)
                case "MailboxSaveBegin", mailboxStageTicks(1)=ioProfile.nowTick();
                case "MailboxSaveEnd"
                    if mailboxStageTicks(1)>0, ioProfile.finish(8,mailboxStageTicks(1)); mailboxStageTicks(1)=0; end
                case "MailboxMoveBegin", mailboxStageTicks(2)=ioProfile.nowTick();
                case "MailboxMoveEnd"
                    if mailboxStageTicks(2)>0, ioProfile.finish(9,mailboxStageTicks(2)); mailboxStageTicks(2)=0; end
            end
        end
        event(name,value);
        names=["LiveSnapshotBegin","MailboxSaveBegin","MailboxMoveBegin"];
        stages=["snapshot","save","movefile"];
        if ~mockDelayUsed && mockLiveDelay.Seconds>0 ...
                && any(string(name)==names & string(mockLiveDelay.Stage)==stages)
            mockDelayUsed=true; pause(mockLiveDelay.Seconds);
        end
    end
    function yes=continueDiscard()
        yes=~cancelled() && withinLifetime();
    end
    function checkDiscardIndex(metadata,priorIndex)
        assert(last==priorIndex,'sdr:ofdm:MUFastGap','Discard RX accounting changed unexpectedly.');
        checkRXIndex(metadata,'discard'); last=metadata.Index;
    end
    function observeDiscard(values,metadata)
        if discardFirstIndex==0, discardFirstIndex=metadata.Index; end
        output.RXSkippedBlocks=output.RXSkippedBlocks+1;
        if diagEnabled
            captureBlock(values,metadata,false,false,true);
            trace.record('RXDiscard',engine.Phase,engine.Cycle, ...
                activeSequence+2*(engine.Cycle-1),metadata.Index,1);
        end
    end
    function yes=feedbackAdmission()
        event('FeedbackAdmissionBegin',output.EnqueuedBlocks+1);
        yes = ~cancelled() && withinLifetime();
        if ~yes, event('FeedbackAdmissionEnd',0); return; end
        status=pollStatus(); lastStats=toc(clock);
        assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative','Native failure: %s',status.Error);
        observeRXDrops('feedback');
        assert(output.EnqueuedBlocks+feedbackBlocks<=cfg.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX block budget exceeded before enqueue.');
        % Status/readback can take time: recheck cancellation and lifetime.
        yes = ~cancelled() && withinLifetime();
        event('FeedbackAdmissionEnd',double(yes));
    end
    function accepted=enqueueFeedbackBlock(block)
        % The bounded two-block helper must yield after one permitted copy.
        if ~isempty(ulControl) && ulControl.WaitingFence, accepted=false; return; end
        event('FeedbackNativeEnqueueBegin',output.EnqueuedBlocks+1);
        if ~isempty(ioProfile), enqueueTick=ioProfile.nowTick(); end
        if isempty(ulControl), accepted=sdr.nativeTransport('enqueue',block);
        else, accepted=ulControl.enqueue(block); end
        if accepted && mockIQ, localLink.send(block); end
        if ~isempty(ioProfile)
            ioProfile.finish(4,enqueueTick);
            if accepted
                ioProfile.feedback('TXEnqueued',profileContext(),0,pendingUser,pendingSequence,output.EnqueuedBlocks+1);
            end
        end
        event('FeedbackNativeEnqueueEnd',double(accepted));
    end
    function feedbackAccepted()
        output.EnqueuedBlocks=output.EnqueuedBlocks+feedbackBlocks;
        event([pendingKind 'Enqueue'],output.EnqueuedBlocks);
    end
    function recordQueue(st)
        if queueCount>=size(queueRows,1), queueLost=queueLost+1; return; end
        at=toc(clock);
        queueCount=queueCount+1;
        queueRows(queueCount,:)=[queueStage at st.ElapsedSeconds st.ReadBlocks ...
            st.RxQueueDepth st.MaxRxQueueDepth output.PHYSeconds queuePush ...
            queueGUI queueGap at-queueLastRead queueRead queuePoll staged];
        queueRead=0; queuePoll=0;
        queueGUI=0; queueGap=0; queuePush=0;
    end
    function status=pollStatus()
        if diagEnabled, before=trace.nowTick(); end
        if ~isempty(ioProfile), statsTick=ioProfile.nowTick(); end
        if ~isempty(rsmaClock), clockBefore=qpc(); end
        status=sdr.nativeTransport('stats');
        if queueAudit, recordQueue(status); end
        if watchFDMA && ~isempty(flagBaseline)
            sdr.ofdm.rsmaFDMAWatch(status,flagBaseline);
        end
        if ~isempty(rsmaClock), rsmaClock.anchor(clockBefore,qpc(),status); end
        if ~isempty(ioProfile)
            ioProfile.finish(2,statsTick);
            if status.CompletedDataBlocks>completed, ioProfile.record('TXCompleted',status.CompletedDataBlocks); end
        end
        output.TXStatistics=sdr.ofdm.muFastTXStatistics(output.TXStatistics,status.CompletedDataBlocks);
        if ~isempty(status.Error) || ~status.Running, freezeUSBTrace("NativeFault"); end
        if diagEnabled
            after=trace.nowTick();
            if numel(brackets)<4096
                brackets(end+1)=struct('BeforeTick',before,'AfterTick',after, ...
                    'NativeElapsedSeconds',status.ElapsedSeconds);
            end
            if status.CompletedDataBlocks>completed
                completed=status.CompletedDataBlocks; event('TXCompleted',completed);
            end
        end
        completed=max(completed,status.CompletedDataBlocks);
    end
    function freezeUSBTrace(reason)
        if ~usbActive || usbFrozen, return; end
        try
            sdr.nativeUSBTrace('freeze'); usbFrozen=true; usbFreezeReason=reason;
            event('USBTraceFrozen',0);
        catch traceException
            output.USBTraceCaptureError=string(traceException.message);
        end
    end
    function finishUSBTrace()
        % Join all local libusb operations before detaching the callback.
        stopNative();
        if ~usbActive, return; end
        try
            freezeUSBTrace("Cleanup");
            output.USBTrace=sdr.nativeUSBTrace('stop'); usbActive=false;
            resources('TraceActive')=false;
            output.USBTrace.FreezeReason=usbFreezeReason;
            output.USBTrace.Role=string(role); output.USBTrace.OwnerID=owner.OwnerID;
            output.USBTrace.ProcessID=feature('getpid');
            output.USBTrace.NativeSessionStarted=output.NativeStarted;
            output.USBTrace.NativeHardwareSessionStarted=output.NativeStarted && ~native.Mock;
            output.USBTrace.Startup=output.USBTraceStartup;
            output.USBTrace.FinishedUTC=datetime('now','TimeZone','UTC');
        catch traceException
            output.USBTraceCaptureError=string(traceException.message);
        end
        if strlength(output.USBTraceCaptureError)>0
            output.Error=output.Error+" USB trace: "+output.USBTraceCaptureError;
        end
    end
    function tick=qpc()
        tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
    end
    function path=readyPath(id,phy)
        if nargin<2, phy=false; end
        assert(~isempty(regexp(char(id),'^[A-Za-z][A-Za-z0-9_-]*$','once')), ...
            'sdr:ofdm:MUFastRXBarrier','Unsafe RX owner identifier.');
        prefix="live-rx-ready-"; if phy, prefix="live-phy-ready-"; end
        path=fullfile(stopDirectory,prefix+string(id)+".mat");
    end
    function yes=withinLifetime()
        if liveLimits.Enabled
            yes=~isempty(fieldnames(sessionWindow)) && qpc()<sessionWindow.EndTick;
        else
            yes=toc(clock)<cfg.Fast.MaxSeconds;
        end
    end
    function gotBlock=drainWaitingRX(processPHY,startupDiscard)
        if nargin<1, processPHY=false; end
        if nargin<2, startupDiscard=false; end
        gotBlock=false;
        if cancelled(), return; end
        tick=qpc(); frequency=double(System.Diagnostics.Stopwatch.Frequency);
        if tick-lastBoundaryStatsTick>=.01*frequency
            lastBoundaryStatsTick=tick;
            status=pollStatus();
            if processPHY || startupDiscard, output.StartupWait.StatsPolls=output.StartupWait.StatsPolls+1; end
            assert(isempty(status.Error) && status.Running,'sdr:ofdm:MUFastNative', ...
                'Native failure while waiting for session boundary: %s',status.Error);
            observeRXDrops('boundary');
        end
        if cancelled(), return; end
        [values,metadata]=readRX();
        if isempty(values)
            if processPHY || startupDiscard, output.StartupWait.EmptyReads=output.StartupWait.EmptyReads+1; end
            return;
        end
        gotBlock=true;
        if processPHY || startupDiscard, output.StartupWait.RXBlocks=output.StartupWait.RXBlocks+1; end
        if startupDiscard, output.StartupWait.DiscardedBlocks=output.StartupWait.DiscardedBlocks+1; end
        checkRXIndex(metadata,'boundary');
        last=metadata.Index;
        if diagEnabled, captureBlock(values,metadata,false,false,~processPHY); end
        if processPHY && ~cancelled()
            % Do not lose a first pilot racing with the window publication.
            % Prepared feedback stays in RAM until the common window is read.
            phyValues=values;
            if role=="ue", phyValues=values(:,rxOrder); end
            event('PHYBegin',0); timer=tic;
            engine.push(phyValues,toc(clock)); elapsed=toc(timer);
            event('PHYEnd',elapsed);
            output.PHYSeconds=output.PHYSeconds+elapsed;
            output.MaxPHYSeconds=max(output.MaxPHYSeconds,elapsed);
        end
    end
end

function closeParallel(engine)
if isa(engine,'sdr.ofdm.MUFastParallelUE'), engine.close(); end
end

function closeULResources(resources)
control=resources('Control');
if ~isempty(control), control.close(); end
end

function cleanupNativeAndTrace(resources)
% Emergency cleanup captures only a resource handle, not cleared local vars.
if resources('TraceActive')
    try
        sdr.nativeUSBTrace('freeze');
    catch
    end
end
stopNative();
if resources('TraceActive')
    try
        sdr.nativeUSBTrace('stop');
        resources('TraceActive')=false; %#ok<NASGU> Mark the shared handle released.
    catch
    end
end
end

function stopNative()
try
    sdr.nativeTransport('stop');
catch
    % A prior native exception may already have released its context.
end
end

function output=notStarted(message,readiness)
output=struct('Error',message,'NativeStarted',false,'NativeStartCount',0, ...
    'Readiness',readiness,'Stats',struct(),'Engine',struct(),'Ring',{cell(1,8)});
end

function closeTelemetry(value)
if ~isempty(value), value.close(); end
end
