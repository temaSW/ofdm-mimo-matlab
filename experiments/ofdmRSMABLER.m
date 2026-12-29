function result=ofdmRSMABLER(opt)
%OFDMRSMABLER Single-stream NR LDPC in complex AWGN. No radio or OFDM I/O.
% Example: setup; r=ofdmRSMABLER();
arguments
    opt.Orders (1,:) double {mustBeMember(opt.Orders,[2 4 16 64 256 1024])}=[2 4 16 64 256 1024]
    opt.RateIndices (1,:) double {mustBeInteger,mustBeInRange(opt.RateIndices,4,30)}=4:30
    opt.Seed (1,1) double {mustBeInteger,mustBeInRange(opt.Seed,0,4294967295)}=73
    opt.Blocks (1,1) double {mustBeInteger,mustBePositive}=128
    opt.StepdB (1,1) double {mustBeMember(opt.StepdB,[.1 .2 .25 .5 1])}=.2
    opt.TargetBLER (1,1) double {mustBeInRange(opt.TargetBLER,.001,.1)}=.1
    opt.Refine (1,1) logical=false
    opt.MaxExtraPoints (1,1) double {mustBeInteger,mustBeNonnegative}=0
    opt.GoalErrors (1,1) double {mustBeInteger,mustBePositive}=200
    opt.MaxBlocks (1,1) double {mustBeInteger,mustBePositive}=100000
    opt.SaveResults (1,1) logical=true
end
assert(~isempty(opt.Orders) && ~isempty(opt.RateIndices) && ...
    numel(unique(opt.Orders))==numel(opt.Orders) && numel(unique(opt.RateIndices))==numel(opt.RateIndices), ...
    'sdr:ofdm:BLERGrid','Specify nonempty, unique orders and rate indices.');
c=sdr.ofdm.rsmaLiveConfig(); c.NumDataSymbols=32;
ref=sdr.ofdm.training(c); layout=sdr.ofdm.rsmaFrameLayout(c);
cfg=opt; cfg.Mode="simulation"; cfg.Name="rsma_awgn_bler";
cfg.Tones=numel(ref.DataPositions); cfg.Symbols=c.NumDataSymbols;
cfg.Scramble=c.PayloadScrambling; cfg.IdentityBits=layout.PayloadIdentityBits;
cfg.LimitsdB=[-10 45];
result=sdr.runExperiment(@runSweep,cfg,SaveResults=opt.SaveResults);
if opt.SaveResults
    fprintf('Saved %s\n',result.artifactPath);
end
end

function out=runSweep(cfg)
[J,M]=ndgrid(cfg.RateIndices,cfg.Orders);
M=M(:); J=J(:); n=numel(M);
curves=cell(n,1);
timer=tic;
for i=1:n
    curves{i}=oneCurve(cfg,M(i),J(i));
    fprintf('Curve %d/%d M=%d R=%d/32 blocks=%d seconds=%.2f\n', ...
        i,n,M(i),J(i),curves{i}.Trials,curves{i}.Seconds);
end
elapsed=toc(timer);
curves=vertcat(curves{:});
total=sum([curves.Trials]);
out=struct('Curves',curves,'metrics',struct('Workers',1, ...
    'ComputeSeconds',elapsed,'Trials',total,'BlocksPerSecond',total/elapsed));
end

function curve=oneCurve(cfg,M,j)
started=tic;
plan=sdr.ofdm.rsmaNRPlan(cfg.Tones*cfg.Symbols,M,j/32);
% Each (M, rate, SNR, stage) has a distinct seed independent of scheduling.
base=cfg.Seed+10000*(32*log2(M)+j);
stream=RandStream('mt19937ar','Seed',mod(base,2^32));
bits=rand(stream,plan.TransportBits,1)>.5;
x=sdr.ofdm.rsmaNREncode(bits,plan,cfg.Scramble);
[d,ok]=sdr.ofdm.rsmaNRDecode(reshape(x,cfg.Tones,[]),ones(cfg.Tones,1)*1e5,plan,cfg.Scramble);
assert(ok && isequal(d,bits),'sdr:ofdm:BLERSanity','Noiseless round trip failed.');
% Independent bisection locates the waterfall. Do not mix pilot counts into BLER.
lo=round(cfg.LimitsdB(1)/cfg.StepdB); hi=round(cfg.LimitsdB(2)/cfg.StepdB);
left=lo; right=hi; probes=0;
while right-left>1
    mid=floor((left+right)/2);
    e=measure(cfg,plan,base+1000,mid*cfg.StepdB,8);
    probes=probes+8;
    if e>=4, left=mid; else, right=mid; end
