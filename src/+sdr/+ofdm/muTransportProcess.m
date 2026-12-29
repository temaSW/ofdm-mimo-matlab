function muTransportProcess(directory)
%MUTRANSPORTPROCESS Bounded native idle-zero TX/RX owner; no PHY/GUI/IQ IPC.
result=struct('Error',"",'NativeStarted',false,'Stopped',true,'StopReason',"", ...
    'PID',feature('getpid'),'Profile',struct(),'Stats',struct(),'Fault',struct(), ...
    'USBTrace',struct(),'USBTraceStartup',struct(),'Samples',{{}},'SamplesOmitted',0, ...
    'RXReads',0,'IndexGapBlocks',0,'Metadata',struct([]),'Metrics',struct());
resources=containers.Map({'Active','Trace'},{false,false});
prior=getenv('PATH'); cleanup=onCleanup(@()disposeNative(resources,prior));
samples=cell(1,512); count=0; omitted=0; metaRing=cell(1,128); metaCount=0;
last=0; status=struct(); clock=tic; lastPoll=-Inf; lastSample=-Inf;
lastControl=-Inf; lastParent=-Inf; window=struct(); root=""; parentPID=0;
try
    job=load(fullfile(directory,'config.mat'));
    native=job.cfg; mode=string(job.Mode); root=string(job.root); parentPID=job.ParentPID;
    assert(any(mode==["simulation","pluto"]) && native.Mock==double(mode=="simulation"), ...
        'sdr:ofdm:TransportMode','Explicit mode and native Mock must agree.');
    assert(native.BlockSamples==4096 && native.SampleRateHz==1e6 && native.SerializedIO==0, ...
        'sdr:ofdm:TransportProfile','Unexpected transport profile.');
    assert(native.LowLatencyMode==1 && native.RxKernelBuffers==2 && any(native.TxKernelBuffers==[1 2]), ...
        'sdr:ofdm:TransportProfile','Probe requires TX1 or TX2 with RX2 kernel buffers.');
    assert(isequal(native.TxChannels,[1 2]) && isequal(native.RxChannels,[1 2]), ...
        'sdr:ofdm:TransportProfile','Probe requires two channels per direction.');
    result.Profile=native;
    build=sdr.buildNativeTransport();
    setenv('PATH',char(strjoin([build.RuntimeDirectories,string(prior)],string(pathsep))));
    if native.TxKernelBuffers==2
        capabilities=sdr.nativeTransport('capabilities');
        assert(isfield(capabilities,'LowLatencyMaxTxKernelBuffers') ...
            && capabilities.LowLatencyMaxTxKernelBuffers>=2, ...
            'sdr:ofdm:TransportCapability','Loaded native MEX lacks low-latency TX2 support.');
    end
    tick(); parentAlive(); % Resolve QPC/process APIs before starting radio.
    result.USBTraceStartup=sdr.ofdm.muFastUSBTraceStart(native); resources('Trace')=true;
    sdr.ofdm.viewerMailbox('write',fullfile(directory,'transport-ready.mat'), ...
        struct('PID',feature('getpid'),'Mock',native.Mock));
    wait=tic;
    while ~isfile(fullfile(root,'transport-start'))
        if stopped(), result.StopReason="StoppedBeforeStart"; finish(); return; end
        assert(toc(wait)<90,'sdr:ofdm:TransportTimeout','No start command.'); pause(.005);
    end
    if stopped(), result.StopReason="StoppedBeforeStart"; finish(); return; end
    sdr.nativeTransport('start',native); resources('Active')=true;
    result.NativeStarted=true; result.Stopped=false;
    sdr.ofdm.viewerMailbox('write',fullfile(directory,'transport-started.mat'),struct('PID',feature('getpid')));
    wait=tic;
    while isempty(fieldnames(window))
        readBatch(); poll();
        if toc(clock)-lastControl>=.02
            if stopped(), result.StopReason="StopRequested"; finish(); return; end
            value=sdr.ofdm.viewerMailbox('read',fullfile(root,'transport-window.mat'));
            if ~isempty(value), window=value; result.Window=window; end
            lastControl=toc(clock);
        end
        assert(toc(wait)<10,'sdr:ofdm:TransportTimeout','No observation window after native start.');
        if ~readBatch(), pause(.001); end
    end
    while tick()<window.StartTick
        readBatch(); poll();
        if stopped(), result.StopReason="StopRequested"; finish(); return; end
        pause(.001);
    end
    result.Baseline=observation(); lastPoll=toc(clock);
    while tick()<window.EndTick
        worked=readBatch(); poll();
        if toc(clock)-lastControl>=.02
            if stopped(), result.StopReason="StopRequested"; break; end
            lastControl=toc(clock);
        end
        if ~worked, pause(.001); end
    end
    result.FinalObservation=observation();
    if result.StopReason=="", result.StopReason="DurationCompleted"; end
catch exception
    if resources('Trace'), sdr.nativeUSBTrace('freeze'); end
    result.Error=string(getReport(exception,'extended','hyperlinks','off'));
    result.StopReason="Fault";
    if resources('Active')
        try
            result.FinalObservation=observation();
        catch
        end
    end
