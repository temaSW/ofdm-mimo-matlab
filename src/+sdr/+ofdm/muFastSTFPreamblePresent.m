function [present,start,state,probe]=muFastSTFPreamblePresent(iq,cfg,state,removed)
%MUFASTSTFPREAMBLEPRESENT STF acquisition and local paired LTF gate.
% Unlike the legacy LTF-only gate, this detector requires retained STF samples.
% Reset state after an RX discontinuity. A partial STF shorter than lag+window
% is not sufficient; there is deliberately no full-window LTF fallback.
% CFO acquisition is modulo Fs/lag, with a second boundary hypothesis only
% when the STF estimate approaches that ambiguity boundary.
if nargin<3, state=[]; end
if nargin<4, removed=0; end
% Optional per-scan peaks and completed LTF misses. Never count a deferred
% check as a rejection, even if the current partial window missed the pair.
if nargout>3, probe=[NaN NaN 0]; end
ref=sdr.ofdm.training(cfg); n=cfg.Nfft; lag=cfg.ShortPeriod;
width=6*lag;
key={ref.Long,cfg.SampleRateHz,lag,numel(ref.Short),cfg.LongPrefix, ...
    cfg.DetectionThreshold,cfg.TrainingThreshold,width};
reset=isempty(state) || ~isstruct(state) || ~isfield(state,'STFKey') ...
    || ~isequaln(state.STFKey,key) || size(state.Confirmed,2)~=3 || removed>state.InputSamples ...
    || numel(iq)<state.InputSamples-removed;
if reset
    state=struct('STFKey',{key},'InputSamples',0,'ScanSample',1, ...
        'Armed',true,'Pending',zeros(0,3),'Confirmed',zeros(0,3), ...
        'LastScanSamples',0,'LastCandidateCount',0,'LastCWRejectedCount',0,'LastLTFChecks',0, ...
        'LastCFOHz',NaN);
elseif removed>0
    state.ScanSample=max(1,state.ScanSample-removed);
    state.Pending(:,1)=state.Pending(:,1)-removed;
    state.Pending(:,3)=state.Pending(:,3)-removed;
    state.Confirmed(:,1)=state.Confirmed(:,1)-removed;
    state.Confirmed=state.Confirmed(state.Confirmed(:,1)>=1,:);
end
present=false; start=1; state.LastScanSamples=0;
state.LastCandidateCount=0; state.LastCWRejectedCount=0; state.LastLTFChecks=0;
first=state.ScanSample; last=numel(iq)-lag-width+1;
if first<=last
    values=iq(first:end);
    a=values(1:end-lag); b=values(lag+1:end);
    products=[0;cumsum(conj(a).*b)];
    powerA=[0;cumsum(abs(a).^2)]; powerB=[0;cumsum(abs(b).^2)];
    correlation=products(width+1:end)-products(1:end-width);
    energyA=powerA(width+1:end)-powerA(1:end-width);
    energyB=powerB(width+1:end)-powerB(1:end-width);
    % The epsilon floor matches receive's normalized STF acquisition metric.
    metric=abs(correlation).^2./max(energyA.*energyB,eps);
    if nargout>3, probe(1)=max(metric); end
    % Use receive/MIMO acquisition criteria, not repeated low-threshold hits.
    % Lag-one versus lag-period coherence distinguishes a narrow tone from
    % the broad multicarrier STF, independent of the tone's frequency.
    high=metric>cfg.DetectionThreshold;
    good=false(size(metric)); release=metric<.8*cfg.DetectionThreshold;
    if any(high)
        q=[0;cumsum(conj(values(1:end-1)).*values(2:end))];
        one=q(width:end-lag)-q(1:end-width-lag+1);
        power=abs(values).^2;
        oneFirst=max(0,energyA-power(width:end-lag));
        oneSecond=max(0,energyA-power(1:end-width-lag+1));
        coherence=abs(one).^2./max(oneFirst.*oneSecond,eps);
        good=high & coherence<.8*metric;
        release=release | coherence>.9*metric;
        rejected=high & ~good;
        state.LastCWRejectedCount=sum(diff([false;rejected])==1);
    end
    % One candidate per armed interval. Hysteresis survives append/trim and
    % does not schedule LTF checks at every sample of a sustained plateau.
    positions=find(good); resets=cumsum(release);
    if ~isempty(positions)
        groups=resets(positions); take=[true;diff(groups)>0];
        if ~state.Armed && groups(1)==0, take(1)=false; end
        positions=positions(take);
    end
    lastGood=find(good,1,'last'); lastRelease=find(release,1,'last');
    if ~isempty(lastRelease) && (isempty(lastGood) || lastRelease>lastGood)
        state.Armed=true;
    elseif ~isempty(lastGood)
        state.Armed=false;
    end
    for local=reshape(positions,1,[])
        stop=min(numel(metric),local+width-1);
        localMetric=metric(local:stop); localMetric(~good(local:stop))=-Inf;
        [~,bestLocal]=max(localMetric); phaseIndex=local+bestLocal-1;
        cfo=angle(correlation(phaseIndex))*cfg.SampleRateHz/(2*pi*lag);
        state.Pending(end+1,:)=[local+first-1 cfo 0];
        state.LastCandidateCount=state.LastCandidateCount+1;
    end
    state.ScanSample=last+1; state.LastScanSamples=last-first+1;
end
state.InputSamples=numel(iq);
keep=true(size(state.Pending,1),1);
for index=1:size(state.Pending,1)
    candidate=state.Pending(index,1); cfo=state.Pending(index,2);
    if state.Pending(index,3)==numel(iq), continue; end
    state.Pending(index,3)=numel(iq);
    lo=max(1,candidate+4*lag);
    fullHi=candidate+width+lag+numel(ref.Short)+cfg.LongPrefix;
    hi=min(fullHi,numel(iq)-2*n+1);
    if hi>=lo
        hypotheses=cfo;
        ambiguity=cfg.SampleRateHz/lag;
        if abs(cfo)>.8*ambiguity/2
            hypotheses=[cfo cfo-sign(cfo)*ambiguity];
        end
        for frequency=hypotheses
            [best,relative]=sdr.ofdm.matchLongPair(iq(lo:hi+2*n-1),ref.Long,frequency,cfg.SampleRateHz);
            state.LastLTFChecks=state.LastLTFChecks+1;
            if nargout>3 && (isnan(probe(2)) || best>probe(2)), probe(2)=best; end
            if best>=cfg.TrainingThreshold
                longStart=lo+relative-1;
                % Keep the winning hypothesis with its LTF through append/trim.
                state.Confirmed(end+1,:)=[longStart frequency best];
                state.LastCFOHz=frequency; keep(index)=false;
                break;
            end
        end
    end
    if numel(iq)>=fullHi+2*n-1
        if nargout>3 && keep(index), probe(3)=probe(3)+1; end
        keep(index)=false;
    end
end
state.Pending=state.Pending(keep,:);
if isempty(state.Confirmed), return; end
[~,firstHit]=unique(state.Confirmed(:,1));
state.Confirmed=state.Confirmed(firstHit,:);
present=true;
% Keep the complete STF, including uncertainty of the forward-looking gate.
start=max(1,state.Confirmed(1,1)-numel(ref.Short)-cfg.LongPrefix-2*n);
end
