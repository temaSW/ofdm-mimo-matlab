classdef TestMUFDD < matlab.unittest.TestCase
    methods (Test)
        function explicitCSIClosesLoop(testCase)
            cfg = sdr.ofdm.muFDDConfig(); before = rng;
            out = ofdmMUFDDBench(cfg);
            testCase.verifyEqual(rng,before);
            testCase.verifyEqual(out.metrics.PayloadsDelivered,[3 3]);
            testCase.verifyEqual(out.metrics.PositiveACKs,[3 3]);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
            testCase.verifyEqual(out.metrics.MUCycles,3);
            testCase.verifyFalse(out.metrics.HardwareUsed);
            testCase.verifyGreaterThan(out.metrics.CSIPayloadBits,0);
            testCase.verifyEqual(out.metrics.FeedbackPayloadBits,2653);
            testCase.verifyLessThanOrEqual(max(out.history.TxPeak),cfg.MU.PeakAmplitude);
            slots = out.timeline;
            testCase.verifyGreaterThanOrEqual(slots.StartSeconds(2:end),slots.EndSeconds(1:end-1));
            testCase.verifyTrue(any(slots.Kind=="dl-sounding"));
            testCase.verifyNotEqual(out.frames{1}.Reference{1}.Bits,out.frames{1}.Reference{2}.Bits);
            testCase.verifySize(out.frames{1}.Receivers{1}.IQ,[size(out.frames{1}.TxIQ,1) 1]);
        end
        function uplinkAndCalibrationCannotSubstituteDL(testCase)
            cfg = cleanConfig(); a = ofdmMUFDDBench(cfg);
            cfg.MU.UplinkChannelTaps = reshape([.1j 1 -.8j .2],1,2,2);
            cfg.MU.Calibration = [50j .01];
            b = ofdmMUFDDBench(cfg);
            testCase.verifyEqual(a.frames{1}.Precoder,b.frames{1}.Precoder,'AbsTol',1e-12);
            testCase.verifyEqual(b.metrics.BER,[0 0]);
        end
        function frequencySelectiveAndDifferentRFResponses(testCase)
            cfg = cleanConfig();
            cfg.MU.ChannelTaps(4,:,:) = .08j*cfg.MU.ChannelTaps(1,:,:);
            cfg.MU.BSTxResponse = [1 2*exp(1.5j)];
            cfg.MU.UERxResponse = [.7j 1.3];
            cfg.MU.UplinkChannelTaps(3,:,:) = .05;
            out = ofdmMUFDDBench(cfg);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
        end
        function quantizationCRCAndTruncation(testCase)
            cfg = cleanConfig(); out = ofdmMUFDDBench(cfg);
            bits = out.feedback{1}.TxBits{1};
            [packet,h,ok] = sdr.ofdm.muDecodeCSI(bits,52);
            testCase.verifyTrue(ok); testCase.verifyEqual(packet.Sequence,65535);
            expected = out.feedback{1}.Sounding.Receivers{1}.ChannelEstimate;
            testCase.verifyLessThan(max(abs(h-expected),[],'all'),.001);
            bits(160) = ~bits(160);
            [~,~,ok] = sdr.ofdm.muDecodeCSI(bits,52); testCase.verifyFalse(ok);
            [~,~,ok] = sdr.ofdm.muDecodeCSI(bits(1:150),52); testCase.verifyFalse(ok);
            [~,~,ok] = sdr.ofdm.muDecodeCSI(out.feedback{1}.TxBits{1},51); testCase.verifyFalse(ok);
        end
        function feedbackLossAndAge(testCase)
            cfg = cleanConfig(); cfg.MU.DropFeedback(1,1) = true;
            out = ofdmMUFDDBench(cfg);
            testCase.verifyEqual(out.history.Scheduled(1,:),[false true]);
            testCase.verifyTrue(out.history.MU(2));
            cfg = cleanConfig(); cfg.MU.MaxCSIAgeSeconds = 0;
            out = ofdmMUFDDBench(cfg); testCase.verifyEqual(out.metrics.MUCycles,0);
            testCase.verifyFalse(any(out.history.Scheduled,'all'));
            cfg = cleanConfig(); cfg.MU.FeedbackDelaySeconds(:,1) = 1;
            out = ofdmMUFDDBench(cfg); testCase.verifyFalse(any(out.history.Scheduled(:,1)));
        end
        function independentACKAndMCS(testCase)
            cfg = cleanConfig(); cfg.MU.AdaptMCS = true;
            cfg.MU.DropFeedback(2,1) = true;
            out = ofdmMUFDDBench(cfg);
            testCase.verifyEqual(out.history.FeedbackACK(1,:),[false true]);
            testCase.verifyEqual(out.history.MCS(2,1),cfg.MU.InitialMCS);
            testCase.verifyGreaterThan(out.history.MCS(2,2),cfg.MU.InitialMCS);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
        end
        function rankDeficientAndMissingUL(testCase)
            cfg = cleanConfig(); cfg.MU.ChannelTaps = ones(1,2,2);
            out = ofdmMUFDDBench(cfg); testCase.verifyEqual(out.metrics.MUCycles,0);
            testCase.verifyEqual(sum(out.history.Scheduled,2),ones(3,1));
            cfg = cleanConfig(); cfg.MU.UplinkChannelTaps(:) = 0;
            out = ofdmMUFDDBench(cfg); testCase.verifyFalse(any(out.history.Scheduled,'all'));
        end
        function radioPreparationIsInert(testCase)
            plan = sdr.ofdm.muFDDRadioPlan();
            testCase.verifyFalse(plan.HardwareUsed);
            testCase.verifyFalse(plan.ExecutionEnabled);
            testCase.verifyFalse(plan.BackendImplemented);
            testCase.verifyEqual(plan.BSTxFrequencyHz,plan.UERxFrequencyHz);
            testCase.verifyEqual(plan.BSRxFrequencyHz,plan.UETxFrequencyHz);
            testCase.verifyNotEqual(plan.BSTxFrequencyHz,plan.BSRxFrequencyHz);
            testCase.verifyLessThanOrEqual(plan.BS.PeakAmplitude,.4);
        end
        function rejectsHardwareAndInvalidConfig(testCase)
            cfg = cleanConfig(); cfg.Mode = "pluto";
            testCase.verifyError(@()ofdmMUFDDBench(cfg),'sdr:ofdm:MUModelOnly');
            cfg = cleanConfig(); cfg.MU.UplinkFrequencyHz = cfg.MU.DownlinkFrequencyHz;
            testCase.verifyError(@()ofdmMUFDDBench(cfg),'sdr:ofdm:MUConfig');
        end
    end
end

function cfg = cleanConfig()
cfg = sdr.ofdm.muFDDConfig(); cfg.MU.NoiseVariance = 0; cfg.MU.Precoder = "zf";
end
