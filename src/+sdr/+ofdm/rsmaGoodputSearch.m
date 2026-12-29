function d=rsmaGoodputSearch(channel,directions,fractions,p)
%RSMAGOODPUTSEARCH Maximize expected complete user bits for fixed frame time.
target=p.Goodput.TargetBLER; tones=p.Goodput.DataPositions;
margin=p.Goodput.MarginDB;
validateattributes(margin,{'double'},{'size',[1 2],'real','finite','nonnegative'});
validateattributes(target,{'double'},{'scalar','finite','>=',.001,'<=',.1});
assert(isempty(p.PowerFractions) && numel(unique(tones))==48 && numel(tones)==48, ...
    'sdr:ofdm:RSMAAdaptive','Use the full power grid and 48 DATA tones.');
t=sdr.ofdm.rsmaGoodputTable(p.Goodput);
policy=sdr.ofdm.rsmaPrivateProtection(p.Goodput);
balanced=~isempty(policy) && policy.BalanceCommon;
% Keep wire indices intact. Older recorded configurations used the full table.
allowed=1:numel(t.M);
if isfield(p.Goodput,'MaxModulationOrder')
    limit=p.Goodput.MaxModulationOrder;
    validateattributes(limit,{'double'},{'scalar','real','finite','integer'});
    mustBeMember(limit,t.M);
    allowed=find(t.M<=limit);
end
privateMax=31;
if isfield(p.Goodput,'MaxPrivateMCS')
    privateMax=p.Goodput.MaxPrivateMCS;
    validateattributes(privateMax,{'double'},{'scalar','integer','>=',0,'<=',31});
end
noise=reshape(p.NoiseVariance,1,[])+zeros(1,2);
h=permute(channel(tones,:,:),[2 3 1]);
w=permute(directions(tones,:,:),[2 3 1]);
gain=abs(pagemtimes(h,w)).^2;
if ~isempty(policy)
    % Nominal unit-power ZF SNR before applying direction uncertainty.
    unitSNR=[mean(gain(1,2,:)) mean(gain(2,3,:))]./noise;
end
a=reshape(channel(tones,1,:),[],2); b=reshape(channel(tones,2,:),[],2);
rho=abs(sum(conj(a).*b,2))./(vecnorm(a,2,2).*vecnorm(b,2,2));
rho(rho>1)=1;
guarded=isfield(p.Goodput,'ZFLeakageFraction');
commonGain=gain;
privateLimit=31;
if guarded
    leakage=p.Goodput.ZFLeakageFraction;
    validateattributes(leakage,{'double'},{'size',[1 2],'real','finite','>=',0,'<=',1});
    privateLimit=privateMax;
    if any(fractions(:,2:3)>0,'all')
        [gain,commonGain]=guardZF(gain,h,reshape(rho,1,1,[]),leakage);
    end
end
n=size(fractions,1);
scores=-inf(n,1); choice=zeros(n,3); estimates=nan(n,4); snr=zeros(n,4);
privateMargin=repmat(margin(2),n,2); loss=zeros(n,2); cautious=false(n,2);
% Bound the size of the candidate matrices even on a dense power grid.
for start=1:1024:n
    ix=start:min(start+1023,n);
    power=fractions(ix,:)*p.TotalGridPower;
    s=zeros(numel(ix),4);
    for k=1:size(gain,3)
        for u=1:2
            r=power.*commonGain(u,:,k);
            s(:,u)=s(:,u)+r(:,1)./(noise(u)+r(:,2)+r(:,3));
            s(:,u+2)=s(:,u+2)+power(:,u+1)*gain(u,u+1,k)./(noise(u)+r(:,4-u));
        end
    end
    snr(ix,:)=10*log10(s/size(gain,3));
    if ~isempty(policy)
        % dB sensitivity to direction errors and residual multiuser
        % interference. Both the victim and interfering powers are known.
        ideal=power(:,2:3).*unitSNR;
        delta=10*(log10(max(ideal,realmin))-log10(max(s(:,3:4)/size(gain,3),realmin)));
        loss(ix,:)=max(0,delta);
        privateMargin(ix,:)=max(0,margin(2)+min(policy.ExtraDB, ...
            policy.LossWeight*loss(ix,:)-policy.ReliefDB));
        cautious(ix,:)=loss(ix,:)>=policy.QPSKLossDB;
    end
    db=[snr(ix,1:2)-margin(1) snr(ix,3:4)-privateMargin(ix,:)];
    [scores(ix),choice(ix,:),estimates(ix,:)]=bestMCS(db, ...
        power>0,target,t,allowed,privateLimit,cautious(ix,:),balanced);
