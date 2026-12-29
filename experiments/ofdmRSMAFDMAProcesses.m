function out=ofdmRSMAFDMAProcesses(opt)
%OFDMRSMAFDMAPROCESSES Wall-clock IQ experiment. Caller is BS, two MATLAB UEs.
arguments
    opt.Cycles (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(opt.Cycles,12000)}=100
    opt.PacedOnly (1,:) logical {mustBeNonempty}=false
    opt.Warmup (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(opt.Warmup,200)}=30
    opt.ULMode (1,:) string {mustBeNonempty,mustBeMember(opt.ULMode,["batch","blocks"])}="batch"
    opt.UEProfile (1,:) string {mustBeNonempty,mustBeMember(opt.UEProfile,["off","qpc","etw"])}="off"
    opt.ComputeThreads (1,:) double {mustBeNonempty,mustBeInteger,mustBeInRange(opt.ComputeThreads,0,64)}=0
    opt.PinCores (1,:) logical {mustBeNonempty}=false
    opt.CoreRotation (1,:) double {mustBeNonempty,mustBeMember(opt.CoreRotation,0:2)}=0
    opt.DropUL (:,2) logical=false(0,2)
    opt.Observer = []
    opt.ViewerDirectory (1,1) string = ""
end
assert(ispc,'sdr:ofdm:FDMAClock','Windows QPC required.');
assert(all(opt.PacedOnly) || opt.Cycles<=2000,'sdr:ofdm:FDMAOptions','Use PacedOnly for more than 2000 periods.');
hosts={sdr.ofdm.SessionProcess("rsmafdma",1),sdr.ofdm.SessionProcess("rsmafdma",2)};
close1=onCleanup(@()hosts{1}.close()); %#ok<NASGU>
close2=onCleanup(@()hosts{2}.close()); %#ok<NASGU>
fields={'ULMode','UEProfile','ComputeThreads','PinCores','CoreRotation','PacedOnly'};
sizes=cellfun(@(k)numel(opt.(k)),fields);
assert(all(sizes==1 | sizes==max(sizes)),'sdr:ofdm:FDMAOptions','Use scalar options or matching series lengths.');
for j=1:max(sizes)
    trial=opt;
    for k=fields, trial.(k{1})=opt.(k{1})(min(j,end)); end
    out(j)=runOne(trial,hosts); %#ok<AGROW>
    assert(isequal(out(j).ProcessIDs,out(1).ProcessIDs),'sdr:ofdm:FDMAIPC','Worker restarted during comparison.');
end
end

function out=runOne(opt,hosts)
observer=opt.Observer;
viewer=opt.ViewerDirectory;
opt=rmfield(opt,{'Observer','ViewerDirectory'});
if ~isempty(observer), observer(0,[]); end
% The warmup precedes the measured grid. N periods require N+1 starts.
step=.05;
n=opt.Warmup+(2-double(opt.PacedOnly))*(opt.Cycles+1);
duration=n*step;
if opt.PacedOnly, duration=max(.1,opt.Cycles*step); end
c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(DurationSeconds=duration,CycleIntervalSeconds=step));
assert(c.Fast.Sequence+2*(n-1)<32768,'sdr:ofdm:FDMAOptions','Sequence space exhausted.');
if opt.ComputeThreads>0, c.Fast.ComputeThreads=opt.ComputeThreads; end
sdr.ofdm.rsmaLiveValidate(c);
L=sdr.ofdm.rsmaFDMALink(c);
hz=double(System.Diagnostics.Stopwatch.Frequency);
dlCfg=struct('BlockSamples',4096,'SampleRateHz',c.SampleRateHz,'TxChannels',[1 2], ...
    'TxCapacity',4,'IPCSessionID',floor(double(System.Diagnostics.Stopwatch.GetTimestamp())/100));
ulCfg=dlCfg; ulCfg.TxChannels=1; ulCfg.BlockSamples=L.BurstSamples;
job=struct('Config',c,'Link',L,'Count',n,'FrequencyHz',hz,'TimeoutSeconds',180, ...
    'CFOHz',[950 -1350],'GainDB',[0 -9],'ULChannel',[1 .35j;-.45j 1], ...
    'DelaySamples',[37 452],'NoiseRMS',.001,'DL',dlCfg,'UL',ulCfg,'Drop',false(n,2));
