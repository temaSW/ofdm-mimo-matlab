function result=ofdmRSMACalibrate256(opt)
%OFDMRSMACALIBRATE256 Estimate the DATA 256 transport waterfall in AWGN.
% Independent probe, fit and validation draws for every wire MCS.
arguments
    opt.Indices (1,:) double {mustBeInteger,mustBeNonempty,mustBeInRange(opt.Indices,0,31)}=0:31
    opt.Seed (1,1) double {mustBeInteger,mustBeInRange(opt.Seed,0,4294967295)}=2561225
    opt.Blocks (1,7) double {mustBeInteger,mustBePositive}=[64 80 128 144 160 192 192]
    opt.ValidationBlocks (1,3) double {mustBeInteger,mustBePositive}=[160 160 320]
    opt.SaveResults (1,1) logical=false
end
assert(numel(unique(opt.Indices))==numel(opt.Indices),'sdr:ofdm:BLERGrid','Duplicate MCS.');
c=rmfield(opt,'SaveResults');
c.Name="rsma_bler256"; c.Mode="simulation"; c.Tones=48; c.Symbols=256;
c.Scramble=true; c.ComputeThreads=1;
c.FitLevels=[.75 .4 .16 .07 .025 .006 .0004];
c.ValidationLevels=[.1 .01 .001];
result=sdr.runExperiment(@sweep,c,SaveResults=opt.SaveResults);
if opt.SaveResults, fprintf('Saved %s\n',result.artifactPath); end
end

function out=sweep(c)
guard=sdr.ofdm.muFastComputeGuard(struct('Fast',c)); %#ok<NASGU>
t=sdr.ofdm.rsmaMCS32();
n=numel(c.Indices); points=cell(n,1);
db=zeros(n,numel(t.BLER)); shape=zeros(n,2); counts=zeros(n,2);
for k=1:n
    id=c.Indices(k); i=id+1;
    p=sdr.ofdm.rsmaNRPlan(c.Tones*c.Symbols,t.M(i),t.R(i));
    counts(k,:)=[p.TransportBits p.Info.C];
    seed=mod(c.Seed+1000*id,2^32);
    stream=RandStream('mt19937ar','Seed',seed);
    bits=rand(stream,p.TransportBits,1)>.5;
    x=sdr.ofdm.rsmaNREncode(bits,p,c.Scramble);
    [d,valid]=sdr.ofdm.rsmaNRDecode(reshape(x,c.Tones,[]),1e5*ones(c.Tones,1),p,c.Scramble);
    assert(valid && isequal(d,bits),'sdr:ofdm:BLERSanity','Noiseless round trip failed.');
    % Locate the transition. DATA 32 only centers the broad initial bracket.
    left=t.SNRdB(i,1)-3; right=left+6;
    probe=zeros(6,6);
    for j=1:6
        mid=(left+right)/2;
        probe(j,:)=sample(p,c,seed+j,mid,8);
        if probe(j,3)>=4, left=mid; else, right=mid; end
    end
    scale=.16; center=(left+right)/2-scale*quantileZ(.5,p.Info.C);
    guide=center+scale*quantileZ([.8 .3 .08],p.Info.C);
    for j=1:numel(guide)
        probe(end+1,:)=sample(p,c,seed+10+j,guide(j),24); %#ok<AGROW>
    end
    pilot=estimate(probe,p.Info.C,[center scale]);
    % Bound the pilot slope only. The final fit uses fresh, fixed batches.
    spread=max(.07,min(.4,pilot(2)));
    z0=quantileZ(.5,p.Info.C);
    grid=pilot(1)+pilot(2)*z0+spread*(quantileZ(c.FitLevels,p.Info.C)-z0);
    fprintf('MCS %d pilot: %.3f ... %.3f dB (%d CB)\n',id,grid(1),grid(end),p.Info.C);
    fit=zeros(numel(grid),6);
    for j=1:numel(grid)
        fit(j,:)=sample(p,c,seed+100+j,grid(j),c.Blocks(j));
    end
    shape(k,:)=estimate(fit,p.Info.C,pilot);
    db(k,:)=shape(k,1)+shape(k,2)*quantileZ(t.BLER,p.Info.C);
    assert(all(diff(db(k,:))>0) && all(isfinite(db(k,:))) && ...
        db(k,1)>=grid(1) && db(k,1)<=grid(end),'sdr:ofdm:BLERFit','Unresolved waterfall.');
    % These independent outcomes never enter the fitted curve.
    check=zeros(numel(c.ValidationLevels),6);
    for j=1:numel(c.ValidationLevels)
        check(j,:)=sample(p,c,seed+200+j,db(k,t.BLER==c.ValidationLevels(j)),c.ValidationBlocks(j));
    end
    a=[probe;fit;check];
    stage=[repmat("probe",size(probe,1),1);repmat("fit",size(fit,1),1); ...
        repmat("check",size(check,1),1)];
    v=array2table(a,'VariableNames',{'EsN0dB','Blocks','Errors','Undetected','Seconds','Seed'});
    v.MCS=repmat(id,height(v),1); v.Stage=stage;
    v.BLER=v.Errors./v.Blocks;
    z=1.959963984540054;
    center=(v.Errors+z^2/2)./(v.Blocks+z^2);
    span=z*sqrt(v.Errors.*(1-v.BLER)+z^2/4)./(v.Blocks+z^2);
    v.Lower95=max(0,center-span); v.Upper95=min(1,center+span);
    v.FittedBLER=probability(v.EsN0dB,shape(k,:),p.Info.C);
    points{k}=v;
    fprintf('MCS %d: %.3f .. %.3f dB, check %d %d %d errors, %.1f seconds\n', ...
        id,db(k,1),db(k,end),check(:,3),sum(v.Seconds));
end
ix=c.Indices(:)+1;
out.Points=vertcat(points{:});
out.Levels=t.BLER;
out.metrics=table(ix-1,reshape(t.M(ix),[],1),reshape(t.R(ix),[],1),counts(:,1), ...
    counts(:,2),shape(:,1),shape(:,2),db,'VariableNames', ...
    {'MCS','M','R','TransportBits','CodeBlocks','LocationdB','ScaledB','SNRdB'});
end

function a=sample(plan,c,seed,db,n)
seed=mod(seed,2^32);
[e,u,seconds]=sdr.ofdm.rsmaAWGNPoint(plan,c.Scramble,c.Tones,seed,db,n);
a=[db n e u seconds seed];
end

function z=quantileZ(bler,count)
% Working model for TB success: Phi((EsN0dB-location)/scale)^count.
z=sqrt(2)*erfcinv(-2*expm1(log1p(-bler)/count));
end

function p=probability(x,b,count)
p=-expm1(count*log1p(-.5*erfc((x-b(1))/(sqrt(2)*b(2)))));
end

function b=estimate(a,count,initial)
% Binomial likelihood of the full TB outcomes, including zero-error points.
loss=@(v)deviance(a,probability(a(:,1),[v(1) exp(v(2))],count));
v=fminsearch(loss,[initial(1) log(initial(2))], ...
    optimset('Display','off','TolX',1e-8,'TolFun',1e-8));
b=[v(1) exp(v(2))];
end

function y=deviance(a,p)
p=min(1-eps,max(eps,p));
y=-sum(a(:,3).*log(p)+(a(:,2)-a(:,3)).*log1p(-p));
end
