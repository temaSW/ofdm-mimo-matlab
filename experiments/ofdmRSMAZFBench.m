function result=ofdmRSMAZFBench(opt)
%OFDMRSMAZFBENCH Paired DATA 256 IQ trials with imperfect CSI, no radio.
arguments
    opt.Trials (1,1) double {mustBeInteger,mustBeInRange(opt.Trials,1,1000)}=32
    opt.Seed (1,1) double {mustBeInteger,mustBeInRange(opt.Seed,0,4294967295)}=73
    opt.CompareBLER (1,1) logical=false
    opt.ComparePrivate (1,1) logical=false
    opt.BalanceCommon (1,1) logical=false
    opt.ReportIntervals (1,1) double {mustBeInteger,mustBeInRange(opt.ReportIntervals,1,6)}=2
    % Row correlation at the last report, RMS direction steps for UE1/UE2.
    opt.Cases (:,3) double {mustBeFinite,mustBeReal,mustBeNonempty,mustBeInRange(opt.Cases,0,1)}= ...
        [.45 0 0; .97 0 0; .995 0 0; .926 .01 .01; .90 .04 .04; ...
         .97 .04 .04; .97 .08 .02; .97 .02 .08; .995 .08 .08]
    opt.SaveResults (1,1) logical=false
end
assert(~(opt.CompareBLER && opt.ComparePrivate),'sdr:ofdm:RSMAComparison', ...
    'Select one paired comparison.');
c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3,GroupedData=true, ...
    IndependentBS=true,ContinuousUE=true,ComputeThreads=1,ProtectPrivate=opt.ComparePrivate, ...
    BalanceCommon=opt.BalanceCommon);
c.RSMA.NoiseVariance=[2.5e-4 1e-4];
% Pin the historical ZF experiment, including its guarded reference arm.
if ~opt.ComparePrivate, c.RSMA.Goodput.BLERSymbols=32; end
cfg=struct('Name',"rsma_zf_data256",'Mode',"simulation",'Seed',opt.Seed, ...
    'Cases',opt.Cases,'Trials',opt.Trials,'Profile',c,'CompareBLER',opt.CompareBLER, ...
    'ComparePrivate',opt.ComparePrivate,'ReportIntervals',opt.ReportIntervals);
if opt.CompareBLER, cfg.Name="rsma_bler256_iq"; end
if opt.ComparePrivate, cfg.Name="rsma_private256_iq"; end
result=sdr.runExperiment(@compare,cfg,SaveResults=opt.SaveResults);
end

