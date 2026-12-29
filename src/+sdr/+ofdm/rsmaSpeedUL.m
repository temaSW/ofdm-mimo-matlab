function rsmaSpeedUL(folder)
%RSMASPEEDUL Concurrent BS feedback receiver. Merge two ordered, possibly sparse streams.
s=load(fullfile(folder,'job.mat')); c=s.cfg;
assert(c.Mode=="simulation" && c.Fast.SpeedBench && c.Fast.SpeedConcurrentUL);
compute=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
link=sdr.ofdm.rsmaFDMALink(c);
grouped=isfield(c.Fast,'FeedbackEvery') && c.Fast.FeedbackEvery>1;
designTicks=nan(s.n,2); designs=cell(s.n,1);
if grouped
    plans=sdr.ofdm.NativeIQMailbox(fullfile(folder,'plans.bin'),s.planRing,"tx",FastMapping=true);
end
rings=cell(1,2);
for u=1:2
    rings{u}=sdr.ofdm.NativeIQMailbox(fullfile(s.folders(u),'ul.bin'),s.ulRing, ...
        "tx",Role="consumer",FastMapping=true);
end
reports=cell(s.n,2); ticks=nan(s.n,2);
head=nan(1,2); waves=cell(1,2); seen=zeros(1,2); last=0; csiState=[];
timer=tic;
sdr.ofdm.viewerMailbox("write",fullfile(folder,'ready.mat'),true);
while true
    assert(toc(timer)<300 && ~isfile(fullfile(folder,'stop.mat')), ...
        'sdr:ofdm:SpeedTimeout','UL stopped or timed out.');
    for u=find(isnan(head))
        [iq,m]=rings{u}.read();
        if isempty(iq)
            total=sdr.ofdm.viewerMailbox("read",fullfile(s.folders(u),'sent.mat'));
            if ~isempty(total) && total==seen(u), head(u)=Inf; end
        else
            seen(u)=seen(u)+1;
            assert(m.Index>last && m.Index<=s.n && m.IPCSequence==seen(u));
            head(u)=m.Index; waves{u}=iq;
        end
    end
    if any(isnan(head)), pause(.001); continue; end
    k=min(head);
    if isinf(k), break; end
    mask=head==k; input=waves; input(~mask)={[]};
    [reports(k,:),ticks(k,:)]=sdr.ofdm.rsmaSpeedULFrame(c,link,c.Fast.Sequence+2*(k-1),input);
    if grouped && all(mask)
        % The generator never waits for a new design. Only use matching decoded CSI.
        pair=reports(k,:);
        designTicks(k,1)=double(System.Diagnostics.Stopwatch.GetTimestamp());
        [candidate,csiState]=sdr.ofdm.rsmaFeedbackDesign(pair,c.RSMA,pair{1}.Sequence,csiState);
        designTicks(k,2)=double(System.Diagnostics.Stopwatch.GetTimestamp());
        if candidate.Transmit
            designs{k}=struct('Weights',candidate.Weights,'MCS',candidate.MCS);
            data=[candidate.Weights(:);candidate.MCS(:);ticks(k,2)];
            assert(plans.writeBlock(data,k,designTicks(k,2)/double(System.Diagnostics.Stopwatch.Frequency),false), ...
                'sdr:ofdm:SpeedPlans','Design ring full.');
        end
    end
    head(mask)=NaN; last=k;
    if k==s.warm
        sdr.ofdm.viewerMailbox("write",fullfile(folder,'warm.mat'),true);
    end
end
stats=cellfun(@(x)x.stats(),rings);
assert(all([stats.RejectedBlocks]==0 & [stats.Depth]==0) && isequal([stats.ConsumedBlocks],seen));
save(fullfile(folder,'received.mat'),'reports','ticks','stats','designTicks','designs');
end