end
% Visit both sides of the transition. Bound even an unresolved error floor.
points=zeros(0,5);
for direction=[-1 1]
    if direction<0, indices=left:-1:lo; else, indices=right:hi; end
    for k=indices
        snr=k*cfg.StepdB;
        [e,undetected,seconds]=measure(cfg,plan,base+2000,snr,cfg.Blocks);
        points(end+1,:)=[snr cfg.Blocks e undetected seconds]; %#ok<AGROW>
        if direction<0 && k<=left-2 && e>=.97*cfg.Blocks, break; end
        if direction>0 && k>=right+2 && e<=min(.01,cfg.TargetBLER/2)*cfg.Blocks, break; end
    end
end
points=sortrows(points,1);
fine=zeros(0,5);
if cfg.Refine
    % Independent fixed sample counts avoid stopping at a random error count.
    % Sample the estimated threshold and its two 0.1 dB neighbours.
    crossing=threshold(points,cfg.TargetBLER);
    if isfinite(crossing)
        count=min(cfg.MaxBlocks,ceil(cfg.GoalErrors/cfg.TargetBLER));
        grid=round(10*crossing)+(-1:1);
        for snr=grid(grid>=10*cfg.LimitsdB(1) & grid<=10*cfg.LimitsdB(2))/10
            [e,undetected,seconds]=measure(cfg,plan,base+3000,snr,count);
            fine(end+1,:)=[snr count e undetected seconds]; %#ok<AGROW>
        end
        % Extend only the missing side of the bracket, keeping the same seed per SNR.
        for extra=1:cfg.MaxExtraPoints
            if isfinite(threshold(fine,cfg.TargetBLER)), break; end
            if sum(fine(:,3))>cfg.TargetBLER*sum(fine(:,2))
                snr=(round(10*fine(end,1))+1)/10;
            else
                snr=(round(10*fine(1,1))-1)/10;
            end
            if snr<cfg.LimitsdB(1) || snr>cfg.LimitsdB(2), break; end
            [e,undetected,seconds]=measure(cfg,plan,base+3000,snr,count);
            fine=sortrows([fine;snr count e undetected seconds],1);
        end
    end
end
curve=struct('M',M,'Rate',j/32,'TransportBits',plan.TransportBits, ...
    'UsefulBits',plan.TransportBits-cfg.IdentityBits,'BaseGraph',plan.Info.BGN, ...
    'CodeBlocks',plan.Info.C,'Points',pointTable(points),'Fine',pointTable(fine), ...
    'ThresholdDB',threshold(points,cfg.TargetBLER),'FineThresholdDB',threshold(fine,cfg.TargetBLER), ...
    'ProbeBlocks',probes,'Trials',probes+sum(points(:,2))+sum(fine(:,2)),'Seconds',toc(started));
end

function [errors,undetected,seconds]=measure(cfg,plan,seed,snr,n)
[errors,undetected,seconds]=sdr.ofdm.rsmaAWGNPoint(plan,cfg.Scramble,cfg.Tones, ...
    mod(seed+round(10*snr)+100,2^32),snr,n);
end

function t=pointTable(a)
t=array2table(a,'VariableNames',{'EsN0dB','Blocks','Errors','Undetected','Seconds'});
n=t.Blocks; p=t.Errors./n; z=1.959963984540054;
t.BLER=p;
center=(p+z^2./(2*n))./(1+z^2./n);
span=z*sqrt(p.*(1-p)./n+z^2./(4*n.^2))./(1+z^2./n);
t.Lower95=max(0,center-span); t.Upper95=min(1,center+span);
end

function snr=threshold(a,target)
snr=NaN;
if isempty(a), return; end
p=a(:,3)./a(:,2);
% Pool adjacent violations for a nonincreasing binomial estimate.
for k=2:numel(p)
    first=k;
    while first>1 && p(first)>p(first-1)
        first=first-1;
        while first>1 && p(first)==p(first-1), first=first-1; end
        p(first:k)=sum(a(first:k,3))/sum(a(first:k,2));
    end
end
j=find(p<=target,1);
if isempty(j),return;end
if p(j)==target, snr=a(j,1); return; end
if j==1,return;end
snr=a(j-1,1)+(a(j,1)-a(j-1,1))*(p(j-1)-target)/(p(j-1)-p(j));
end
