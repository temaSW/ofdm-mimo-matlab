function out=ofdmRSMAFDMABench(c,opt)
%OFDMRSMAFDMABENCH Offline FDMA uplink and previous-DATA acknowledgements.
% Durations are explicit model assumptions. Host timings do not drive slots.
arguments
    c (1,1) struct=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(CycleIntervalSeconds=.05))
    opt.Cycles (1,1) double {mustBeInteger,mustBePositive}=6
    opt.ULCFOHz (1,2) double {mustBeFinite,mustBeReal}=[950 -1350]
    opt.ULGainDB (1,2) double {mustBeFinite,mustBeReal}=[0 -9]
    opt.ULChannel (2,2) double {mustBeFinite}=[1 .35j;-.45j 1]
    opt.ULDelaySamples (1,2) double {mustBeInteger,mustBeNonnegative}=[37 452]
    opt.ULNoiseRMS (1,1) double {mustBeNonnegative,mustBeFinite}=0.001
    opt.ReportSeconds (1,2) double {mustBeNonnegative,mustBeFinite}=[.005 .006]
    opt.DecodeSeconds (1,2) double {mustBeNonnegative,mustBeFinite}=[.018 .018]
    opt.TransportSeconds (1,1) double {mustBeNonnegative,mustBeFinite}=0
    opt.BSReserveSeconds (1,1) double {mustBeNonnegative,mustBeFinite}=.015
    opt.DropUL (:,2) logical=false(0,2)
    opt.Pipeline table=table()
end
assert(c.Mode=="simulation",'sdr:ofdm:RSMAFDMAModel','Simulation only.');
original=c;
sdr.ofdm.rsmaLiveValidate(c);
link=sdr.ofdm.rsmaFDMALink(c); fs=c.SampleRateHz; p=c.RSMA;
N=opt.Cycles; period=c.Fast.CycleStartIntervalSeconds; first=c.Fast.Sequence;
validateattributes(p.DelaySamples,{'double'},{'size',[1 2],'integer','nonnegative','<=',4096});
validateattributes(p.ChannelTaps,{'double'},{'size',[NaN 2 2],'nonempty','finite'});
assert(size(p.ChannelTaps,1)<=c.CyclicPrefix+1 && link.Layout.WireVersion==8 && fs==1e6 && c.Nfft==64 && N<=c.Fast.MaxCycles ...
    && first+2*(N-1)<32768 && (isempty(opt.DropUL) || size(opt.DropUL,1)==N), ...
    'sdr:ofdm:RSMAFDMA','Expected bounded v8 simulation and one drop row per cycle.');
slot=round(fs*period); cutoff=slot-ceil(fs*opt.BSReserveSeconds);
assert(cutoff>0 && slot<=fs,'sdr:ofdm:RSMAFDMA','Invalid receive window.');
prefix=link.Prefix; head=link.Head;
control=link.Control; centers=link.CentersHz; h=link.Filter;
t=(0:slot-1)'/fs;
mix=exp(2j*pi*t*centers);
stream=RandStream('mt19937ar','Seed',c.Seed);
prev=[]; pending={[],[]}; noise=p.NoiseVariance+zeros(1,2);
seq=first+2*(0:N-1)'; boot=false(N,1); source=nan(N,1); age=source;
local=false(N,2); received=false(N,2); ackSeq=nan(N,2);
states=nan(N,2,2); active=false(N,3); ready=nan(N,2); cfo=ready;
host=zeros(N,6); overlap=zeros(N,1); consumed=zeros(N,1); late=false(N,2); branch=zeros(N,2);
startsBS=(0:N-1)'*period;
pipeline=~isempty(opt.Pipeline);
if pipeline
    plan=opt.Pipeline;
    assert(height(plan)==N && all(diff(plan.Sequence)==2) && ...
        all(diff(plan.StartMs)>=1000*period-1e-8) && all(plan.FinishMs>plan.StartMs), ...
        'sdr:ofdm:PipelinePlan','Expected ordered timing rows for all DATA.');
    startsBS=plan.StartMs/1000; history=cell(N,1);