function out=compare(cfg)
c=cfg.Profile;
assert(c.Mode=="simulation" && c.NumDataSymbols==256 && c.Fast.ContinuousUE);
guard=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
link=sdr.ofdm.rsmaFDMALink(c);
stream=RandStream('mt19937ar','Seed',cfg.Seed);
methods=["legacy" "joint" "guarded"];
if cfg.CompareBLER, methods=["table32" "table256"]; end
if cfg.ComparePrivate, methods=["current" "protected"]; end
n=cfg.Trials*size(cfg.Cases,1)*numel(methods);
scenario=zeros(n,1); trial=scenario; method=strings(n,1);
mcs=-ones(n,3); power=zeros(n,3); leakage=nan(n,2); forecast=leakage;
header=false(n,2); valid=header; commonCRC=header; privateCRC=header;
offered=zeros(n,2); delivered=offered;
predictedSINR=leakage; ltf=leakage; inr=leakage;
designSeconds=nan(n,1); receiveSeconds=leakage;
privateMarginDB=leakage; privateLossDB=leakage; qpskOnly=false(n,2);
commonPerUE=zeros(n,2); movedToCommon=zeros(n,2);
wireVersion=zeros(n,1);
% Generate three past increments backwards from a fixed latest channel.
% The new independent increments between the latest report and DATA are
% hidden from the transmitter. Each report period spans three DATA slots.
k=0;
for s=1:size(cfg.Cases,1)
    rho=cfg.Cases(s,1); sigma=cfg.Cases(s,2:3).';
    h=[1 0;rho sqrt(1-rho^2)]*[1 1;1 -1]/sqrt(2);
    for j=1:cfg.Trials
        % Leave room for the payload and both UE noise seeds per trial.
        c.Seed=mod(cfg.Seed+1024*((s-1)*cfg.Trials+j),2^32);
        seq=c.Fast.Sequence;
        past=cell(1,4); past{4}=h;
        for i=3:-1:1, past{i}=rotateRows(past{i+1},sigma,stream); end
        state=[];
        for i=1:3
            source=seq+6*(i-1);
            prev=feedback(c,past{i},source,stream);
            [~,state]=sdr.ofdm.rsmaFeedbackDesign(prev,c.RSMA,source,state);
        end
        source=seq+18;
        reports=feedback(c,h,source,stream);
        actual=h;
        for i=1:cfg.ReportIntervals, actual=rotateRows(actual,sigma,stream); end
        c.RSMA.Sequence=source+6*cfg.ReportIntervals;
        previous={false(0,1),false(0,1)};
        for variant=1:numel(methods)
            k=k+1; scenario(k)=s; trial(k)=j; method(k)=methods(variant);
            p=c.RSMA; history=[];
            if method(k)=="legacy"
                p.Goodput=rmfield(p.Goodput,'ZFLeakageFraction');
            elseif method(k)=="joint"
                p.Goodput.ZFLeakageFraction=[0 0];
            else
                history=state;
                if method(k)=="table256", p.Goodput.BLERSymbols=256; end
                if method(k)=="current", p.Goodput=rmfield(p.Goodput,'PrivateProtection'); end
            end
            start=tic;
            d=sdr.ofdm.rsmaFeedbackDesign(reports,p,source,history);
            designSeconds(k)=toc(start);
            assert(d.BLERSymbols==p.Goodput.BLERSymbols);
            if isfield(d,'ZFLeakageFraction'), leakage(k,:)=d.ZFLeakageFraction; end
            if ~d.Transmit, continue; end
            mcs(k,:)=d.MCS; power(k,:)=d.PowerFractions;
            forecast(k,:)=d.MessageBLER; offered(k,:)=d.UserBits;
            predictedSINR(k,:)=d.PrivateSINRdB;
            predictedSINR(k,d.MCS(2:3)<0)=NaN;
            rxCfg=c; rxCfg.RSMA=p;
            txCfg=rxCfg; txCfg.RSMA.MCS=d.MCS;
            if method(k)=="protected"
                privateMarginDB(k,:)=d.PrivateMarginDB;
                privateLossDB(k,:)=d.PrivateLossDB; qpskOnly(k,:)=d.QPSKOnly;
                % Repack the same UE queues after the BS has committed to
                % its split. Extra capacity reads new bits from the tail.
                messages=prefixes(previous,d.UserBits,c.Seed);
                [wave,tx]=sdr.ofdm.rsmaDataTransmit(txCfg,d.Weights,messages);
                movedToCommon(k,:)=max(0,min(offered(k-1,:),tx.CommonBitsPerUser)-commonPerUE(k-1,:));
            else
                [wave,tx]=sdr.ofdm.rsmaDataTransmit(txCfg,d.Weights);
                previous=tx.UserMessages;
                privateMarginDB(k,d.MCS(2:3)>=0)=p.Goodput.MarginDB(2);
            end
            commonPerUE(k,:)=tx.CommonBitsPerUser;
            wireVersion(k)=tx.Layout.WireVersion;
            assert(isequal(tx.UsefulBits,d.UsefulBits) && ...
                wireVersion(k)==9+(method(k)=="protected" && link.Layout.WireVersion==10));
            assert(isequal(cellfun(@numel,tx.UserMessages),d.UserBits));
            wave(end+1:link.DataSamples,:)=0;
            channel=c; channel.RSMA.ChannelTaps=taps(actual);
            for u=1:2
                iq=sdr.ofdm.rsmaSpeedChannel(wave,channel,u,c.RSMA.Sequence);
                start=tic;
                rx=sdr.ofdm.rsmaDataReceive(iq,rxCfg,u);
                receiveSeconds(k,u)=toc(start);
                header(k,u)=rx.HeaderValid;
                if rx.HeaderValid
                    assert(isequal(rx.MCS,d.MCS))
                    commonCRC(k,u)=rx.CommonCRCValid;
                    privateCRC(k,u)=rx.PrivateCRCValid;
                    ltf(k,u)=rx.DataLTF.SINRdB(2);
                    inr(k,u)=rx.DataLTF.MUIINRdB;
                end
                if rx.Valid
                    assert(isequal(rx.UserMessage,tx.UserMessages{u}))
                    if method(k)=="protected"
                        count=min(numel(previous{u}),commonPerUE(k,u));
                        assert(isequal(rx.UserCommonBits(1:count),previous{u}(1:count)))
                    end
                    valid(k,u)=true; delivered(k,u)=numel(rx.UserMessage);
                end
            end
        end
    end
