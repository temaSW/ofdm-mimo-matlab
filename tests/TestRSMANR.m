classdef TestRSMANR < matlab.unittest.TestCase
    methods (Test)
        function rateMapsMatchToolbox(t)
            stream=RandStream('mt19937ar','Seed',723);
            m=sdr.ofdm.rsmaMCS32();
            for k=[1:numel(m.M) numel(m.M):-1:1]
                p=sdr.ofdm.rsmaNRPlan(1536,m.M(k),m.R(k));
                map=sdr.ofdm.rsmaNRRateMap(p);
                bits=rand(stream,p.TransportBits,1)>.5;
                tb=nrCRCEncode(int8(bits),p.Info.CRC);
                blocks=nrCodeBlockSegmentLDPC(tb,p.Info.BGN);
                encoded=nrLDPCEncode(blocks,p.Info.BGN);
                coded=nrRateMatchLDPC(encoded,p.CodedBits,0,p.Modulation,1);
                z=sdr.ofdm.rsmaNREncode(bits,p,false);
                t.verifyEqual(z,nrSymbolModulate(coded,p.Modulation));
                if isempty(map)
                    t.verifyLessThan(p.Info.C*(p.Info.N-p.Info.F),p.CodedBits);
                    continue
                end
                t.verifyEqual(encoded(map.Order),coded);
                llr=randn(stream,p.CodedBits,1);
                soft=map.Template; soft(map.Order)=llr;
                t.verifyEqual(soft,nrRateRecoverLDPC(llr,p.TransportBits,p.Rate,0,p.Modulation,1));
            end
            t.verifyEmpty(sdr.ofdm.rsmaNRRateMap(sdr.ofdm.rsmaNRPlan(384,4,.5)));
            t.verifyEmpty(sdr.ofdm.rsmaNRRateMap(sdr.ofdm.rsmaNRPlan(1536,4,511/1024)));
        end

        function nrModulationsAndSegmentation(t)
            stream=RandStream('mt19937ar','Seed',317);
            for order=[2 4 16 64 256 1024]
                plan=sdr.ofdm.rsmaNRPlan(48*32,order,.75);
                bits=rand(stream,plan.TransportBits,1)>.5;
                z=sdr.ofdm.rsmaNREncode(bits,plan,true);
                [decoded,ok]=sdr.ofdm.rsmaNRDecode(reshape(z,48,[]),1e5*ones(48,1),plan,true);
                t.verifyTrue(ok);
                t.verifyEqual(decoded,bits);
            end
            t.verifyGreaterThan(plan.Info.C,1);
        end

        function correctsKnownSymbolDamage(t)
            plan=sdr.ofdm.rsmaNRPlan(384,4,.5);
            t.verifyEqual(plan.Info.BGN,2);
            stream=RandStream('mt19937ar','Seed',45);
            bits=rand(stream,plan.TransportBits,1)>.5;
            z=sdr.ofdm.rsmaNREncode(bits,plan,false);
            z([15 132 287])=-z([15 132 287]);
            [decoded,ok]=sdr.ofdm.rsmaNRDecode(reshape(z,48,[]),10*ones(48,1),plan,false);
            t.verifyTrue(ok);
            t.verifyEqual(decoded,bits);
        end

        function mixedRatesFromHeaderAndVerifiedReconstruction(t)
            c=sdr.ofdm.rsmaOFDMConfig(); c.NumDataSymbols=8;
            c.RSMA.NRCodeRates=[.5 .625 .75];
            c.RSMA.ModulationOrders=[4 16 64];
            c.RSMA.PowerFractions=[.8 .1 .1];
            before=rng;
            out=ofdmRSMAOFDMBench(c);
            t.verifyEqual(rng,before);
            t.verifyEqual(out.tx.Layout.Version,2);
            t.verifyEqual(out.tx.CommonBitsPerUser,119);
            t.verifyEqual(cellfun(@numel,out.tx.UserMessages),[119+814 119+1582]);
            t.verifyEqual(out.metrics.CommonBER,[0 0]);
            t.verifyEqual(out.metrics.PrivateBER,[0 0]);
            t.verifyTrue(all(isnan(out.metrics.PrivateBERBeforeSIC)));
            rx=c; rx.RSMA.NRCodeRates=[.25 .25 .25];
            rx.RSMA=rmfield(rx.RSMA,{'ModulationOrders','NoiseVariance','ChannelTaps','PowerFractions'});
            for u=1:2
                d=sdr.ofdm.rsmaDataReceive(out.rxIQ{u},rx,u);
                t.assertTrue(d.Valid,d.Failure);
                t.verifyEqual(d.NRCodeRates,c.RSMA.NRCodeRates);
                t.verifyEqual(d.SIC.CommonSymbols,out.tx.Reference{1}.Symbols);
                t.verifyEqual(d.PrivateBits,out.tx.Reference{u+1}.Bits);
                t.verifyEqual(d.UserMessage,out.tx.UserMessages{u});
            end
        end

        function failedCommonBlocksCancellation(t)
            c=sdr.ofdm.rsmaOFDMConfig(); c.NumDataSymbols=8;
            c.RSMA.NRCodeRates=[.5 .5 .5]; c.RSMA.PowerFractions=[.8 .1 .1];
            out=ofdmRSMAOFDMBench(c);
            iq=out.rxIQ{1}; layout=out.tx.Layout;
            first=out.decoded{1}.StartSample+layout.HeaderSamples+6*layout.Reference.SymbolLength;
            iq(first:end)=0;
            d=sdr.ofdm.rsmaDataReceive(iq,c,1);
            t.assertTrue(d.HeaderValid);
            t.verifyFalse(d.CommonCRCValid);
            t.verifyFalse(d.SIC.CommonCancelled);
            t.verifyEmpty(d.SIC.CommonSymbols);
            t.verifyEmpty(d.PrivateBits);
            t.verifyEmpty(d.UserCommonBits);
            t.verifyEmpty(d.UserMessage);
            t.verifyFalse(d.Valid);
        end

        function longLiveFrame(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false); c.NumDataSymbols=32;
            c.RSMA.NRCodeRates=[.5 .5 .5]; c.RSMA.PowerFractions=[.8 .1 .1];
            c.Fast.MaxCycles=1;
            o=ofdmMUFastBench(c);
            t.verifyEqual(o.metrics.Bits,3*(1536-146));
            t.verifyEqual(o.metrics.UserBits,[2085 2085]);
            t.verifyEqual(o.BS.Current.Delivery,[2 2 2]);
            [wave,meta]=sdr.ofdm.rsmaDataTransmit(c,o.BS.Current.Design.Weights);
            t.verifyEqual(meta.FrameSamples,4096);
            t.verifyEqual(meta.Layout.Version,3);
            t.verifyEqual(numel(meta.HeaderBits),288);
            t.verifyEqual(meta.CommonBitsPerUser,695);
            t.verifyEqual(meta.Reference{1}.Bits(147:end), ...
                [meta.UserMessages{1}(1:695);meta.UserMessages{2}(1:695)]);
            for u=1:2
                iq=wave*reshape(c.RSMA.ChannelTaps(:,u,:),2,1);
                buffer=[zeros(4095,1);iq;0];
                d=sdr.ofdm.rsmaDataReceive(buffer,c,u);
                t.assertTrue(d.Valid,d.Failure);
                t.verifyEqual(d.PrivateBits,meta.Reference{u+1}.Bits);
                t.verifyEqual(d.UserMessage,meta.UserMessages{u});
                t.verifyEqual(o.UEs{u}.Current.Decoded.UserMessage,meta.UserMessages{u});
                old=c; old.NumDataSymbols=8;
                t.verifyFalse(sdr.ofdm.rsmaDataReceive(buffer,old,u).HeaderValid);
            end
        end

        function liveAutoPowerUsesReportedCSI(t)
            c=sdr.ofdm.rsmaLiveConfig(); c.NumDataSymbols=32;
            c.RSMA.NRCodeRates=[.5 .5 .5]; c.RSMA.PowerFractions=[];
            o=sdr.ofdm.rsmaLiveModel(c,2);
            t.verifyTrue(o.BS.History{1}.Bootstrap);
            for item=o.BS.History(2:end)
                a=item{1};
                t.assertNotEmpty(a.Design);
                t.verifyEqual(a.Design.PowerSource,"csi-grid");
                h=permute(cat(3,a.CSI{1}.H,a.CSI{2}.H),[1 3 2]);
                p=c.RSMA; p.NoiseVariance=[a.CSI{1}.Noise a.CSI{2}.Noise];
                expected=sdr.ofdm.rsmaPrecode(h,p);
                t.verifyEqual(a.Design.PowerFractions,expected.PowerFractions);
                t.verifyEqual(a.Design.Rates.SumSE,max(expected.Search.SumSE),'AbsTol',1e-10);
                t.verifyEqual(a.Active,a.Design.PowerFractions>0);
            end
        end

        function livePhaseAlignmentWithSoundingBackoff(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false); c.NumDataSymbols=32;
            c.RSMA.NRCodeRates=[.5 .5 .5]; c.RSMA.PowerFractions=[.8 .1 .1];
            c.RSMA.NoiseVariance=[0 0]; c.RSMA.CFOHz=[0 0];
            c.MURadio.ChannelTimingBackoff=4;
            o=sdr.ofdm.rsmaLiveModel(c,1); ref=sdr.ofdm.training(c);
            t.verifyEqual(o.metrics.ACK,[1 1 1]);
            for u=1:2
                d=o.UEs{u}.Current.Decoded;
                g=d.EffectiveChannel(ref.DataPositions,:);
                % Quantized UL CSI leaves a small angle error on the true link.
                t.verifyLessThan(max(abs(angle(g(:,u+1)./g(:,1)))),deg2rad(1));
            end
        end

        function expireBeforeEnqueue(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false); c.NumDataSymbols=32;
            c.RSMA.NRCodeRates=[.5 .5 .5]; c.RSMA.PowerFractions=[.8 .1 .1];
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            for u=1:2
                ue=sdr.ofdm.RSMAEngine(c,u); ue.begin(0);
                ue.push(w*reshape(c.RSMA.ChannelTaps(:,u,:),2,1),.01);
                ul=ue.takeTX(); bs.push([ul ul],.02*u);
            end
            t.assertSize(bs.takeTX(),[4096 2]);
            t.verifyError(@()bs.discardStaleDATA(.1),'sdr:ofdm:RSMAExpiry');
            bs.discardStaleDATA(.5);
            t.verifyEqual(bs.CycleLog{1}.MissedPhase,"stale");
            t.verifyTrue(all(isnan(bs.CycleLog{1}.Power)));
            t.verifyEqual([bs.Totals.Unknown bs.Totals.ACK bs.Totals.LostStatus bs.Totals.Bits],zeros(1,9));
            bs.poll(.51); t.verifyEqual(bs.Phase,"csi");
            t.verifyEqual(bs.Current.Sequence,c.Fast.Sequence+2);
            t.verifyTrue(bs.hasPendingTX());
        end

        function liveReportsAndUsefulBits(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false);
            c.RSMA.NRCodeRates=[.5 .5 .5];
            c.RSMA.PowerFractions=[.8 .1 .1];
            c.RSMA.ModulationOrders=[4 16 64];
            o=sdr.ofdm.rsmaLiveModel(c,3);
            t.verifyEqual(o.metrics.ACK,[3 3 3]);
            t.verifyEqual(o.metrics.Bits,3*(238+622+1006));
            t.verifyTrue(all(isfinite(o.BS.CycleLog{end}.EVMPercent),'all'));
            for u=1:2
                d=o.UEs{u}.Current.Decoded;
                t.verifyTrue(d.SIC.CommonCancelled);
                t.verifyEqual(o.BS.Current.Status{u}.EVM,d.SIC.DDEVM,'AbsTol',1e-6);
            end
            c.RSMA.DropUL(2,2)=true;
            o=sdr.ofdm.rsmaLiveModel(c,1);
            t.verifyEqual(o.metrics.Unknown,[1 0 1]);
            t.verifyEqual(o.metrics.Bits,622);
            t.verifyEqual(o.metrics.UserBits,[119+622 0]);
            c.RSMA.DropUL(:)=false; c.RSMA.PowerFractions=[0 .5 .5];
            o=sdr.ofdm.rsmaLiveModel(c,1);
            t.verifyEqual(o.BS.Current.Delivery,[0 2 2]);
            t.verifyEqual(o.metrics.Bits,622+1006);
            t.verifyEqual(o.metrics.UserBits,[622 1006]);
        end

        function liveSettingsAndReplay(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false,DurationSeconds=15);
            c.RSMA.PowerFractions=[.8 .1 .1];
            a=ofdmRSMALive(c,Visible="off"); t.addTeardown(@()delete(a));
            a.Controls.Rates.String='0.5 0.1'; t.verifyFalse(a.applySettings());
            a.Controls.Rates.String='0.5 0.625 0.5'; t.assertTrue(a.applySettings());
            a.start(); a.poll(); a.stop();
            t.assertEqual(a.LastError,"");
            x=a.selectedFrame(); t.assertNotEmpty(x);
            t.verifyEqual(x.BS.Delivery,[2 2 2]);
            t.verifyEqual(x.BS.UsefulBits,[238 334 238]);
            path=a.saveEpisode(); t.addTeardown(@()delete(path));
            a.Controls.Rates.String='off'; t.assertTrue(a.applySettings());
            t.verifyEmpty(a.Config.RSMA.NRCodeRates);
            a.replay(path); t.assertTrue(a.applySettings());
            t.verifyEqual(a.Config.RSMA.NRCodeRates,[.5 .625 .5]);
            t.verifyEqual(a.selectedFrame(),x);
        end

        function failedCommonStatus(t)
            c=sdr.ofdm.rsmaLiveConfig(EmbeddedCSI=false); c.RSMA.NRCodeRates=[.5 .5 .5];
            c.RSMA.PowerFractions=[.01 .49 .5];
            o=sdr.ofdm.rsmaLiveModel(c,1);
            t.verifyEqual(o.BS.Current.Delivery,[1 1 1]);
            t.verifyEqual(o.metrics.Bits,0);
            t.verifyTrue(all(isnan(o.BS.CycleLog{1}.EVMPercent(:,2))));
            t.verifyTrue(all(isfinite(o.BS.CycleLog{1}.EVMPercent(:,1))));
            t.verifyFalse(o.UEs{1}.Current.Decoded.SIC.CommonCancelled);
        end

        function optionalStreamsAndGuards(t)
            c=sdr.ofdm.rsmaOFDMConfig(); c.RSMA.NRCodeRates=[.5 .5 .5];
            for split={[1 0 0],[0 .5 .5]}
                c.RSMA.PowerFractions=split{1};
                out=ofdmRSMAOFDMBench(c);
                t.verifyTrue(all(out.metrics.Valid));
                t.verifyEqual(out.decoded{1}.SIC.CommonCancelled,split{1}(1)>0);
            end
            c.Mode="pluto";
            t.verifyError(@()sdr.ofdm.rsmaFrameLayout(c),'sdr:ofdm:RSMANROffline');
            t.verifyError(@()sdr.ofdm.rsmaNRPlan(384,4,.125),'sdr:ofdm:RSMATBSize');
            live=sdr.ofdm.rsmaLiveConfig(); live.RSMA.NRCodeRates=[.5 .5 .5];
            sdr.ofdm.rsmaLiveValidate(live);
            live.RSMA.NRCodeRates(1)=.125;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(live),'sdr:ofdm:RSMATBSize');
            radio=sdr.ofdm.rsmaRadioConfig(sdr.ofdm.muFastThreeRadioConfig());
            radio.RSMA.NRCodeRates=[.5 .5 .5];
            t.verifyError(@()sdr.ofdm.rsmaRadioProfiles(radio),'sdr:ofdm:RSMANROffline');
        end
    end
end
