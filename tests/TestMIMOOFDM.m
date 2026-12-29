classdef TestMIMOOFDM < matlab.unittest.TestCase
    %TESTMIMOOFDM Independent spatial data and training-only channel estimates.
    methods (Test)
        function noiseGateCanBeDisabledWithoutDisablingMMSE(testCase)
            cfg = idealConfig();
            H = [.02 .003;.001 .004]; noise = 1e-5; y = [.01+.003j;.002-.001j];
            testCase.verifyEqual(cfg.MIMO.NoiseGateSigma,0);
            [x,~,usable] = sdr.ofdm.mimoEqualize(y,H,noise,cfg);
            testCase.verifyTrue(usable);
            effective = cfg.MIMO.TxScale*H;
            W = (effective'*effective+noise*eye(2))\effective';
            response = W*effective;
            testCase.verifyEqual(x,(W*y)./diag(response),'AbsTol',1e-12);
            cfg.MIMO.NoiseGateSigma = 3;
            [~,~,usable] = sdr.ofdm.mimoEqualize(y,H,noise,cfg);
            testCase.verifyFalse(usable);
            cfg.MIMO.NoiseGateSigma = 0;
            [~,~,usable] = sdr.ofdm.mimoEqualize(y,ones(2),0,cfg);
            testCase.verifyFalse(usable);
        end

        function completePacketWinsOverStrongerTruncatedTail(testCase)
            cfg = idealConfig();
            [first,reference] = sdr.ofdm.mimoTransmit(cfg,[],41);
            [tail,tailReference] = sdr.ofdm.mimoTransmit(cfg,[],42);
            wave = [first;zeros(128,2);3*tail(1:tailReference.HeaderLength+160,:)];
            iq = sdr.ofdm.mimoImpair(wave,cfg);
            stream = RandStream('mt19937ar','Seed',673);
            iq = iq+1e-4*(randn(stream,size(iq))+1j*randn(stream,size(iq)));
            decoded = sdr.ofdm.mimoReceive(iq,cfg);
            testCase.assertTrue(decoded.HeaderValid);
            testCase.verifyEqual(decoded.Header.Sequence,41);
            testCase.verifyTrue(decoded.PayloadCRCValid);
            testCase.verifyEqual(decoded.Bits,reference.Bits);
        end

        function recoversMixedChannelWithoutPayloadOracle(testCase)
            cfg = idealConfig();
            h = [1,0.35+0.2j;-0.15+0.25j,0.8-0.1j];
            cfg.MIMO.ChannelTaps = reshape(h,1,2,2);
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],19);
            testCase.verifySize(wave,[ref.FrameLength 2]);
            difference = ref.Symbols(:,1,:)-ref.Symbols(:,2,:);
            testCase.verifyGreaterThan(norm(difference(:)),0);
            iq = sdr.ofdm.mimoImpair(wave,cfg);
            rxCfg = cfg; rxCfg.Seed = cfg.Seed+1234;
            % The simulator's true channel is not receiver side information.
            rxCfg.MIMO.ChannelTaps = reshape([.4 .3;-.2 .8],1,2,2);
            d = sdr.ofdm.mimoReceive(iq,rxCfg);
            testCase.assertTrue(d.HeaderValid);
            testCase.verifyEqual(d.Header.Sequence,19);
            testCase.verifyTrue(d.PayloadCRCValid);
            testCase.verifyEqual(d.Bits,ref.Bits);
            expected = repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
            testCase.verifyLessThan(norm(d.Channel(:)-expected(:))/norm(expected(:)),1e-8);
            testCase.verifyEqual(d.Symbols,ref.Symbols,'AbsTol',1e-8);
        end

        function allExistingConstellationsUseTwoIndependentStreams(testCase)
            cfg = idealConfig();
            cfg.MIMO.ChannelTaps = reshape([1 .2j;.3 .9],1,2,2);
            for order = [2 4 16 64 256 1024]
                cfg.ModulationOrder = order;
                [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],7);
                d = sdr.ofdm.mimoReceive(sdr.ofdm.mimoImpair(wave,cfg),cfg);
                testCase.assertTrue(d.HeaderValid,sprintf('Header failed for order %d',order));
                testCase.verifyTrue(d.PayloadCRCValid,sprintf('CRC failed for order %d',order));
                testCase.verifyEqual(d.Bits,ref.Bits);
            end
        end

        function totalUsefulSymbolEnergyMatchesSingleStreamBudget(testCase)
            cfg = idealConfig();
            cfg.ModulationOrder = 4;
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],6);
            dataFirst = ref.HeaderLength+2*ref.TrainingLength+1;
            for symbol = 1:cfg.NumDataSymbols
                first = dataFirst+(symbol-1)*(cfg.Nfft+cfg.CyclicPrefix) ...
                    +cfg.CyclicPrefix;
                useful = wave(first:first+cfg.Nfft-1,:);
                % Unit-energy QPSK and unitary IFFT imply one unit per active bin.
                testCase.verifyEqual(sum(abs(useful).^2,'all'), ...
                    double(numel(cfg.ActiveCarriers)),'AbsTol',1e-10);
            end
        end

        function recoversFIRWithCommonClockAndFrequencyErrors(testCase)
            cfg = idealConfig();
            cfg.TimingBackoff = 4;
            cfg.ModulationOrder = 16;
            cfg.MIMO.ChannelTaps = complex(zeros(4,2,2));
            cfg.MIMO.ChannelTaps(1,:,:) = reshape([1 .3+.1j;-.2j .85],1,2,2);
            cfg.MIMO.ChannelTaps(4,:,:) = reshape([.08j .04;.025j -.06],1,2,2);
            cfg.Simulation.SNRdB = 45;
            cfg.Simulation.CFOHz = -4500;
            cfg.Simulation.SampleClockOffsetPPM = 40;
            cfg.Simulation.DelaySamples = 137;
            cfg.Simulation.PhaseRadians = 0.7;
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],23);
            d = sdr.ofdm.mimoReceive(sdr.ofdm.mimoImpair(wave,cfg),cfg);
            testCase.assertTrue(d.HeaderValid);
            testCase.verifyTrue(d.PayloadCRCValid);
            testCase.verifyEqual(d.Bits,ref.Bits);
            testCase.verifyEqual(d.CFOHz,cfg.Simulation.CFOHz,'AbsTol',100);
            testCase.verifyTrue(all(isfinite(d.PostEqualizationSINRdB)));
        end

        function acquiresHeaderThroughStrongerReceiveBranch(testCase)
            cfg = idealConfig();
            cfg.MIMO.ChannelTaps = reshape([.03 .015j;.3+.2j .9],1,2,2);
            cfg.Simulation.SNRdB = 60;
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],4);
            d = sdr.ofdm.mimoReceive(sdr.ofdm.mimoImpair(wave,cfg),cfg);
            testCase.assertTrue(d.HeaderValid);
            testCase.verifyTrue(d.PayloadCRCValid);
            testCase.verifyEqual(d.Bits,ref.Bits);
        end

        function rankDeficientChannelDoesNotClaimDelivery(testCase)
            cfg = idealConfig();
            cfg.MIMO.ChannelTaps = reshape(ones(2),1,2,2);
            wave = sdr.ofdm.mimoTransmit(cfg,[],9);
            d = sdr.ofdm.mimoReceive(sdr.ofdm.mimoImpair(wave,cfg),cfg);
            testCase.assertTrue(d.HeaderValid);
            testCase.verifyFalse(d.ChannelUsable);
            testCase.verifyFalse(d.PayloadCRCValid);
            testCase.verifyTrue(all(isfinite(d.Channel),'all'));
            testCase.verifyTrue(all(isfinite(d.Symbols),'all'));
        end

        function missingSignalCannotProduceHeaderOrDelivery(testCase)
            cfg = idealConfig();
            d = sdr.ofdm.mimoReceive(complex(zeros(8192,2)),cfg);
            testCase.verifyFalse(d.HeaderValid);
            testCase.verifyFalse(d.PayloadCRCValid);
            testCase.verifyEmpty(d.Bits);
        end

        function deterministicModelPreservesCallingRNG(testCase)
            cfg = idealConfig();
            cfg.Simulation.SNRdB = 35;
            before = rng;
            [wave,a] = sdr.ofdm.mimoTransmit(cfg,[],11);
            [iq,meta] = sdr.ofdm.mimoImpair(wave,cfg);
            [wave2,b] = sdr.ofdm.mimoTransmit(cfg,[],11);
            [iq2,meta2] = sdr.ofdm.mimoImpair(wave2,cfg);
            testCase.verifyEqual(rng,before);
            testCase.verifyEqual(wave,wave2);
            testCase.verifyEqual(a,b);
            testCase.verifyEqual(iq,iq2);
            testCase.verifyEqual(meta,meta2);
            testCase.verifyGreaterThan(meta.NoiseVariance,0);
            different = cfg; different.Seed = cfg.Seed+1;
            [~,other] = sdr.ofdm.mimoTransmit(different,[],11);
            testCase.verifyNotEqual(a.Bits,other.Bits);
        end

        function zfAndMMSEAgreeInIdealChannel(testCase)
            cfg = idealConfig();
            cfg.MIMO.ChannelTaps = reshape([1 .4j;.2 .8],1,2,2);
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],3);
            iq = sdr.ofdm.mimoImpair(wave,cfg);
            mmse = sdr.ofdm.mimoReceive(iq,cfg);
            cfg.MIMO.Equalizer = "zf";
            zf = sdr.ofdm.mimoReceive(iq,cfg);
            testCase.verifyTrue(mmse.PayloadCRCValid);
            testCase.verifyTrue(zf.PayloadCRCValid);
            testCase.verifyEqual(zf.Bits,ref.Bits);
            testCase.verifyEqual(mmse.Symbols,zf.Symbols,'AbsTol',1e-8);
        end

        function mmseMatchesIndependentMatrixOracle(testCase)
            cfg = idealConfig();
            h = [1 .35+.2j;-.15+.25j .8-.1j];
            variance = 0.025;
            y = [.7+.2j;-.4+.8j];
            a = 1/sqrt(2);
            testCase.verifyEqual(cfg.MIMO.TxScale,a,'AbsTol',1e-14);
            % Solve the regularized normal equations independently of the helper.
            effective = a*h;
            weight = (effective'*effective+variance*eye(2))\effective';
            response = weight*effective;
            expected = (weight*y)./diag(response);
            expectedSINR = zeros(1,2);
            for stream = 1:2
                other = 3-stream;
                noise = variance*sum(abs(weight(stream,:)).^2);
                expectedSINR(stream) = 10*log10(abs(response(stream,stream))^2 ...
                    /(abs(response(stream,other))^2+noise));
            end
            [actual,sinrDb,usable,singularValues] = ...
                sdr.ofdm.mimoEqualize(y,h,variance,cfg);
            testCase.verifyTrue(usable);
            testCase.verifyEqual(actual,expected,'AbsTol',1e-11);
            testCase.verifyEqual(sinrDb(:),expectedSINR(:),'AbsTol',1e-10);
            testCase.verifyEqual(singularValues(:),svd(h),'AbsTol',1e-12);
        end

        function headerAloneSuppliesPayloadOrderAndLength(testCase)
            cfg = idealConfig();
            cfg.ModulationOrder = 64;
            cfg.NumDataSymbols = 24;
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],55);
            iq = sdr.ofdm.mimoImpair(wave,cfg);
            rxCfg = cfg;
            rxCfg.ModulationOrder = 2;
            rxCfg.NumDataSymbols = 8;
            d = sdr.ofdm.mimoReceive(iq,rxCfg);
            testCase.assertTrue(d.HeaderValid);
            testCase.verifyTrue(d.PayloadCRCValid);
            testCase.verifyEqual(d.Bits,ref.Bits);
            payloadStart = ref.FrameLength-cfg.GuardSamples ...
                -cfg.NumDataSymbols*(cfg.Nfft+cfg.CyclicPrefix)+1;
            wave(payloadStart:end-cfg.GuardSamples,:) = 0;
            damaged = sdr.ofdm.mimoReceive(sdr.ofdm.mimoImpair(wave,cfg),rxCfg);
            testCase.verifyTrue(damaged.HeaderValid);
            testCase.verifyFalse(damaged.PayloadCRCValid);
        end

        function rejectsForeignHeaderAndTruncatedPayload(testCase)
            cfg = idealConfig();
            [wave,ref] = sdr.ofdm.mimoTransmit(cfg,[],29);
            iq = sdr.ofdm.mimoImpair(wave,cfg);
            foreignCfg = cfg; foreignCfg.PeerAddress = 9;
            foreign = sdr.ofdm.mimoReceive(iq,foreignCfg);
            testCase.verifyFalse(foreign.HeaderValid);
            testCase.verifyFalse(foreign.PayloadCRCValid);
            last = ref.HeaderLength+2*ref.TrainingLength ...
                +floor(cfg.NumDataSymbols/2)*(cfg.Nfft+cfg.CyclicPrefix);
            truncated = sdr.ofdm.mimoReceive(iq(1:last,:),cfg);
            testCase.verifyTrue(truncated.HeaderValid);
            testCase.verifyFalse(truncated.PayloadCRCValid);
            testCase.verifyEmpty(truncated.Bits);
        end
    end
end

function cfg = idealConfig()
cfg = sdr.ofdm.mimoConfig();
cfg.TimingBackoff = 0;
cfg.Simulation.SNRdB = Inf;
cfg.Simulation.CFOHz = 0;
cfg.Simulation.SampleClockOffsetPPM = 0;
cfg.Simulation.DelaySamples = 0;
cfg.Simulation.PhaseRadians = 0;
end