job.Profile=opt.UEProfile;
if viewer~=""
    assert(opt.PacedOnly && isfolder(viewer),'sdr:ofdm:FDMAViewer','Invalid paced viewer.');
    job.ViewerDirectory=viewer;
    job.WarmupCount=opt.Warmup;
    job.SnapshotIndices=unique([1:10:opt.Cycles opt.Cycles]);
end
job.Masks=[];
schedule=[];
if job.Profile=="etw" || opt.PinCores
    root=fileparts(fileparts(mfilename('fullpath')));
    job.TraceAssembly=string(fullfile(root,'results','SdrFdmaSchedule.dll'));
    assert(isfile(job.TraceAssembly),'sdr:ofdm:TraceBuild','Build tools/SdrUeSchedule.cs first.');
    NET.addAssembly(char(job.TraceAssembly));
    if opt.PinCores
        job.PhysicalCores=int64(SdrDiagnostics.CoreMap.Masks());
        job.Masks=sdr.ofdm.rsmaFDMAOwners(job.PhysicalCores,SdrDiagnostics.CoreMap.Current(),opt.CoreRotation);
    end
end
if ~isempty(opt.DropUL)
    assert(size(opt.DropUL,1)==opt.Cycles+1,'sdr:ofdm:FDMADrop','One row per paced DATA required.');
    job.Drop(end-opt.Cycles:end,:)=opt.DropUL;
end
directory=string(tempname); mkdir(directory);
control=sdr.ofdm.ViewerControl(fullfile(directory,'control.bin'),Create=true);
dl=cell(1,2); ul=dl; sent=dl; returned=dl;
job.EventName="rsma-"+string(System.Guid.NewGuid().ToString());
cleanup=onCleanup(@shutdown);
save(fullfile(directory,'job.mat'),'job');
for u=1:2
    sent{u}=System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,char(job.EventName+"dl"+u));
    returned{u}=System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,char(job.EventName+"ul"+u));
    dl{u}=sdr.ofdm.NativeIQMailbox(fullfile(directory,"dl"+u+".bin"),dlCfg,"tx",Create=true,FastMapping=true);
    ul{u}=sdr.ofdm.NativeIQMailbox(fullfile(directory,"ul"+u+".bin"),ulCfg,"tx",Create=true,Role="consumer",FastMapping=true);
    hosts{u}.submit(directory,@()control.requestStop());
end
[resources,resourceInfo]=sdr.ofdm.rsmaFDMAResources(job,0);
warm=sdr.ofdm.rsmaWarmAdaptiveNR(c);
waitForHosts(false);
if opt.PacedOnly && opt.Cycles>=1200
    fprintf('FDMA warmup (%d), then %d paced periods. IPC %s\n',opt.Warmup,opt.Cycles,directory);
end
if job.Profile=="etw"
    ids=zeros(1,2);
    for u=1:2
        ids(u)=sdr.ofdm.viewerMailbox("read",fullfile(directory,"ready"+u+".mat"));
    end
    station=SdrDiagnostics.UeSchedule.GetCurrentThreadId();
    recorder=SdrDiagnostics.UeSchedule(int32(ids(1)),int32(ids(2)),station);
    traceGuard=onCleanup(@()recorder.Dispose()); %#ok<NASGU>
    System.Threading.Thread.Sleep(int32(5)); % Bracket the run with CSwitch events.
end
bs=exchange(job,dl,ul,opt,directory,sent,returned,observer);
bs.Resources=resourceInfo;
if job.Profile=="etw"
    System.Threading.Thread.Sleep(int32(5));
    assert(station==SdrDiagnostics.UeSchedule.GetCurrentThreadId(),'sdr:ofdm:BSThread','BS switched main threads.');
    raw=double(recorder.Finish());
    schedule=struct('Events',reshape(raw,5,[]).','ThreadIDs',ids,'BSThreadID',double(station),'FrequencyHz',hz, ...
        'Columns','Tick ThreadID Kind(-1=out,0=ready,1=in) OldState CPU', ...
        'Lost',double(recorder.Lost),'BuffersLost',double(recorder.BuffersLost), ...
        'Dropped',double(recorder.Dropped),'Source',fileread(fullfile(root,'tools','SdrUeSchedule.cs')));
end
clear resources
waitForHosts(true);
ue=cell(1,2); stats=cell(2);
for u=1:2
    hosts{u}.check();
    hosts{u}.release();
    s=load(fullfile(directory,"ue"+u+".mat"),'result'); ue{u}=s.result;
    stats{1,u}=dl{u}.stats(); stats{2,u}=ul{u}.stats();
