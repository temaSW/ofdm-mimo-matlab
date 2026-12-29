function rsmaSpeedOwner(folder,u)
%RSMASPEEDOWNER Offline DATA dispatcher, with one independent slot per decoder.
s=load(fullfile(folder,'decode.mat'),'cfg','ring','warm','n','decoderFolders','ulRing');
c=s.cfg;
assert(c.Mode=="simulation" && c.Fast.SpeedBench && ismember(u,[1 2]));
compute=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
link=sdr.ofdm.rsmaFDMALink(c);
dl=sdr.ofdm.NativeIQMailbox(fullfile(folder,'dl.bin'),s.ring,"tx",Role="consumer",FastMapping=true);
count=numel(s.decoderFolders);
slots=cell(1,count);
for j=1:count
    slots{j}=sdr.ofdm.RSMAUEDecoder(s.decoderFolders(j),c,u,false);
end
cleanup=onCleanup(@()stopAll(slots));
online=c.Fast.SpeedConcurrentUL;
grouped=c.Fast.FeedbackEvery>1;
if online
    uplink=sdr.ofdm.NativeIQMailbox(fullfile(folder,'ul.bin'),s.ulRing,"tx",FastMapping=true);
    ul=[];
else
    ul=complex(zeros(8192,s.n));
end
% Read, channel done, prefix done, report start/end, submit, take, unpack, free slot.
ticks=nan(s.n,9); valid=false(s.n,1); status=nan(s.n,2);
pending=zeros(1,count); worker=zeros(s.n,1); last=0; done=false;
acks=cell(s.n,1); csi=cell(s.n,1); waiting=[];
timer=tic;
while ~all(cellfun(@(x)x.ready()>0,slots))
    checkDeadline(); pause(.01);
end
pids=cellfun(@(x)x.ready(),slots);
assert(numel(unique(pids))==count);
sdr.ofdm.viewerMailbox("write",fullfile(folder,'ready.mat'),true);
while true
    checkDeadline();
    pollSlots();
    [w,m]=dl.read();
    if isempty(w)
        if done, drain(); break; end
        done=isfile(fullfile(folder,'end.mat'));
        if ~done, pause(.001); end
        continue
    end
    k=m.Index;
    assert(k>last && k<=s.n && m.Discontinuity==(k~=last+1));
    last=k; seq=c.Fast.Sequence+2*(k-1);
    ticks(k,1)=stamp();
    y=sdr.ofdm.rsmaSpeedChannel(w,c,u,seq);
    ticks(k,2)=stamp();
    [d,~,rx]=sdr.ofdm.rsmaDataReceive(y(1:c.Fast.BlockSamples),c,u,seq,[],true,link.Layout);
    ticks(k,3)=stamp();
    assert(d.HeaderValid && d.Sequence==seq && ~isempty(d.PhysicalCSI));
    if grouped && c.Fast.SpeedReportMask(k)
        % Send immediately, even when both decoders are still occupied.
        pollSlots();
        ticks(k,4)=stamp();
        window=zeros(16,2);
        first=1+s.warm*(k>s.warm);
        for offset=1:min(16,k-first)
            if ~isempty(acks{k-offset}), window(offset,:)=acks{k-offset}.State; end
        end
        groupFrame=c; groupFrame.RSMA.Sequence=seq; groupFrame.RSMA.GroupPeriod=c.Fast.FeedbackEvery;
        groupWave=sdr.ofdm.rsmaFDMAWave(groupFrame,u,d.PhysicalCSI,window,link);
        publish(k,groupWave);
    end
    % Bound both the number of submitted jobs and the ordered report backlog.
    while all(pending) || numel(waiting)>=count
        if ~pollSlots(), pause(.001); end
    end
    lane=find(~pending,1);
    worker(k)=lane; ticks(k,9)=stamp();
    if ~grouped
        csi{k}=d.PhysicalCSI;
        waiting(end+1)=k; %#ok<AGROW> At most two indices, bounded above by count.
        if ~online && count==1, sendReady(); end % Original replay ordering.
    end
    payload=y(d.EndSample+(1:link.Layout.PayloadSamples));
    ticks(k,6)=slots{lane}.submit(payload,seq,rx);
    pending(lane)=k;
    sendReady();
    if k==s.warm
        drain();
        sdr.ofdm.viewerMailbox("write",fullfile(folder,'warm.mat'),true);
    end
end
if online, sdr.ofdm.viewerMailbox("write",fullfile(folder,'sent.mat'),nnz(isfinite(ticks(:,5)))); end
save(fullfile(folder,'owner.mat'),'ticks','valid','status','ul','worker','pids','-v7','-nocompression');

    function progress=pollSlots()
        progress=false;
        for i=find(pending)
            [r,observed]=slots{i}.take();
            if isempty(r), continue; end
            idx=pending(i); ticks(idx,7:8)=[observed stamp()];
            expected=c.Fast.Sequence+2*(idx-1);
            assert(isempty(acks{idx}) && r.Sequence==expected && r.Data.Sequence==expected ...
                && r.Data.HeaderValid,'sdr:ofdm:SpeedIdentity','Duplicate or misrouted result.');
            if c.Fast.SpeedCompact
                a=r.Data.Status;
            else
                a=sdr.ofdm.rsmaStatus(r.Data,u);
            end
            a.Sequence=expected;
            acks{idx}=a; status(idx,:)=a.State; valid(idx)=r.Data.Valid;
            pending(i)=0; progress=true;
        end
        if progress, sendReady(); end
    end

    function sendReady()
        while ~isempty(waiting)
            idx=waiting(1); previous=[];
            if idx>1 && idx~=s.warm+1 && worker(idx-1)>0
                previous=acks{idx-1};
                if isempty(previous), return; end
            end
            ticks(idx,4)=stamp();
            frame=c; frame.RSMA.Sequence=c.Fast.Sequence+2*(idx-1);
            burst=sdr.ofdm.rsmaFDMAWave(frame,u,csi{idx},previous,link);
            publish(idx,burst);
            waiting(1)=[]; csi{idx}=[];
        end
    end

    function publish(idx,signal)
        if online
            assert(uplink.writeBlock(signal,idx,stamp()/double(System.Diagnostics.Stopwatch.Frequency),false), ...
                'sdr:ofdm:SpeedULFull','UL ring full.');
        else
            ul(:,idx)=signal;
        end
        ticks(idx,5)=stamp();
    end

    function drain()
        while any(pending)
            if ~pollSlots(), pause(.001); end
        end
        assert(isempty(waiting) && all(isfinite(ticks(worker>0,[1:3 6:9])),'all') ...
            && isequal(isfinite(ticks(:,5)),worker>0 & c.Fast.SpeedReportMask));
    end

    function checkDeadline()
        assert(toc(timer)<300 && ~isfile(fullfile(folder,'stop.mat')), ...
            'sdr:ofdm:SpeedTimeout','Stopped or timed out.');
    end
end

function stopAll(slots)
for j=1:numel(slots), slots{j}.stop(); end
end

function t=stamp()
t=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
