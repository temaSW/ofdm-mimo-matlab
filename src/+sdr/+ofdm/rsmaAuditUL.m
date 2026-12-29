function a=rsmaAuditUL(o)
%RSMAAUDITUL Trace the recorded report path without modifying live credit.
% The retrospective pass tests all scheduled identities, including late
% arrivals. It has no permit/timeout authority and never feeds the engine.
c=o.EffectiveConfig;
assert(c.Fast.ContinuousUE && c.Fast.CaptureFDMAUL && c.Fast.ProfileRSMAQPC);
cap=o.BS.FDMAUL; g=o.BS.Engine.Scheduler;
rows=[o.BS.Engine.CycleLog{:}]; seq=[rows(1:3:end).Sequence].';
assert(~cap.Truncated && all(diff(cap.Blocks(:,1))==1),'sdr:ofdm:ULCapture','Incomplete capture.');
n=numel(seq); live=vertcat(rows(1:3:end).NextCSIReceived);
t=nan(n,2,6);
for u=1:2
    t(:,u,1)=events(o.BS,'DataEnqueue',0);
    t(:,u,2)=events(o.UEs{u},'Ready',u);
    t(:,u,3)=events(o.BS,'Permit',u);
    t(:,u,4)=events(o.UEs{u},'ULEnqueue',u);
    t(:,u,5)=events(o.BS,'ReportValid',u);
    t(:,u,6)=events(o.BS,'DrainSeen',u);
end
link=sdr.ofdm.rsmaFDMALink(c);
c.RSMA.PendingULSequences={seq.' seq.'};
c.RSMA.Sequence=c.Fast.Sequence;
state=[]; replay=nan(n,2); frames=zeros(1,2); crc=frames;
for i=1:numel(cap.IQ)
    [r,~,~,~,state,trace]=sdr.ofdm.rsmaFDMAReceive(double(cap.IQ{i}),c, ...
        link.Control,link.CentersHz,link.Filter,state);
    for u=1:2
        for b=1:2
            x=trace{u,b}; if isempty(x), continue; end
            for f=x.Frames
                frames(u)=frames(u)+1;
                [~,ok]=sdr.ofdm.rsmaFDMAReadFrame(f,c,u,link.Control);
                crc(u)=crc(u)+ok;
            end
        end
        if isempty(r{u}), continue; end
        j=find(seq==r{u}.Sequence);
        if isnan(replay(j,u)), replay(j,u)=cap.Blocks(i,1); end
        state.Reports{u}=[]; state.Branch(u)=0;
    end
end
a=struct('Sequence',seq,'Ticks',t,'Columns',{{'DATA','Ready','Permit','ULEnqueue','ReportValid','DrainSeen'}}, ...
    'FrequencyHz',o.BS.QPC.FrequencyHz,'Live',live,'ReplayBlock',replay, ...
    'FrameCandidates',frames,'OuterCRC',crc,'TraceDrops',[o.BS.QPC.Dropped ...
    o.UEs{1}.QPC.Dropped o.UEs{2}.QPC.Dropped]);
a.Counts=[reshape(sum(isfinite(t),1),2,6) sum(live,1).' sum(isfinite(replay),1).' ...
    sum(isfinite(g.ULResults(:,3:4)),1).'];
a.WorkerBlocks=g.ULJobs(:,1);
a.Token=c.Fast.SessionToken;
a.WorkerResults=g.ULResults;
% Probe the newest allowed identity only. Older eligible identities were
% not logged. A hit locates the job, a miss is inconclusive.
[a.NewestJob,a.ReplayWindow]=probeJobs(cap,g,c,link,seq);
a.JobCollected=ismember(a.NewestJob,find(ismember(a.WorkerBlocks,g.ULResults(:,1))));
a.ULDelayMs=1e3*(t(:,:,4)-t(:,:,1))/a.FrequencyHz;
a.ReportDelayMs=1e3*(t(:,:,5)-t(:,:,1))/a.FrequencyHz;

    function v=events(node,name,user)
        q=node.QPC;
        assert(isequal(c.Fast.SessionToken,q.Token));
        code=find(strcmp(cellstr(q.Names),name));
        v=nan(n,1);
        if isempty(code), return; end
        x=q.Events(q.Events(:,6)==code & q.Events(:,3)==user,:);
        [found,jj]=ismember(x(:,2),seq);
        v(jj(found))=x(found,1);
    end
end

function [first,windows]=probeJobs(cap,g,c,link,seq)
first=nan(numel(seq),2);
windows=cell(numel(seq),2);
state=[];
[found,rows]=ismember(g.ULJobs(:,1),cap.Blocks(:,1));
assert(all(found & rows>1),'sdr:ofdm:ULCapture','Missing worker input.');
for k=1:numel(rows)
    if k==1 || rows(k)~=rows(k-1)+2, state=[]; end
    for u=1:2
        c.RSMA.PendingULSequences{u}=seq(seq==g.ULJobs(k,2+u)).';
    end
    iq=double(vertcat(cap.IQ{rows(k)-1:rows(k)}));
    [reports,~,~,~,state]=sdr.ofdm.rsmaFDMAReceive(iq,c, ...
        link.Control,link.CentersHz,link.Filter,state);
    for u=1:2
        if isempty(reports{u}), continue; end
        j=find(seq==reports{u}.Sequence);
        if isnan(first(j,u))
            first(j,u)=k;
            windows{j,u}=reports{u}.Window;
        end
        state.Reports{u}=[]; state.Branch(u)=0;
    end
end
end