end
pids=[double(feature('getpid')) ue{1}.PID ue{2}.PID];
assert(numel(unique(pids))==3 && all(cellfun(@(v)v.RejectedBlocks==0 && ...
    v.ProducedBlocks==n && v.ConsumedBlocks==n,stats),'all'),'sdr:ofdm:FDMAIPC','Invalid process or ring counters.');
for u=1:2
    t=ue{u}.Times;
    assert(all(t(:,1)>=bs.Start & t(:,3)==bs.Return(:,u) & t(:,3)<=bs.Read(:,u)) ...
        && all(diff(t,1,2)>=0,'all'),'sdr:ofdm:FDMAClock','Invalid QPC ordering.');
    got=find(isfinite(bs.Ack(:,u)));
    assert(all(got>1) && isequal(bs.Ack(got,u),bs.Sequence(got-1)) && ...
        isequal(reshape(bs.State(got,u,:),[],2),ue{u}.State(got-1,:)), ...
        'sdr:ofdm:FDMAStatus','Received status differs from original UE decision.');
end
if viewer~="", job=rmfield(job,'ViewerDirectory'); end
out=struct('HardwareUsed',false,'UTC',datetime('now','TimeZone','UTC'),'Environment',ver,'Warmup',warm, ...
    'Options',opt,'Job',job,'ProcessIDs',pids,'BS',bs,'UEs',{ue},'Queues',{stats},'Schedule',schedule);
for name=["ofdmRSMAFDMAProcesses","sdr.ofdm.rsmaFDMAWorker","sdr.ofdm.rsmaFDMALink","sdr.ofdm.rsmaWarmAdaptiveNR", ...
        "sdr.ofdm.rsmaFDMAOwners","sdr.ofdm.rsmaFDMAResources","sdr.ofdm.muFastComputeGuard", ...
        "sdr.ofdm.rsmaDataReceive","sdr.ofdm.rsmaDataPayload","sdr.ofdm.rsmaDataFFT", ...
        "sdr.ofdm.rsmaFDMAComplete","sdr.ofdm.receive","sdr.ofdm.matchLongPair","sdr.ofdm.rsmaNRDecode","sdr.ofdm.rsmaNREncode","sdr.ofdm.RSMAQPC", ...
        "sdr.ofdm.rsmaFDMAReport","sdr.ofdm.rsmaFDMAReceive","sdr.ofdm.NativeIQMailbox"]
    parts=split(name,"."); out.Code.(parts(end))=fileread(which(name));
end
for mode=1:2
    ix=n-opt.Cycles:n-1;
    if mode==1
        ix=opt.Warmup+(1:opt.Cycles);
        if opt.PacedOnly, ix=1:0; end
    end
    a=struct();
    a.PeriodMs=1000*(bs.Start(ix+1)-bs.Start(ix));
    a.PublishedPeriodMs=1000*(bs.Sent(ix+1)-bs.Sent(ix));
    a.DesignPeriodMs=1000*(bs.Design(ix+1)-bs.Design(ix));
    a.ReadyMs=1000*(bs.Ready(ix+1)-bs.Start(ix));
    a.Fresh=all(bs.Received(ix,:),2) & bs.Source(ix+1)==bs.Sequence(ix) & ~bs.Bootstrap(ix+1);
    a.Within50=a.Fresh & a.PeriodMs<=50;
    a.SlackMs=1000*(bs.Target(ix+1)-bs.Ready(ix+1));
    a.LatenessMs=1000*(bs.Start(ix+1)-bs.Target(ix+1));
    a.AgeMs=1000*bs.Age(ix+1);
    a.ReadyWithin50=a.Fresh & a.ReadyMs<=50;
    a.Index=ix; a.QuantilesMs=nan(3);
    if ~isempty(ix), a.QuantilesMs=prctile([a.PeriodMs a.DesignPeriodMs a.ReadyMs],[50 95 100],1); end
    if mode==1, out.Free=a; else, out.Paced=a; end
