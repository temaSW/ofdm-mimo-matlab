classdef TestNumerology < matlab.unittest.TestCase
    %TESTNUMEROLOGY Decode configurable PHY formats without a radio or TX bits.
    methods (Test)
        function largeFftDetectsEveryCompleteRepeatedFrame(testCase)
            cfg = format(1024); cfg.NumDataSymbols = 8;
            waveform = sdr.ofdm.transmit(cfg);
            decoded = sdr.ofdm.receive([zeros(2048,1);repmat(waveform,6,1);zeros(2048,1)],cfg);
            testCase.verifyEqual(numel(decoded.Frames),6);
        end

        function shortCirProjectionReducesTrainingNoise(testCase)
            cfg = format(1024); cfg.CompensateIQ = false;
            [waveform,reference] = sdr.ofdm.transmit(cfg);
            tr = sdr.ofdm.training(cfg);
            iq = [zeros(2048,1);waveform;zeros(2048,1)];
            random = RandStream('mt19937ar','Seed',301);
            first = 2048+numel(tr.Short)+cfg.LongPrefix+1;
            idx = first+(0:2*cfg.Nfft-1);
            iq(idx) = iq(idx)+0.08*(randn(random,numel(idx),1)+1j*randn(random,numel(idx),1));
            plain = sdr.ofdm.receive(iq,cfg);
            cfg.ChannelEstimator = "cp-ls";
            projected = sdr.ofdm.receive(iq,cfg);
            testCase.assertNotEmpty(plain.Frames);
            testCase.assertNotEmpty(projected.Frames);
            a = mean(abs(plain.Frames(1).Symbols-reference.Symbols).^2,'all');
            b = mean(abs(projected.Frames(1).Symbols-reference.Symbols).^2,'all');
            testCase.verifyLessThan(b,0.5*a);
            testCase.verifyEqual(projected.Frames(1).Bits,reference.Bits);
            testCase.verifyEqual(projected.Frames(1).TrainingSNRdB,plain.Frames(1).TrainingSNRdB);
        end

        function allSupportedFftsAndModulationsDecode(testCase)
            before = rng;
            for n = [32 64 128 256 512 1024]
                cfg = format(n);
                for order = [2 4 16 64 256 1024]
                    cfg.ModulationOrder = order;
                    [waveform,reference] = sdr.ofdm.transmit(cfg);
                    iq = [zeros(cfg.GuardSamples,1);waveform;zeros(cfg.GuardSamples,1)];
                    decoded = sdr.ofdm.receive(iq,cfg);
                    testCase.assertNotEmpty(decoded.Frames,sprintf('FFT %d, M %d',n,order));
                    frame = decoded.Frames(1);
                    testCase.verifyEqual(frame.Bits,reference.Bits);
                    testCase.verifyEqual(size(frame.InputPSD),[n cfg.NumDataSymbols]);
                    testCase.verifyLessThan(max(abs(frame.Symbols-reference.Symbols),[],'all'),1e-8);
                end
            end
            testCase.verifyEqual(rng,before);
        end

        function pilotsPrefixesAndIqCorrectionFollowConfiguration(testCase)
            for cp = [2 8 32]
                cfg = format(128);
                cfg.CyclicPrefix = cp; cfg.TimingBackoff = min(4,cp/2);
                cfg.PilotCarriers = [-45;-30;-15;-3;3;15;30;45];
                if cp==2, cfg.PilotCarriers = [-30;30]; end
                cfg.ModulationOrder = 64;
                [waveform,reference] = sdr.ofdm.transmit(cfg);
                iq = [zeros(cfg.GuardSamples,1);waveform+0.04j*conj(waveform);zeros(cfg.GuardSamples,1)];
                decoded = sdr.ofdm.receive(iq,cfg);
                testCase.assertNotEmpty(decoded.Frames);
                testCase.verifyEqual(decoded.Frames(1).Bits,reference.Bits);
                testCase.verifyTrue(decoded.Frames(1).IQCorrectionApplied);
                testCase.verifySize(decoded.Frames(1).Symbols, ...
                    [numel(cfg.ActiveCarriers)-numel(cfg.PilotCarriers),cfg.NumDataSymbols]);
            end
        end

        function adaptiveNewCarrierMapCompletesDecodedFeedback(testCase)
            cfg = format(32); cfg.Radio.OversamplingFactor = 1;
            cfg.Radio.Normalization = "rms"; % This test isolates carrier-map ACM.
            defaults = sdr.ofdm.adaptiveConfig(); cfg.Adaptive = defaults.Adaptive;
            stream = sdr.ofdm.AdaptiveStream(cfg,8192);
            for cycle = 1:3
                stream.accept(stream.nextBlock(cycle),false);
                testCase.verifyEqual(stream.Stage,"feedback");
                stream.accept(stream.nextBlock(cycle),false);
            end
            testCase.verifyEqual(stream.DeliveredFrames,3);
            testCase.verifyEqual(stream.FeedbackAccepted,3);
            testCase.verifyEqual(stream.CRCFailures,0);
            testCase.verifyEqual([stream.History.TxMCS],[0 5 5]);
            data = numel(cfg.ActiveCarriers)-numel(cfg.PilotCarriers);
            testCase.verifyEqual(stream.DeliveredBits,data*cfg.NumDataSymbols*21-3*40);
        end

        function controlGrowsToFitSmallDataMap(testCase)
            cfg = format(32);
            cfg.ActiveCarriers = [-4:-1,1:4].';
            cfg.PilotCarriers = [-3;-2;-1;1;2;3];
            control = sdr.ofdm.controlConfig(cfg);
            testCase.verifyEqual(control.NumDataSymbols,39);
            packet = struct('Type',1,'Sequence',317,'MCS',2,'SNRdB',25,'ACK',false);
            packet = sdr.ofdm.addressControl(packet,cfg);
            bits = sdr.ofdm.encodeControl(packet);
            waveform = sdr.ofdm.transmit(control,[bits;false(1,1)]);
            decoded = sdr.ofdm.receive([zeros(128,1);waveform;zeros(128,1)],control);
            testCase.assertNotEmpty(decoded.Frames);
            [received,valid] = sdr.ofdm.decodeControl(decoded.Frames(1).Bits);
            testCase.verifyTrue(valid);
            testCase.verifyEqual(received,packet);
        end

        function rejectsUnsupportedAndInconsistentNumerology(testCase)
            cfg = format(64);
            invalid = cfg; invalid.Nfft = 96;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Numerology');
            invalid = cfg; invalid.CyclicPrefix = 7;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Numerology');
            invalid = cfg; invalid.ShortPeriod = 8;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Numerology');
            invalid = cfg; invalid.LongPrefix = cfg.Nfft+1;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Numerology');
            invalid = cfg; invalid.TimingBackoff = cfg.CyclicPrefix;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Numerology');
            invalid = cfg; invalid.ActiveCarriers(1) = -32;
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Carriers');
            invalid = cfg; invalid.PilotCarriers = [-21;-7;7;20];
            testCase.verifyError(@()sdr.ofdm.validateNumerology(invalid),'sdr:ofdm:Carriers');
        end
    end
end

function cfg = format(n)
cfg = sdr.ofdm.config();
cfg.Nfft = n; cfg.ShortPeriod = n/4;
cfg.CyclicPrefix = n/8; cfg.LongPrefix = n/2;
cfg.TimingBackoff = min(4,cfg.CyclicPrefix/2);
cfg.GuardSamples = max(128,cfg.CyclicPrefix);
cfg.NumDataSymbols = 8;
k = floor(n*13/32);
if n==32, k = 12; end
cfg.ActiveCarriers = [-k:-1,1:k].';
p = max(1,round(k*0.8));
cfg.PilotCarriers = [-p;p];
end
