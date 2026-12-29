classdef TestMUTDD < matlab.unittest.TestCase
    %TESTMUTDD Reciprocal CSI from legacy feedback and independent UE payloads.
    methods (Test)
        function closesLoopWithoutCSIPayload(testCase)
            cfg = cleanConfig();
            before = rng;
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(rng,before);
            testCase.verifyFalse(out.metrics.HardwareUsed);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
            testCase.verifyEqual(out.metrics.PayloadsDelivered,[3 3]);
            testCase.verifyEqual(out.metrics.PositiveACKs,[3 3]);
            testCase.verifyEqual(out.metrics.MUCycles,3);
            testCase.verifyEqual(out.metrics.CSIPayloadBits,0);
            testCase.verifyTrue(all(out.history.FeedbackAccepted,'all'));
            for user = 1:2
                testCase.verifySize(out.feedback{1}.TxBits{user},[77 1]);
                [packet,valid] = sdr.ofdm.decodeControl(out.feedback{1}.TxBits{user});
                testCase.verifyTrue(valid);
                testCase.verifyFalse(packet.ACK);
                testCase.verifyEqual(packet.SourceAddress,cfg.MU.UserAddresses(user));
                control = sdr.ofdm.controlConfig(cfg);
                training = sdr.ofdm.training(control);
                testCase.verifySize(out.feedback{1}.RxIQ{user},[training.FrameLength 2]);
            end
            testCase.verifyNotEqual(out.frames{1}.Reference{1}.Bits, ...
                out.frames{1}.Reference{2}.Bits);
            testCase.verifyLessThanOrEqual(max(out.history.TxPeak),cfg.MU.PeakAmplitude);
            slots = out.timeline;
            testCase.verifyGreaterThanOrEqual(slots.StartSeconds(2:end),slots.EndSeconds(1:end-1));
        end

        function zfSuppressesCrossUserChannel(testCase)
            cfg = cleanConfig();
            h = reshape([1 .2 .3 1],1,2,2);
            [w,selected] = sdr.ofdm.muPrecode(h,[true true],cfg.MU);
            effective = reshape(h,2,2)*reshape(w,2,2);
            testCase.verifyTrue(all(selected));
            testCase.verifyLessThan(abs(effective(1,2))+abs(effective(2,1)),1e-10);
            testCase.verifyEqual(sum(abs(w(:)).^2),cfg.MU.TotalGridPower,'AbsTol',1e-12);
        end

        function calibrationRestoresSpatialNulls(testCase)
            cfg = cleanConfig();
            cfg.MU.BSTxResponse = [1 2*exp(1.5j)];
            cfg.MU.BSRxResponse = [1 .5*exp(-.8j)];
            cfg.MU.Calibration = cfg.MU.BSTxResponse./cfg.MU.BSRxResponse;
            corrected = ofdmMUTDDBench(cfg);
            cfg.MU.Calibration = [1 1];
            uncorrected = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(corrected.metrics.BER,[0 0]);
            testCase.verifyLessThan(max(corrected.history.EVMPct,[],'all'),1e-8);
            testCase.verifyGreaterThan(max(uncorrected.history.EVMPct,[],'all'),10);
        end

        function independentUsersMayHaveDifferentScalarRFResponses(testCase)
            cfg = cleanConfig();
            cfg.MU.UETxResponse = [.4*exp(1j) 1.8*exp(-2j)];
            cfg.MU.UERxResponse = [1.3*exp(-.5j) .6*exp(.7j)];
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
            testCase.verifyEqual(out.metrics.MUCycles,3);
        end

        function frequencySelectiveReciprocalChannel(testCase)
            cfg = cleanConfig();
            cfg.MU.ChannelTaps(4,:,:) = .08j*cfg.MU.ChannelTaps(1,:,:);
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
            testCase.verifyEqual(out.metrics.PayloadsDelivered,[3 3]);
        end

        function lostACKDoesNotUndoDeliveryOrOtherUserACK(testCase)
            cfg = cleanConfig();
            cfg.MU.DropFeedback(2,1) = true;
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.metrics.PayloadsDelivered,[3 3]);
            testCase.verifyEqual(out.history.FeedbackACK(1,:),[false true]);
            testCase.verifyEqual(out.history.FeedbackAccepted(1,:),[false true]);
        end

        function missingStartupCSISelectsSingleUser(testCase)
            cfg = cleanConfig();
            cfg.MU.DropFeedback(1,1) = true;
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.history.Scheduled(1,:),[false true]);
            testCase.verifyFalse(out.history.MU(1));
            testCase.verifyTrue(out.history.MU(2));
            testCase.verifyEqual(out.history.ComparedBits(1,1),0);
        end

        function staleAndLateFeedbackCannotEnableMU(testCase)
            cfg = cleanConfig();
            cfg.MU.MaxCSIAgeSeconds = 0;
            stale = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(stale.metrics.MUCycles,0);
            testCase.verifyFalse(any(stale.history.Scheduled,'all'));
            testCase.verifyTrue(all(isnan(stale.metrics.BER)));
            cfg = cleanConfig();
            cfg.MU.FeedbackDelaySeconds(:,1) = 1;
            late = ofdmMUTDDBench(cfg);
            testCase.verifyFalse(any(late.history.Scheduled(:,1)));
            testCase.verifyTrue(all(late.history.PayloadCRCValid(:,2)));
        end

        function collinearUsersFallBackToSU(testCase)
            cfg = cleanConfig();
            cfg.MU.ChannelTaps = ones(1,2,2);
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.metrics.MUCycles,0);
            testCase.verifyEqual(sum(out.history.Scheduled,2),ones(3,1));
            testCase.verifyEqual(sum(out.metrics.PayloadsDelivered),3);
        end

        function finiteNoiseRZFModelAndProvenance(testCase)
            cfg = sdr.ofdm.muConfig();
            run = sdr.runExperiment(@ofdmMUTDDBench,cfg);
            testCase.verifyEqual(run.output.metrics.PayloadsDelivered,[3 3]);
            testCase.verifyEqual(run.artifactPath,"");
            testCase.verifyTrue(isfield(run.metadata,'sourceSnapshot'));
            testCase.verifyGreaterThan(run.output.metrics.SumGoodputBitsPerSecond,0);
        end

        function acceptedRecommendationsControlEachUserMCS(testCase)
            cfg = cleanConfig();
            cfg.MU.AdaptMCS = true;
            cfg.MU.DropFeedback(2,1) = true;
            out = ofdmMUTDDBench(cfg);
            testCase.verifyEqual(out.history.MCS(2,1),cfg.MU.InitialMCS);
            testCase.verifyGreaterThan(out.history.MCS(2,2),cfg.MU.InitialMCS);
            testCase.verifyGreaterThan(out.history.MCS(3,1),cfg.MU.InitialMCS);
            testCase.verifyEqual(out.metrics.BER,[0 0]);
        end

        function rejectsHardwareModeAndInvalidResponses(testCase)
            cfg = cleanConfig(); cfg.Mode = "pluto";
            testCase.verifyError(@()ofdmMUTDDBench(cfg),'sdr:ofdm:MUModelOnly');
            cfg = cleanConfig(); cfg.MU.BSRxResponse(2) = 0;
            testCase.verifyError(@()ofdmMUTDDBench(cfg),'sdr:ofdm:MUConfig');
        end
    end
end

function cfg = cleanConfig()
cfg = sdr.ofdm.muConfig();
cfg.MU.NoiseVariance = 0;
cfg.MU.Precoder = "zf";
end
