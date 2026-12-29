function r=rsmaPipelineTiming(x,depth,periodMs,receiptCapMs)
%RSMAPIPELINETIMING Offline event replay with bounded outstanding DATA.
% One FIFO per UE. Never overlap two grants on the same subband.
validateattributes(depth,{'double'},{'scalar','integer','positive','finite'});
validateattributes(periodMs,{'double'},{'scalar','finite','>=',x.MinimumMs});
validateattributes(receiptCapMs,{'double'},{'scalar','nonnegative','nonnan'});
n=numel(x.Sequence);
assert(n>1 && all(diff(x.Sequence)==2) && all(x.DrainMs>=0,'all') && ...
    all(x.SeenMs>=x.DrainMs,'all') && all(x.PermitMs>=x.PrepMs,'all') && ...
    all(x.ResponseMs>=max(x.PermitMs,[],2)) && all(x.PrepMs>0), ...
    'sdr:ofdm:PipelineTrace','Invalid event order or sequence.');
start=zeros(n,1); finish=inf(n,1); source=nan(n,1); age=source;
grant=zeros(n,2); release=grant; wait=grant; valid=false(n,1);
inFlight=zeros(n,1);
for k=1:n
    prior=1:k-1;
    if k>1
        now=start(k-1)+max(periodMs,x.PrepMs(k-1));
        % At most one extra DATA while the preceding UL is still draining.
        if k>2, now=max(now,max(release(k-2,:))); end
        active=finish(prior)>now;
        if nnz(active)>=depth, now=min(finish(prior(active))); end
        start(k)=now;
    end
    inFlight(k)=1+nnz(finish(prior)>start(k));
    % A late older pair must never overwrite a newer completed pair.
    j=find(valid(prior) & finish(prior)<=start(k),1,'last');
    if ~isempty(j)
        candidate=start(k)+x.PrepMs(k)+x.LeadMs-start(j);
        if candidate<=x.MaxAgeMs
            source(k)=x.Sequence(j); age(k)=candidate;
        end
    end
    requested=start(k)+x.PermitMs(k,:);
    grant(k,:)=requested;
    if k>1, grant(k,:)=max(requested,release(k-1,:)); end
    wait(k,:)=grant(k,:)-requested;
    % Only vary visibility of the completed receipt, never the fence or guard.
    hold=min(x.SeenMs(k,:),x.DrainMs(k,:)+receiptCapMs);
    release(k,:)=grant(k,:)+hold;
    % Conservatively delay the pair by the larger of the two lane waits.
    response=x.ResponseMs(k)+max(wait(k,:));
    valid(k)=all(x.Received(k,:)) && response<=x.TimeoutMs;
    if valid(k), finish(k)=start(k)+response;
    else, finish(k)=start(k)+x.TimeoutMs; end
end
r=table(x.Sequence,start,finish,inFlight,source,age,grant,release,wait,valid, ...
    'VariableNames',{'Sequence','StartMs','FinishMs','InFlight','SourceSequence', ...
    'AgeMs','GrantMs','ReleaseMs','WaitMs','PairValid'});
end
