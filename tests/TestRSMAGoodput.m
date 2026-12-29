classdef TestRSMAGoodput < matlab.unittest.TestCase
    methods (Test)
        function exactSearch(t)
            c=sdr.ofdm.rsmaGoodputConfig(); p=c.RSMA;
            p.Goodput.MaxModulationOrder=1024;
            p.PowerSearchSteps=5; p.NoiseVariance=[.004 .007];
            p.Goodput.MarginDB=[0 0];
            h=repmat(reshape([1 .57;.51 1],1,2,2),52,1,1);
            h(1:24,:,:)=.65*h(1:24,:,:);
            h(setdiff(1:52,p.Goodput.DataPositions),:,:)=100*h(setdiff(1:52,p.Goodput.DataPositions),:,:);
            d=sdr.ofdm.rsmaDesign(h,p);
            grid=d.Search.PowerFractions; t.verifySize(grid,[21 3]);
            % Exhaust all active MCS triples on a small grid, independently of the optimizer.
            a=sdr.ofdm.rsmaMCS32(); bits=[0 a.UsefulBits];
            scores=-inf(size(grid,1),1);
            for k=1:size(grid,1)
                w=d.Directions.*reshape(sqrt(grid(k,:)),1,1,3);
                r=sdr.ofdm.rsmaRates(h,w,p.NoiseVariance);
                sinr=[r.CommonSINR r.PrivateSINR];
                db=10*log10(mean(sinr(p.Goodput.DataPositions,:),1));
                ok=zeros(4,33);
                for j=1:32
                    for u=1:4
                        x=a.SNRdB(j,:);
                        if db(u)>=x(1)
                            ok(u,j+1)=1-exp(interp1(x,log(a.BLER),min(db(u),x(end))));
                        end
                    end
                end
                ok(:,1)=grid(k,[1 1 2 3])==0;
                [ic,i1,i2]=ndgrid(1:33,1:33,1:33);
                q1=ok(1,ic(:)).*ok(3,i1(:));
                q2=ok(2,ic(:)).*ok(4,i2(:));
                value=(bits(ic(:))/2+bits(i1(:))).*q1+(bits(ic(:))/2+bits(i2(:))).*q2;
                value(q1<.9-eps | q2<.9-eps)=-Inf;
                scores(k)=max(value);
            end
            t.verifyEqual(d.Search.ExpectedBits,scores,'AbsTol',1e-8);
            cOn=grid(:,1)>0; n=sum(grid(:,2:3)>0,2);
            t.verifyEqual(d.ModeExpectedBits,[max(scores(~cOn & n==2)) max(scores(cOn & n>0)) ...
                max(scores(cOn & n==0)) max(scores(~cOn & n==1))],'AbsTol',1e-8);
            t.verifyEqual(sum(d.ExpectedUserBits),max(scores),'AbsTol',1e-8);
            t.verifyEqual(d.UserBits,d.UsefulBits(1)/2+d.UsefulBits(2:3));
            t.verifyTrue(all(d.MessageBLER(d.UserBits>0)<=.1+eps));
        end

        function privateBackoffAfterPowerSearch(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            p=c.RSMA; p.NoiseVariance=1e-8;
            t.verifyEqual(p.Goodput.MaxPrivateMCS,16);
            h=repmat(reshape(eye(2),1,2,2),52,1,1);
            a=sdr.ofdm.rsmaDesign(h,p);
            t.verifyEqual(a.MCS,[-1 16 16]);
            t.verifyEqual(a.Search.ExpectedBits(a.Search.BestIndex),sum(a.ExpectedUserBits),'AbsTol',1e-8);
            t.verifyEqual(a.ModeExpectedBits(1),sum(a.ExpectedUserBits),'AbsTol',1e-8);
            t.verifyEqual(sdr.ofdm.rsmaDesign(ones(size(h)),p).MCS,[22 -1 -1]);
            p.Goodput=rmfield(p.Goodput,'MaxPrivateMCS');
            b=sdr.ofdm.rsmaDesign(h,p);
            t.verifyEqual(a.Weights,b.Weights);
            t.verifyEqual(a.Search.SelectionBits,b.Search.ExpectedBits);
            t.verifyGreaterThan(sum(b.UserBits),sum(a.UserBits));
        end

        function residualAndCorrelation(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            p=c.RSMA; q=[.0004 .0009]; p.Goodput.ZFLeakageFraction=q;
            p.NoiseVariance=[1e-4 2e-4];
            rho=.8; h=repmat(reshape([1 0;rho .6],1,2,2),52,1,1);
            beams=sdr.ofdm.rsmaDesign(h,p);
            % Hold the powers fixed to check the two SINR calculations.
            f=[.6 .25 .15];
            d=sdr.ofdm.rsmaGoodputSearch(h,beams.Directions,f,p);
            t.assertTrue(d.Transmit);
            low=(.6*sqrt(1-q)-rho*sqrt(q)).^2;
            high=(.6*sqrt(1-q)+rho*sqrt(q)).^2;
            cross=q.*f([3 2]);
            t.verifyEqual(d.PredictedMUIPower,cross,'AbsTol',1e-12);
            t.verifyEqual(d.PrivateSINRdB,10*log10(low.*f(2:3)./(p.NoiseVariance+cross)),'AbsTol',1e-10);
            t.verifyEqual(d.CommonSINRdB,10*log10(.9*f(1)./(p.NoiseVariance+cross+high.*f(2:3))),'AbsTol',1e-10);
            % An inactive interferer cannot leak into its peer.
            d=sdr.ofdm.rsmaGoodputSearch(h,beams.Directions,[.8 .2 0],p);
            t.verifyEqual(d.PredictedMUIPower,[0 .2*q(2)],'AbsTol',1e-12);
            t.verifyEqual(d.MCS(3),-1);
            t.verifyEqual(d.PowerFractions,[.8 .2 0]);
        end

        function causalCSI(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            p=c.RSMA; p.PowerSearchSteps=8;
            row=@(h)struct('H',repmat(h,52,1),'Noise',1e-4);
            a={row([1 0]),row([0 1])}; b=a;
            b{1}.H=exp(1j*(1:52)').*repmat([.96 .28j],52,1);
            b{2}.H=3j*b{2}.H;
            pilots=setdiff(1:52,p.Goodput.DataPositions);
            b{2}.H(pilots,:)=repmat([1 0],4,1);
            [d,state]=sdr.ofdm.rsmaFeedbackDesign(a,p,1,[]);
            t.verifyEqual(d.ZFLeakageFraction,p.Goodput.ZFLeakageFraction);
            [d,state]=sdr.ofdm.rsmaFeedbackDesign(b,p,7,state);
            initial=p.Goodput.ZFLeakageFraction(2);
            t.verifyEqual(d.ZFLeakageFraction,[.28^2 initial/2],'AbsTol',1e-12);
            [again,same]=sdr.ofdm.rsmaFeedbackDesign(b,p,7,state);
            t.verifyEqual(again,d); t.verifyEqual(same,state);
            [calmer,decay]=sdr.ofdm.rsmaFeedbackDesign(b,p,13,state);
            t.verifyEqual(calmer.ZFLeakageFraction,[.28^2/2 initial/4],'AbsTol',1e-12);
            jumped=sdr.ofdm.rsmaFeedbackDesign(a,p,19,decay);
            t.verifyEqual(jumped.ZFLeakageFraction,[.28^2 initial/8],'AbsTol',1e-12);
            [~,late]=sdr.ofdm.rsmaFeedbackDesign(a,p,1,state);
            t.verifyEqual(late,state);
            p.SessionToken(1)=bitxor(p.SessionToken(1),uint32(1));
            reset=sdr.ofdm.rsmaFeedbackDesign(a,p,13,state);
            t.verifyEqual(reset.ZFLeakageFraction,p.Goodput.ZFLeakageFraction);
        end

        function jointPowerAndCap(t)
            short=sdr.ofdm.rsmaFDMARadioConfig();
            t.verifyFalse(isfield(short.RSMA.Goodput,'ZFLeakageFraction'));
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            p=c.RSMA; h=repmat(reshape([1 0;.9 sqrt(.19)],1,2,2),52,1,1);
            old=p; old.Goodput=rmfield(old.Goodput,'ZFLeakageFraction');
            a=sdr.ofdm.rsmaDesign(h,old);
            joint=p; joint.Goodput.ZFLeakageFraction=[0 0];
            d=sdr.ofdm.rsmaDesign(h,joint);
            t.verifyGreaterThan(sum(d.ExpectedUserBits),sum(a.ExpectedUserBits));
            t.verifyEqual(max(d.Search.ExpectedBits),sum(d.ExpectedUserBits),'AbsTol',1e-8);
            t.verifyNotEqual(d.PowerFractions,a.PowerFractions);
            t.verifyEqual(d.Search.SelectionBits,d.Search.ExpectedBits);
            t.verifyLessThanOrEqual(d.MCS(2:3),[16 16]);
            p.Goodput.ZFLeakageFraction=[.01 .01];
            uncertain=sdr.ofdm.rsmaDesign(h,p);
            t.verifyLessThanOrEqual(uncertain.MessageBLER,[.1 .1]);
            t.verifyEqual(sum(uncertain.PowerFractions),1,'AbsTol',1e-12);
            t.verifyNotEqual(uncertain.MCS,d.MCS);
            h(:,2,1)=.997; h(:,2,2)=sqrt(1-.997^2);
            t.verifyEqual(sdr.ofdm.rsmaDesign(h,p).PowerFractions,[1 0 0]);
            t.verifyEqual(sdr.ofdm.rsmaDesign(ones(52,2,2),p).PredictedMUIPower,[0 0]);
            t.verifyFalse(sdr.ofdm.rsmaDesign(zeros(52,2,2),p).Transmit);
            c.RSMA.Goodput.ZFLeakageFraction=[1.1 0];
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'MATLAB:notLessEqual');
        end

        function pairedIQ256(t)
            before=rng;
            a=ofdmRSMAZFBench(Trials=1,Cases=[.45 0 0;.995 .08 .08]);
            t.verifyEqual(rng,before);
            b=ofdmRSMAZFBench(Trials=1,Cases=a.config.Cases);
            fields={'designSeconds','receiveSeconds'};
            t.verifyEqual(removevars(a.output.Frames,fields),removevars(b.output.Frames,fields));
            f=a.output.Frames;
            t.verifyTrue(all(f.header,'all'));
            t.verifyTrue(all(f.valid(f.scenario==1,:),'all'));
            t.verifyEqual(f.delivered,f.offered.*f.valid);
            t.verifyTrue(all(f.mcs(:,2:3)<=16,'all'));
            t.verifyTrue(all(sum(f.power,2)>1-1e-12));
            t.verifyEqual(a.output.metrics.Served,ones(6,2));
            t.verifyEqual(sum(a.output.metrics.Errors,1),sum(~f.valid,1));
            t.verifyEqual(a.output.metrics,b.output.metrics);
        end

        function longCalibration(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            t.verifyEqual(c.RSMA.Goodput.BLERSymbols,256);
            p=c.RSMA;
            b=sdr.ofdm.rsmaGoodputTable(p.Goodput);
            old=p; old.Goodput=rmfield(old.Goodput,'BLERSymbols');
            a=sdr.ofdm.rsmaGoodputTable(old.Goodput);
            t.verifyEqual(a.SNRdB,sdr.ofdm.rsmaMCS32().SNRdB);
            t.verifyEqual(a.BLERSymbols,32); t.verifyEqual(b.BLERSymbols,256);
            t.verifyEqual(a.UsefulBits,b.UsefulBits);
            t.verifyEqual(a.BLER,b.BLER); t.verifyEqual(a.M,b.M); t.verifyEqual(a.R,b.R);
            t.verifySize(b.SNRdB,[32 7]);
            t.verifyTrue(all(isfinite(b.SNRdB),'all') && all(diff(b.SNRdB,1,2)>0,'all'));
            for i=1:32
                plan=sdr.ofdm.rsmaNRPlan(48*256,b.M(i),b.R(i));
                t.verifyEqual(b.UsefulBits(i),plan.TransportBits-146);
            end
            % Common-only unit gain. Put both UEs between the two MCS 0 thresholds.
            h=ones(52,2,2)/sqrt(2);
            db=mean([a.SNRdB(1,1) b.SNRdB(1,1)]);
            p.NoiseVariance=10^(-(db+p.Goodput.MarginDB(1))/10);
            old.NoiseVariance=p.NoiseVariance;
            x=sdr.ofdm.rsmaDesign(h,old); y=sdr.ofdm.rsmaDesign(h,p);
            t.verifyNotEqual(x.Transmit,y.Transmit);
            t.verifyEqual([x.Transmit y.Transmit],db>=[a.SNRdB(1,1) b.SNRdB(1,1)]);
            old.Goodput.BLERSymbols=32;
            t.verifyEqual(sdr.ofdm.rsmaDesign(h,old),x);
            c.RSMA.Goodput.BLERSymbols=128;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:RSMACalibration');
            c=sdr.ofdm.rsmaFDMARadioConfig();
            c.RSMA.Goodput.BLERSymbols=256;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:RSMACalibration');
        end

        function pairedCurves(t)
            before=rng;
            r=ofdmRSMAZFBench(CompareBLER=true,Trials=2,Cases=[.97 .04 .04]);
            t.verifyEqual(rng,before);
            f=r.output.Frames; a=f(f.method=="table32",:); b=f(f.method=="table256",:);
            t.verifyEqual(height(a),2); t.verifyEqual(a.trial,b.trial);
            t.verifyEqual(a.leakage,b.leakage);
            t.verifyTrue(all(f.header,'all'));
            t.verifyEqual(f.delivered,f.offered.*f.valid);
            delta=sum(b.delivered-a.delivered,2);
            t.verifyEqual(r.output.Paired.DeltaBits,mean(delta));
            t.verifyEqual(r.output.Paired.PairedSEBits,std(delta)/sqrt(2),'AbsTol',1e-10);
            t.verifyEqual(r.output.Paired.ChangedDecision,nnz(any(a.mcs~=b.mcs | a.power~=b.power,2)));
        end

        function perUserProtection(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256,ProtectPrivate=true);
            p=c.RSMA; p.NoiseVariance=[1e-5 1e-5];
            p.Goodput.ZFLeakageFraction=[.002 0];
            h=repmat(reshape([1 0;.8 .6],1,2,2),52,1,1);
            w=sdr.ofdm.rsmaDesign(h,p).Directions; power=[.8 .1 .1];
            a=sdr.ofdm.rsmaGoodputSearch(h,w,power,p);
            t.verifyEqual(a.QPSKOnly,[true false]);
            t.verifyEqual(a.PrivateMarginDB,[10 5],'AbsTol',1e-10);
            t.verifyEqual(a.MCS(2:3),[10 16]);
            t.verifyEqual(a.PrivateLossDB,10*log10(.36*.1./p.NoiseVariance)-a.PrivateSINRdB, ...
                'AbsTol',1e-10);
            uncapped=p; uncapped.Goodput.PrivateProtection.QPSKLossDB=50;
            b=sdr.ofdm.rsmaGoodputSearch(h,w,power,uncapped);
            t.verifyGreaterThan(b.MCS(2),10);
            t.verifyEqual(b.PrivateMarginDB,a.PrivateMarginDB);
            p.Goodput.ZFLeakageFraction=fliplr(p.Goodput.ZFLeakageFraction);
            flip=sdr.ofdm.rsmaGoodputSearch(h(:,[2 1],:),w(:,:,[1 3 2]),power,p);
            t.verifyEqual(flip.MCS,a.MCS([1 3 2]));
            t.verifyEqual(flip.PrivateMarginDB,fliplr(a.PrivateMarginDB),'AbsTol',1e-10);
            t.verifyEqual(flip.QPSKOnly,fliplr(a.QPSKOnly));
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(ProtectPrivate=true), ...
                'sdr:ofdm:PrivateProtection');
            c.RSMA.Goodput.PrivateProtection.QPSKLossDB=NaN;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'MATLAB:expectedFinite');
        end

        function protectCommonPayload(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256,ProtectPrivate=true);
            p=c.RSMA; p.NoiseVariance=[2.5e-4 1e-4];
            p.Goodput.ZFLeakageFraction=[.0005 .008];
            h=repmat(reshape([1 0;.97 sqrt(1-.97^2)],1,2,2),52,1,1);
            w=sdr.ofdm.rsmaDesign(h,p).Directions;
            f=[.94 .04 .02;.96 .04 0;.98 .02 0];
            original=p; original.Goodput=rmfield(original.Goodput,'PrivateProtection');
            a=sdr.ofdm.rsmaGoodputSearch(h,w,f,original);
            b=sdr.ofdm.rsmaGoodputSearch(h,w,f,p);
            t.verifyEqual(a.MCS,[21 8 1]);
            t.verifyEqual(b.MCS,[21 8 -1]);
            t.verifyEqual(b.PowerFractions,[.96 .04 0]);
            t.verifyLessThan(b.UserBits(2),a.UserBits(2));
            t.verifyEqual(b.UserBits(2),b.UsefulBits(1)/2);
            t.verifyEqual(max(b.Search.ExpectedBits),sum(b.ExpectedUserBits),'AbsTol',1e-8);
            t.verifyTrue(isnan(b.PrivateMarginDB(2)));
            balanced=p; balanced.Goodput.PrivateProtection.BalanceCommon=true;
            d=sdr.ofdm.rsmaGoodputSearch(h,w,f,balanced);
            t.verifyEqual(d.MCS,b.MCS);
            t.verifyEqual(d.UserBits,repmat(sum(b.UsefulBits)/2,1,2));
            t.verifyGreaterThan(d.UserBits(2),a.UserBits(2));
            t.verifyEqual(max(d.Search.ExpectedBits),sum(d.ExpectedUserBits),'AbsTol',1e-8);
            % At a fixed margin, UE2 would use BPSK with too little extra
            % payload to cover the Common bits at risk. Isolate that test.
            p.Goodput.PrivateProtection.ReliefDB=0;
            p.Goodput.PrivateProtection.ExtraDB=0;
            p.Goodput.PrivateProtection.LossWeight=0;
            off=sdr.ofdm.rsmaGoodputSearch(h,w,f,p);
            t.verifyEqual(off.MCS(3),-1);
            t.verifyEqual(off.PowerFractions,[.96 .04 0]);
            t.verifyLessThan(off.Search.ExpectedBits(1),off.Search.ExpectedBits(2));
            t.verifyLessThanOrEqual(a.UsefulBits(3),p.Goodput.TargetBLER*a.UserBits(2));
            off=sdr.ofdm.rsmaDesign(ones(size(h)),p);
            t.verifyEqual(off.PowerFractions,[1 0 0]);
            t.verifyTrue(all(isnan(off.PrivateMarginDB)));
            t.verifyFalse(sdr.ofdm.rsmaDesign(zeros(size(h)),p).Transmit);
        end

        function balancedCommon(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256, ...
                ProtectPrivate=true,BalanceCommon=true);
            old=c; old.RSMA.Goodput=rmfield(c.RSMA.Goodput,'PrivateProtection');
            t.verifyEqual(sdr.ofdm.rsmaFrameLayout(old).WireVersion,9);
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256, ...
                BalanceCommon=true),'sdr:ofdm:PrivateProtection');
            t.verifyEqual(sdr.ofdm.rsmaCommonShares([8 0 0;8 4 2;8 4 0;8 0 12;0 2 0],true), ...
                [4 4;4 4;2 6;8 0;0 0]);
            for u=1:2
                txCfg=c; txCfg.RSMA.MCS=[10 -1 -1]; txCfg.RSMA.MCS(u+1)=6;
                w=zeros(52,2,3); w(:,1,1)=1; w(:,2,u+1)=.1;
                [wave,tx]=sdr.ofdm.rsmaDataTransmit(txCfg,w);
                t.verifyEqual(tx.Layout.WireVersion,10);
                t.verifyEqual(tx.Layout.FrameSamples,sdr.ofdm.rsmaFrameLayout(old).FrameSamples);
                t.verifyEqual(sum(tx.CommonBitsPerUser),tx.UsefulBits(1));
                t.verifyGreaterThan(tx.CommonBitsPerUser(3-u),tx.UsefulBits(1)/2);
                t.verifyEqual(cellfun(@numel,tx.UserMessages),repmat(sum(tx.UsefulBits)/2,1,2));
                iq=sum(wave,2);
                t.verifyFalse(sdr.ofdm.rsmaDataReceive(iq,old,u).HeaderValid);
                for j=1:2
                    rx=sdr.ofdm.rsmaDataReceive(iq,c,j);
                    t.assertTrue(rx.Valid);
                    t.verifyEqual(rx.UserMessage,tx.UserMessages{j});
                    t.verifyEqual(numel(rx.UserCommonBits),tx.CommonBitsPerUser(j));
                end
            end
        end

        function groupedProtection(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256, ...
                GroupedData=true,ProtectPrivate=true,BalanceCommon=true);
            c.RSMA.NoiseVariance=[2.5e-4 1e-4];
            c.RSMA.Goodput.ZFLeakageFraction=[.02 .0001];
            h=[1 0;.97 sqrt(1-.97^2)]*[1 1;1 -1]/sqrt(2);
            c.RSMA.ChannelTaps=reshape(h,1,2,2);
            o=sdr.ofdm.rsmaLiveModel(c,7);
            rows=vertcat(o.BS.CycleLog{:});
            t.verifyEqual(o.metrics.Status,[6 6]);
            t.verifyEqual(rows(2).MCS(2),-1);
            t.verifyGreaterThanOrEqual(rows(2).MCS(3),0);
            t.verifyTrue(isnan(rows(2).PrivateMarginDB(1)));
            t.verifyTrue(isfinite(rows(2).PrivateMarginDB(2)));
            for u=1:2
                % The seventh DATA does not yet have a grouped ACK.
                sizes=cellfun(@(x)numel(x.Decoded.UserMessage),o.UEs{u}.History(1:6));
                t.verifyEqual(o.metrics.UserBits(u),sum(sizes));
            end
        end

        function pairedProtection(t)
            state=rng;
            r=ofdmRSMAZFBench(ComparePrivate=true,Trials=2,Cases=[.97 0 0;.97 .02 .08], ...
                ReportIntervals=3,Seed=1451,BalanceCommon=true);
            t.verifyEqual(rng,state);
            o=r.output; f=o.Frames;
            a=f(f.method=="current",:); b=f(f.method=="protected",:);
            t.verifyEqual(a.leakage,b.leakage);
            t.verifyTrue(all(a.wireVersion==9 & b.wireVersion==10));
            t.verifyEqual(o.SlotSeconds,24576/1e6);
            t.verifyEqual(f.delivered,f.offered.*f.valid);
            t.verifyTrue(all(f.header,'all'));
            t.verifyEqual(b.movedToCommon,max(0,min(a.offered,b.commonPerUE)-a.commonPerUE));
            t.verifyGreaterThan(sum(b.movedToCommon,'all'),0);
            t.verifyEqual(o.Users.DeliveredBits,[sum(a.delivered,1) sum(b.delivered,1)].');
            t.verifyEqual(o.Users.GoodputMbps,o.Users.DeliveredBits/(4*24576),'AbsTol',1e-12);
            t.verifyEqual(o.Users.MessageBLER,o.Users.Errors./o.Users.Served);
            t.verifyEqual(o.Users.Served,o.Users.BPSK+o.Users.QPSK+o.Users.QAM16+o.Users.OnlyCommon);
            for k=1:2
                ix=a.scenario==k;
                du=b.delivered(ix,:)-a.delivered(ix,:);
                t.verifyEqual(o.Paired.DeltaUserBits(k,:),mean(du,1));
                t.verifyEqual(o.Paired.PairedSEUserBits(k,:),std(du,0,1)/sqrt(2),'AbsTol',1e-10);
            end
            t.verifyError(@()ofdmRSMAZFBench(CompareBLER=true,ComparePrivate=true), ...
                'sdr:ofdm:RSMAComparison');
        end

        function modulationLimit(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig());
            p=c.RSMA; p.NoiseVariance=1e-8;
            t.verifyEqual(p.Goodput.MaxModulationOrder,64);
            h=repmat(reshape(eye(2),1,2,2),52,1,1);
            a=sdr.ofdm.rsmaMCS32();
            for limit=[64 1024]
                p.Goodput.MaxModulationOrder=limit;
                top=find(a.M==limit,1,'last')-1;
                d=sdr.ofdm.rsmaDesign(h,p);
                t.verifyEqual(d.MCS,[-1 top top]);
                t.verifyEqual(d.UsefulBits,[0 a.UsefulBits(top+1)*[1 1]]);
                b=sdr.ofdm.rsmaDesign(ones(size(h)),p);
                t.verifyEqual(b.MCS,[top -1 -1]);
                t.verifyEqual(b.UsefulBits,[a.UsefulBits(top+1) 0 0]);
            end
            p.Goodput=rmfield(p.Goodput,'MaxModulationOrder');
            old=sdr.ofdm.rsmaDesign(h,p);
            t.verifyEqual(old.MCS,[-1 31 31]);
        end

        function channelDiagnostics(t)
            c=sdr.ofdm.rsmaGoodputConfig(); p=c.RSMA;
            h=repmat(reshape([1 0;.8 .6],1,2,2),52,1,1);
            h(setdiff(1:52,p.Goodput.DataPositions),:,:)=repmat(reshape(eye(2),1,2,2),4,1,1);
            d=sdr.ofdm.rsmaDesign(h,p);
            t.verifyEqual(d.ChannelCorrelation,.8,'AbsTol',1e-12);
            t.verifyEqual(d.ConditionNumber,3,'AbsTol',1e-12);
            t.verifyEqual(d.ZFLossDB,-10*log10(.36),'AbsTol',1e-12);
            t.verifyEqual(max(d.ModeExpectedBits),sum(d.ExpectedUserBits),'AbsTol',1e-8);
            d=sdr.ofdm.rsmaDesign(ones(52,2,2),p);
            t.verifyTrue(d.CommonOnlyFallback);
            t.verifyEqual(d.ModeExpectedBits([1 2 4]),-inf(1,3));
            t.verifyGreaterThan(d.ModeExpectedBits(3),0);
        end

        function boundaryModes(t)
            c=sdr.ofdm.rsmaGoodputConfig(); p=c.RSMA;
            p.NoiseVariance=.001; p.Goodput.MarginDB=[0 0];
            h=repmat(reshape(eye(2),1,2,2),52,1,1);
            d=sdr.ofdm.rsmaDesign(h,p);
            t.verifySize(d.Search.PowerFractions,[1326 3]);
            t.verifyEqual(d.MCS>=0,[false true true]);
            t.verifyEqual(d.MessageBLER,d.PrivateBLERGivenCommon,'AbsTol',1e-14);
            p.NoiseVariance=[.001 1000];
            d=sdr.ofdm.rsmaDesign(h,p);
            t.verifyEqual(d.PowerFractions,[0 1 0]);
            t.verifyTrue(isnan(d.MessageBLER(2)));
            t.verifyEqual(d.ExpectedUserBits(2),0);
            p.NoiseVariance=.001;
            d=sdr.ofdm.rsmaDesign(ones(52,2,2),p);
            t.verifyEqual(d.PowerFractions,[1 0 0]);
            t.verifyEqual(d.MessageBLER,d.CommonBLER,'AbsTol',1e-14);
            t.verifyEqual(sum(d.UserBits),d.UsefulBits(1));
            c.RSMA.ChannelTaps=zeros(1,2,2);
            o=sdr.ofdm.rsmaOFDMModel(c);
            t.verifyFalse(o.design.Transmit);
            t.verifyEmpty(o.txIQ);
            t.verifyEqual(o.design.Search.BestIndex,0);
            t.verifyEqual(o.metrics.UserBits,[0 0]);
        end

        function wireIndexOnly(t)
            c=sdr.ofdm.rsmaGoodputConfig(); rx=c;
            rx.RSMA=rmfield(rx.RSMA,{'ChannelTaps','ModulationOrders','NRCodeRates','PowerFractions'});
            % Both receivers must hear the header on TX1, including UE2.
            h=[1 1;1 -1];
            w=complex(zeros(52,2,3)); w(:,:,2)=.5; w(:,:,3)=repmat([.5 -.5],52,1);
            a=sdr.ofdm.rsmaMCS32();
            for j=0:15
                c.RSMA.MCS=[-1 j 31-j];
                [wave,meta]=sdr.ofdm.rsmaDataTransmit(c,w);
                t.verifyEqual(meta.Layout.Version,4);
                t.verifyEqual(numel(meta.HeaderBits),264);
                t.verifyEqual(double(meta.HeaderBits(230:232)).',[0 1 1]);
                fields=(2.^(4:-1:0))*reshape(double(meta.HeaderBits(233:247)),5,3);
                t.verifyEqual(fields,[0 j 31-j]);
                t.verifyEqual(meta.UsefulBits,[0 a.UsefulBits(j+1) a.UsefulBits(32-j)]);
                for u=1:2
                    d=sdr.ofdm.rsmaDataReceive(wave*h(u,:).',rx,u);
                    t.assertTrue(d.Valid,d.Failure);
                    t.verifyEqual(d.MCS,c.RSMA.MCS);
                    t.verifyEqual(d.UserMessage,meta.UserMessages{u});
                    t.verifyEqual(d.NRCodeRates(u+1),a.R(fields(u+1)+1));
                end
            end
            c.RSMA.MCS=[0 1 2];
            t.verifyError(@()sdr.ofdm.rsmaDataTransmit(c,w),'sdr:ofdm:RSMAMCS');
            % Re-encode the BPSK header after a one-bit change without updating its CRC.
            bad=meta.HeaderBits; bad(247)=~bad(247);
            ctl=meta.Layout.Control;
            n=ctl.NumDataSymbols*numel(meta.Layout.Reference.DataBins);
            wave(1:meta.Layout.HeaderSamples,1)=meta.TxScale* ...
                sdr.ofdm.transmit(ctl,[bad;false(n-numel(bad),1)]);
            d=sdr.ofdm.rsmaDataReceive(wave*h(1,:).',rx,1);
            t.verifyFalse(d.HeaderValid);
            t.verifyEmpty(d.UserMessage);
        end

        function completeMessageAndSIC(t)
            c=sdr.ofdm.rsmaGoodputConfig();
            c.RSMA.NoiseVariance=1e-6; c.RSMA.Goodput.MarginDB=[0 0];
            o=ofdmRSMAOFDMBench(c); d=o.design;
            t.assertTrue(all(o.tx.ActiveStreams));
            t.verifyEqual(o.tx.MCS,d.MCS);
            t.verifyEqual(o.tx.UsefulBits,d.UsefulBits);
            t.verifyEqual(d.MessageBLER,1-(1-d.CommonBLER).*(1-d.PrivateBLERGivenCommon),'AbsTol',1e-14);
            for u=1:2
                t.verifyTrue(o.decoded{u}.SIC.CommonCancelled);
                t.verifyEqual(o.decoded{u}.UserMessage,o.tx.UserMessages{u});
            end
            t.verifyEqual(o.metrics.UserBits,d.UserBits);
        end

        function dataWindowRejectsTailDistortion(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig());
            c.RSMA.MCS=[-1 26 28];
            w=complex(zeros(52,2,3)); w(:,:,2)=.5; w(:,:,3)=repmat([.5 -.5],52,1);
            [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,w);
            L=tx.Layout; t.verifyEqual(L.DataTimingBackoff,8);
            t.verifyEqual(L.FrameSamples,4096);
            iq=(wave*[1;1]).*exp(2j*pi*420*(0:size(wave,1)-1).'/c.SampleRateHz);
            clean=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.assertTrue(clean.Valid,clean.Failure);
            % Mimic a transient at the end of each precoded LTF and DATA
            % symbol. A CP-centered FFT and CFO estimator exclude it.
            last=L.HeaderSamples+(1:L.TrainingSymbols+c.NumDataSymbols)*L.Reference.SymbolLength;
            tail=last+(-7:0).';
            iq(tail)=.35*exp(1j*double(tail));
            d=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.assertTrue(d.Valid,d.Failure);
            t.verifyEqual(d.DataTimingBackoff,8);
            t.verifyEqual([d.StartSample d.EndSample],[clean.StartSample clean.EndSample]);
            t.verifyEqual(d.UserMessage,tx.UserMessages{1});
            t.verifyEqual(d.CFOHz,clean.CFOHz,'AbsTol',1e-8);
            t.verifyEqual(d.EffectiveChannel,clean.EffectiveChannel,'AbsTol',1e-10);
            c.RSMA.DataTimingBackoff=0;
            original=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.verifyTrue(original.HeaderValid);
            t.verifyFalse(original.Valid);
            c.RSMA.DataTimingBackoff=c.CyclicPrefix+1;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'MATLAB:notLessEqual');
        end

        function readinessCoversAllBlockSizes(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig());
            % Exercise the real warmup without depending on host speed.
            c.Fast.Readiness=sdr.ofdm.muFastReadinessConfig();
            c.Fast.Readiness.MaxProbes=c.Fast.Readiness.MinConsecutive;
            state=rng;
            r=sdr.ofdm.muFastReadiness(c,NowFcn=@()0);
            t.assertTrue(isfield(r,'RSMAMCSWarmup'),r.Error);
            t.verifyEqual(r.RSMAMCSWarmup.MCS,0:31);
            t.verifySize(r.RSMAMCSWarmup.Seconds,[2 32]);
            t.verifyTrue(all(isfinite(r.RSMAMCSWarmup.Seconds),'all'));
            t.verifyFalse(r.HardwareUsed);
            t.verifyEqual(rng,state);
        end

        function feedback(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false));
            c.Fast.MaxCycles=2; c.RSMA.DropUL(2,2)=true;
            sdr.ofdm.rsmaLiveValidate(c);
            o=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyEqual(o.metrics.Status,[2 0]);
            t.verifyEqual(o.metrics.UserBits(2),0);
            for k=1:2
                x=o.BS.History{k}; d=x.Design; row=o.BS.CycleLog{k};
                t.verifyEqual(row.MCS,d.MCS);
                t.verifyEqual(row.PredictedBLER,d.MessageBLER);
                t.verifyEqual(row.ChannelCorrelation,d.ChannelCorrelation);
                forecast=[d.CommonSINRdB(:) d.PrivateSINRdB(:)];
                forecast(~x.Active([1 2;1 3]))=NaN;
                t.verifyEqual(row.CSISINRdB,forecast);
                t.verifyEqual(row.LTFSINRdB(2,:),o.UEs{2}.History{k}.Decoded.DataLTF.SINRdB);
                t.verifyEqual(row.ModeGoodputKbps,d.ModeExpectedBits/(1000*c.Fast.CycleStartIntervalSeconds));
                t.verifyEqual(x.Active,d.MCS>=0);
                for u=1:2
                    t.verifyEqual(o.UEs{u}.History{k}.Decoded.MCS,d.MCS);
                end
            end
        end

        function skipAndResumeSounding(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false));
            c.RSMA.Goodput.MarginDB=[150 150];
            o=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyEqual(o.metrics.CSI,[2 2]);
            t.verifyEqual(o.metrics.Status,[0 0]);
            t.verifyEqual(o.metrics.UserBits,[0 0]);
            t.verifyEqual(o.metrics.LostStatus,[0 0]);
            t.verifyEqual(o.metrics.NACK,[0 0 0]);
            t.verifyEqual(o.BS.CycleLog{2}.MissedPhase,"outage");
            t.verifyEqual(o.BS.CycleLog{2}.ModeExpectedBits,-inf(1,4));
        end

        function adaptiveViewer(t)
            c=sdr.ofdm.rsmaLiveConfig(DurationSeconds=15);
            a=ofdmRSMALive(c,Visible="off"); t.addTeardown(@()delete(a));
            a.Controls.Rates.String='auto';
            t.assertTrue(a.applySettings(),a.LastError);
            t.verifyEqual(a.Config.NumDataSymbols,32);
            t.verifyEqual(a.Controls.Orders.String,'auto ≤64');
            a.start(); a.poll(); deadline=tic;
            while numel(a.CycleLog)<2 && toc(deadline)<5 && a.Running, pause(.05); a.poll(); end
            a.stop();
            t.assertEqual(a.LastError,"");
            t.assertGreaterThanOrEqual(numel(a.CycleLog),2);
            t.verifyTrue(a.CycleLog{1}.Bootstrap);
            t.verifyEqual(a.CycleLog{2}.CSISourceSequence,a.CycleLog{1}.Sequence);
            x=a.selectedFrame(); t.assertNotEmpty(x);
            t.verifyLessThanOrEqual(max(x.BS.Design.MCS),22);
            t.verifyEqual(x.BS.Design.MCS,x.UE{1}.Decoded.MCS);
            t.verifyEqual(x.BS.Design.MCS,x.UE{2}.Decoded.MCS);
            t.verifyTrue(any(contains(string(a.Controls.Info.String),"SDMA")));
            t.verifyTrue(any(contains(string(a.Controls.Info.String),"DATA LTF")));
            a.showLog(); logView=findall(groot,'Type','figure','-regexp','Name','Журнал BS');
            t.assertNotEmpty(logView); t.addTeardown(@()delete(logView(1)));
            view=findobj(logView(1),'Type','uitable');
            t.verifyEqual(view.Data{2,16},round(a.CycleLog{2}.ChannelCorrelation,4));
            t.verifyEqual(view.Data{2,31},a.CycleLog{1}.Sequence);
            t.verifyEqual(view.Data{1,24},mat2str(round(a.CycleLog{1}.LTFSINRdB(1,:),2)));
            t.verifyEqual(view.Data{1,30},round(a.CycleLog{1}.LTFMUIINRdB(2),2));
            a.Controls.Rates.String='off'; t.assertTrue(a.applySettings());
            t.verifyFalse(isfield(a.Config.RSMA,'Goodput'));
        end
    end
end
