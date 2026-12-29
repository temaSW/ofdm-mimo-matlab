function out=ofdmRSMAHighSpeedBench(opt)
%OFDMRSMAHIGHSPEEDBENCH Offline capacity test, independent of Live pacing.
arguments
    opt (1,1) struct
end
assert(ispc && opt.Mode=="simulation",'sdr:ofdm:SpeedMode','Windows simulation only.');
validateattributes(opt.Cycles,{'double'},{'scalar','integer','>=',8,'<=',1000});
validateattributes(opt.Warmup,{'double'},{'scalar','integer','>=',2,'<=',64});
validateattributes(opt.Seed,{'double'},{'scalar','integer','nonnegative','<=',2^32-1});
validateattributes(opt.Compact,{'logical'},{'scalar'});
if ~isfield(opt,'DecodersPerUE'), opt.DecodersPerUE=1; end
if ~isfield(opt,'ConcurrentUL'), opt.ConcurrentUL=false; end
if ~isfield(opt,'ComputeThreads'), opt.ComputeThreads=2; end
if ~isfield(opt,'FeedbackEvery'), opt.FeedbackEvery=1; end
validateattributes(opt.FeedbackEvery,{'double'},{'scalar','integer'});
assert(ismember(opt.FeedbackEvery,[1 3 4]) && (opt.FeedbackEvery==1 || opt.ConcurrentUL), ...
    'sdr:ofdm:SpeedPeriod','Grouped feedback needs concurrent UL and period 3 or 4.');
validateattributes(opt.DecodersPerUE,{'double'},{'scalar','integer','>=',1,'<=',2});
validateattributes(opt.ConcurrentUL,{'logical'},{'scalar'});
warm=opt.Warmup; n=opt.Cycles+warm;
cfg=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256, ...
    ComputeThreads=opt.ComputeThreads,DurationSeconds=max(3,ceil(n*.075)));
cfg.Seed=opt.Seed; cfg.Fast.SpeedBench=true; cfg.Fast.SpeedCompact=opt.Compact;
cfg.Fast.SpeedDecoders=opt.DecodersPerUE;
cfg.Fast.SpeedConcurrentUL=opt.ConcurrentUL;
cfg.Fast.FeedbackEvery=opt.FeedbackEvery;
cfg.Fast.SpeedReportMask=[mod((1:warm)',opt.FeedbackEvery)==0;mod((0:opt.Cycles-1)',opt.FeedbackEvery)==0];
cfg.Fast.SpeedReportMask(warm)=true;
assert(n<=cfg.Fast.MaxCycles && cfg.Fast.Sequence+2*(n-1)<32768);
compute=sdr.ofdm.muFastComputeGuard(cfg); %#ok<NASGU>
model=sdr.ofdm.rsmaLiveModel(cfg,4);
design=model.BS.History{end}.Design;
assert(all(design.MCS>=0),'sdr:ofdm:SpeedMCS','Need three active streams.');
cfg.RSMA.MCS=design.MCS;
link=sdr.ofdm.rsmaFDMALink(cfg);
period=link.DataSamples/cfg.SampleRateHz;
hz=double(System.Diagnostics.Stopwatch.Frequency);
out.Config=cfg; out.Design=design; out.FrequencyHz=hz;
out.Sequence=cfg.Fast.Sequence+2*(0:n-1)';
out.IsolatedMs=isolated(cfg,design,link,out.Sequence,warm,hz);
fprintf('Isolated BS/UE1/UE2 mean ms: %.3f %.3f %.3f\n',mean(out.IsolatedMs(:,1:3)));
root=string(tempname); mkdir(root);
hosts=cell(1,2+2*opt.DecodersPerUE);
for u=1:2
    hosts{u}=sdr.ofdm.SessionProcess("rsmaspeed",u);
    for j=1:opt.DecodersPerUE
        hosts{2*j+u}=sdr.ofdm.SessionProcess("rsmadecode",u);
    end
