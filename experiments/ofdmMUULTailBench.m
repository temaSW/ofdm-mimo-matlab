function output=ofdmMUULTailBench(cfg,options)
%OFDMMUULTAILBENCH Isolated bounded UL drain evidence for two physical UEs.
% One isolated waveform per UE. FDMA uses two gated blocks in one generation.
% Passed is finite-window evidence for this exact profile, never RF-off proof.
arguments
    cfg (1,1) struct
    options.StopFile (1,1) string = ""
end
assert(cfg.Mode=="pluto" && ~cfg.Fast.UseNativeMock, ...
    'sdr:ofdm:MUULTail','Explicit RF mode is required for a measured tail qualification.');
fdma=sdr.ofdm.rsmaFDMAEnabled(cfg);
if fdma
    sdr.ofdm.rsmaLiveValidate(cfg);
    runtime=sdr.nativeIIOPaths(Root=string(cfg.Fast.RuntimeRoot));
    priorRoot=getenv('SDR_LIBIIO_ROOT');
    restoreRoot=onCleanup(@()setenv('SDR_LIBIIO_ROOT',priorRoot));
    setenv('SDR_LIBIIO_ROOT',char(runtime.Root));
    token=erase(char(java.util.UUID.randomUUID()),'-');
    cfg.Fast.SessionToken=uint32(hex2dec(reshape(token,8,4).')).';
    cfg.RSMA.SessionToken=cfg.Fast.SessionToken;
    cfg.RSMA.Sequence=cfg.Fast.Sequence;
end
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent" && cfg.Fast.BlockSamples==4096 ...
    && isfield(cfg.Fast,'OwnerRadio') && cfg.Radio.Connection=="antennas", ...
    'sdr:ofdm:MUULTail','Three independent owner-bound antenna profiles required.');
inert=cfg; inert.Mode="simulation"; inert.Fast.UseNativeMock=true;
inert.Fast.ULArbitration=struct('Enabled',false);
profiles=sdr.ofdm.muFastOwnerProfiles(inert);
assert(numel(profiles)==3 && all(arrayfun(@(p)isscalar(p.UEIDs),profiles(2:3))), ...
    'sdr:ofdm:MUULTail','One scalar UE per radio is required.');
build=sdr.buildNativeTransport(); priorPath=getenv('PATH');
restore=onCleanup(@()setenv('PATH',priorPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
cap=sdr.nativeTransport('capabilities');
assert(isfield(cap,'SupportsTXPermitFence') && cap.SupportsTXPermitFence, ...
    'sdr:ofdm:MUULTail','Updated native generation drain support is required.');
output=struct('Error',"",'Configuration',cfg,'StartedUTC',datetime('now','TimeZone','UTC'), ...
    'FinishedUTC',NaT('TimeZone','UTC'),'Environment',sdr.checkEnvironment(), ...
    'Profiles',profiles,'Radios',struct([]),'Probes',{{}},'qualification',struct(), ...
    'metrics',struct('HardwareUsed',false,'AllStopped',true,'Passed',false));
backend=backendIdentity(build); modules=runtimeModules(build.DLLDirectory);
qualification=struct('Passed',false,'FiniteWindowOnly',true,'RadioIDs',[nodes.Devices.RadioID], ...
    'SampleRateHz',cfg.SampleRateHz,'BlockSamples',cfg.Fast.BlockSamples, ...
    'TxKernelBuffers',cfg.Fast.TxKernelBuffers,'OwnerRadio',cfg.Fast.OwnerRadio, ...
    'TailGuardSamples',4096,'DownlinkFrequencyHz',cfg.MU.DownlinkFrequencyHz, ...
    'UplinkFrequencyHz',cfg.MU.UplinkFrequencyHz,'BackendIdentity',backend, ...
    'MeasurementWindowSeconds',.1,'MinimumBaselineBlocks',4,'MinimumTailBlocks',16, ...
    'PowerCriterion',"Each retained tail block RX RMS <= max(4*baseline median block RMS, baseline+0.002).", ...
    'Scope',"One isolated CSI block per UE; no repeated valid CSI or strong tail in the observed window. Host QPC is not an ADC timestamp; weak, later or unobserved signals are not excluded.");
if fdma
    link=sdr.ofdm.rsmaFDMALink(cfg);
    qualification.BaselineSeconds=5;
    qualification.MinimumBaselineBlocks=ceil(qualification.BaselineSeconds*cfg.SampleRateHz/cfg.Fast.BlockSamples);
    qualification.PowerCriterion="FDMA v5: v4 guards plus measured block replay veto and worst-phase observability at -20 dB.";
    qualification.FDMA=struct('TailVersion',5,'Kind',165,'Blocks',2,'BurstSamples',link.BurstSamples, ...
        'CentersHz',link.CentersHz,'Filter',link.Filter);
    qualification.Scope="One isolated two-block FDMA report per UE. No paired RF or RF-off guarantee.";
end
if isfile(options.StopFile), output.Error="Cancelled before discovery."; finish(); return; end
output.Radios=sdr.scanNativeUSB();
fir=sdr.plutoFIR(4);
for index=1:3
    serial=erase(nodes.Devices([nodes.Devices.OwnerID]==profiles(index).OwnerID).RadioID,"sn:");
    matches=find(strcmpi(string({output.Radios.Serial}),serial));
    assert(isscalar(matches),'sdr:ofdm:MUULTail','Each selected serial requires exactly one fresh USB match.');
    profiles(index).Native.Mock=0;
    profiles(index).Native.URI=char(output.Radios(matches).URI);
    profiles(index).Native.MaxSeconds=5;
    profiles(index).Native.FIRFactor=4; profiles(index).Native.FIRConfig=fir.Config;
end
% Extend only the receive-only BS watchdog. UE permit limits are unchanged.
if fdma, profiles(1).Native.MaxSeconds=5+qualification.BaselineSeconds; end
output.Profiles=profiles;
for index=1:2
    probe=isolatedProbe(cfg,profiles(1),profiles(index+1),options.StopFile,modules,qualification.MinimumBaselineBlocks);
    output.Probes{index}=probe;
    if strlength(probe.Error)>0 || (fdma && ~probe.Passed)
        output.Error=probe.Error;
        if strlength(output.Error)==0, output.Error="FDMA CRC or tail check failed."; end
        break; % A fault never triggers an automatic repeat.
    end
end
qualification.Passed=numel(output.Probes)==2 && all(cellfun(@(p)p.Passed,output.Probes));
finish();

    function finish()
        output.qualification=qualification; output.FinishedUTC=datetime('now','TimeZone','UTC');
        output.metrics.Passed=qualification.Passed;
        for item=1:numel(output.Probes)
            p=output.Probes{item}; output.metrics.HardwareUsed=output.metrics.HardwareUsed || p.HardwareUsed;
            output.metrics.AllStopped=output.metrics.AllStopped && p.AllStopped;
        end
    end
end

function probe=isolatedProbe(cfg,bs,ue,stopFile,modules,baselineBlocks)
root=string(tempname); mkdir(root); directory=fullfile(root,'ue'); mkdir(directory);
user=ue.UEIDs; worker=sdr.ofdm.SessionProcess("mufast",user);
active=false;
resources=containers.Map({'Active','Root','Directory','Worker'}, ...
    {false,root,directory,worker},'UniformValues',false);
cleanup=onCleanup(@()emergencyDispose(resources));
probe=struct('Error',"",'UEID',user,'OwnerID',ue.OwnerID,'Passed',false, ...
    'HardwareUsed',false,'AllStopped',true,'BSProfile',bs.Native,'UEProfile',ue.Native, ...
    'BSStats',struct(),'BSInitialStats',struct(),'RuntimeModules',modules, ...
    'UE',struct(),'Ready',struct(),'Drained',struct(), ...
    'BSStartTick',NaN,'GoTick',NaN,'ObservationEndTick',NaN, ...
    'ClockFrequencyHz',double(System.Diagnostics.Stopwatch.Frequency),'Blocks',{{}}, ...
    'BaselineCapture',{{}},'TotalRXBlocks',0,'PreWindowDiscardedBlocks',0, ...
    'PreWindowDiscardedFirstIndex',NaN,'PreWindowDiscardedLastIndex',NaN, ...
    'CaptureWindowNativeIndices',[],'TailNativeIndices',[], ...
    'IQRetentionPolicy',"BaselineBlocks retained separately; rolling 124 blocks before marker, then at most 128 post-marker blocks. Baseline and probe windows are never concatenated.", ...
    'RFReports',struct([]),'RFValid',false,'CRCFrameCounts',[0 0], ...
    'TailBlockIndices',[],'BaselineRMS',[NaN NaN],'TailRMSThreshold',[NaN NaN], ...
    'TailBlockRMS',zeros(0,2),'TailQuiet',false,'BaselineBlocks',baselineBlocks, ...
    'HostQPCIsADCTimestamp',false,'WorkerLogs',struct());
try
    assert(~isfile(stopFile),'sdr:ofdm:MUULTail','Cancelled before isolated probe.');
    job=struct('cfg',cfg,'native',ue.Native,'Mode',"pluto",'Action',"tail", ...
        'OwnerID',ue.OwnerID,'RootDirectory',root,'StopFile',stopFile, ...
        'OwnerRadio',ue.Radio,'KnownChannel',repmat([1 .2j],numel(cfg.ActiveCarriers),1), ...
        'TailGuardSamples',4096);
    fdma=sdr.ofdm.rsmaFDMAEnabled(cfg);
    blocks=1+double(fdma);
    job.native.TXPermitMode=1; job.native.TXPermitMaxBlocks=blocks;
    probe.UEProfile=job.native;
    save(fullfile(directory,'config.mat'),'-struct','job');
    worker.submit(directory,@()touch(fullfile(root,'stop')));
    waiting=tic;
    while ~isfile(fullfile(directory,'ready.mat')) && toc(waiting)<120
        assert(~cancelled() && ~worker.finished(),'sdr:ofdm:MUULTail','Worker exited or probe cancelled before readiness.');
        pause(.01);
    end
    probe.Ready=sdr.ofdm.viewerMailbox("read",fullfile(directory,'ready.mat'));
    assert(~isempty(probe.Ready) && probe.Ready.Ready && probe.Ready.OwnerID==ue.OwnerID, ...
        'sdr:ofdm:MUULTail','UE readiness was not confirmed.');
    native=bs.Native; native.Direction='rx'; probe.BSProfile=native;
    sdr.nativeTransport('start',native); active=true; resources('Active')=true;
    probe.HardwareUsed=true; probe.AllStopped=false;
    probe.BSInitialStats=sdr.nativeTransport('stats');
    assert(contains(string(probe.BSInitialStats.Model),"ANTSDR",'IgnoreCase',true) ...
        && string(probe.BSInitialStats.Firmware)=="v0.38-dirty" ...
        && strcmpi(string(probe.BSInitialStats.Serial),string(native.Serial)), ...
        'sdr:ofdm:MUULTail','Unexpected BS model, firmware or serial; RF go withheld.');
    if fdma
        assert(string(probe.BSInitialStats.Model)=="Analog Devices ANTSDR Rev.C (Z7020-AD9361)" ...
            && abs(probe.BSInitialStats.AppliedRxSampleRateHz-native.SampleRateHz)<=1 ...
            && abs(probe.BSInitialStats.AppliedRxFrequencyHz-native.RxFrequencyHz)<=5 ...
            && probe.BSInitialStats.FIRFactor==native.FIRFactor, ...
            'sdr:ofdm:FDMAProfile','BS readback differs; isolated TX withheld.');
    end
    probe.BSStartTick=qpc(); window=tic; lastIndex=0;
    markerSeenAt=NaN; markerBlockCount=NaN; baseline=zeros(baselineBlocks,2);
    while numel(probe.BaselineCapture)<baselineBlocks && toc(window)<native.MaxSeconds-4.5
        assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled during BS baseline.');
        collect();
    end
    assert(numel(probe.BaselineCapture)==baselineBlocks,'sdr:ofdm:MUULTail','Insufficient BS baseline before TX.');
    probe.BaselineDurationSeconds=baselineBlocks*native.BlockSamples/cfg.SampleRateHz;
    if fdma
        probe.BaselineStats=sdr.nativeTransport('stats');
        assert(probe.BaselineStats.HardwareOverflowAvailable && probe.BaselineStats.StatusPolls>0 ...
            && probe.BaselineStats.RxOverflowIntervals==0 && probe.BaselineStats.RxDroppedBlocks==0, ...
            'sdr:ofdm:MUULTail','Missing or failed RX baseline check before TX.');
    end
    probe.BaselineRMS=median(baseline,1);
    probe.TailRMSThreshold=max(4*probe.BaselineRMS,probe.BaselineRMS+.002);
    assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled before RF go.');
    probe.GoTick=qpc(); touch(fullfile(directory,'go'));
    while toc(window)<native.MaxSeconds-.5
        collect();
        if isempty(fieldnames(probe.Drained))
            marker=sdr.ofdm.viewerMailbox("read",fullfile(directory,'drained.mat'));
            if ~isempty(marker)
                assert(marker.OwnerID==ue.OwnerID && marker.Generation==1 && marker.Fence.Drained ...
                    && marker.ClockFrequencyHz==probe.ClockFrequencyHz && marker.GuardEndTick<=qpc() ...
                    && (marker.GuardEndTick-marker.DrainTick)/probe.ClockFrequencyHz>=4096/cfg.SampleRateHz, ...
                    'sdr:ofdm:MUULTail','Invalid generation drain marker.');
                probe.Drained=marker; markerSeenAt=qpc(); markerBlockCount=numel(probe.Blocks);
            end
        end
        if isfinite(markerSeenAt) && (qpc()-markerSeenAt)/probe.ClockFrequencyHz>=.1
            break;
        end
        assert(~cancelled() && ~worker.finished(),'sdr:ofdm:MUULTail','Worker stopped before BS tail capture.');
    end
    probe.ObservationEndTick=qpc();
    assert(isfinite(markerSeenAt) && (probe.ObservationEndTick-markerSeenAt)/probe.ClockFrequencyHz>=.1, ...
        'sdr:ofdm:MUULTail','Full post-marker observation did not finish.');
    % Discard the already queued RX blocks and three more native RX blocks.
    % This is deliberately conservative host-window selection, not ADC timing.
    firstTail=markerBlockCount+native.RxKernelBuffers+2;
    probe.TailBlockIndices=firstTail:numel(probe.Blocks);
    assert(numel(probe.TailBlockIndices)>=16,'sdr:ofdm:MUULTail','At least 16 tail blocks are required.');
    probe.TailNativeIndices=cellfun(@(block)block.Meta.Index,probe.Blocks(probe.TailBlockIndices));
    for k=probe.TailBlockIndices
        probe.TailBlockRMS(end+1,:)=sqrt(mean(abs(probe.Blocks{k}.IQ).^2,1)); %#ok<AGROW>
    end
    probe.TailQuiet=all(probe.TailBlockRMS<=probe.TailRMSThreshold,'all');
    if fdma
        % Cover the observation with a live hardware poll before teardown.
        status=sdr.nativeTransport('stats');
        polls=status.StatusPolls;
        while status.StatusPolls==polls && toc(window)<native.MaxSeconds-.5 && ~cancelled()
            for n=1:8
                [extra,~]=sdr.nativeTransport('read');
                if isempty(extra), break; end
            end
            pause(.001);
            status=sdr.nativeTransport('stats');
            assert(status.Running && strlength(string(status.Error))==0,'BS stopped before live RX poll.');
        end
        probe.PostWindowStats=status;
        assert(status.StatusPolls>polls && status.HardwareOverflowAvailable ...
            && status.RxOverflowIntervals==0 && status.RxDroppedBlocks==0, ...
            'sdr:ofdm:MUULTail','Missing or failed post-window BS overflow check.');
    end
    probe.BSStats=sdr.nativeTransport('quiesce');
    % The FDMA observation ends before the extra status poll.
    while true
        [iq,meta]=sdr.nativeTransport('read');
        if isempty(iq), break; end
        if ~fdma, retain(iq,meta,qpc(),qpc()); end
    end
    probe.BSStats=sdr.nativeTransport('stop'); active=false; resources('Active')=false;
    touch(fullfile(root,'stop')); join();
    worker.check(); probe.UE=sdr.ofdm.viewerMailbox("read",fullfile(directory,'result.mat'));
    assert(~isempty(probe.UE) && isfield(probe.UE,'Error'), ...
        'sdr:ofdm:MUULTail','Isolated UE result is missing.');
    assert(strlength(probe.UE.Error)==0, ...
        'sdr:ofdm:MUULTail','Isolated UE failed: %s.',string(probe.UE.Error));
    probe.AllStopped=~probe.BSStats.Running && ~probe.UE.Stats.Running;
    assert(probe.BSStats.RxDroppedBlocks==0 && probe.UE.Stats.RxDroppedBlocks==0 ...
        && probe.BSStats.RxOverflowIntervals==0 ...
        && strlength(string(probe.BSStats.Error))==0 && strlength(string(probe.UE.Stats.Error))==0 ...
        && probe.BSStats.FinalProfileVerified && probe.UE.Stats.FinalProfileVerified ...
        && probe.UE.Stats.EnqueuedBlocks==blocks && probe.UE.Stats.CompletedDataBlocks==blocks, ...
        'sdr:ofdm:MUULTail','Exact TX block count, intact RX and final profile readback required.');
    iq=vertcatBlocks(probe.Blocks);
    if fdma
        [probe.RFReports,probe.CRCFrameCounts]=sdr.ofdm.rsmaFDMATailDecode(iq,cfg,user);
        probe.RFValid=probe.RFReports(user).Valid;
        tx=sdr.ofdm.rsmaFDMAWave(cfg,user,struct('H',job.KnownChannel,'Noise',.001), ...
            [],sdr.ofdm.rsmaFDMALink(cfg));
        beforeTX=cellfun(@(v)v.AfterReadTick<probe.UE.NativeStartTick,probe.Blocks);
        pre=vertcatBlocks(probe.BaselineCapture);
        main=vertcatBlocks(probe.Blocks(~beforeTX & (1:numel(probe.Blocks))<firstTail));
        tail=vertcatBlocks(probe.Blocks(probe.TailBlockIndices));
        probe.RawTailQuiet=probe.TailQuiet;
        probe.Correlation=sdr.ofdm.rsmaFDMATailCheck(tx,pre,main,tail,probe.TailRMSThreshold);
        probe.TailQuiet=probe.Correlation.Passed;
        if ~probe.TailQuiet
            probe.Error="FDMA tail: "+probe.Correlation.Decision;
        end
    else
        waveCfg=cfg; waveCfg.Radio=ue.Radio;
        [~,control]=sdr.ofdm.muFDDFeedbackWaveform(waveCfg,job.KnownChannel,user, ...
            cfg.Fast.Sequence,cfg.Fast.SessionToken,false);
        control.MaxFrames=20;
        reports=repmat(struct('Valid',false,'Channel',[],'ACK',false,'DetectionRX',0,'ControlBits',false(0,1)),1,2);
        probe.RFReports=sdr.ofdm.muFastFeedbackReceive(iq,control,cfg,cfg.Fast.Sequence,cfg.Fast.SessionToken,reports);
        probe.RFValid=probe.RFReports(user).Valid;
        for branch=1:2
            decoded=sdr.ofdm.receive(iq(:,branch),control);
            for frame=decoded.Frames
                [~,~,valid]=sdr.ofdm.muDecodeCSI(frame.Bits,numel(cfg.ActiveCarriers),cfg.Fast.SessionToken);
                if valid
                    probe.CRCFrameCounts(branch)=probe.CRCFrameCounts(branch)+1;
                end
            end
        end
    end
    probe.Passed=probe.RFValid && probe.TailQuiet && all(probe.CRCFrameCounts<=1) ...
        && any(probe.CRCFrameCounts==1) && probe.AllStopped;
catch exception
    probe.Error=string(getReport(exception,'extended','hyperlinks','off'));
end
dispose(); clear cleanup;

    function collect()
        for n=1:8
            before=qpc(); [iq,meta]=sdr.nativeTransport('read'); after=qpc();
            if isempty(iq), break; end
            retain(iq,meta,before,after);
        end
        status=sdr.nativeTransport('stats');
        assert(strlength(string(status.Error))==0 && status.Running && status.RxDroppedBlocks==0, ...
            'sdr:ofdm:MUULTail','BS native failure or RX loss.');
        pause(.0005);
    end
    function retain(iq,meta,before,after)
        assert(lastIndex==0 || meta.Index==lastIndex+1,'sdr:ofdm:MUULTail','Noncontiguous BS RX indices.');
        lastIndex=meta.Index; probe.TotalRXBlocks=probe.TotalRXBlocks+1;
        record=struct('IQ',iq,'Meta',meta,'BeforeReadTick',before,'AfterReadTick',after);
        if numel(probe.BaselineCapture)<baselineBlocks
            probe.BaselineCapture{end+1}=record;
            baseline(numel(probe.BaselineCapture),:)=sqrt(mean(abs(iq).^2,1));
            return;
        end
        if ~isfinite(markerSeenAt) && numel(probe.Blocks)>=124
            evicted=probe.Blocks{1}.Meta.Index; probe.Blocks(1)=[];
            if probe.PreWindowDiscardedBlocks==0, probe.PreWindowDiscardedFirstIndex=evicted; end
            probe.PreWindowDiscardedLastIndex=evicted;
            probe.PreWindowDiscardedBlocks=probe.PreWindowDiscardedBlocks+1;
        end
        assert(~isfinite(markerSeenAt) || numel(probe.Blocks)-markerBlockCount<128, ...
            'sdr:ofdm:MUULTail','BS post-marker IQ budget of 128 blocks exhausted.');
        assert(numel(probe.Blocks)<252, ...
            'sdr:ofdm:MUULTail','BS probe IQ budget of 252 blocks exhausted.');
        probe.Blocks{end+1}=record;
    end
    function yes=cancelled()
        yes=isfile(fullfile(root,'stop')) || isfile(stopFile);
    end
    function join()
        clock=tic;
        while ~worker.finished() && toc(clock)<6, pause(.005); end
        assert(worker.finished(),'sdr:ofdm:MUULTail','Tail worker did not stop.');
    end
    function dispose()
        if isfolder(root), touch(fullfile(root,'stop')); end
        if active
            try
                probe.BSStats=sdr.nativeTransport('stop'); active=false; resources('Active')=false;
            catch exception
                probe.Error=probe.Error+" BS stop: "+string(exception.message);
            end
        end
        worker.close(); probe.WorkerLogs=worker.processLogs();
        if ~isfield(probe.UE,'Stats') && isfile(fullfile(directory,'result.mat'))
            result=sdr.ofdm.viewerMailbox("read",fullfile(directory,'result.mat'));
            if ~isempty(result), probe.UE=result; end
        end
        probe.AllStopped=~active && isfield(probe.BSStats,'Running') && ~probe.BSStats.Running ...
            && isfield(probe.UE,'Stats') && isfield(probe.UE.Stats,'Running') && ~probe.UE.Stats.Running;
        if ~isempty(probe.Blocks)
            probe.CaptureWindowNativeIndices=[probe.Blocks{1}.Meta.Index probe.Blocks{end}.Meta.Index];
        end
        if strlength(worker.ActiveDirectory)==0
            removeDirectory(directory); removeDirectory(root);
        end
    end
end

function emergencyDispose(resources)
root=resources('Root'); directory=resources('Directory'); worker=resources('Worker');
if isfolder(root), touch(fullfile(root,'stop')); end
if resources('Active')
    try
        sdr.nativeTransport('stop'); resources('Active')=false;
    catch
    end
end
worker.close();
if strlength(worker.ActiveDirectory)==0
    removeDirectory(directory); removeDirectory(root);
end
end

function iq=vertcatBlocks(blocks)
iq=complex(zeros(numel(blocks)*size(blocks{1}.IQ,1),2)); offset=0;
for k=1:numel(blocks)
    count=size(blocks{k}.IQ,1); iq(offset+(1:count),:)=blocks{k}.IQ; offset=offset+count;
end
end
function identity=backendIdentity(build)
folder=fileparts(build.Source);
identity=struct('SourcePath',build.Source,'SourceSHA256',sha256(build.Source), ...
    'MexPath',build.Binary,'MexSHA256',sha256(build.Binary), ...
    'IOGateSHA256',sha256(fullfile(folder,'nativeIOGate.h')),'RuntimeDLLs',struct('Path',{},'SHA256',{}));
dlls=dir(fullfile(build.DLLDirectory,'*.dll')); paths=string(fullfile({dlls.folder},{dlls.name}));
for directory=build.RuntimeDirectories
    pthread=fullfile(directory,'libwinpthread-1.dll');
    if isfile(pthread), paths(end+1)=pthread; end %#ok<AGROW>
end
paths=unique(paths,'stable');
for k=1:numel(paths)
    identity.RuntimeDLLs(end+1)=struct('Path',paths(k),'SHA256',sha256(paths(k))); %#ok<AGROW>
end
end
function value=sha256(path)
fid=fopen(path,'rb'); assert(fid>=0,'sdr:ofdm:MUULTail','Cannot hash backend file.');
cleanup=onCleanup(@()fclose(fid)); bytes=fread(fid,Inf,'*uint8');
digest=java.security.MessageDigest.getInstance('SHA-256'); digest.update(bytes);
value=string(lower(reshape(dec2hex(typecast(digest.digest(),'uint8'),2).',1,[])));
end
function records=runtimeModules(expectedDirectory)
process=System.Diagnostics.Process.GetCurrentProcess(); modules=process.Modules;
records=struct('Name',{},'Path',{}); matched=false;
for k=0:modules.Count-1
    item=modules.Item(k); name=string(item.ModuleName); path=string(item.FileName);
    if contains(lower(name),["libiio","libusb","libwinpthread"])
        records(end+1)=struct('Name',name,'Path',path); %#ok<AGROW>
    end
    if strcmpi(name,"libiio.dll")
        assert(strcmpi(path,fullfile(expectedDirectory,'libiio.dll')), ...
            'sdr:ofdm:MUULTail','Loaded libiio DLL differs from the recorded runtime.');
        matched=true;
    end
    if contains(lower(name),"libusb")
        assert(strcmpi(path,fullfile(expectedDirectory,name)), ...
            'sdr:ofdm:MUULTail','Loaded libusb DLL differs from the selected runtime.');
    end
end
assert(matched,'sdr:ofdm:MUULTail','Loaded libiio runtime identity is unavailable.');
end
function tick=qpc()
tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
function touch(path)
fid=fopen(path,'w'); assert(fid>=0,'sdr:ofdm:MUULTail','Cannot write own control marker.'); fclose(fid);
end
function removeDirectory(directory)
if ~isfolder(directory), return; end
files=dir(directory);
for k=1:numel(files)
    if ~files(k).isdir, delete(fullfile(directory,files(k).name)); end
end
rmdir(directory);
end
