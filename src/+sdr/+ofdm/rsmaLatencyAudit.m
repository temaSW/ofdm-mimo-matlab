function d=rsmaLatencyAudit(o,a)
%RSMALATENCYAUDIT Diagnose a completed local ContinuousUE run without crediting replay.
% a is the rsmaAuditUL result for this same output. All times are host times.
c=o.EffectiveConfig; f=c.Fast; g=o.BS.Engine.Scheduler;
r=vertcat(o.BS.Engine.CycleLog{:});
seq=[r.Sequence].'; n=numel(r); ix=(1:3:n).';
assert(f.ContinuousUE && n>=3 && all(diff(seq)==2) && seq(1)==f.Sequence && ...
    isequal(a.Sequence,seq(ix)) && isequal(a.Token,f.SessionToken) && ~any(a.TraceDrops), ...
    'sdr:ofdm:LatencyTrace','Expected matching complete grouped traces.');
hz=a.FrequencyHz;
assert(isequal(g.ULJobs(1:size(g.ULResults,1),1),g.ULResults(:,1)) && ...
    all(diff(g.ULJobs(:,1))>0),'sdr:ofdm:LatencyTrace','Broken UL order.');
t=a.Ticks;
starts=[r.StartSeconds].'; enq=[r.EnqueueSeconds].';
pairs=all(a.Live,2);
available=nan(size(ix)); phases=nan(numel(ix),6);
for i=find(pairs).'
    % Follow the lane whose ReportValid closes the pair, including ties
    % resolved by the order of the two marks in the owner.
    [~,u]=max(t(i,:,5));
    k=find(g.ULResults(:,2+u)==seq(ix(i)));
    assert(isscalar(k),'sdr:ofdm:LatencyTrace','Missing or duplicate pair result.');
    available(i)=g.ULResults(k,2);
    block=o.BS.FDMAUL.Blocks(:,1)==g.ULResults(k,1);
    ticks=reshape(t(i,u,1:5),1,[]);
    read=o.BS.FDMAUL.Blocks(block,3);
    service=g.ServiceSeconds{3}(k);
    % Residual covers handoff, queuing and collection, not just worker wait.
    phases(i,:)=1000*[diff(ticks(1:4))/hz (read-ticks(4))/hz service ...
        (ticks(5)-read)/hz-service];
end
d.Pairs=table(seq(ix),pairs,1000*(available-starts(ix)),sum(phases,2), ...
    'VariableNames',{'Sequence','Accepted','AgeAtPollMs','EnqueueToValidMs'});
d.StagesMs=array2table(phases,'VariableNames',{'DataToReady','ReadyToPermit', ...
    'PermitToUL','ULToBlock','Service','OtherBS'});