end
common=fractions(:,1)>0; privates=sum(fractions(:,2:3)>0,2);
% If Common is feasible, turning off a private stream must still serve
% that UE. Reallocate power on the full grid, including Common-only.
if ~isempty(policy) && any(common & isfinite(scores))
    scores(~common & privates==1)=-Inf;
end
% Preserve post-selection backoff for legacy profiles and recorded sessions.
[best,i]=max(scores);
selectionScores=scores;
if ~guarded && privateMax<31
    curve=griddedInterpolant(t.SNRdB(privateMax+1,:),log(t.BLER),'linear','nearest');
    for u=1:2
        ix=find(isfinite(scores) & choice(:,u+1)>privateMax+2);
        if isempty(ix), continue; end
        choice(ix,u+1)=privateMax+2;
        estimates(ix,u+2)=exp(curve(snr(ix,u+2)-margin(2)));
        payload=[0 t.UsefulBits];
        sizes=reshape(payload(choice(ix,:)),[],3);
        scores(ix)=sum((sizes(:,1)/2+sizes(:,2:3)).*(1-estimates(ix,1:2)).*(1-estimates(ix,3:4)),2);
    end
end
% Best complete-message bits per DATA. Preserve infeasible modes as -Inf.
masks=[~common & privates==2, common & privates>0, common & privates==0, ~common & privates==1];
modeBits=-inf(1,4);
for k=1:4
    modeBits(k)=max([-Inf; scores(masks(:,k))]);
end
send=isfinite(best);
split=zeros(1,3); mcs=-ones(1,3); bler=nan(1,4); db=nan(1,4);
if send
    split=fractions(i,:); mcs=choice(i,:)-2; bler=estimates(i,:); db=snr(i,:);
else
    i=0;
end
power=split*p.TotalGridPower;
weights=directions.*reshape(sqrt(power),1,1,3);
payload=[0 t.UsefulBits]; bits=payload(mcs+2);
userBits=sdr.ofdm.rsmaCommonShares(bits,balanced)+bits(2:3);
success=(1-bler(1:2)).*(1-bler(3:4));
expected=userBits.*success; expected(userBits==0)=0;
success(userBits==0)=NaN;
% Inactive stream BLER is undefined. Its success factor above was one.
bler(~logical(split([1 1 2 3])))=NaN;
d=struct('Directions',directions,'Weights',weights,'StreamPower',power, ...
    'PowerFractions',split,'PowerSource',"csi-goodput",'Transmit',send,'MCS',mcs, ...
    'UsefulBits',bits,'UserBits',userBits,'ExpectedUserBits',expected,'ModeExpectedBits',modeBits, ...
    'MessageBLER',1-success,'CommonBLER',bler(1:2),'PrivateBLERGivenCommon',bler(3:4), ...
    'CommonSINRdB',db(1:2),'PrivateSINRdB',db(3:4),'MarginDB',margin,'BLERSymbols',t.BLERSymbols, ...
    'Rates',sdr.ofdm.rsmaRates(channel,weights,noise), ...
    'Search',struct('PowerFractions',fractions,'ExpectedBits',scores,'SelectionBits',selectionScores,'BestIndex',i));
d.ChannelCorrelation=median(rho);
d.ZFLossDB=-10*log10(mean(1-rho.^2));
if ~isempty(policy)
    d.PrivateMarginDB=nan(1,2); d.PrivateLossDB=nan(1,2); d.QPSKOnly=false(1,2);
    if send
        on=split(2:3)>0;
        d.PrivateMarginDB(on)=privateMargin(i,on);
        d.PrivateLossDB(on)=loss(i,on);
        d.QPSKOnly=on & cautious(i,:);
    end