end
if opt.ConcurrentUL, hosts{end+1}=sdr.ofdm.SessionProcess("rsmaspeed",0); end
cleanup=onCleanup(@()shutdown(hosts,root));
[out.BS,out.UE,ul]=concurrent(cfg,design,link,out.Sequence,warm,hz,period,hosts,root);
clear cleanup
if opt.ConcurrentUL
    out.ULStats=ul.stats;
    out.DesignTicks=ul.designTicks;
    out.Designs=ul.designs;
else
    ul=replay(cfg,link,out.Sequence,ul);
end
out.Reports=ul.reports; out.ULTicks=ul.ticks;
out.ULDecodeMs=diff(ul.ticks,1,2)*1000/hz;
verifyReports(out,warm);
onTime=opt.ConcurrentUL & (out.ULTicks(:,2)-out.BS.Ticks(:,2)<=cfg.Fast.PacketTimeoutSeconds*hz);
out.Delivery=sdr.ofdm.rsmaSpeedDelivery(out.Sequence,out.BS.UserBits,out.BS.MCS, ...
    out.Reports,out.ULTicks(:,2),onTime,warm);
for u=1:2
    assert(~any(out.Delivery.Credited(:,u) & ~out.UE{u}.valid));
end
out.metrics=summarize(out,warm,period);
end

function [w,tx]=generate(c,design,link,seq)
c.RSMA.Sequence=seq;
c.RSMA.MCS=design.MCS;
[w,tx]=sdr.ofdm.rsmaDataTransmit(c,design.Weights);
w(end+1:link.DataSamples,:)=0;
end

function ms=isolated(c,design,link,sequences,warm,hz)
% Interleave isolated calls on the same thread, without child processes.
trace=sdr.ofdm.RSMAQPC(c,1,true);
ticks=zeros(numel(sequences),5);
for k=1:numel(sequences)
    seq=sequences(k); start=stamp();
    [w,tx]=generate(c,design,link,seq);
    ticks(k,1)=stamp()-start;
    for u=1:2
        y=sdr.ofdm.rsmaSpeedChannel(w,c,u,seq);
        y=[y(c.RSMA.DelaySamples(u)+1:end);zeros(c.RSMA.DelaySamples(u),1)];
        start=stamp();
        d=sdr.ofdm.rsmaDataReceive(y,c,u,seq,trace);
        ticks(k,u+1)=stamp()-start;
        assert(d.Valid && d.Sequence==seq && isequal(d.UserMessage,tx.UserMessages{u}), ...
            'sdr:ofdm:SpeedData','Synthetic message mismatch.');
    end
end
q=trace.snapshot(); assert(q.Dropped==0);
names=strtrim(string(q.Names)); events=names(q.Events(:,6));
ldpc=q.Events(events=="LDPCEnd",1)-q.Events(events=="LDPCBegin",1);
ticks(:,4:5)=reshape(sum(reshape(ldpc,2,[]),1),2,[]).';
ms=ticks(warm+1:end,:)*1000/hz;
end

function [bs,ue,ul]=concurrent(cfg,design,link,seq,warm,hz,period,hosts,root)
n=numel(seq);
ring=struct('BlockSamples',link.DataSamples,'SampleRateHz',cfg.SampleRateHz, ...
    'TxChannels',[1 2],'TxCapacity',10,'IPCSessionID',floor(stamp()/100));
