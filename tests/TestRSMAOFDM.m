classdef TestRSMAOFDM < matlab.unittest.TestCase
    methods (Test)
        function iqFrameUsesMeasuredGainsAndRecoversBothUE(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA.NoiseVariance=1e-9;
            cfg.RSMA.PowerFractions=[.96 .02 .02];
            run=ofdmRSMAOFDMBench(cfg);
            testCase.verifyTrue(all(run.metrics.Valid));
            testCase.verifyEqual(run.metrics.CommonBER,[0 0]);
            testCase.verifyEqual(run.metrics.PrivateBER,[0 0]);
            testCase.verifyGreaterThan(min(run.metrics.PrivateBERBeforeSIC),.1);
            testCase.verifyLessThanOrEqual(run.tx.TxPeak,cfg.Radio.PeakAmplitude);
            testCase.verifyLessThanOrEqual(run.tx.CombinedRMS,cfg.Radio.RMSAmplitude);
            for u=1:2
                d=run.decoded{u};
                testCase.verifyEqual(d.StartSample,cfg.RSMA.DelaySamples(u)+1);
                testCase.verifyEqual(d.EndSample,d.StartSample+size(run.txIQ,1)-1);
                testCase.verifyEqual(d.CFOHz,cfg.RSMA.CFOHz(u),'AbsTol',.1);
                testCase.verifyEqual(nnz(d.UsablePilots),3);
                testCase.verifyLessThan(max(abs(d.PilotSlopeRadiansPerCarrier)),1e-3);
                h=reshape(cfg.RSMA.ChannelTaps(1,u,:),1,2);
                expected=complex(zeros(52,3));
                for k=1:52
                    expected(k,:)=h*reshape(run.design.Weights(k,:,:),2,3)*run.tx.TxScale;
                end
                testCase.verifyEqual(d.EffectiveChannel,expected,'AbsTol',1e-5);
                testCase.verifyEqual(d.ModulationOrders,cfg.RSMA.ModulationOrders);
            end
        end
        function uncodedQAMAndMultipathRoundTrip(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA.NoiseVariance=1e-10;
            cfg.RSMA.PowerFractions=[.999 .0005 .0005];
            cfg.RSMA.ModulationOrders=[4 16 64];
            cfg.RSMA.ChannelTaps=cat(1,cfg.RSMA.ChannelTaps, ...
                reshape([.02j .01 -.01j .015],1,2,2));
            cfg.RSMA.CFOHz=[0 0];
            run=ofdmRSMAOFDMBench(cfg);
            testCase.verifyTrue(all(run.metrics.Valid));
            testCase.verifyEqual(run.metrics.PrivateBER,[0 0]);
            % Only IQ and public schedule/session are required by the RX.
            rxCfg=cfg; rxCfg.RSMA=rmfield(rxCfg.RSMA, ...
                {'ChannelTaps','PowerFractions','ModulationOrders','NoiseVariance'});
            d=sdr.ofdm.rsmaDataReceive(run.rxIQ{2},rxCfg,2);
            testCase.verifyTrue(d.Valid,d.Failure);
            testCase.verifyEqual(nnz(d.PrivateBits~=run.tx.Reference{3}.Bits),0);
        end
        function explicitMessagesSplitAndReassemble(t)
            c=sdr.ofdm.rsmaOFDMConfig(); c.RSMA.PowerFractions=[.96 .02 .02];
            c.RSMA.ModulationOrders=[4 16 64];
            o=ofdmRSMAOFDMBench(c); n=48*c.NumDataSymbols; half=(2*n-162)/2;
            messages={[false(half,1);true(4*n-162,1)],[true(half,1);false(6*n-162,1)]};
            [wave,meta]=sdr.ofdm.rsmaDataTransmit(c,o.design.Weights,messages);
            t.verifyEqual(meta.Reference{1}.Bits(147:end-16),[false(half,1);true(half,1)]);
            for u=1:2
                iq=wave*reshape(c.RSMA.ChannelTaps(:,u,:),2,1);
                d=sdr.ofdm.rsmaDataReceive(iq,c,u);
                t.assertTrue(d.Valid,d.Failure);
                t.verifyEqual(d.UserCommonBits,messages{u}(1:half));
                t.verifyEqual(d.UserMessage,messages{u});
            end
        end
        function disabledCommonAndCommonOnlyRemainDecodable(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA.NoiseVariance=1e-9;
            for fractions={[0 .5 .5],[1 0 0],[0 1 0]}
                cfg.RSMA.PowerFractions=fractions{1}; run=ofdmRSMAOFDMBench(cfg);
                testCase.verifyTrue(run.decoded{1}.Valid,run.decoded{1}.Failure);
                for u=1:2
                    testCase.verifyEqual(run.decoded{u}.UserMessage,run.tx.UserMessages{u});
                end
                if fractions{1}(3)>0 || fractions{1}(1)>0
                    testCase.verifyTrue(run.decoded{2}.Valid,run.decoded{2}.Failure);
                else
                    testCase.verifyFalse(run.decoded{2}.Valid);
                end
                if fractions{1}(1)==0
                    testCase.verifyEmpty(run.decoded{1}.CommonBits);
                    testCase.verifyEqual(run.decoded{1}.SIC.Residual, ...
                        run.decoded{1}.SIC.PrivateBeforeSIC.* ...
                        run.decoded{1}.EffectiveChannel(run.tx.Layout.Reference.DataPositions,2), ...
                        'AbsTol',1e-12);
                end
            end
        end
        function damagedCommonStillRunsSymbolSIC(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA.NoiseVariance=1e-10;
            cfg.RSMA.PowerFractions=[.98 .01 .01];
            run=ofdmRSMAOFDMBench(cfg); wave=run.txIQ;
            ref=run.tx.Layout.Reference; first=run.tx.Layout.HeaderSamples+1;
            blocks=reshape(wave(first:first+(cfg.NumDataSymbols+6)*ref.SymbolLength-1,:), ...
                ref.SymbolLength,[],2);
            bins=fftshift(fft(blocks(cfg.CyclicPrefix+1:end,:,:),[],1),1)/sqrt(cfg.Nfft);
            % Invert all data tones in one DATA symbol; training/pilots stay intact.
            bins(ref.DataBins,7,:)=-bins(ref.DataBins,7,:);
            time=ifft(ifftshift(bins,1),[],1)*sqrt(cfg.Nfft);
            blocks=[time(end-cfg.CyclicPrefix+1:end,:,:);time];
            wave(first:first+numel(blocks)/2-1,:)=reshape(blocks,[],2);
            h=reshape(cfg.RSMA.ChannelTaps(1,1,:),1,2);
            d=sdr.ofdm.rsmaDataReceive(wave*h.',cfg,1);
            testCase.verifyTrue(d.HeaderValid);
            testCase.verifyFalse(d.CommonCRCValid);
            testCase.verifyEmpty(d.UserMessage);
            testCase.verifyNotEmpty(d.SIC.PrivateSymbols);
            testCase.verifyGreaterThan(norm(d.SIC.CommonSymbols(:)),0);
            testCase.verifyNotEqual(d.SIC.Residual,d.SIC.PrivateBeforeSIC.* ...
                d.EffectiveChannel(ref.DataPositions,2));
        end
        function sessionAndTruncationRejectBeforeSIC(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA.NoiseVariance=1e-10;
            run=ofdmRSMAOFDMBench(cfg);
            wrong=cfg; wrong.RSMA.SessionToken(1)=uint32(99);
            d=sdr.ofdm.rsmaDataReceive(run.rxIQ{1},wrong,1);
            testCase.verifyFalse(d.HeaderValid); testCase.verifyEmpty(d.SIC);
            d=sdr.ofdm.rsmaDataReceive(run.rxIQ{1}(1:end-2*cfg.GuardSamples),cfg,1);
            testCase.verifyTrue(d.HeaderValid); testCase.verifyFalse(d.Valid);
            testCase.verifyEmpty(d.SIC);
        end
        function modelPreservesRNGAndRejectsRadioMode(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig(); before=rng;
            a=ofdmRSMAOFDMBench(cfg); b=ofdmRSMAOFDMBench(cfg);
            testCase.verifyEqual(rng,before); testCase.verifyEqual(a,b);
            cfg.Mode="pluto";
            testCase.verifyError(@()ofdmRSMAOFDMBench(cfg),'sdr:ofdm:RSMAModelOnly');
        end
        function symbolSlicerSupportsMixedBPSKAndQAM(testCase)
            for orders={[2 4],[16 64],[256 1024]}
                pair=orders{1}; a=sdr.ofdm.constellation(pair(1)); b=sdr.ofdm.constellation(pair(2));
                a=reshape(a(mod(0:1023,numel(a))+1),1,[]);
                b=reshape(b(mod(0:1023,numel(b))+1),1,[]);
                d=sdr.ofdm.rsmaReceive(1000*a+b,[1000 1 0],pair);
                testCase.verifyEqual(max(abs(d.CommonSymbols-a)),0,'AbsTol',1e-12);
                testCase.verifyEqual(max(abs(d.PrivateSymbols-b)),0,'AbsTol',1e-12);
            end
        end
        function weakPrivatePilotDoesNotRotateStrongCommon(testCase)
            cfg=sdr.ofdm.rsmaOFDMConfig();
            h=[1 .15j;.2 .9]; channel=repmat(reshape(h,1,2,2),52,1,1);
            design=sdr.ofdm.rsmaPrecode(channel,cfg.RSMA);
            w=design.Directions.*reshape(sqrt([.96 .02 .02]),1,1,3);
            [wave,meta]=sdr.ofdm.rsmaDataTransmit(cfg,w);
            ref=meta.Layout.Reference; first=meta.Layout.HeaderSamples+1;
            rows=first:first+(cfg.NumDataSymbols+6)*ref.SymbolLength-1;
            blocks=reshape(wave(rows,:),ref.SymbolLength,[],2);
            bins=fftshift(fft(blocks(cfg.CyclicPrefix+1:end,:,:),[],1),1)/sqrt(cfg.Nfft);
            pilot=cfg.PilotCarriers(2)+cfg.Nfft/2+1;
            bins(pilot,7:end,:)=bins(pilot,7:end,:).*exp(.35j);
            time=ifft(ifftshift(bins,1),[],1)*sqrt(cfg.Nfft);
            blocks=[time(end-cfg.CyclicPrefix+1:end,:,:);time];
            wave(rows,:)=reshape(blocks,[],2);
            d=sdr.ofdm.rsmaDataReceive(wave*h(1,:).',cfg,1);
            testCase.verifyTrue(d.Valid,d.Failure);
            testCase.verifyLessThan(max(abs(d.PilotPhaseRadians)),.02);
        end
    end
end
