function muFastRadioNodeProcess(directory)
%MUFASTRADIONODEPROCESS One autonomous local SDR, with no peer IPC or LAN.
saved=load(fullfile(directory,'config.mat'),'cfg','OwnerID','StopFile','LocalStart','USBBinding');
cfg=saved.cfg;
localStart=isfield(saved,'LocalStart') && saved.LocalStart.Enabled;
diagnosticEnabled=isfield(cfg.Fast,'Diagnostic') && cfg.Fast.Diagnostic.Enabled;
captureEnabled=diagnosticEnabled && isfield(cfg.Fast.Diagnostic,'HostCaptureEnabled') ...
    && cfg.Fast.Diagnostic.HostCaptureEnabled;
captureLimit=256;
if captureEnabled, captureLimit=min(captureLimit,cfg.Fast.Diagnostic.MaxCaptureBlocks); end
rxRing=cell(1,captureLimit); rxCount=0; txCapture={};
loopTimings=struct('MaxEndpointPushSeconds',0,'MaxPublicationSeconds',0,'MaxIterationSeconds',0);
ulTail=struct('Checks',0,'MinimumWaitSeconds',Inf,'RequiredSeconds',cfg.Fast.ULArbitration.TailGuardSamples/cfg.SampleRateHz);
if isfield(cfg.Fast,'RuntimeRoot') && strlength(string(cfg.Fast.RuntimeRoot))>0
    previous=getenv('SDR_LIBIIO_ROOT');
    setenv('SDR_LIBIIO_ROOT',char(cfg.Fast.RuntimeRoot));
    restoreRuntime=onCleanup(@()setenv('SDR_LIBIIO_ROOT',previous));
end
guard=sdr.ofdm.muFastComputeGuard(cfg); %#ok<NASGU>
output=struct('Error',"",'OwnerID',saved.OwnerID,'ProcessID',feature('getpid'), ...
    'NativeStarted',false,'NativeStartCount',0,'EnqueuedBlocks',0,'Stats',struct(), ...
    'LiveSnapshot',struct(),'Cancelled',false,'LocalOnly',true);