folders=fullfile(root,["ue1" "ue2"]);
readyFolders=folders;
grouped=cfg.Fast.FeedbackEvery>1;
ulRing=ring; ulRing.BlockSamples=8192; ulRing.TxChannels=1; ulRing.TxCapacity=32;
dl=cell(1,2); ue=dl; ul=dl;
for u=1:2
    f=folders(u); mkdir(f);
    decoderFolders=f+"d"+(1:cfg.Fast.SpeedDecoders);
    save(fullfile(f,'decode.mat'),'cfg','ring','warm','n','decoderFolders','ulRing');
    dl{u}=sdr.ofdm.NativeIQMailbox(fullfile(f,'dl.bin'),ring,"tx",Create=true,FastMapping=true);
    if cfg.Fast.SpeedConcurrentUL
        mailbox=sdr.ofdm.NativeIQMailbox(fullfile(f,'ul.bin'),ulRing,"tx",Create=true,FastMapping=true);
        mailbox.close();
    end
    for j=1:numel(decoderFolders)
        path=decoderFolders(j); mkdir(path);
        save(fullfile(path,'decode.mat'),'cfg');
        slot=sdr.ofdm.RSMAUEDecoder(path,cfg,u,true);
        hosts{2*j+u}.submit(path,@()slot.stop());
    end
    hosts{u}.submit(f,@()sdr.ofdm.viewerMailbox("write",fullfile(f,'stop.mat'),true));
end
if cfg.Fast.SpeedConcurrentUL
    receiver=fullfile(root,'ul'); mkdir(receiver);
    planRing=ulRing; planRing.BlockSamples=numel(design.Weights)+4;
    if grouped
        plans=sdr.ofdm.NativeIQMailbox(fullfile(receiver,'plans.bin'),planRing,"tx", ...
            Create=true,Role="consumer",FastMapping=true);
        bootstrap=struct('Weights',zeros(size(design.Weights)),'MCS',[0 -1 -1]);
        bootstrap.Weights(:,1,1)=sqrt(cfg.RSMA.TotalGridPower);
        cache=cell(n,1); current=0; latest=0;
    end
    save(fullfile(receiver,'job.mat'),'cfg','folders','ulRing','planRing','warm','n');
    readyFolders(end+1)=receiver;
    hosts{end}.submit(receiver,@()sdr.ofdm.viewerMailbox("write",fullfile(receiver,'stop.mat'),true));