end
if guarded
    d.ZFLeakageFraction=leakage;
    d.PredictedMUIPower=[power(3)*mean(gain(1,3,:)),power(2)*mean(gain(2,2,:))];
end
end

function [gain,commonGain]=guardZF(gain,h,rho,leakage)
% In 2x2 ZF the normalized own-beam projection is sqrt(1-rho^2).
% Rotate the CSI row by sin(theta)=sqrt(leakage). Use the smaller own
% projection for private decoding and the larger one as common interference.
% All gains are per unit stream power, before applying each candidate split.
commonGain=gain;
for u=1:2
    q=leakage(u); own=u+1; other=4-u;
    energy=sum(abs(h(u,:,:)).^2,2);
    projection=sqrt(gain(u,own,:));
    delta=sqrt(q*energy).*rho;
    gain(u,own,:)=max(0,sqrt(1-q)*projection-delta).^2;
    upper=(sqrt(1-q)*projection+delta).^2;
    upper(rho.^2<=q)=energy(rho.^2<=q);
    commonGain(u,own,:)=max(commonGain(u,own,:),upper);
    gain(u,other,:)=max(gain(u,other,:),q*energy);
    commonGain(u,other,:)=gain(u,other,:);
end
end

function [scores,choice,est]=bestMCS(db,active,target,t,allowed,privateLimit,cautious,balanced)
% Column 1 denotes an absent stream, columns 2:33 denote MCS 0:31.
n=size(db,1); errors=ones(4*n,33);
enabled=active(:,[1 1 2 3]);
errors(~enabled(:),1)=0;
% Excluded rows retain BLER 1 for both common and private choices.
for j=allowed
    x=t.SNRdB(j,:);
    use=db(:)>=x(1);
    if ~any(use), continue; end
    % Below the 10% knot no MCS is admissible. Do not extrapolate below 1e-3.
    f=griddedInterpolant(x,log(t.BLER),'linear','nearest');
    errors(use,j+1)=exp(f(db(use)));
end
scores=-inf(n,1); choice=zeros(n,3); est=nan(n,4);
possible=max(errors(1:n,:),errors(n+(1:n),:))<=target+eps;
[common,row]=find(possible.');
if isempty(row), return; end
payload=[0;t.UsefulBits(:)];
half=payload(common)/2;
utility=zeros(size(row)); indices=[common zeros(numel(row),2)];
e=zeros(numel(row),4);
e(:,1:2)=errors(row+[0 n]+(common-1)*4*n);
extra=payload(1:privateLimit+2).';
for u=1:2
    private=errors(row+(u+1)*n,1:privateLimit+2);
    q=(1-e(:,u)).*(1-private);
    value=q.*(half+extra);
    if balanced
        % With a single Private, its candidate size determines both
        % Common shares. Credit the shift at the peer's success rate.
        one=active(row,u+1) & ~active(row,4-u);
        if any(one)
            shift=min(half(one),extra/2);
            value(one,:)=value(one,:)+shift.*(1-e(one,3-u)-q(one,:));
        end
    end
    value(q<1-target-eps)=-Inf;
    risk=cautious(row,u);
    if any(risk)
        % Keep BPSK and QPSK. At the error budget, a small Private can
        % forfeit more Common bits than it contributes on success.
        value(risk,[false t.M(1:privateLimit+1)>4])=-Inf;
        atRisk=half(risk);
        if balanced, atRisk=atRisk-one(risk).*min(atRisk,extra/2); end
        reject=extra>0 & (1-target)*extra<=target*atRisk;
        safe=value(risk,:); safe(reject)=-Inf; value(risk,:)=safe;
    end
    [score,idx]=max(value,[],2);
    utility=utility+score; indices(:,u+1)=idx;
    e(:,u+2)=private((1:numel(row)).'+(idx-1)*numel(row));
end
% The private choices separate once power and common MCS are fixed.
scores=accumarray(row,utility,[n 1],@max,-Inf);
win=find(isfinite(utility) & utility==scores(row));
[rows,first]=unique(row(win),'first');
choice(rows,:)=indices(win(first),:);
est(rows,:)=e(win(first),:);
end
