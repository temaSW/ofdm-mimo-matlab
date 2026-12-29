classdef TestOFDM < matlab.unittest.TestCase
    %TESTOFDM Acquisition and tracking without using a connected SDR.
    methods (Test)
        function protectsEachRepeatedIQCopy(testCase)
            cfg = sdr.ofdm.config();
            cfg.Simulation.SNRdB = 40;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = 1;
            cfg.Simulation.NumFrames = 6;
            [waveform,reference] = sdr.ofdm.transmit(cfg);
            waveform = waveform+0.06*exp(0.4j)*conj(waveform);
            tr = sdr.ofdm.training(cfg);
            clean = sdr.ofdm.impair(waveform,cfg);
            stream = RandStream('mt19937ar','Seed',142);
            for copy = 1:3
                iq = clean;
                first = cfg.Simulation.DelaySamples+2*tr.FrameLength ...
                    +numel(tr.Short)+cfg.LongPrefix+2*cfg.Nfft ...
                    +(copy-1)*(cfg.LongPrefix+cfg.Nfft)+cfg.LongPrefix+1;
                indices = first+(0:cfg.Nfft-1);
                iq(indices) = iq(indices)+0.8*(randn(stream,cfg.Nfft,1) ...
                    +1j*randn(stream,cfg.Nfft,1));
                d = sdr.ofdm.receive(iq,cfg);
                frame = d.Frames(3);
                evm = 100*sqrt(mean(abs(frame.Symbols-reference.Symbols).^2,'all'));
                testCase.verifyLessThan(evm,3);
                testCase.verifyEqual(frame.Bits,reference.Bits);
                testCase.verifyEqual(frame.IQTrainingState,"accepted");
                testCase.verifyFalse(frame.IQTrainingCopiesUsed(copy));
                testCase.verifyEqual(nnz(frame.IQTrainingCopiesUsed),2);
                if copy==1
                    cfg.ProtectIQTraining = false;
                    unprotected = sdr.ofdm.receive(iq,cfg);
                    badEVM = 100*sqrt(mean(abs(unprotected.Frames(3).Symbols ...
                        -reference.Symbols).^2,'all'));
                    testCase.verifyGreaterThan(badEVM,5*evm);
                    cfg.ProtectIQTraining = true;
                end
            end
        end

        function fallsBackWithoutDroppingInconsistentFrame(testCase)
            cfg = sdr.ofdm.config();
            cfg.Simulation.SNRdB = 40;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = 1;
            cfg.Simulation.NumFrames = 6;
            waveform = sdr.ofdm.transmit(cfg);
            waveform = waveform+0.06j*conj(waveform);
            iq = sdr.ofdm.impair(waveform,cfg);
            tr = sdr.ofdm.training(cfg);
            stream = RandStream('mt19937ar','Seed',143);
            % With two OR three independent corrupted copies there is no pair.
            for damaged = [2 3]
                input = iq;
                for copy = 1:damaged
                    first = cfg.Simulation.DelaySamples+2*tr.FrameLength ...
                        +numel(tr.Short)+cfg.LongPrefix+2*cfg.Nfft ...
                        +(copy-1)*(cfg.LongPrefix+cfg.Nfft)+cfg.LongPrefix+1;
                    indices = first+(0:cfg.Nfft-1);
                    input(indices) = input(indices)+0.8*(randn(stream,cfg.Nfft,1) ...
                        +1j*randn(stream,cfg.Nfft,1));
                end
                d = sdr.ofdm.receive(input,cfg);
                testCase.verifyEqual(numel(d.Frames),6);
                testCase.verifyEqual(d.Frames(3).IQTrainingState,"fallback-inconsistent");
                testCase.verifyFalse(d.Frames(3).IQCorrectionApplied);
                cfg.CompensateIQ = false;
                plain = sdr.ofdm.receive(input,cfg);
                testCase.verifyEqual(d.Frames(3).Symbols,plain.Frames(3).Symbols,'AbsTol',1e-12);
                cfg.CompensateIQ = true;
            end
        end

        function retainsLegacyTrainingFormats(testCase)
            cfg = sdr.ofdm.config();
            cfg = rmfield(cfg,{'IQTrainingCopies','ProtectIQTraining','IQTrainingMaxNMSE'});
            tr = sdr.ofdm.training(cfg);
            testCase.verifyEqual(tr.FrameLength,3104);
            testCase.verifyEqual(tr.IQTrainingCopies,1);
            cfg.Simulation.SNRdB = Inf;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = 1;
            o = ofdmBench(cfg);
            testCase.verifyEqual(o.metrics.BER,0);
            testCase.verifyEqual(o.decoded.Frames(1).IQTrainingState,"single");
            cfg.IQCalibration = false;
            tr = sdr.ofdm.training(cfg);
            testCase.verifyEqual(tr.FrameLength,3008);
            o = ofdmBench(cfg);
            testCase.verifyEqual(o.metrics.BER,0);
            testCase.verifyFalse(o.decoded.Frames(1).IQCorrectionApplied);
        end

        function localizesTrainingAndPayloadBursts(testCase)
            cfg = sdr.ofdm.config();
            cfg.IQTrainingCopies = 1; % Diagnose the original unprotected format.
            cfg.Simulation.SNRdB = 40;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = 1;
            cfg.Simulation.NumFrames = 8;
            waveform = sdr.ofdm.transmit(cfg);
            training = sdr.ofdm.training(cfg);
            iq = sdr.ofdm.impair(waveform,cfg);
            stream = RandStream('mt19937ar','Seed',41);
            amplitude = 0.5*sqrt(mean(abs(waveform).^2)/2);
            thirdStart = cfg.Simulation.DelaySamples+2*training.FrameLength ...
                +numel(training.Short)+cfg.LongPrefix+2*cfg.Nfft+cfg.LongPrefix+1;
            payloadStart = cfg.Simulation.DelaySamples+5*training.FrameLength ...
                +training.PayloadOffset+7*training.SymbolLength+cfg.CyclicPrefix+1;
            for first = [thirdStart,payloadStart]
                indices = first+(0:cfg.Nfft-1);
                iq(indices) = iq(indices)+amplitude*(randn(stream,cfg.Nfft,1) ...
                    +1j*randn(stream,cfg.Nfft,1));
            end
            report = sdr.ofdm.diagnoseEVM(iq,cfg);
            frames = report.frames;
            testCase.verifyEqual(height(frames),8);
            testCase.verifyGreaterThan(frames.TrainingSNRdB(3),30);
            testCase.verifyGreaterThan(frames.EVMPercent(3),10);
            testCase.verifyGreaterThan(frames.IQLTFResidualDb(3) ...
                -median(frames.IQLTFResidualDb([1 2 4 5 6 7 8])),15);
            testCase.verifyGreaterThan(frames.MaxSymbolEVM(6), ...
                3*frames.MedianSymbolEVM(6));
            testCase.verifyGreaterThan(frames.PayloadResidualDb(6) ...
                -median(frames.PayloadResidualDb([1 2 4 5 7 8])),10);
        end

        function oversampledRoundTripPreservesBand(testCase)
            testCase.assumeNotEmpty(which('resample'));
            cfg = sdr.ofdm.config();
            [waveform,reference] = sdr.ofdm.transmit(cfg);
            [up,b] = sdr.resampleIQ(waveform,4,1,Periodic=true);
            down = sdr.resampleIQ(repmat(up,5,1),1,4);
            decoded = sdr.ofdm.receive(down,cfg);
            testCase.verifyGreaterThanOrEqual(numel(decoded.Frames),4);
            frame = decoded.Frames(2);
            testCase.verifyEqual(frame.Bits,reference.Bits);
            evm = 100*sqrt(mean(abs(frame.Symbols-reference.Symbols).^2,'all'));
            % Finite CP16 does not contain every tail of the 193-tap RF FIR.
            testCase.verifyLessThan(evm,0.5);
            frequency = (1:26).'/64/4;
            response = exp(-2j*pi*frequency*(0:numel(b)-1))*b(:)/4;
            ripple = 20*log10(max(abs(response))/min(abs(response)));
            testCase.verifyLessThan(ripple,0.01);
            cfg.Radio.OversamplingFactor = 3;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoInvalidOversampling');
        end

        function compensatesImageUsingTrainingOnly(testCase)
            cfg = sdr.ofdm.config();
            cfg.Simulation.SNRdB = 40;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = [1;0;0.15j];
            [waveform,reference] = sdr.ofdm.transmit(cfg);
            waveform = waveform+0.06*exp(0.4j)*conj(waveform);
            iq = sdr.ofdm.impair(waveform,cfg);
            decoded = sdr.ofdm.receive(iq,cfg);
            testCase.verifyGreaterThanOrEqual(numel(decoded.Frames),4);
            frame = decoded.Frames(2);
            testCase.verifyEqual(frame.Bits,reference.Bits);
            evm = 100*sqrt(mean(abs(frame.Symbols-reference.Symbols).^2,'all'));
            testCase.verifyLessThan(evm,3);
            cfg.CompensateIQ = false;
            plain = sdr.ofdm.receive(iq,cfg);
            plainEVM = 100*sqrt(mean(abs(plain.Frames(2).Symbols-reference.Symbols).^2,'all'));
            testCase.verifyGreaterThan(plainEVM,3*evm);
        end

        function diagnosesWeakPeriodicFrame(testCase)
            cfg = sdr.ofdm.config();
            waveform = sdr.ofdm.transmit(cfg);
            stream = RandStream('mt19937ar','Seed',98);
            x = [zeros(137,1);repmat(waveform,64,1)];
            n = (0:numel(x)-1).';
            iq = x.*exp(1j*2*pi*50/cfg.SampleRateHz*n) ...
                +3*sqrt(mean(abs(x).^2)/2) ...
                *(randn(stream,size(x))+1j*randn(stream,size(x)));
            report = sdr.ofdm.inspectCapture(iq,cfg);
            testCase.verifyGreaterThan(report.BestFoldedScore,0.6);
            testCase.verifyEqual(report.BestFoldCFOHz,50,'AbsTol',5);
            testCase.verifyGreaterThan(report.FramePeriods,60);
        end

        function guardsPairedCaptureBeforeHardwareAccess(testCase)
            cfg = sdr.ofdm.config("antennas");
            waveform = sdr.ofdm.transmit(cfg);
            cfg.Radio.CaptureBackground = true;
            cfg.Radio.RxGainSource = "AGC Slow Attack";
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoBackgroundNeedsManualGain');
            cfg.Radio.RxGainSource = "Manual";
            cfg.Radio.CaptureSamples = 1e6;
            cfg.Radio.MaxReadAttempts = 8;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoCaptureTooLong');
        end

        function idealRoundTrip(testCase)
            cfg = sdr.ofdm.config();
            cfg.Simulation.SNRdB = Inf;
            cfg.Simulation.CFOHz = 0;
            cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.ChannelTaps = 1;
            output = ofdmBench(cfg);
            testCase.verifyEqual(output.metrics.BER,0);
            testCase.verifyLessThan(output.metrics.EVMPercent,1e-8);
            testCase.verifyEqual(output.metrics.Frames,cfg.Simulation.NumFrames);
        end

        function acquiresImpairedFrames(testCase)
            cfg = sdr.ofdm.config();
            output = ofdmBench(cfg);
            testCase.verifyGreaterThanOrEqual(output.metrics.Frames,4);
            testCase.verifyLessThan(output.metrics.BER,1e-3);
            testCase.verifyLessThan(output.metrics.EVMPercent,15);
            testCase.verifyLessThan(abs(output.metrics.MeanCFOHz-cfg.Simulation.CFOHz),100);
            testCase.verifyEqual(output.metrics.MeanTrainingSNRdB, ...
                cfg.Simulation.SNRdB,'AbsTol',4);
        end

        function tracksNegativeCfoAndClockDrift(testCase)
            cfg = sdr.ofdm.config();
            cfg.NumDataSymbols = 128;
            cfg.Simulation.CFOHz = -22000;
            cfg.Simulation.SNRdB = 35;
            cfg.Simulation.ChannelTaps = [1;0;0.2j];
            for ppm = [-300,300]
                cfg.Simulation.SampleClockOffsetPPM = ppm;
                output = ofdmBench(cfg);
                testCase.verifyGreaterThanOrEqual(output.metrics.Frames,4);
                testCase.verifyLessThan(output.metrics.BER,1e-3);
                testCase.verifyLessThan(abs(output.metrics.MeanCFOHz+22000),100);
                testCase.verifyLessThan(abs(output.metrics.MeanSampleClockOffsetPPM-ppm),100);
                testCase.verifyGreaterThan(max(abs(output.decoded.Frames(1).TimingShiftSamples)),0);
            end
        end

        function rejectsNoiseAndTruncatedFrames(testCase)
            cfg = sdr.ofdm.config();
            stream = RandStream('mt19937ar','Seed',21);
            noise = randn(stream,15000,1)+1j*randn(stream,15000,1);
            decoded = sdr.ofdm.receive(noise,cfg);
            testCase.verifyEmpty(decoded.Frames);
            waveform = sdr.ofdm.transmit(cfg);
            decoded = sdr.ofdm.receive(waveform(1:1000),cfg);
            testCase.verifyEmpty(decoded.Frames);
        end

        function rejectsUnsafeRadioSettingsBeforeAccess(testCase)
            cfg = sdr.ofdm.config();
            waveform = sdr.ofdm.transmit(cfg);
            cfg.Radio.TxGainDb = -10;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoUnsafeDirectCable');
            cfg.Radio.TxGainDb = -50;
            cfg.Radio.PeakAmplitude = 0.5;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoUnsafeDirectCable');
        end

        function validatesGainModeBeforeHardwareAccess(testCase)
            cfg = sdr.ofdm.config("antennas");
            cfg.Radio.RxGainSource = "automatic";
            waveform = sdr.ofdm.transmit(cfg);
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoInvalidGainSource');
            cfg.Radio.RxGainSource = "AGC Slow Attack";
            cfg.Radio.Connection = "cable";
            cfg.Radio.TxGainDb = -10;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoUnsafeDirectCable');
        end

        function requiresExplicitAntennaConnection(testCase)
            cfg = sdr.ofdm.config("antennas");
            waveform = sdr.ofdm.transmit(cfg);
            cfg.Radio.Connection = "cable";
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoUnsafeDirectCable');
            cfg.Radio.Connection = "antennas";
            testCase.verifyError(@() sdr.plutoCapture(zeros(size(waveform)),cfg.Radio), ...
                'sdr:PlutoZeroWaveform');
            cfg.Radio.PeakAmplitude = 0.81;
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoUnsafeAntennaLevel');
            cfg.Radio.PeakAmplitude = 0.8;
            cfg.Radio.Connection = "unknown";
            testCase.verifyError(@() sdr.plutoCapture(waveform,cfg.Radio), ...
                'sdr:PlutoInvalidConnection');
        end
    end
end