end
barrier("ready"); startup=tic;
bs.Ticks=zeros(n,4); bs.Accepted=false(n,2); bs.Depth=zeros(n,2);
bs.Source=zeros(n,1); bs.AgeSeconds=nan(n,1); bs.MCS=zeros(n,3);
bs.UserBits=zeros(n,2); bs.Rebuilt=false(n,1);
for k=1:n
    if k==warm+1
        barrier("warm");
        bs.Start=stamp();
    end
    if k>warm
        due=bs.Start+(k-warm-1)*period*hz;
        while stamp()<due, pause(.001); end
    else
        while any(cellfun(@(x)x.stats().Depth>=ring.TxCapacity,dl))
            assert(~any(cellfun(@(x)x.finished(),hosts),'all') && toc(startup)<180);
            pause(.002);
        end
    end
    bs.Ticks(k,1)=stamp();
    if grouped && k>warm
        % Drain only plans already published by the independent UL process.
        while true
            [packet,meta]=plans.read();
            if isempty(packet), break; end
            j=meta.Index;
            assert(j<k && cfg.Fast.SpeedReportMask(j));
            if j<=warm || j<=latest || real(packet(end))-bs.Ticks(j,2)>cfg.Fast.PacketTimeoutSeconds*hz
                continue
            end
            cache{j}=struct('Weights',reshape(packet(1:end-4),size(design.Weights)), ...
                'MCS',real(packet(end-3:end-1)).');
            latest=j;
        end
        current=sdr.ofdm.rsmaSpeedSelect(current,latest,cfg.Fast.SpeedReportMask(k), ...
            stamp(),bs.Ticks(:,2),hz,cfg);
        if current==0, chosen=bootstrap; else, chosen=cache{current}; end
        [w,tx]=generate(cfg,chosen,link,seq(k));
        % Recheck after generation. Discard a stale waveform before either write.
        [safe,age]=sdr.ofdm.rsmaSpeedSelect(current,current,false,stamp(),bs.Ticks(:,2),hz,cfg);
        if safe~=current
            [w,tx]=generate(cfg,bootstrap,link,seq(k));
            current=0; bs.Rebuilt(k)=true;
        end
        bs.Source(k)=current; bs.AgeSeconds(k)=age;
    else
        [w,tx]=generate(cfg,design,link,seq(k));
    end
    bs.MCS(k,:)=tx.MCS;
    bs.UserBits(k,:)=cellfun(@numel,tx.UserMessages);
    bs.Ticks(k,2)=stamp();
    for u=1:2
        bs.Accepted(k,u)=dl{u}.writeBlock(w,k,bs.Ticks(k,2)/hz,false);
        bs.Ticks(k,u+2)=stamp();
        bs.Depth(k,u)=dl{u}.stats().Depth;
    end
end
bs.End=stamp();
for u=1:2
    sdr.ofdm.viewerMailbox("write",fullfile(folders(u),'end.mat'),true);
end
barrier("end");
if cfg.Fast.SpeedConcurrentUL, ul=load(fullfile(receiver,'received.mat')); end
if grouped
    while ~isempty(plans.read()), end
    bs.PlanStats=plans.stats();
    assert(bs.PlanStats.Depth==0 && bs.PlanStats.RejectedBlocks==0);
    for k=find(bs.Source>0).'
        j=bs.Source(k);
        assert(j>warm && j<k && ul.designTicks(j,2)<=bs.Ticks(k,2) && ...
            isequal(ul.designs{j},cache{j}) && isequal(bs.MCS(k,:),cache{j}.MCS) && ...
            (bs.Ticks(k,4)-bs.Ticks(j,2))/hz+cfg.Fast.TXLeadSeconds<=cfg.MU.MaxCSIAgeSeconds, ...
            'sdr:ofdm:SpeedCSI','Wrong or expired precoder.');
    end
end
for u=1:2
    x=load(fullfile(folders(u),'owner.mat'));
    if ~cfg.Fast.SpeedConcurrentUL, ul{u}=x.ul; end
    x=rmfield(x,'ul');
    keep=bs.Accepted(:,u);
    assert(isequal(keep,isfinite(x.ticks(:,1))) && isequal(keep,x.worker>0));
    x.Decoder=nan(n,6);
    for j=1:cfg.Fast.SpeedDecoders
        d=load(fullfile(folders(u)+"d"+j,'timing.mat'));
        assigned=x.worker==j;
        assert(isequal(d.timing(1:nnz(assigned),1),seq(assigned)) && ...
            all(d.timing(nnz(assigned)+1:end,2)==0),'sdr:ofdm:SpeedIdentity','Decoder log mismatch.');
        x.Decoder(assigned,:)=d.timing(1:nnz(assigned),:);
    end
    assert(isequal(x.Decoder(keep,1),seq(keep)));
    x.Ring=dl{u}.stats();
    assert(x.Ring.RejectedBlocks==nnz(~keep) && x.Ring.ConsumedBlocks==nnz(keep) && x.Ring.Depth==0);
    ue{u}=x;
end

    function barrier(name)
        timeout=tic;
        while toc(timeout)<180
            finished=cellfun(@(x)x.finished(),hosts);
            for h=find(finished(:)).', hosts{h}.check(); end
            if name=="end"
                if all(finished,'all'), return; end
            else
                if any(finished,'all')
                    % An owner can stop its decoder before publishing its own exception.
                    pause(.25);
                    for h=find(cellfun(@(x)x.finished(),hosts)), hosts{h}.check(); end
                    error('sdr:ofdm:SpeedExit','Unexpected worker exit at %s: %s.',name,mat2str(find(finished)));
                end
                if all(isfile(fullfile(readyFolders,name+".mat"))), return; end
            end
            pause(.02);
        end
        error('sdr:ofdm:SpeedTimeout','Timeout at %s.',name);
    end
end

function shutdown(hosts,root)
for j=1:numel(hosts), hosts{j}.close(); end
if any(cellfun(@(x)~isempty(x.Process),hosts),'all'), return; end
for folder=fullfile(root,["ue1" "ue2" "ue1d1" "ue1d2" "ue2d1" "ue2d2" "ul"])
    if ~isfolder(folder), continue; end
    files=dir(folder);
    for file=files(:).'
        if ~file.isdir, delete(fullfile(folder,file.name)); end
    end
    rmdir(folder);
end
rmdir(root);
end

function ul=replay(c,link,seq,waves)
ul.reports=cell(numel(seq),2); ul.ticks=nan(numel(seq),2);
for k=1:numel(seq)
    frame={waves{1}(:,k),waves{2}(:,k)};
    present=cellfun(@any,frame);
    if ~any(present), continue; end
    frame(~present)={[]};
    [ul.reports(k,:),ul.ticks(k,:)]=sdr.ofdm.rsmaSpeedULFrame(c,link,seq(k),frame);
end
end

function verifyReports(out,warm)
keep=out.BS.Accepted; seq=out.Sequence;
expected=keep & out.Config.Fast.SpeedReportMask;
assert(isequal(expected,~cellfun(@isempty,out.Reports)));
for u=1:2
    x=out.UE{u};
    for k=find(expected(:,u)).'
        a=out.Reports{k,u};
        assert(a.Sequence==seq(k));
        if out.Config.Fast.FeedbackEvery>1
            assert(x.ticks(k,5)<=x.ticks(k,6));
            first=1+warm*(k>warm);
            truth=zeros(16,2);
            for offset=1:min(k-first,16)
                if x.ticks(k-offset,8)<=x.ticks(k,4)
                    truth(offset,:)=x.status(k-offset,:);
                end
            end
            assert(isequal(a.Window,truth),'sdr:ofdm:SpeedIdentity','Decoded window mismatch.');
        elseif k>1 && k~=warm+1 && keep(k-1,u)
            assert(a.StatusSequence==seq(k-1) && isequal(a.State,x.status(k-1,:)) ...
                && x.ticks(k-1,8)<=x.ticks(k,4));
        else
            assert(isnan(a.StatusSequence) && ~any(a.State));
        end
    end
end
end

function m=summarize(out,warm,period)
bs=out.BS; hz=out.FrequencyHz; rows=(warm+1:numel(out.Sequence))'; n=numel(rows);
online=out.Config.Fast.SpeedConcurrentUL;
m.TargetFPS=1/period; m.Quantiles=[50 95 99];
m.IsolatedMs=prctile(out.IsolatedMs,m.Quantiles,1);
m.IsolatedFPS=1000./mean(out.IsolatedMs(:,1:3));
m.ULDecodeMs=prctile(out.ULDecodeMs(rows),m.Quantiles);
gen=bs.Ticks(rows,1:2);
m.GenerationMs=prctile(diff(gen,1,2)*1000/hz,m.Quantiles);
m.LateBS=nnz(gen(:,2)>bs.Start+(1:n)'*period*hz);
m.ProducerSeconds=(bs.End-bs.Start)/hz; m.ProducerFPS=n/m.ProducerSeconds;
m.Dropped=sum(~bs.Accepted(rows,:),1);
m.PeakQueue=max(bs.Depth(rows,:),[],1); m.EndQueue=bs.Depth(end,:);
m.UserBits=out.Delivery.UserBits;
m.Confirmed=sum(out.Delivery.Credited(rows,:),1);
m.RepeatedStatuses=out.Delivery.Repeats;
m.Reports=sum(~cellfun(@isempty,out.Reports(rows,:)),1);
m.Columns=["Channel" "Prefix" "WaitSlot" "Submit" "Dispatch" ...
    "Decoder" "Serialize" "WriteReply" "Poll" "Unpack" "RoundTrip" "Queue" ...
    "ToReport" "EndToEnd" "WaitReport" "Report"];
finish=bs.End;
if online
    finish=max(finish,max(out.ULTicks(rows,2),[],'omitnan'));
    m.TimelyBits=out.Delivery.TimelyBits;
    if out.Config.Fast.FeedbackEvery>1
        finish=max(finish,max(out.DesignTicks(rows,2),[],'omitnan'));
        sources=bs.Source(rows); used=sources(sources>0);
        m.Designs=nnz(~cellfun(@isempty,out.Designs(rows)));
        m.Applied=numel(unique(used));
        m.Reused=numel(used)-m.Applied;
        m.Bootstrap=nnz(sources==0);
        m.CommonOnly=nnz(all(bs.MCS(rows,2:3)<0,2));
        m.CSIAgeMs=prctile(bs.AgeSeconds(rows)*1000,m.Quantiles);
        m.MaxAgeMs=max(bs.AgeSeconds(rows),[],'omitnan')*1000;
        m.DesignMs=prctile(diff(out.DesignTicks(rows,:),1,2)*1000/hz,m.Quantiles);
    end
end
for u=1:2
    x=out.UE{u}; ix=rows(bs.Accepted(rows,u));
    t=x.ticks(ix,:); d=x.Decoder(ix,:); sent=bs.Ticks(ix,2);
    chain=[t(:,1:3) t(:,9) t(:,6) d(:,2:5) t(:,7:8)];
    reported=out.Config.Fast.SpeedReportMask(ix);
    assert(all(diff(chain,1,2)>=0,'all') && all(t(reported,4)>=t(reported,3) & t(reported,5)>=t(reported,4)), ...
        'sdr:ofdm:SpeedClock','UE%d inconsistent QPC intervals.',u);
    times=[diff(chain,1,2) t(:,8)-t(:,9) t(:,1)-sent t(:,5)-sent ...
        t(:,8)-bs.Ticks(ix,1) t(:,4)-t(:,3) t(:,5)-t(:,4)]*1000/hz;
    m.UE(u).Ms=prctile(times,m.Quantiles,1);
    m.UE(u).MeanMs=mean(times,1,'omitnan');
    m.UE(u).Bytes=median(d(:,6));
    m.UE(u).DeadlineMisses=nnz(t(:,8)-sent>period*hz);
    m.UE(u).LateReports=nnz(t(:,5)-sent>out.Config.Fast.PacketTimeoutSeconds*hz);
    m.UE(u).ServiceFPS=hz/mean(diff(sort(t(:,8))));
    m.UE(u).JobsPerDecoder=sum(x.worker(ix)==(1:out.Config.Fast.SpeedDecoders),1);
    m.UE(u).Reordered=nnz(t(:,8)<cummax(t(:,8)));
    % True concurrent decoder time, excluding queueing, serialization and polling.
    [events,order]=sort([d(:,2);d(:,3)]);
    active=cumsum(1-2*(order>numel(ix)));
    assert(max(active)<=out.Config.Fast.SpeedDecoders && active(end)==0);
    m.UE(u).OverlapSeconds=sum(diff(events).*(active(1:end-1)==2))/hz;
    m.Valid(u)=nnz(x.valid(ix));
    finish=max([finish; t(:,8); t(reported,5)]);
    if online
        delay=(out.ULTicks(ix,2)-sent)/hz;
        m.UE(u).FeedbackMs=prctile(delay*1000,m.Quantiles);
        m.UE(u).LateUL=nnz(delay>out.Config.Fast.PacketTimeoutSeconds);
    end
end
m.ElapsedSeconds=max(n*period,(finish-bs.Start)/hz);
if online
    m.ConfirmedMbps=m.UserBits/1e6/m.ElapsedSeconds;
    % Separate deadline sensitivity estimate. No simulated Live permissions.
    m.TimelyMbps=m.TimelyBits/1e6/m.ElapsedSeconds;
else
    m.ReplayMbps=m.UserBits/1e6/m.ElapsedSeconds;
end
end

function t=stamp()
t=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
