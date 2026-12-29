function output = muFastOwnersBench(cfg,bindings,stopFile)
%MUFASTOWNERSBENCH One mock native session per process and explicit UE owner.
% Shared go/QPC is a host barrier, not timestamped RF transmission.
if nargin<2, bindings=struct([]); end
if nargin<3, stopFile=""; end
ul=sdr.ofdm.muFastULConfig(cfg);
if cfg.Mode=="pluto"
    token=erase(string(char(java.util.UUID.randomUUID())),"-");
    cfg.Fast.SessionToken=uint32(hex2dec(reshape(char(token),8,4).')).';
    cfg.Fast.Sequence=double(mod(cfg.Fast.SessionToken(1),uint32(min(30000,32768-2*(cfg.Fast.MaxCycles-1)))));
end
if isfield(cfg,'RSMA')
    cfg.RSMA.SessionToken=cfg.Fast.SessionToken; cfg.RSMA.Sequence=cfg.Fast.Sequence;
end
profiles=sdr.ofdm.muFastOwnerProfiles(cfg);
assert(((cfg.Mode=="simulation" && cfg.Fast.UseNativeMock) || ul.Enabled) && numel(profiles)==3, ...
    'sdr:ofdm:MUFastTopology','Independent owners are restricted to native mock.');
workers=cell(1,2); owned=isempty(bindings);
if ~owned
    assert(isstruct(bindings) && numel(bindings)==2 && all(isfield(bindings,{'OwnerID','Worker'})), ...
        'sdr:ofdm:MUFastWorker','Provide one OwnerID/Worker binding for each UE owner.');
end
for index=1:2
    if owned
        workers{index}=sdr.ofdm.SessionProcess("mufast",index);
    else
        match=find(string({bindings.OwnerID})==profiles(index+1).OwnerID);
        assert(isscalar(match),'sdr:ofdm:MUFastWorker','Missing or duplicate owner binding.');
        workers{index}=bindings(match).Worker;
    end
    worker=workers{index};
    assert(isa(worker,'sdr.ofdm.SessionProcess') && startsWith(worker.marker('host-done'),'host-done-mufast-'), ...
        'sdr:ofdm:MUFastWorker','Use an idle mufast SessionProcess per owner.');
    assert(strlength(worker.ActiveDirectory)==0 || worker.finished(), ...
        'sdr:ofdm:MUFastWorker','Owner worker is busy.');
end
assert(workers{1}~=workers{2},'sdr:ofdm:MUFastWorker','A worker cannot own two devices.');
if ~isempty(workers{1}.Process) && ~isempty(workers{2}.Process)
    assert(workers{1}.Process.Id~=workers{2}.Process.Id, ...
        'sdr:ofdm:MUFastWorker','Owners require distinct MATLAB processes.');
end
output=struct('BS',neverStarted(),'UEs',{{neverStarted(),neverStarted()}}, ...
    'Error',"",'Owners',profiles,'WorkerPreparation',{{}},'WorkerRun',{{}}, ...
    'UEReadiness',{{}},'BSReadiness',struct(),'GoIssued',false,'ControlPlaneGo',struct(), ...
    'JobDirectory',"",'JobDirectoryPreserved',false,'WorkerLogs',{{}},'metrics',struct());
if isfile(stopFile)
    output.Error="Cancelled before owner preparation."; output.metrics=summarize(); return;
end
build=sdr.buildNativeTransport(); priorPath=getenv('PATH');
restore=onCleanup(@()setenv('PATH',priorPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
if ul.Enabled
    capabilities=sdr.nativeTransport('capabilities');
    assert(isfield(capabilities,'SupportsTXPermitFence') && capabilities.SupportsTXPermitFence, ...
        'sdr:ofdm:MUULNative','Updated native TX permit/fence support required.');
end
if cfg.Mode=="pluto"
    radios=sdr.scanNativeUSB();
    usbBindings=sdr.ofdm.muFastResolveLocalUSB(cfg,radios);
    for index=1:numel(profiles)
        match=[usbBindings.OwnerID]==profiles(index).OwnerID;
        profiles(index).Native.URI=char(usbBindings(match).URI);
    end
    output.Radios=radios;
end
if isfield(cfg,'RSMA'), output.EffectiveConfig=cfg; end
output.SessionToken=cfg.Fast.SessionToken; output.InitialSequence=cfg.Fast.Sequence;
output.Owners=profiles;
limits=sdr.ofdm.muFastLimits(cfg);
sdr.ofdm.muFastCheckTXKernel(limits.TxKernelBuffers);
sdr.ofdm.muFastCheckRXClipping(cfg);
root=string(tempname);
assert(strcmpi(fileparts(root),strip(tempdir,'right',filesep)), ...
    'sdr:ofdm:MUFastOwner','Owner control root must be in system temp.');
mkdir(root); jobs=strings(1,2);
for index=1:2, jobs(index)=fullfile(root,"owner"+index); mkdir(jobs(index)); end
output.JobDirectory=root; runSubmitted=false;
asyncData=isfield(cfg.Fast,'AsyncUEData') && cfg.Fast.AsyncUEData;
decoders={}; decoderFolders=jobs;
if asyncData
    decoders={sdr.ofdm.SessionProcess("rsmadecode",1),sdr.ofdm.SessionProcess("rsmadecode",2)};
    if isfield(cfg.Fast,'DecodersPerUE')
        decoderFolders=[jobs jobs+"-lane2"];
        for i=3:4
            mkdir(decoderFolders(i));
            decoders{i}=sdr.ofdm.SessionProcess("rsmadecode",i-2);
        end
    end
end
cleanup=onCleanup(@()disposeOwners(root,workers,owned,decoders,decoderFolders));
try
    if ul.Enabled && ul.Transport=="mapped"
        sdr.ofdm.MUFastULMailbox.createAll(cfg,root);
    end
    if isfield(cfg.Fast,'ContinuousUE'), sdr.ofdm.RSMAOwnerLink.create(root,cfg); end
    grouped=numel(decoders)==4;
    bsWorkers=[];
    if isfield(cfg.Fast,'IndependentBS')
        sdr.ofdm.rsmaLiveValidate(cfg);
        bsWorkers=sdr.ofdm.RSMABSWorkers();
        bsCleanup=onCleanup(@()bsWorkers.close());
        bsWorkers.start(cfg,@cancelled);
        output.BSSyntheticIQ=sdr.ofdm.rsmaPrimeBS(cfg,bsWorkers);
    end
    for index=1:2
        if ~grouped
            writeJob(index,'prepare'); workers{index}.submit(jobs(index),@()touchIfExists(root));
        end
        for lane=index:2:numel(decoders)
            folder=decoderFolders(lane);
            save(fullfile(folder,'decode.mat'),'cfg');
            slot=sdr.ofdm.RSMAUEDecoder(folder,cfg,index,true);
            clear slot
            decoders{lane}.submit(folder,@()touch(fullfile(folder,'decode-stop')));
        end
    end
    if grouped
        % Keep cold starts of four decoders out of the three readiness windows.
        waitDecoders();
    end
    if sdr.ofdm.rsmaFDMAEnabled(cfg)
        % Compile the BS FDMA receiver and LDPC table.
        % Only the subsequent run-phase readiness may authorize a start.
        output.BSPreparation=sdr.ofdm.muFastReadiness(cfg);
        assert(output.BSPreparation.Ready,'sdr:ofdm:MUFastReadiness', ...
            'FDMA preparation failed: %s',output.BSPreparation.Error);
    end
    if grouped
        for index=1:2
            writeJob(index,'prepare'); workers{index}.submit(jobs(index),@()touchIfExists(root));
        end
    end
    waitAll('prepared',120);
    if asyncData && ~grouped, waitDecoders(); end
    for index=1:2
        worker=workers{index}; worker.check();
        result=sdr.ofdm.viewerMailbox("read",fullfile(jobs(index),'result.mat'));
        assert(~isempty(result) && result.Prepared && result.Readiness.Ready ...
            && result.OwnerID==profiles(index+1).OwnerID, ...
            'sdr:ofdm:MUFastReadiness','Owner preparation failed.');
        result.Host=worker.statistics(); output.WorkerPreparation{index}=result;
        output.UEs{index}=result; worker.release();
        markers={'result.mat',worker.marker('host-entered'),worker.marker('host-done')};
        for marker=1:numel(markers), delete(fullfile(jobs(index),markers{marker})); end
    end
    output.UEs={struct(),struct()}; runSubmitted=true;
    for index=1:2
        writeJob(index,'run'); workers{index}.submit(jobs(index),@()touchIfExists(root));
    end
    % Check BS while both UE hosts check their run jobs; common go still waits
    % for all reports and the radio loop independently rejects stale readiness.
    output.BSReadiness=sdr.ofdm.muFastReadiness(cfg);
    assert(output.BSReadiness.Ready,'sdr:ofdm:MUFastReadiness','BS readiness failed.');
    waitAll('ready',70);
    for index=1:numel(decoders)
        assert(~decoders{index}.finished(),'sdr:ofdm:UEData','Decoder exited before the start barrier.');
    end
    if ~isempty(bsWorkers), bsWorkers.check(); end
    pids=zeros(1,2);
    for index=1:2
        ready=sdr.ofdm.viewerMailbox("read",fullfile(jobs(index),'ready.mat'));
        assert(ready.Readiness.Ready && ready.OwnerID==profiles(index+1).OwnerID ...
            && isequaln(ready.OwnerBinding.Native,profiles(index+1).Native), ...
            'sdr:ofdm:MUFastOwner','Ready report does not match owner/native profile.');
        output.UEReadiness{index}=ready.Readiness; pids(index)=ready.ProcessID;
    end
    assert(numel(unique([feature('getpid') pids]))==3, ...
        'sdr:ofdm:MUFastOwner','BS and UE owners require distinct processes.');
    assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Cancelled before common go.');
    barrier=struct('Tick',double(System.Diagnostics.Stopwatch.GetTimestamp()), ...
        'FrequencyHz',double(System.Diagnostics.Stopwatch.Frequency), ...
        'UTC',datetime('now','TimeZone','UTC'),'SessionToken',cfg.Fast.SessionToken, ...
        'Sequence',cfg.Fast.Sequence,'OwnerIDs',[profiles(2:3).OwnerID], ...
        'ReadyProcessIDs',pids,'ControlPlaneOnly',true,'NativeTimingQualified',false);
    output.ControlPlaneGo=barrier; output.GoIssued=true;
    sdr.ofdm.viewerMailbox("write",fullfile(root,'go.mat'),barrier);
    waitAll('started',10);
    assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Cancelled before BS start.');
    output.BS=sdr.ofdm.muFastRadioLoop(cfg,profiles(1).Native,"bs",root, ...
        output.BSReadiness,profiles(1).OwnerID,root,stopFile,[],[],bsWorkers);
    output.BS.ControlPlaneGo=barrier; output.Error=output.BS.Error;
catch exception
    clear slot
    output.Error=string(getReport(exception,'extended','hyperlinks','off'));
end
requestStop(); clock=tic;
while any(cellfun(@(w)~w.finished(),workers)) && toc(clock)<6, drawnow; pause(.01); end
for index=1:2
    worker=workers{index};
    if ~isempty(worker.Process), output.WorkerRun{index}=worker.statistics(); end
    if ~worker.finished()
        output.Error=output.Error+" Owner stop deadline exceeded: "+profiles(index+1).OwnerID;
        worker.close(); % A late result may appear during the bounded host join.
    end
    result=sdr.ofdm.viewerMailbox("read",fullfile(jobs(index),'result.mat'));
    if ~isempty(result)
        output.UEs{index}=result; output.Error=output.Error+result.Error;
    elseif ~runSubmitted
        output.UEs{index}=neverStarted();
    else
        output.Error=output.Error+" Owner result missing: "+profiles(index+1).OwnerID;
        touch(fullfile(root,'preserve')); % Keep the remaining barrier/job evidence.
    end
    if worker.finished() && strlength(worker.ActiveDirectory)>0
        try
            worker.check();
        catch exception
            output.Error=output.Error+string(exception.message);
        end
    end
end
if isfile(stopFile), output.Error=output.Error+" Cancelled by stop file."; end
clear cleanup bsCleanup;
output.JobDirectoryPreserved=isfolder(root);
for index=1:2, output.WorkerLogs{index}=workers{index}.processLogs(); end
output.metrics=summarize();
if isfield(cfg,'RSMA') && isfield(output.BS,'Engine') && isfield(output.BS.Engine,'CycleLog')
    output.BS.Engine.CycleLog=sdr.ofdm.rsmaJoinLTF(output.BS.Engine.CycleLog,output.UEs);
end
captureSettings=sdr.ofdm.muFastExchangeCaptureConfig(cfg);
if captureSettings.Enabled && captureSettings.Mode=="first-error"
    try
        output=sdr.ofdm.muFastSelectFailedExchange(output,cfg);
    catch exception
        % Observation failure must not replace the original radio outcome.
        output.ExchangeCaptureSelection=struct('Found',false,'SelectionUnavailable',true, ...
            'Error',string(exception.message),'Reason',"Post-stop selection could not be verified; bounded archives retained.");
    end
end

    function waitDecoders()
        deadline=tic;
        ids=zeros(size(decoders));
        for whichDecoder=1:numel(decoders)
            decoderSlot=sdr.ofdm.RSMAUEDecoder(decoderFolders(whichDecoder),cfg,1+mod(whichDecoder-1,2),false);
            while decoderSlot.ready()==0
                assert(~cancelled() && toc(deadline)<90,'sdr:ofdm:UEData','Decoder preparation interrupted or timed out.');
                if decoders{whichDecoder}.finished()
                    decoders{whichDecoder}.check();
                    error('sdr:ofdm:UEData','Decoder exited during preparation.');
                end
                pause(.02);
            end
            ids(whichDecoder)=decoderSlot.ready();
            clear decoderSlot
        end
        assert(numel(unique(ids))==numel(ids),'sdr:ofdm:UEData','Decoder processes must be distinct.');
        output.DecoderPIDs=ids;
    end
    function writeJob(index,action)
        native=profiles(index+1).Native; Mode=cfg.Mode;
        OwnerID=profiles(index+1).OwnerID; RootDirectory=root; StopFile=stopFile;
        jobCfg=cfg;
        if ul.Enabled
            jobCfg.Fast.FeedbackLimits=struct('RMSAmplitude',profiles(index+1).Radio.RMSAmplitude, ...
                'PeakAmplitude',profiles(index+1).Radio.PeakAmplitude);
        end
        job=struct('cfg',jobCfg,'native',native,'Mode',Mode,'Action',action, ...
            'OwnerID',OwnerID,'RootDirectory',RootDirectory,'StopFile',StopFile);
        save(fullfile(jobs(index),'config.mat'),'-struct','job');
    end
    function yes=cancelled()
        yes=isfile(fullfile(root,'stop')) || isfile(stopFile);
    end
    function requestStop()
        if isfolder(root), touch(fullfile(root,'stop')); end
    end
    function waitAll(stage,seconds)
        clock=tic;
        while toc(clock)<seconds
            assert(~cancelled(),'sdr:ofdm:MUFastCancelled','Stopped while waiting for %s.',stage);
            done=false(1,2);
            for item=1:2
                worker=workers{item};
                if strcmp(stage,'prepared')
                    done(item)=worker.finished();
                    if done(item), worker.check(); end
                else
                    done(item)=isfile(fullfile(jobs(item),[stage '.mat']));
                    if worker.finished()
                        worker.check(); error('sdr:ofdm:MUFastReady','Owner ended before %s.',stage);
                    end
                end
            end
            if all(done), return; end
            drawnow; pause(.01);
        end
        error('sdr:ofdm:MUFastReady','Owner barrier timed out: %s.',stage);
    end
    function metrics=summarize()
        nodes=[{output.BS} output.UEs]; starts=NaN(1,3); pids=NaN(1,3);
        stopped=true; verified=true; hardware=false(1,3);
        for item=1:3
            node=nodes{item};
            if ~isfield(node,'NativeStartCount'), stopped=false; verified=false; continue; end
            starts(item)=node.NativeStartCount;
            if isfield(node,'ProcessID'), pids(item)=node.ProcessID; end
            if starts(item)==0 && isfield(node,'NativeStarted') && ~node.NativeStarted, continue; end
            valid=isfield(node,'Stats') && isfield(node.Stats,'Running');
            stopped=stopped && valid && ~node.Stats.Running;
            verified=verified && valid && logical(node.Stats.FinalProfileVerified);
            if valid, hardware(item)=logical(node.Stats.HardwareUsed); end
        end
        reused=false(1,2);
        for item=1:2
            if numel(output.WorkerRun)>=item && numel(output.WorkerPreparation)>=item ...
                    && isfield(output.UEs{item},'PreparedJobReused')
                reused(item)=output.WorkerRun{item}.Reused && output.UEs{item}.PreparedJobReused ...
                    && output.WorkerPreparation{item}.ProcessID==output.UEs{item}.ProcessID;
            end
        end
        applicable=starts>0 & hardware;
        metrics=struct('HardwareUsed',any(hardware),'NativeStartCount',starts,'OwnerProcessIDs',pids, ...
            'PersistentSessions',all(starts==1),'AllStopped',stopped,'FinalProfilesVerified',any(applicable) && verified, ...
            'ProfileVerificationApplicable',applicable,'PreparedWorkerReused',all(reused), ...
            'PreparedOwnerReuse',reused,'MUDataTransmitted',false,'RFACKs',[0 0], ...
            'FeedbackSlotTimingEnforced',false,'NativeTimingQualified',false, ...
            'ControlPlaneBarrierOnly',true,'HardwareIQTimestampsAvailable',false,'HardRealtimeProven',false);
        metrics.MaxCSIAgeSeconds=cfg.MU.MaxCSIAgeSeconds;
        metrics.CSIAgeLimitEnabled=isfinite(cfg.MU.MaxCSIAgeSeconds);
        if isfield(cfg,'RSMA')
            if isfield(output.BS,'Engine') && isfield(output.BS.Engine,'Totals')
                metrics.RSMA=output.BS.Engine.Totals;
            end
            return
        end
        packetMetrics=sdr.ofdm.muFastPacketMetrics(output.BS,cfg);
        names=fieldnames(packetMetrics);
        for item=1:numel(names), metrics.(names{item})=packetMetrics.(names{item}); end
        metrics.MUDataTransmitted=any(hardware) && metrics.TransmittedMUCycles>0;
    end
end

function disposeOwners(root,workers,owned,decoders,decoderFolders)
touchIfExists(root); preserve=false;
for index=1:numel(decoders)
    touch(fullfile(decoderFolders(index),'decode-stop'));
end
for index=1:numel(decoders)
    decoders{index}.close();
    if strlength(decoders{index}.ActiveDirectory)>0, preserve=true; end
end
for index=1:2
    worker=workers{index};
    if owned || ~worker.finished(), worker.close();
    else, worker.release(); end
    if strlength(worker.ActiveDirectory)>0, preserve=true; end
end
if preserve || isfile(fullfile(root,'preserve')), return; end
for folder=decoderFolders, removeOwnDirectory(folder); end
removeOwnDirectory(root);
end
function touchIfExists(root)
if isfolder(root), touch(fullfile(root,'stop')); end
end
function value=neverStarted()
value=struct('Error',"",'NativeStarted',false,'NativeStartCount',0);
end
function touch(path)
fid=fopen(path,'w'); assert(fid>=0,'sdr:ofdm:MUFastFile','Cannot write stop marker.'); fclose(fid);
end
function removeOwnDirectory(directory)
if ~isfolder(directory), return; end
files=dir(directory);
for index=1:numel(files)
    if ~files(index).isdir, delete(fullfile(directory,files(index).name)); end
end
rmdir(directory);
end