end
for k=1:N
    now=startsBS(k); c.Fast.Sequence=seq(k); c.RSMA.Sequence=seq(k);
    clock=tic;
    bs=sdr.ofdm.RSMAEngine(c,0);
    if pipeline
        % Replay independent IQ slots but expose only completed CSI to DATA.
        j=find(plan.Sequence==plan.SourceSequence(k));
        if isnan(plan.SourceSequence(k))
            bs.begin(now);
        else
            assert(isscalar(j) && j<k && plan.PairValid(j) && plan.FinishMs(j)<=plan.StartMs(k), ...
                'sdr:ofdm:PipelineSource','CSI is not available at this start.');
            bs.begin(now,history{j},k-j);
        end
    else
        bs.begin(now,prev);
    end
    wave=bs.takeTX();
    host(k,1)=toc(clock);
    boot(k)=bs.Current.Bootstrap; source(k)=bs.Current.CSISourceSequence;
    age(k)=bs.Current.Age; active(k,:)=bs.Current.Active;
    rx=opt.ULNoiseRMS*[awgnIQ(stream,slot) awgnIQ(stream,slot)];
    dl=cell(1,2); acquired=cell(1,2); starts=nan(1,2); ends=starts;
    for u=1:2
        y=filter(p.ChannelTaps(:,u,1),1,wave(:,1))+filter(p.ChannelTaps(:,u,2),1,wave(:,2));
        y=[zeros(p.DelaySamples(u),1);y];
        y=y.*exp(2j*pi*p.CFOHz(u)*(0:numel(y)-1)'/fs);
        y=y+sqrt(noise(u))*c.Radio.RMSAmplitude*awgnIQ(stream,numel(y));
        if p.CorruptDATA(u), y(prefix+p.DelaySamples(u)+1:end)=0; end
        dl{u}=y;
        clock=tic;
        [burst,acquired{u}]=sdr.ofdm.rsmaFDMAReport(y,c,u,pending{u},link);
        if isempty(burst), continue; end
        host(k,1+u)=toc(clock);
        offset=head+ceil(fs*(opt.ReportSeconds(u)+opt.TransportSeconds))+opt.ULDelaySamples(u);
        last=offset+numel(burst);
        ready(k,u)=(last+numel(h)-1)/fs;
        late(k,u)=ready(k,u)>cutoff/fs;
        if any(p.DropUL(:,u)) || (~isempty(opt.DropUL) && opt.DropUL(k,u)), continue; end
        % An overrun cannot spill into a new slot. Keep late IQ inside this slot.
        if last>slot, continue; end
        ix=offset+1:last; starts(u)=offset; ends(u)=last;
        signal=10^(opt.ULGainDB(u)/20)*burst.*mix(ix,u).*exp(2j*pi*opt.ULCFOHz(u)*t(ix));
        rx(ix,:)=rx(ix,:)+signal*opt.ULChannel(u,:);
    end
    if all(isfinite(starts)), overlap(k)=max(0,min(ends)-max(starts)); end
    % Neither UE has decoded the current payload when the reports are built.
    pending={[],[]};
    for u=1:2
        clock=tic;
        d=sdr.ofdm.rsmaFDMAComplete(dl{u},c,u,link,acquired{u});
        host(k,3+u)=toc(clock);
        if ~d.HeaderValid || d.Sequence~=seq(k), continue; end
        local(k,u)=d.Valid;
        if d.EndSample/fs+opt.DecodeSeconds(u)>period+head/fs, continue; end
        pending{u}=sdr.ofdm.rsmaStatus(d,u); pending{u}.Sequence=seq(k);
    end
    clock=tic;
    [in,cfo(k,:),branch(k,:),consumed(k)]=sdr.ofdm.rsmaFDMAReceive(rx(1:cutoff,:),c,control,centers,h);
    reports=cell(1,2);
    for u=1:2
        r=in{u};
        if isempty(r), continue; end
        if isfinite(r.StatusSequence)
            if k==1 || r.StatusSequence~=seq(k-1) || ~isequal(r.State>0,active(k-1,[1 u+1])), continue; end
            ackSeq(k,u)=r.StatusSequence; states(k-1,u,:)=r.State;
        end
        reports{u}=struct('H',r.H,'Noise',r.Noise);
        received(k,u)=true;
    end
    prev=struct('Token',c.Fast.SessionToken,'Sequence',seq(k),'Seconds',now, ...
        'Complete',all(received(k,:)),'NextCSI',{reports});
    if pipeline, history{k}=prev; end
    host(k,6)=toc(clock);
end
% An idealized parallel path, excluding queueing and full UE decode.
arrival=ready-opt.ReportSeconds+host(:,2:3);
path=max(consumed/fs,max(arrival,[],2))+host(:,6)+[host(2:end,1);NaN];
path(~all(received,2))=NaN;
out=struct('HardwareUsed',false,'Config',original,'Options',opt,'CentersHz',centers, ...
    'StartSeconds',startsBS,'Sequence',seq,'Bootstrap',boot,'SourceSequence',source, ...
    'AgeSeconds',age,'LocalValid',local,'CSIReceived',received,'StatusSequence',ackSeq, ...
    'StateByDATA',states,'Active',active,'OverlapSamples',overlap,'CFOHz',cfo, ...
    'Late',late,'ReadySeconds',ready,'CutoffSeconds',cutoff/fs,'PrefixSamples',prefix, ...
    'HostSeconds',host,'HostColumns',["BSData","Early1","Early2","Full1","Full2","BSFeedback"], ...
    'ConsumedSamples',consumed,'Branch',branch,'ProjectedSeconds',path,'LastIQ',rx,'LastReports',{reports});
end

function y=awgnIQ(stream,n)
y=complex(randn(stream,n,1),randn(stream,n,1))/sqrt(2);
end