end
assert(isequal(delivered,offered.*valid))
out.Frames=table(scenario,trial,method,mcs,power,leakage,forecast,header,commonCRC, ...
    privateCRC,valid,offered,delivered,predictedSINR,ltf,inr,designSeconds,receiveSeconds);
% An unserved UE contributes zero bits and is excluded from conditional BLER.
[group,caseID,name]=findgroups(scenario,method);
rows=numel(caseID);
served=zeros(rows,2); errors=served; bits=served; predicted=served;
commonPower=zeros(rows,1); triples=commonPower; missingHeaders=served;
for i=1:rows
    ix=group==i;
    served(i,:)=sum(offered(ix,:)>0,1);
    errors(i,:)=sum(offered(ix,:)>0 & ~valid(ix,:),1);
    bits(i,:)=mean(delivered(ix,:),1);
    predicted(i,:)=mean(forecast(ix,:),1,'omitnan');
    commonPower(i)=mean(power(ix,1));
    triples(i)=nnz(all(mcs(ix,:)>=0,2));
    missingHeaders(i,:)=sum(~header(ix,:) & any(offered(ix,:)>0,2),1);
end
out.metrics=table(caseID,name, ...
    served,errors,errors./served,predicted,bits,sum(bits,2),commonPower,triples,missingHeaders, ...
    'VariableNames',{'Case','Method','Served','Errors','MessageBLER','ForecastBLER', ...
    'UserBits','SumBits','CommonPower','ThreeStreams','HeaderErrors'});
if cfg.ComparePrivate
    out.SlotSeconds=link.DataSamples/c.SampleRateHz;
    assert(out.SlotSeconds==c.Fast.CycleStartIntervalSeconds);
    out.Frames=[out.Frames table(privateMarginDB,privateLossDB,qpskOnly,commonPerUE,movedToCommon,wireVersion)];
    out.metrics.GoodputMbps=bits/(1e6*out.SlotSeconds);
    out.Users=users(out.Frames,out.SlotSeconds,methods);
end
if cfg.CompareBLER || cfg.ComparePrivate
    out.Paired=paired(out.Frames,size(cfg.Cases,1),methods);
end
end

function messages=prefixes(previous,sizes,seed)
messages=cell(1,2);
for u=1:2
    kept=min(numel(previous{u}),sizes(u));
    tail=RandStream('mt19937ar','Seed',mod(seed+2^30+u,2^32));
    messages{u}=[previous{u}(1:kept);rand(tail,sizes(u)-kept,1)>.5];
end
end

function t=paired(f,n,methods)
% One observation is a pair of DATA frames with the same two UE channels.
% Sum both UE payloads before estimating the variance of the difference.
a=f(f.method==methods(1),:); b=f(f.method==methods(2),:);
assert(isequaln(a(:,{'scenario','trial','leakage'}),b(:,{'scenario','trial','leakage'})));
changedMCS=any(a.mcs~=b.mcs,2); changedPower=any(a.power~=b.power,2);
delta=sum(b.delivered-a.delivered,2);
same=~(changedMCS | changedPower) & all(a.offered==b.offered,2);
% A different wire version changes the header symbols and peak scaling.
identical=same;
if methods(2)=="protected", identical=same & a.wireVersion==b.wireVersion; end
assert(isequal(a.delivered(identical,:),b.delivered(identical,:)));
rows=zeros(n,7);
deltaUser=zeros(n,2); seUser=nan(n,2);
recovered=zeros(n,2); lost=zeros(n,2); switched=zeros(n,2); moved=zeros(n,2);
for k=1:n
    j=a.scenario==k; d=delta(j); se=NaN;
    du=b.delivered(j,:)-a.delivered(j,:);
    deltaUser(k,:)=mean(du,1);
    if numel(d)>1
        se=std(d)/sqrt(numel(d));
        seUser(k,:)=std(du,0,1)/sqrt(numel(d));
    end
    both=a.offered(j,:)>0 & b.offered(j,:)>0;
    recovered(k,:)=sum(both & ~a.valid(j,:) & b.valid(j,:),1);
    lost(k,:)=sum(both & a.valid(j,:) & ~b.valid(j,:),1);
    if methods(2)=="protected"
        off=a.mcs(j,2:3)>=0 & b.mcs(j,2:3)<0 & b.commonPerUE(j,:)>0;
        switched(k,:)=sum(off,1);
        moved(k,:)=sum(off.*b.movedToCommon(j,:).*b.valid(j,:),1);
    end
    rows(k,:)=[nnz(changedMCS(j)) nnz(changedPower(j)) nnz(~same(j)) ...
        nnz(d>0) nnz(d<0) mean(d) se];
