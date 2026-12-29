classdef TestRSMAEmbedded < matlab.unittest.TestCase
    methods (Test)
        function bpskHeader(t)
            sizes=[205 235 235 211];
            for v=1:4
                c=sdr.ofdm.rsmaLiveConfig();
                if v==2 || v==3, c.RSMA.NRCodeRates=[.5 .5 .5]; end
                if v==3, c.NumDataSymbols=32; end
                if v==4, c=sdr.ofdm.rsmaGoodputConfig(c); end
                sdr.ofdm.rsmaLiveValidate(c);
                L=sdr.ofdm.rsmaFrameLayout(c);
                t.verifyEqual([L.WireVersion L.HeaderBitCount L.Control.ModulationOrder ...
                    L.Control.NumDataSymbols L.HeaderSamples],[v+4 sizes(v) 2 5 720]);
                t.verifyEqual([L.PhysicalSymbols L.TrainingSymbols L.TailSamples],[4 10 16]);
                t.verifyEqual(L.FrameSamples,1536+80*c.NumDataSymbols);
                bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
                t.verifyEqual(bs.Phase,"ack");
                wave=bs.takeTX(); t.verifySize(wave,[4096 2]);
                t.verifyFalse(bs.hasPendingTX());
                z=sdr.ofdm.rsmaDataReceive(wave*[1;.15j],c,1);
                t.assertTrue(z.Valid,z.Failure);
                t.verifyEqual(z.ActiveStreams,[true false false]);
                legacy=c; legacy.Fast.EmbeddedCSI=false;
                t.verifyFalse(sdr.ofdm.rsmaDataReceive(wave(:,1),legacy,1).HeaderValid);
            end
        end

        function physicalAndEffective(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig());
            c.RSMA.MCS=[-1 0 0];
            w=complex(zeros(52,2,3)); w(:,1,2)=.7; w(:,2,3)=.7j;
            [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,w);
            h=[1;.2j]; n=(0:size(wave,1)-1).';
            z=sdr.ofdm.rsmaDataReceive((wave*h).*exp(2j*pi*420*n/c.SampleRateHz),c,1);
            t.assertTrue(z.Valid,z.Failure);
            t.verifyEqual(z.CFOHz,420,'AbsTol',1e-7);
            t.verifyEqual(z.PhysicalCSI.H,tx.TxScale*repmat(h.',52,1),'AbsTol',1e-10);
            t.verifyLessThan(z.PhysicalCSI.Noise,1e-19);
            t.verifyEqual(z.EffectiveChannel,tx.TxScale*repmat([0 .7 -.14],52,1),'AbsTol',1e-10);
            t.verifyEqual(z.UserMessage,tx.UserMessages{1});
            t.verifyEqual(z.MCS,c.RSMA.MCS);
        end

        function recordedChannels(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(RecordChannels=true));
            sdr.ofdm.rsmaLiveValidate(c);
            plain=c; plain.Fast.RecordRSMAChannels=false;
            a=sdr.ofdm.rsmaLiveModel(plain,3);
            o=sdr.ofdm.rsmaLiveModel(c,3);
            t.verifyEqual(o.metrics,a.metrics);
            ref=sdr.ofdm.training(c); ltf=ref.LongGrid(ref.ActiveBins);
            for k=1:3
                tx=o.BS.CycleLog{k}; saved=tx.Channel;
                t.verifyFalse(isfield(a.BS.CycleLog{k},'Channel'));
                t.verifyEqual(saved.Weights,o.BS.History{k}.Design.Weights);
                t.verifyEqual(saved.CSI,o.BS.History{k}.CSI);
                t.verifyEqual(saved.NextCSI,o.BS.History{k}.NextCSI);
                t.verifyGreaterThan(saved.TxScale,0);
                for u=1:2
                    x=o.UEs{u}.History{k}; d=x.Decoded;
                    t.verifyEqual(d,a.UEs{u}.History{k}.Decoded);
                    rec=o.UEs{u}.CycleLog{k}.Channel;
                    t.verifyFalse(isfield(a.UEs{u}.CycleLog{k},'Channel'));
                    t.verifyEqual(rec.PhysicalCSI,d.PhysicalCSI);
                    t.verifyEqual(rec.PilotPhaseRadians,d.PilotPhaseRadians);
                    t.verifyEqual(rec.Valid,d.Valid);
                    t.verifyClass(rec.Grid,'single'); t.verifySize(rec.Grid,[52 42]);
                    v=double(rec.Grid);
                    t.verifyEqual((v(:,[1 3])+v(:,[2 4]))./(2*ltf),d.PhysicalCSI.H,'AbsTol',1e-7);
                    for j=find(x.Active)
                        t.verifyEqual(mean(v(:,(3:4)+2*j),2)./ltf,d.EffectiveChannel(:,j),'AbsTol',1e-7);
                    end
                end
            end
            c.RSMA.DropUL(2,2)=true;
            m=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyEmpty(m.BS.CycleLog{1}.Channel.NextCSI{2});
            t.verifyTrue(m.UEs{2}.CycleLog{1}.Channel.Valid);
            t.verifyTrue(m.BS.CycleLog{2}.Bootstrap);
            c.Fast.EmbeddedCSI=false;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:RSMAChannelLog');
        end

        function previousPairOnly(t)
            c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig());
            o=sdr.ofdm.rsmaLiveModel(c,3);
            t.verifyEqual([o.metrics.CSI o.metrics.Status],3*ones(1,4));
            t.verifyEqual(o.BS.CycleLog{1}.MCS,[0 -1 -1]);
            t.verifyTrue(isnan(o.BS.CycleLog{1}.AgeMs));
            for k=2:3
                x=o.BS.History{k}; last=o.BS.History{k-1};
                t.verifyFalse(x.Bootstrap);
                t.verifyEqual(x.CSI,last.NextCSI);
                t.verifyEqual(x.CSISourceSequence,last.Sequence);
                t.verifyEqual(x.Seconds-last.Seconds,.2,'AbsTol',2e-6);
                t.verifyEqual(x.Age,x.Seconds-last.Seconds+c.Fast.TXLeadSeconds,'AbsTol',1e-10);
                t.verifyEqual(x.Design.ModeGoodputKbps,x.Design.ModeExpectedBits/200);
                for u=1:2
                    d=o.UEs{u}.History{k}.Decoded;
                    t.verifyEqual(d.MCS,x.Design.MCS);
                    t.verifyEqual(d.Sequence,last.Sequence+2);
                end
            end
        end

        function selectiveChannelAndNoise(t)
            c=sdr.ofdm.rsmaLiveConfig();
            w=zeros(52,2,3); w(:,1,1)=1;
            [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,w);
            taps=[1 .17j;.05j .1;-.02 .04j];
            iq=filter(taps(:,1),1,wave(:,1))+filter(taps(:,2),1,wave(:,2));
            z=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.assertTrue(z.Valid,z.Failure);
            h=fftshift(fft(taps,c.Nfft,1),1);
            t.verifyEqual(z.PhysicalCSI.H,tx.TxScale*h(tx.Layout.Reference.ActiveBins,:),'AbsTol',1e-10);
            % Opposite perturbations preserve H and isolate the physical noise estimator.
            pair=tx.Layout.HeaderSamples+(1:2*tx.Layout.Reference.SymbolLength);
            iq(pair)=iq(pair).*(1+.1*repelem([1;-1],tx.Layout.Reference.SymbolLength));
            d=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.verifyEqual(d.PhysicalCSI.H,z.PhysicalCSI.H,'AbsTol',1e-10);
            t.verifyEqual(d.PhysicalCSI.Noise,.01*mean(abs(z.PhysicalCSI.H(:,1)).^2),'AbsTol',1e-12);
            t.verifyLessThan(d.NoiseVariance,1e-19);
        end

        function combinedReport(t)
            c=sdr.ofdm.rsmaLiveConfig(); plan=sdr.ofdm.muFastFeedbackPlan(c);
            t.verifyEqual(plan.CSIReference,plan.ACKReference);
            t.verifyTrue(isnan(plan.CSIStartAfterPilotSamples));
            t.verifyEqual([plan.Control.ModulationOrder plan.Control.NumDataSymbols plan.FrameSamples],[2 43 3888]);
            p=struct('State',[2 1],'EVM',[.125 .75],'H',repmat([1 -.2j],52,1),'Noise',.01);
            bits=sdr.ofdm.rsmaFeedbackEncode(c,1,p);
            t.verifyNumElements(bits,2033);
            r=sdr.ofdm.rsmaFeedbackDecode(bits,c,1,true);
            t.verifyEqual(r.Packet.Sequence,c.Fast.Sequence+32768);
            t.verifyEqual([r.State r.EVM],[p.State p.EVM]);
            t.verifyEqual(r.H,p.H,'AbsTol',.01); t.verifyEqual(r.Noise,p.Noise,'RelTol',.002);
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,c,2,true));
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,c,1,false));
            other=c; other.RSMA.SessionToken(4)=bitcmp(c.RSMA.SessionToken(4));
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,other,1,true));
            other=c; other.RSMA.Sequence=c.Fast.Sequence+2;
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,other,1,true));
            other=c; other.Fast.EmbeddedCSI=false;
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,other,1,true));
            bits(313)=~bits(313); t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,c,1,true));
        end

        function badPayloadStillReportsCSI(t)
            c=sdr.ofdm.rsmaLiveConfig(); c.RSMA.CorruptDATA(2)=true;
            c.RSMA.PowerFractions=[.96 .02 .02];
            o=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyEqual(o.BS.Current.Delivery,[1 2 1]);
            t.verifyEqual(o.metrics.CSI,[2 2]);
            t.verifyFalse(o.BS.Current.Bootstrap);
            t.verifyTrue(all(o.BS.CycleLog{2}.NextCSIReceived));
        end

        function missingOrInvalidCSI(t)
            for erase=0:1
                c=sdr.ofdm.rsmaLiveConfig();
                bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
                L=sdr.ofdm.rsmaFrameLayout(c);
                for u=1:2
                    ue=sdr.ofdm.RSMAEngine(c,u); ue.begin(0);
                    y=w*[1;.2j];
                    if u==2
                        if ~erase, continue; end
                        y(L.HeaderSamples+(1:4*L.Reference.SymbolLength))=0;
                    end
                    ue.push(y,.01); ul=ue.takeTX(); bs.push([ul ul],.02*u);
                end
                bs.poll(.46);
                t.verifyEqual(bs.Totals.LostCSI,[0 1]);
                t.verifyEqual(bs.Totals.LostStatus,[0 1-erase]);
                t.verifyEqual(bs.CycleLog{1}.NextCSIReceived,[true false]);
                bs.poll(.47);
                t.verifyEqual(bs.Current.BootstrapReason,"missing");
                t.verifyEqual(bs.Current.CSI,{[],[]});
                w=bs.takeTX();
                for u=1:2
                    ue=sdr.ofdm.RSMAEngine(c,u); ue.begin(.47);
                    ue.push(w*reshape(c.RSMA.ChannelTaps(:,u,:),2,1),.48);
                    ul=ue.takeTX(); bs.push([ul ul],.48+.01*u);
                end
                bs.poll(.78);
                t.verifyFalse(bs.Current.Bootstrap);
                t.verifyEqual(bs.Current.CSISourceSequence,c.Fast.Sequence+2);
            end
        end

        function expiryAndResume(t)
            c=sdr.ofdm.rsmaLiveConfig();
            o=sdr.ofdm.rsmaLiveModel(c,1); last=o.BS.Current;
            c.Fast.Sequence=last.Sequence+2;
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(.3,last);
            t.assertFalse(bs.Current.Bootstrap);
            before=bs.takeTX(); seq=bs.Current.Sequence;
            bs.discardStaleDATA(.5);
            t.verifyEqual(bs.Current.Sequence,seq);
            t.verifyEqual(bs.Current.BootstrapReason,"expired-enqueue");
            t.verifyNotEqual(bs.takeTX(),before);
            t.verifyTrue(isnan(bs.Current.Age));
            record=sdr.ofdm.muFastRecordDATA([],seq,[true true],1,bs.Current.Age);
            totals=sdr.ofdm.muFastTXStatistics([],1,record);
            t.verifyEqual(totals.TransmittedDataCycles,1);
            t.verifyEqual(totals.CSIAgeAtEnqueueSummary.Count,0);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(.6,last);
            t.verifyEqual(bs.Current.BootstrapReason,"expired");
            c=sdr.ofdm.rsmaGoodputConfig(c); c.RSMA.Goodput.MarginDB=[150 150];
            o=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyEqual(o.BS.Current.BootstrapReason,"outage");
            t.verifyEqual(o.metrics.CSI,[2 2]);
        end

        function fragmentedAndSkippedDATA(t)
            c=sdr.ofdm.rsmaLiveConfig(); ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
            c.RSMA.Sequence=c.Fast.Sequence+4;
            w=zeros(52,2,3); w(:,1,1)=1;
            y=sdr.ofdm.rsmaDataTransmit(c,w)*[1;.2j];
            foreign=c; foreign.RSMA.SessionToken(2)=bitcmp(c.RSMA.SessionToken(2));
            t.verifyFalse(sdr.ofdm.rsmaDataReceive(y,foreign,1,c.Fast.Sequence).HeaderValid);
            t.verifyFalse(sdr.ofdm.rsmaDataReceive(y,c,1,c.RSMA.Sequence+2).HeaderValid);
            ue.push(y(1:800),.1); t.verifyFalse(ue.hasPendingTX());
            ue.push(y(801:end),.11); [wave,p]=ue.takeTX();
            t.verifySize(wave,[4096 1]); t.verifyEqual(p.Sequence,c.RSMA.Sequence+32768);
            t.verifyEqual(ue.Current.Sequence,c.RSMA.Sequence);
            ue.push(y,.2); t.verifyFalse(ue.hasPendingTX());
        end
    end
end
