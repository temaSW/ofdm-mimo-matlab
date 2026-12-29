classdef TestMIMOFeedback < matlab.unittest.TestCase
    %TESTMIMOFEEDBACK DATA2x2 and independent addressed BPSK feedback IQ.
    methods (Test)
        function closesLoopThroughSingleReverseWaveform(testCase)
            cfg = cleanBenchConfig();
            cfg.Adaptive.ForwardSNRdB = [50 50 50];
            before = rng;
            output = ofdmMIMOBench(cfg);
            testCase.verifyEqual(rng,before);
            testCase.verifyFalse(output.metrics.HardwareUsed);
            testCase.verifyTrue(all(output.history.HeaderValid));
            testCase.verifyTrue(all(output.history.PayloadCRCValid));
            testCase.verifyTrue(all(output.history.FeedbackAccepted));
            testCase.verifyTrue(all(output.history.FeedbackACK));
            testCase.verifyEqual(output.history.DataWaveformChannels,2*ones(3,1));
            testCase.verifyEqual(output.history.FeedbackWaveformChannels,ones(3,1));
            testCase.verifyEqual(output.metrics.BER,0);
            testCase.verifyEqual(output.metrics.PayloadsDelivered,3);
            testCase.verifyGreaterThan(output.metrics.GoodputBitsPerSecond,0);
        end

        function forwardSuccessDoesNotMaskReverseErasureOrNoise(testCase)
            cfg = cleanBenchConfig();
            cfg.Adaptive.ForwardSNRdB = [50 50 50 50];
            cfg.Adaptive.DropFeedbackCycles = [2 3];
            lost = ofdmMIMOBench(cfg);
            testCase.verifyTrue(all(lost.history.PayloadCRCValid));
            testCase.verifyEqual(lost.history.FeedbackAccepted,[true;false;false;true]);
            testCase.verifyFalse(any(lost.history.FeedbackACK(2:3)));
            cfg.Adaptive.DropFeedbackCycles = [];
            cfg.Adaptive.ReverseSNRdB = -40;
            noisy = ofdmMIMOBench(cfg);
            testCase.verifyTrue(all(noisy.history.PayloadCRCValid));
            testCase.verifyFalse(any(noisy.history.FeedbackAccepted));
            testCase.verifyFalse(any(noisy.history.FeedbackACK));
        end

        function adaptsCommonMCSFromDecodedPostEqualizationSINR(testCase)
            cfg = cleanBenchConfig();
            cfg.MIMO.AdaptMCS = true;
            cfg.Adaptive.SNRSmoothingSeconds = 0;
            cfg.Adaptive.ForwardSNRdB = [55 55 18 18];
            output = ofdmMIMOBench(cfg);
            testCase.verifyEqual(output.history.TxMCS(1),cfg.MIMO.InitialMCS);
            testCase.verifyTrue(output.history.FeedbackAccepted(1));
            testCase.verifyGreaterThan(output.history.NextTxMCS(1), ...
                output.history.TxMCS(1));
            testCase.verifyEqual(output.history.TxMCS(2),output.history.NextTxMCS(1));
            testCase.verifyTrue(output.history.FeedbackAccepted(3));
            testCase.verifyLessThan(output.history.NextTxMCS(3),output.history.TxMCS(3));
            testCase.verifyEqual(output.history.TxMCS(4),output.history.NextTxMCS(3));
            testCase.verifyTrue(all(output.history.HeaderValid));
        end

        function repeatedFeedbackLossHoldsSelectedMCS(testCase)
            cfg = cleanBenchConfig();
            cfg.MIMO.AdaptMCS = true;
            cfg.Adaptive.SNRSmoothingSeconds = 0;
            cfg.Adaptive.ForwardSNRdB = [55 55 55 55 55];
            cfg.Adaptive.DropFeedbackCycles = [2 3 4];
            output = ofdmMIMOBench(cfg);
            selected = output.history.NextTxMCS(1);
            testCase.verifyGreaterThan(selected,cfg.MIMO.InitialMCS);
            testCase.verifyEqual(output.history.FeedbackAccepted, ...
                [true;false;false;false;true]);
            testCase.verifyEqual(output.history.TxMCS(2:5),selected*ones(4,1));
            testCase.verifyEqual(output.history.NextTxMCS(2:4),selected*ones(3,1));
            testCase.verifyFalse(any(output.history.FeedbackACK(2:4)));
        end

        function validNegativeACKCanLowerMCSForRankDeficientData(testCase)
            cfg = cleanBenchConfig();
            cfg.MIMO.AdaptMCS = true;
            cfg.MIMO.ChannelTaps = reshape(ones(2),1,2,2);
            cfg.Adaptive.ForwardSNRdB = [Inf Inf];
            cfg.Adaptive.ReverseSNRdB = Inf;
            output = ofdmMIMOBench(cfg);
            testCase.verifyTrue(all(output.history.HeaderValid));
            testCase.verifyTrue(all(output.history.FeedbackAccepted));
            testCase.verifyFalse(any(output.history.FeedbackACK));
            testCase.verifyEqual(output.history.NextTxMCS,[0;0]);
            testCase.verifyEqual(output.history.TxMCS,[cfg.MIMO.InitialMCS;0]);
        end

        function rankDeficientDataCannotProducePositiveACK(testCase)
            cfg = cleanBenchConfig();
            cfg.MIMO.ChannelTaps = reshape(ones(2),1,2,2);
            cfg.Adaptive.ForwardSNRdB = [Inf Inf];
            cfg.Adaptive.ReverseSNRdB = Inf;
            output = ofdmMIMOBench(cfg);
            testCase.verifyTrue(all(output.history.HeaderValid));
            testCase.verifyFalse(any(output.history.PayloadCRCValid));
            testCase.verifyFalse(any(output.history.FeedbackACK));
            testCase.verifyEqual(output.metrics.PayloadsDelivered,0);
            testCase.verifyEqual(output.metrics.GoodputBitsPerSecond,0);
        end

        function rejectingStaleForeignOrCorruptedFeedbackPreservesMCS(testCase)
            cfg = cleanBenchConfig();
            cfg.DeviceAddress = 4; cfg.PeerAddress = 9;
            p = struct('Type',2,'Sequence',17,'MCS',3,'SNRdB',32,'ACK',true);
            p = sdr.ofdm.addressControl(p,cfg);
            bits = sdr.ofdm.encodeControl(p);
            initial = struct('MCS',1,'MissedFeedback',0);
            accepted = sdr.ofdm.updateFeedback(initial,bits,17,cfg.Adaptive,cfg);
            testCase.verifyTrue(accepted.FeedbackAccepted);
            testCase.verifyEqual(accepted.MCS,3);
            stale = sdr.ofdm.updateFeedback(initial,bits,18,cfg.Adaptive,cfg);
            testCase.verifyFalse(stale.FeedbackAccepted);
            testCase.verifyEqual(stale.MCS,1);
            p.SourceAddress = 8;
            foreign = sdr.ofdm.updateFeedback(initial,sdr.ofdm.encodeControl(p),17,cfg.Adaptive,cfg);
            testCase.verifyFalse(foreign.FeedbackAccepted);
            testCase.verifyEqual(foreign.MCS,1);
            bits(30) = ~bits(30);
            corrupt = sdr.ofdm.updateFeedback(initial,bits,17,cfg.Adaptive,cfg);
            testCase.verifyFalse(corrupt.FeedbackAccepted);
            testCase.verifyEqual(corrupt.MCS,1);
        end

        function versionedHeaderCannotBeMisreadAsLegacyControl(testCase)
            cfg = cleanBenchConfig();
            packet = struct('Type',1,'Sequence',77,'MCS',2,'SNRdB',0, ...
                'ACK',false,'NumStreams',2,'NumDataSymbols',24);
            packet = sdr.ofdm.addressControl(packet,cfg);
            bits = sdr.ofdm.encodeMIMOHeader(packet);
            testCase.verifyNumElements(bits,95);
            [decoded,valid] = sdr.ofdm.decodeMIMOHeader(bits);
            testCase.verifyTrue(valid);
            testCase.verifyEqual(decoded.Sequence,77);
            testCase.verifyEqual(decoded.MCS,2);
            testCase.verifyEqual(decoded.NumStreams,2);
            testCase.verifyEqual(decoded.NumDataSymbols,24);
            [~,legacyValid] = sdr.ofdm.decodeControl(bits);
            testCase.verifyFalse(legacyValid);
            for index = 1:numel(bits)
                bad = bits; bad(index) = ~bad(index);
                [~,valid] = sdr.ofdm.decodeMIMOHeader(bad);
                testCase.verifyFalse(valid);
            end
            [~,valid] = sdr.ofdm.decodeMIMOHeader(bits(1:94));
            testCase.verifyFalse(valid);
            % A valid CRC cannot legitimize a one-stream packet in this mode.
            bad = bits;
            bad(62:63) = [false;true];
            bad(80:95) = sdr.ofdm.crc16(bad(1:79));
            [~,valid] = sdr.ofdm.decodeMIMOHeader(bad);
            testCase.verifyFalse(valid);
            % Oversized, CRC-valid metadata must be rejected before allocation.
            bad = bits;
            bad(64:79) = logical(bitget(uint16(513),16:-1:1)).';
            bad(80:95) = sdr.ofdm.crc16(bad(1:79));
            [~,valid] = sdr.ofdm.decodeMIMOHeader(bad);
            testCase.verifyFalse(valid);
        end
    end
end

function cfg = cleanBenchConfig()
cfg = sdr.ofdm.mimoConfig();
cfg.MIMO.ChannelTaps = reshape([1 .2j;.25 .9],1,2,2);
cfg.MIMO.AdaptMCS = false;
cfg.Adaptive.ReverseSNRdB = 50;
cfg.Simulation.CFOHz = 0;
cfg.Simulation.SampleClockOffsetPPM = 0;
cfg.Simulation.DelaySamples = 37;
cfg.Simulation.PhaseRadians = 0.2;
end