end
clear cleanup
    function waitForHosts(done)
        clock=tic;
        while toc(clock)<job.TimeoutSeconds
            if ~isempty(observer), observer(0,[]); end
            ready=true;
            for j=1:2
                if hosts{j}.finished()
                    hosts{j}.check();
                elseif done || ~isfile(fullfile(directory,"ready"+j+".mat"))
                    ready=false;
                end
            end
            if ready, return; end
            pause(.02);
        end
        error('sdr:ofdm:FDMAHost','UE startup or shutdown timeout.');
    end
    function shutdown()
        control.requestStop();
        for j=1:2
            if ~isempty(sent{j}), sent{j}.Set(); end
        end
        for j=1:2
            if hosts{j}.ActiveDirectory==directory, hosts{j}.close(); end
            if ~isempty(dl{j}), dl{j}.close(); end
            if ~isempty(ul{j}), ul{j}.close(); end
            if ~isempty(sent{j}), sent{j}.Dispose(); end
            if ~isempty(returned{j}), returned{j}.Dispose(); end
        end
        control.close();
        if all(cellfun(@(h)h.ActiveDirectory~=directory,hosts)), rmdir(directory,'s'); end
    end
end

function b=exchange(job,dl,ul,opt,directory,sent,returned,observer)
c=job.Config; hz=job.FrequencyHz;
n=job.Count; paced=n-opt.Cycles; step=c.Fast.CycleStartIntervalSeconds;
seq=c.Fast.Sequence+2*(0:n-1)'; stream=RandStream('mt19937ar','Seed',c.Seed);
v=nan(n,1); z=nan(n,2);
b=struct('Sequence',seq,'Design',v,'Ready',v,'Target',v,'Start',v,'Sent',v,'Read',z, ...
    'Return',z,'ReceiveBegin',v,'LastBlock',v,'WindowSamples',v,'RXSeconds',v, ...
    'Replays',zeros(n,1),'Checked',v,'Source',v,'Age',v,'Received',false(n,2), ...
    'Bootstrap',false(n,1),'Ack',z,'State',nan(n,2,2),'Active',false(n,3),'MCS',nan(n,3),'Overlap',v);
prev=[]; target=NaN; blocks=opt.ULMode=="blocks";
b.RXSpans=cell(n,1);
viewer=isfield(job,'ViewerDirectory');
if viewer
    snapshots=cell(1,8); serial=0;
    path=fullfile(job.ViewerDirectory,"spectrum.mat");
end
for k=1:n
    c.Fast.Sequence=seq(k); c.RSMA.Sequence=seq(k);
    b.Design(k)=stamp();
    engine=sdr.ofdm.RSMAEngine(c,0);
    engine.begin(b.Design(k),prev);
    b.Ready(k)=stamp();
    if k>paced
        target=target+step;
        b.Target(k)=target;
        while stamp()<target, end
    end
    now=stamp();
    if ~engine.Current.Bootstrap
        if now+c.Fast.TXLeadSeconds-prev.Seconds>c.MU.MaxCSIAgeSeconds
            engine.discardStaleDATA(now); b.Ready(k)=stamp();
        else
            engine.recordAge(now+c.Fast.TXLeadSeconds);
        end
    end
    wave=engine.takeTX(); x=engine.Current;
    b.Source(k)=x.CSISourceSequence; b.Age(k)=x.Age;
    b.Bootstrap(k)=x.Bootstrap; b.Active(k,:)=x.Active; b.MCS(k,:)=x.Design.MCS;
    b.Start(k)=stamp();
    if k==paced, target=b.Start(k); b.Target(k)=target; end
    for u=1:2
        assert(dl{u}.writeBlock(wave,k,b.Start(k),false),'sdr:ofdm:FDMAFull','DL ring full.');
        sent{u}.Set();
    end
    b.Sent(k)=stamp();
    capture=viewer && serial<numel(job.SnapshotIndices) && k-paced+1==job.SnapshotIndices(serial+1);
    [in,r]=receiveSlot(job,c,k,b.Start(k),ul,returned,directory,stream,blocks,capture);
    if capture
        serial=serial+1;
        frame=struct('Index',k-paced+1,'Sequence',seq(k), ...
            'Spectrum',sdr.ofdm.rsmaFDMASpectrum(r.Mixture,c.SampleRateHz));
        snapshots{1+mod(serial-1,8)}=frame;
        sdr.ofdm.viewerMailbox("tryatomic",path,frame);
    end
    b.Read(k,:)=r.Read; b.Return(k,:)=r.Return;
    b.ReceiveBegin(k)=r.First; b.LastBlock(k)=r.Last;
    b.RXSeconds(k)=r.Work; b.WindowSamples(k)=r.Count;
    b.RXSpans{k}=r.Spans;
    b.Replays(k)=r.Replays; b.Overlap(k)=r.Overlap;
    reports=cell(1,2);
    for u=1:2
        r=in{u};
        if isempty(r), continue; end
        if isfinite(r.StatusSequence)
            if k==1 || r.StatusSequence~=seq(k-1) || ~isequal(r.State>0,b.Active(k-1,[1 u+1])), continue; end
            b.Ack(k,u)=r.StatusSequence; b.State(k,u,:)=r.State;
        end
        reports{u}=struct('H',r.H,'Noise',r.Noise);
        b.Received(k,u)=true;
    end
    b.Checked(k)=stamp();
    prev=struct('Token',c.Fast.SessionToken,'Sequence',seq(k),'Seconds',b.Start(k), ...
        'Complete',all(b.Received(k,:)),'NextCSI',{reports});
    if ~isempty(observer), observer(k,b); end