end
t=array2table([(1:n).' rows],'VariableNames',{'Case','ChangedMCS','ChangedPower', ...
    'ChangedDecision','MoreBits','FewerBits','DeltaBits','PairedSEBits'});
if methods(2)=="protected"
    t.DeltaUserBits=deltaUser; t.PairedSEUserBits=seUser;
    t.Recovered=recovered; t.Lost=lost;
    t.SwitchedToCommon=switched; t.MovedBitsOnSwitch=moved;
end
end

function t=users(f,slot,methods)
% One denominator per UE for BLER, all slots (including idle) for rate.
parts=cell(1,numel(methods));
for k=1:numel(methods)
    a=f(f.method==methods(k),:);
    served=a.offered>0;
    n=sum(served,1).'; errors=sum(served & ~a.valid,1).';
    bits=sum(a.delivered,1).'; rate=bits/(1e6*slot*height(a));
    on=a.mcs(:,2:3)>=0; viaCommon=~on & a.commonPerUE>0;
    parts{k}=table(repmat(methods(k),2,1),[1;2],n,errors,errors./n,bits,rate, ...
        sum(on & a.mcs(:,2:3)>=11,1).',sum(on & a.mcs(:,2:3)>=2 & a.mcs(:,2:3)<=10,1).', ...
        sum(on & a.mcs(:,2:3)<2,1).',sum(viaCommon,1).',sum(a.qpskOnly,1).', ...
        sum(a.movedToCommon.*a.valid,1).', ...
        'VariableNames',{'Method','UE','Served','Errors','MessageBLER','DeliveredBits', ...
        'GoodputMbps','QAM16','QPSK','BPSK','OnlyCommon','QPSKLimited','MovedBitsDelivered'});
end
t=vertcat(parts{:});
end

function g=rotateRows(h,sigma,stream)
% A complex perturbation in the orthogonal direction preserves row norms
% after renormalization. It has independent phase and size for each UE.
z=sigma.*complex(randn(stream,2,1),randn(stream,2,1))/sqrt(2);
g=(h+z.*conj([-h(:,2),h(:,1)]))./sqrt(1+abs(z).^2);
end

function v=taps(h)
v=complex(zeros(3,2,2));
v(1,:,:)=h; v(3,:,:)=h.*[.1j;-.08];
end

function reports=feedback(c,h,seq,stream)
% Equivalent noise of two averaged physical LTFs. Encode and decode the
% actual report bits, including CIR quantization. No UL erasures here.
c.RSMA.Sequence=seq;
H=fftshift(fft(taps(h),c.Nfft,1),1);
reports=cell(1,2);
for u=1:2
    f=reshape(H(c.ActiveCarriers+c.Nfft/2+1,u,:),[],2);
    noise=c.RSMA.NoiseVariance(u);
    f=f+sqrt(noise/4)*complex(randn(stream,size(f)),randn(stream,size(f)));
    csi=struct('H',f,'Noise',noise);
    bits=sdr.ofdm.rsmaFDMAEncode(c,u,csi,zeros(16,2));
    reports{u}=sdr.ofdm.rsmaFDMADecode(bits,c,u);
    assert(~isempty(reports{u}) && reports{u}.Sequence==seq)
end
end