try
    if stopped(), output.Cancelled=true; finish(); return; end
    profiles=sdr.ofdm.muFastOwnerProfiles(cfg);
    profile=profiles([profiles.OwnerID]==string(saved.OwnerID));
    deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
    assert(~sdr.ofdm.muFastUSBTraceEnabled(cfg),'sdr:ofdm:MURadioTrace', ...
        'Radio-only nodes currently require USB trace disabled.');
    assert(isscalar(profile) && ismember(profile.OwnerID,deployment.LocalOwners), ...
        'sdr:ofdm:MURadioNode','Only an explicitly assigned local owner may start.');
    build=sdr.buildNativeTransport(); priorPath=getenv('PATH');
    restorePath=onCleanup(@()setenv('PATH',priorPath));
    setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
    sdr.ofdm.muFastCheckTXKernel(cfg.Fast.TxKernelBuffers); sdr.ofdm.muFastCheckRXClipping(cfg);
    native=profile.Native;
    if diagnosticEnabled && isfield(cfg.Fast.Diagnostic,'RXCapacity')
        native.RxCapacity=cfg.Fast.Diagnostic.RXCapacity;
    end
    if diagnosticEnabled && isfield(cfg.Fast.Diagnostic,'NativeCapture')
        native.FaultDiagnostics=cfg.Fast.Diagnostic.NativeCapture;
    end
    if cfg.Mode=="pluto"
        if isfield(saved,'USBBinding') && ~isempty(fieldnames(saved.USBBinding))
            binding=saved.USBBinding;
            assert(isscalar(binding) && all(isfield(binding,{'OwnerID','Serial','URI'})) ...
                && string(binding.OwnerID)==profile.OwnerID && strcmpi(string(binding.Serial),string(native.Serial)) ...
                && startsWith(string(binding.URI),"usb:"),'sdr:ofdm:MURadioIdentity', ...
                'Prepared USB binding does not match the local owner/serial.');
            native.URI=char(binding.URI);
        else
            % Compatibility with an independently submitted one-node job.
            localCfg=cfg; localCfg.Fast.Deployment.LocalOwners=profile.OwnerID;
            binding=sdr.ofdm.muFastResolveLocalUSB(localCfg,sdr.scanNativeUSB());
            native.URI=char(binding.URI);
        end
    end
    if profile.Role=="ue"
        cfg.Fast.FeedbackLimits=struct('RMSAmplitude',profile.Radio.RMSAmplitude,'PeakAmplitude',profile.Radio.PeakAmplitude);
    end
    [output.ControlWarmup,warmSnapshots]=sdr.ofdm.muFastWarmRadioEndpoint(cfg);
    readinessCfg=cfg;
    % The established probe checks both PHY branches even for a single UE.
    readinessCfg.Fast.Deployment.ActiveUsers=[true true];
    % The pure probe covers both branches regardless of the local composition.
    readinessCfg.Fast.PacketTimeoutSeconds=max(cfg.Fast.PacketTimeoutSeconds, ...
        2*deployment.PollTimeoutSeconds+2*deployment.GuardSeconds+1);
    endpoint=sdr.ofdm.MUFastRadioEndpoint(cfg,profile.OwnerID);
    warmSnapshot=warmSnapshots.BS;
    if profile.Role=="ue", warmSnapshot=warmSnapshots.UEs{profile.UEIDs}; end
    output.LivePublicationWarmup=sdr.ofdm.muFastWarmLivePublication(cfg,warmSnapshot);
    clear warmSnapshots warmSnapshot;
    if localStart
        mark(fullfile(directory,'prepared'));
        if ~waitFor(fullfile(saved.LocalStart.Root,'native-go'),120), finish(); return; end
    end
    if stopped(), output.Cancelled=true; finish(); return; end
    % Probe only after every local host has warmed. A cold peer cannot expire
    % an early probe or leave RX running while the BS repeats preparation.
    output.Readiness=sdr.ofdm.muFastReadiness(readinessCfg);
    assert(output.Readiness.Ready,'sdr:ofdm:MURadioReadiness','PHY readiness failed: %s',output.Readiness.Error);
    if stopped(), output.Cancelled=true; finish(); return; end
    output.NativeArmedUTC=datetime('now','TimeZone','UTC');
    if localStart
        mark(fullfile(directory,'native-armed'));
        for slot=[1 saved.LocalStart.UEIDs+1]
            if ~waitFor(fullfile(saved.LocalStart.Root,"node"+slot,'native-armed'),120)
                finish(); return;
            end
        end
        if profile.Role=="bs"
            for user=saved.LocalStart.UEIDs
                if ~waitFor(fullfile(saved.LocalStart.Root,"node"+(user+1),'native-ready'),10)
                    finish(); return;
                end
            end
        end
        assert(seconds(datetime('now','TimeZone','UTC')-output.Readiness.FinishedUTC)<=15, ...
            'sdr:ofdm:MURadioReadiness','PHY readiness expired before local native startup.');
    end
    output.RequestedNativeProfile=native;
    cleanup=onCleanup(@stopNative);
    sdr.nativeTransport('start',native); output.NativeStarted=true; output.NativeStartCount=1;
    status=sdr.nativeTransport('stats');
    if cfg.Mode=="pluto"
        assert(contains(string(status.Model),"ANTSDR") && string(status.Firmware)=="v0.38-dirty" ...
            && strcmpi(string(status.Serial),string(native.Serial)), ...
            'sdr:ofdm:MUULIdentity','Unexpected local model, firmware or serial.');
        assert(status.TXPrimed && status.Running,'sdr:ofdm:MURadioNode','Native startup did not become ready.');
    end
    output.NativeReadyUTC=datetime('now','TimeZone','UTC');
    mark(fullfile(directory,'native-ready'));
    if localStart && profile.Role=="bs", mark(fullfile(saved.LocalStart.Root,'bs-started')); end
    clock=tic; workClock=tic; workStarted=~localStart || profile.Role=="bs";
    endpoint.setClock(@()toc(clock));
    endpoint.begin(0); pending=[]; generation=0; permitOpen=false;
    pendingAt=0; lastIndex=0; lastPublish=-Inf; fenceAt=NaN;
    while (~workStarted || toc(workClock)<cfg.Fast.MaxSeconds) && ~stopped() && ~endpoint.Done
        iterationClock=tic;
        if ~workStarted
            if isfile(fullfile(saved.LocalStart.Root,'bs-started'))
                workClock=tic; workStarted=true;
            else
                assert(toc(clock)<10,'sdr:ofdm:MULocalStart','Local BS startup timeout.');
            end
        end
        now=toc(clock); status=sdr.nativeTransport('stats');
        assert(status.Running && isempty(status.Error),'sdr:ofdm:MURadioNode','Native fault: %s',status.Error);
        assert(status.RxDroppedBlocks==0,'sdr:ofdm:MURadioRX','RX continuity was lost.');
        [iq,meta]=sdr.nativeTransport('read');
        if ~isempty(iq)
            if captureEnabled
                rxCount=rxCount+1;
                rxRing{mod(rxCount-1,captureLimit)+1}=struct('IQ',iq,'Meta',meta,'HostSeconds',now);
            end
            assert(meta.Index==lastIndex+1,'sdr:ofdm:MURadioRX','Nonconsecutive native RX index.');
            lastIndex=meta.Index; operationClock=tic; endpoint.push(iq,toc(clock));
            loopTimings.MaxEndpointPushSeconds=max(loopTimings.MaxEndpointPushSeconds,toc(operationClock));
        end
        if ~isempty(pending) && ~endpoint.currentTX(packet)
            if permitOpen
                assert(sdr.nativeTransport('txclose',generation),'sdr:ofdm:MUULNative','Cannot close obsolete permit.');
                permitOpen=false; fenceAt=NaN;
            end
            pending=[];
        end
        if isempty(pending)
            [pending,packet]=endpoint.takeTX(toc(clock)); pendingAt=toc(clock);
            if ~isempty(pending)
                assert(size(pending,1)<=8192,'sdr:ofdm:MURadioNode','Bounded RF frame required.');
                pending(end+1:ceil(size(pending,1)/native.BlockSamples)*native.BlockSamples,:)=0;
            end
        end
        if ~isempty(pending) && ~stopped() && (~workStarted || toc(workClock)<cfg.Fast.MaxSeconds)
            assert(output.EnqueuedBlocks<cfg.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX budget exceeded before admission.');
            accepted=false;
            if profile.Role=="ue"
                assert(size(pending,1)==native.BlockSamples,'sdr:ofdm:MUULNative','Exactly one feedback block required.');
                assert(toc(clock)-pendingAt<deployment.PollTimeoutSeconds/2,'sdr:ofdm:MURadioLate','Late feedback was not admitted.');
                if ~permitOpen
                    fence=sdr.nativeTransport('txfence',generation);
                    if fence.Drained
                        if isnan(fenceAt), fenceAt=toc(clock); end
                        tailWait=toc(clock)-fenceAt;
                        if tailWait>=ulTail.RequiredSeconds
                            generation=generation+1;
                            assert(sdr.nativeTransport('txpermit',generation),'sdr:ofdm:MUULNative','Native permit rejected.');
                            ulTail.Checks=ulTail.Checks+1;
                            ulTail.MinimumWaitSeconds=min(ulTail.MinimumWaitSeconds,tailWait);
                            permitOpen=true;
                        end
                    end
                end
                if permitOpen
                    accepted=sdr.nativeTransport('enqueuePermit',pending,generation);
                    if accepted
                        assert(sdr.nativeTransport('txclose',generation),'sdr:ofdm:MUULNative','Native close rejected.');
                        permitOpen=false; fenceAt=NaN;
                    end
                end
            else
                if packet.Kind=="DATA"
                    assert(toc(clock)-endpoint.Engine.SentAt+cfg.Fast.TXLeadSeconds<=cfg.MU.MaxCSIAgeSeconds, ...
                        'sdr:ofdm:MUFastStaleCSI','DATA admission exceeded the configured CSI age.');
                end
                accepted=sdr.nativeTransport('enqueue',pending(1:native.BlockSamples,:));
            end
            if accepted
                if captureEnabled && numel(txCapture)<64
                    txCapture{end+1}=struct('IQ',pending(1:native.BlockSamples,:), ...
                        'Packet',packet,'HostSeconds',toc(clock),'Generation',generation); %#ok<AGROW>
                end
                pending(1:native.BlockSamples,:)=[]; output.EnqueuedBlocks=output.EnqueuedBlocks+1;
            end
        end
        now=toc(clock);
        if isempty(pending) && now-lastPublish>=cfg.Fast.Live.UpdateSeconds
            operationClock=tic;
            snapshot=endpoint.snapshot(now); snapshot.Stats=status;
            sdr.ofdm.muFastLivePublish(cfg,snapshot); lastPublish=now;
            loopTimings.MaxPublicationSeconds=max(loopTimings.MaxPublicationSeconds,toc(operationClock));
        end
        loopTimings.MaxIterationSeconds=max(loopTimings.MaxIterationSeconds,toc(iterationClock));
        if isempty(iq), pause(.001); end
    end
    output.Error=endpoint.Error; output.Cancelled=stopped();
    output.WorkStarted=workStarted; output.WorkSeconds=toc(workClock);
    sdr.nativeTransport('quiesce'); output.Fault=sdr.nativeTransport('fault');
    output.Stats=sdr.nativeTransport('stop');
    output.LiveSnapshot=endpoint.snapshot(toc(clock)); output.LiveSnapshot.Stats=output.Stats;
    if ~isempty(endpoint.Engine), output.Engine=endpoint.Engine.snapshot(); end
    sdr.ofdm.muFastLivePublish(cfg,output.LiveSnapshot);
    clear cleanup;
catch exception
    output.Error=string(getReport(exception,'extended','hyperlinks','off'));
    if output.NativeStarted
        try
            sdr.nativeTransport('quiesce');
            output.Fault=sdr.nativeTransport('fault');
        catch
        end
        try
            output.Stats=sdr.nativeTransport('stop');
        catch
        end
    end
end
finish();
    function yes=stopped()
        yes=isfile(fullfile(directory,'stop')) || isfile(saved.StopFile);
    end
    function finish()
        output.LoopTimings=loopTimings;
        output.ULTailGuard=ulTail;
        if captureEnabled
            count=min(rxCount,captureLimit); order=mod(rxCount-count:rxCount-1,captureLimit)+1;
            output.Diagnostics=struct('Enabled',true,'CaptureLimit',captureLimit,'RXTotalBlocks',rxCount, ...
                'RX',{rxRing(order)},'TX',{txCapture},'ModelOnly',cfg.Mode=="simulation");
        end
        sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),output);
    end
    function okay=waitFor(path,seconds)
        timer=tic;
        while ~isfile(path) && ~stopped()
            assert(toc(timer)<seconds,'sdr:ofdm:MULocalStart','Local startup barrier timeout: %s',path);
            pause(.01);
        end
        okay=~stopped(); output.Cancelled=~okay;
    end
    function mark(path)
        fid=fopen(path,'w');
        assert(fid>=0,'sdr:ofdm:MULocalStart','Cannot publish local startup marker.'); fclose(fid);
    end
end
function stopNative()
try
    sdr.nativeTransport('stop');
catch
end
end