end
if viewer, b.Snapshots=snapshots(1+mod(max(0,serial-8):serial-1,8)); end
    function value=stamp()
        value=double(System.Diagnostics.Stopwatch.GetTimestamp())/hz;
    end
end

function [reports,r]=receiveSlot(job,c,k,start,ul,returned,directory,stream,blocks,capture)
% The simulated medium knows TX timestamps. Only elapsed mixed IQ is
% released to the receiver. Both modes use the same noise for each slot.
fs=c.SampleRateHz; hz=job.FrequencyHz; L=job.Link;
block=c.Fast.BlockSamples; slot=round(c.Fast.CycleStartIntervalSeconds*fs);
rx=job.NoiseRMS/sqrt(2)*complex(randn(stream,slot,2),randn(stream,slot,2));
r=struct('Read',nan(1,2),'Return',nan(1,2),'First',NaN,'Work',0,'Replays',0);
r.Spans=zeros(0,2);
offsets=inf(1,2); cursor=0; count=slot; state=[];
while cursor<count
    last=min(cursor+block,count);
    if blocks
        while stamp()<start+last/fs, end
    end
    for u=find(isinf(offsets))
        if blocks && last<slot
            if ~returned{u}.WaitOne(int32(0)), continue; end
        else
            deadline=tic;
            while ~returned{u}.WaitOne(int32(250))
                reason=sdr.ofdm.viewerMailbox("read",fullfile(directory,"error"+u+".mat"));
                if ~isempty(reason), error('sdr:ofdm:FDMAWorker','UE%d: %s',u,reason); end
                assert(toc(deadline)<job.TimeoutSeconds,'sdr:ofdm:FDMAWait','UL timeout.');
            end
        end
        [iq,m]=ul{u}.read();
        assert(~isempty(iq) && m.Index==k && ~m.Discontinuity,'sdr:ofdm:FDMAGap','Non-contiguous UL.');
        r.Read(u)=stamp(); r.Return(u)=m.ElapsedSeconds;
        offsets(u)=ceil((m.ElapsedSeconds-start)*fs)+job.DelaySamples(u);
        ix=offsets(u)+1:min(slot,offsets(u)+L.BurstSamples);
        if ~isempty(ix)
            rx(ix,:)=rx(ix,:)+10^(job.GainDB(u)/20)*iq(1:numel(ix))*job.ULChannel(u,:);
        end
        if offsets(u)<cursor
            % A worker can be preempted between timestamp and publication.
            % Rebuild the affected slot before accepting any decisions.
            cursor=0; state=[]; r.Replays=r.Replays+1;
        end
    end
    count=min(slot,max(4*block,ceil((max(offsets)+L.BurstSamples+numel(L.Filter)-1)/block)*block));
    if blocks
        last=min(cursor+block,count);
    else
        last=count;
        while stamp()<start+last/fs, end
    end
    r.Last=stamp();
    if isnan(r.First), r.First=r.Last; end
    if blocks
        [reports,~,~,~,state]=sdr.ofdm.rsmaFDMAReceive(rx(cursor+1:last,:),c,L.Control,L.CentersHz,L.Filter,state);
    else
        reports=sdr.ofdm.rsmaFDMAReceive(rx(1:last,:),c,L.Control,L.CentersHz,L.Filter);
    end
    done=stamp();
    r.Work=r.Work+(done-r.Last);
    if job.Profile=="etw", r.Spans(end+1,:)=[r.Last done]; end
    cursor=last;
end
r.Count=count; r.Overlap=max(0,min(count,min(offsets)+L.BurstSamples)-max(offsets));
if capture, r.Mixture=rx(1:count,:); end
    function value=stamp()
        value=double(System.Diagnostics.Stopwatch.GetTimestamp())/hz;
    end
end