% Older runs preordered j at admission of j-2. With early dispatch the
% actual order may instead follow a UL poll or admission of j-1.
orders=[NaN;NaN;enq(1:end-2)];
period=f.CycleStartIntervalSeconds;
early=isfield(f,'EarlyCSIOrder') && f.EarlyCSIOrder;
d.MaxAgeAtOrderMs=1000*(c.MU.MaxCSIAgeSeconds-f.TXLeadSeconds-(4-early)*period);
limit=repmat(d.MaxAgeAtOrderMs,n,1);
if early
    assert(isfield(g,'Orders') && size(g.Orders,2)>=10, ...
        'sdr:ofdm:LatencyTrace','Early orders require a full BS order trace.');
    initial=g.Orders(g.Orders(:,2)==0 & g.Orders(:,1)<=n,:);
    assert(isequal(initial(:,1),(1:n).'),'sdr:ofdm:LatencyTrace','Missing or duplicate initial order.');
    orders(3:end)=initial(3:end,3);
    limit=1000*(c.MU.MaxCSIAgeSeconds-initial(:,8));
end
latest=nan(n,1); age=nan(n,1);
for j=3:n
    i=find(available<=orders(j),1,'last');
    if isempty(i), continue; end
    latest(j)=seq(ix(i)); age(j)=orders(j)-starts(ix(i));
end
boot=logical([r.Bootstrap].');
q=o.BS.QPC; waves=q.Events(q.Events(:,6)==find(strcmp(cellstr(q.Names),'DataWave')),2);
[found,pos]=ismember(waves,seq);
rebuilds=accumarray(pos(found),1,[n 1])-1;
assert(all(rebuilds>=0),'sdr:ofdm:LatencyTrace','Missing DATA wave.');
reason=repmat("adaptive",n,1);
reason(boot)="unresolved";
reason(boot & isnan(latest))="noPair";
reason(boot & age*1000>limit)="age";
reason(boot & rebuilds>0)="reissued";
d.Frames=table(seq,orders,latest,1000*age,rebuilds,reason,'VariableNames', ...
    {'Sequence','OrderSeconds','LatestSequence','AgeAtOrderMs','Rebuilds','Outcome'});
d.Frames.LimitAtOrderMs=limit;
if isfield(g,'Orders')
    initial=g.Orders(g.Orders(:,2)==0 & g.Orders(:,1)<=n,:);
    assert(isequaln(initial(:,4),latest) && ...
        all(abs(initial(isfinite(age),6)*1000-(limit(isfinite(age))-age(isfinite(age))*1000))<1e-6), ...
        'sdr:ofdm:LatencyTrace','Order reconstruction differs from the scheduler.');
    d.Pairs=firstUse(d.Pairs,available,a,q,g.Orders,r,seq);
end
% Reconstruct payload using the same session-specific masks as the engine.
layout=sdr.ofdm.rsmaFrameLayout(c); m=sdr.ofdm.rsmaMCS32();
bits=[0 8*floor(numel(layout.Reference.DataBins)*c.NumDataSymbols*log2(m.M).*m.R/8)-layout.PayloadIdentityBits];
payload=bits(vertcat(r.MCS)+2);
d.OfferedBits=payload(:,2:3)+sdr.ofdm.rsmaCommonShares(payload,layout.WireVersion==10);
d.Credited=false(n,2); d.DecodeMs=nan(n,2); d.OccupiedMs=nan(n,2);
d.UnconfirmedInLastReport=false(n,2);
d.ReportBudgetMs=1000*c.RSMA.GroupPeriod*f.CycleStartIntervalSeconds;
d.LaneBusyMs=nan(numel(ix),2); d.FenceMs=d.LaneBusyMs; d.TailMs=d.LaneBusyMs;
d.BuiltToReadyMs=d.LaneBusyMs; d.BlockedLowerMs=d.LaneBusyMs;
for u=1:2
    ue=o.UEs{u};
    d.DecodeMs(:,u)=1000*ue.Engine.UEPipeline.StageSeconds(1:n,5);
    sub=events(ue.QPC,'DecodeSubmitted',seq);
    d.OccupiedMs(:,u)=1000*(events(ue.QPC,'DecodeCollected',seq)-sub)/hz;
    fence=events(ue.QPC,'Fence',seq(ix));
    drain=events(ue.QPC,'Drain',seq(ix));
    built=events(ue.QPC,'ReportBuilt',seq(ix));
    d.LaneBusyMs(:,u)=1000*(drain-t(:,u,2))/hz;
    d.FenceMs(:,u)=1000*(fence-t(:,u,4))/hz;
    d.TailMs(:,u)=1000*(drain-fence)/hz;
    d.BuiltToReadyMs(:,u)=1000*(t(:,u,2)-built)/hz;
    % A report is already queued by DecodeSubmitted, even in older traces.
    bound=1000*([NaN;drain(1:end-1)]-sub(ix))/hz;
    bound(bound<0)=0;
    d.BlockedLowerMs(:,u)=bound;
    for j=1:n
        row=r(j).Status(u,:);
        d.Credited(j,u)=all(row==0 | row==2) && any(row==2);
    end
    window=a.ReplayWindow{end,u};
    for off=find(any(window,2)).'
        j=ix(end)-off;
        if j<1 || d.Credited(j,u), continue; end
        state=window(off,:);
        d.UnconfirmedInLastReport(j,u)=all(state==0 | state==2) && ...
            isequal(state>0,r(j).MCS([1 u+1])>=0) && all(isnan(r(j).Status(u,:)));
    end
end
assert(isequal(sum(d.OfferedBits.*d.Credited,1),o.metrics.RSMA.UserBits), ...
    'sdr:ofdm:LatencyTrace','Credit mismatch.');
if isfield(g,'ULTiming')
    assert(~g.ULTimingDropped);
    x=g.ULTiming(1:g.Collected(3),:);
    d.WorkerMs=array2table(1000*[(x(:,2)-x(:,1))/hz (x(:,4)-x(:,3))/hz ...
        x(:,5) (x(:,6)-x(:,2)-x(:,4)+x(:,3))/hz-x(:,5) (x(:,7)-x(:,6))/hz], ...
        'VariableNames',{'Queue','Receive','Design','Other','PackToCollection'});
end
end

function pairs=firstUse(pairs,available,a,q,orders,r,seq)
% Report order decisions on the owner's clock. Measure the path to the
% first admitted waveform for each source on QPC, including any reissue.
src=[r.CSISourceSequence].';
orders=orders(orders(:,1)<=numel(seq),:);
[~,last]=unique(orders(:,1),'last');
assert(isequaln(orders(last,7),src),'sdr:ofdm:LatencyTrace','Source differs from final DATA order.');
ready=events(q,'DataReady',seq);
wave=events(q,'DataWave',seq);
enqueued=events(q,'DataEnqueue',seq);
times=nan(height(pairs),6);
for i=find(pairs.Accepted).'
    id=pairs.Sequence(i);
    first=find(orders(:,7)==id,1);
    if ~isempty(first), times(i,1)=1000*(orders(first,3)-available(i)); end
    j=find(src==id,1);
    if isempty(j), continue; end
    valid=max(a.Ticks(i,:,5));
    dispatch=NaN;
    if size(orders,2)>=10
        dispatch=orders(last(j),10);
        assert(valid<=dispatch && dispatch<=ready(j) && ready(j)<=wave(j) && wave(j)<=enqueued(j), ...
            'sdr:ofdm:LatencyTrace','Inconsistent DATA timestamps.');
    end
    times(i,2)=seq(j);
    times(i,3:6)=1000*([dispatch ready(j) wave(j) enqueued(j)]-valid)/a.FrequencyHz;
end
pairs=[pairs array2table(times,'VariableNames',{'ToOrderMs','FirstDATASequence', ...
    'ToDispatchMs','ToReadyMs','ToWaveMs','ToEnqueueMs'})];
end

function v=events(q,name,seq)
v=nan(size(seq));
code=find(strcmp(cellstr(q.Names),name));
if isempty(code), return; end
x=q.Events(q.Events(:,6)==code,:);
[found,j]=ismember(x(:,2),seq);
v(j(found))=x(found,1);
end