end
finish();
    function out=observation()
        before=tick(); stat=sdr.nativeTransport('stats'); after=tick();
        out=struct('BeforeTick',before,'AfterTick',after,'Stats',stat,'HostRXReads',result.RXReads);
    end
    function poll()
        now=toc(clock);
        if now-lastPoll<.005, return; end
        value=observation(); status=value.Stats; lastPoll=now;
        if ~isempty(status.Error) || ~status.Running
            sdr.nativeUSBTrace('freeze');
            error('sdr:ofdm:TransportNative','Native failure: %s',status.Error);
        end
        if now-lastSample>=.1
            count=count+1;
            if count<=numel(samples), samples{count}=value; else, omitted=omitted+1; end
            lastSample=now;
        end
    end
    function worked=readBatch()
        worked=false;
        for block=1:32
            [iq,meta]=sdr.nativeTransport('read');
            if isempty(iq), break; end
            worked=true; result.RXReads=result.RXReads+1;
            assert(size(iq,1)==4096 && size(iq,2)==2,'sdr:ofdm:TransportShape','Unexpected RX block shape.');
            if meta.Index~=last+1
                stat=sdr.nativeTransport('stats');
                missing=sdr.ofdm.muFastRXGap(last,meta.Index,stat.RxDroppedBlocks,result.IndexGapBlocks,true);
                result.IndexGapBlocks=result.IndexGapBlocks+missing;
            end
            last=meta.Index; meta.ReadTick=tick();
            metaCount=metaCount+1; metaRing{mod(metaCount-1,128)+1}=meta;
        end
    end
    function yes=stopped()
        yes=isfile(fullfile(root,'stop')) || isfile(fullfile(directory,'stop'));
        if toc(clock)-lastParent>=1
            yes=yes || ~parentAlive(); lastParent=toc(clock);
        end
    end
    function yes=parentAlive()
        yes=false;
        try
            process=System.Diagnostics.Process.GetProcessById(parentPID);
            yes=~process.HasExited; process.Dispose();
        catch
        end
    end
    function value=tick(), value=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
    function finish()
        if resources('Trace'), sdr.nativeUSBTrace('freeze'); end
        if resources('Active')
            try
                sdr.nativeTransport('quiesce');
                result.Fault=sdr.nativeTransport('fault'); readBatch();
                result.Stats=sdr.nativeTransport('stop'); resources('Active')=false; result.Stopped=true;
            catch exception
                result.Error=result.Error+" Finalization: "+string(exception.message);
                try
                    result.Stats=sdr.nativeTransport('stop'); resources('Active')=false; result.Stopped=true;
                catch
                end
            end
        end
        if resources('Trace')
            result.USBTrace=sdr.nativeUSBTrace('stop'); resources('Trace')=false;
        end
        result.Samples=samples(1:min(count,numel(samples))); result.SamplesOmitted=omitted;
        kept=metaRing(~cellfun(@isempty,metaRing));
        if ~isempty(kept)
            values=[kept{:}]; [~,order]=sort([values.Index]); result.Metadata=values(order);
        end
        if isfield(result,'FinalObservation') && isfield(result,'Baseline')
            first=result.Baseline.Stats; final=result.FinalObservation.Stats;
            seconds=final.ElapsedSeconds-first.ElapsedSeconds;
            result.Metrics=struct('ObservationSeconds',seconds, ...
                'RXSamplesPerSecond',4096*(final.ReadBlocks-first.ReadBlocks)/seconds, ...
                'TXSamplesPerSecond',4096*(final.PushedBlocks-first.PushedBlocks)/seconds, ...
                'WindowCompleted',result.StopReason=="DurationCompleted");
            result.Metrics.RXBlocks=final.ReadBlocks-first.ReadBlocks;
            result.Metrics.TXBlocks=final.PushedBlocks-first.PushedBlocks;
            result.Metrics.HostRXBlocks=result.FinalObservation.HostRXReads-result.Baseline.HostRXReads;
            result.Metrics.RXDroppedBlocks=final.RxDroppedBlocks-first.RxDroppedBlocks;
            result.Metrics.RxOverflowIntervals=final.RxOverflowIntervals-first.RxOverflowIntervals;
            result.Metrics.TxUnderflowIntervals=final.TxUnderflowIntervals-first.TxUnderflowIntervals;
            result.Metrics.HardwareFlagsAvailable=logical(final.HardwareOverflowAvailable && final.HardwareUnderflowAvailable);
            result.Metrics.NoIOFault=strlength(result.Error)==0 && strlength(result.Stats.Error)==0;
            result.Metrics.NoSoftwareDrops=result.Metrics.RXDroppedBlocks==0;
            result.Metrics.ProfileReadbackVerified=logical(result.Stats.FinalProfileVerified);
            result.Metrics.RateWithinFivePercent=all(abs( ...
                [result.Metrics.RXSamplesPerSecond,result.Metrics.TXSamplesPerSecond]/1e6-1)<=.05);
        end
        sdr.ofdm.viewerMailbox('write',fullfile(directory,'transport-result.mat'),result);
    end
end
function disposeNative(resources,prior)
if resources('Active')
    try
        sdr.nativeTransport('stop');
    catch
    end
end
if resources('Trace')
    try
        sdr.nativeUSBTrace('stop');
    catch
    end
end
setenv('PATH',prior);
end
