classdef TestAdaptiveOFDM < matlab.unittest.TestCase
    %TESTADAPTIVEOFDM Uncoded PHY and bidirectional feedback without SDR.
    methods (Test)
        function nackAppliesPeerMCSAndRejectsStaleFeedback(testCase)
            cfg = sdr.ofdm.adaptiveConfig();
            packet = struct('Type',2,'Sequence',1,'MCS',5,'SNRdB',38,'ACK',false);
            bits = sdr.ofdm.encodeControl(packet);
            state = struct('MCS',4,'MissedFeedback',0);
            stale = sdr.ofdm.updateFeedback(state,bits,2,cfg.Adaptive);
            testCase.verifyFalse(stale.FeedbackAccepted);
            testCase.verifyEqual(stale.MCS,4);
            nack = sdr.ofdm.updateFeedback(state,bits,1,cfg.Adaptive);
            testCase.verifyTrue(nack.FeedbackAccepted);
            testCase.verifyEqual(nack.MCS,5);
            packet.ACK = true;
            ack = sdr.ofdm.updateFeedback(state,sdr.ofdm.encodeControl(packet),1,cfg.Adaptive);
            testCase.verifyEqual(ack.MCS,nack.MCS);
            packet.MCS = 3; packet.ACK = false;
            lower = sdr.ofdm.updateFeedback(state,sdr.ofdm.encodeControl(packet),1,cfg.Adaptive);
            testCase.verifyEqual(lower.MCS,3);
        end
        function qamControlAndThresholds(testCase)
            entries = sdr.ofdm.mcsTable();
            testCase.verifyEqual(entries.Order(entries.Enabled),[2;4;16;64;256;1024]);
            testCase.verifyEqual(entries.BitsPerSymbol(5),8);
            cfg = sdr.ofdm.adaptiveConfig();
            p = cfg.Adaptive;
            testCase.verifyNumElements(p.ThresholdsSNRdB,6);
            testCase.verifyTrue(all(isfinite(p.ThresholdsSNRdB)));
            testCase.verifyTrue(all(diff(p.ThresholdsSNRdB)>0));
            % Fix the edge-test fixture independently of the user's RF profile.
            p.ThresholdsSNRdB = [11 15 19 24 29 33];
            testCase.verifyEqual(sdr.ofdm.recommendMCS(30.9,3,p),3);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(31,0,p),4);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(29,4,p),4);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(28.9,4,p),3);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(6,5,p),0);
            for target = 1:5
                boundary = p.ThresholdsSNRdB(target+1);
                testCase.verifyEqual(sdr.ofdm.recommendMCS(boundary+2,target-1,p),target);
                testCase.verifyEqual(sdr.ofdm.recommendMCS(boundary+1.9,target-1,p),target-1);
                testCase.verifyEqual(sdr.ofdm.recommendMCS(boundary,target,p),target);
                testCase.verifyEqual(sdr.ofdm.recommendMCS(boundary-0.1,target,p),target-1);
            end
            testCase.verifyEqual(entries.BitsPerSymbol(6),10);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(34.9,4,p),4);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(35,0,p),5);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(33,5,p),5);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(32.9,5,p),4);
            p.ThresholdsSNRdB = [12 23 31 39];
            testCase.verifyEqual(sdr.ofdm.recommendMCS(55,0,p),4);
            p.ThresholdsSNRdB = [12 23 31];
            testCase.verifyEqual(sdr.ofdm.recommendMCS(50,0,p),3);
            packet = struct('Type',2,'Sequence',17,'MCS',5,'SNRdB',45,'ACK',true);
            bits = sdr.ofdm.encodeControl(packet);
            [decoded,valid] = sdr.ofdm.decodeControl(bits);
            testCase.verifyTrue(valid);
            testCase.verifyEqual(decoded.MCS,5);
            state = sdr.ofdm.updateFeedback(struct('MCS',0,'MissedFeedback',0), ...
                bits,17,cfg.Adaptive);
            testCase.verifyEqual(state.MCS,5);
            % The first reserved index must be rejected even with a valid CRC.
            bits(46:50) = [false;false;true;true;false];
            bits(62:77) = sdr.ofdm.crc16(bits(1:61));
            [~,valid] = sdr.ofdm.decodeControl(bits);
            testCase.verifyFalse(valid);
        end

        function qam1024ClosedLoopHasZeroBERAtHighSNR(testCase)
            cfg = sdr.ofdm.adaptiveConfig();
            cfg.Adaptive.ForwardSNRdB = [55 55 55];
            cfg.Simulation.SampleClockOffsetPPM = 0; % Isolate modulation from residual SFO error.
            cfg.Adaptive.ReverseSNRdB = 55;
            before = rng;
            output = ofdmAdaptiveBench(cfg);
            testCase.verifyEqual(rng,before);
            testCase.verifyEqual(output.history.TxMCS,[0;5;5]);
            testCase.verifyEqual(output.history.RxMCS,[0;5;5]);
            testCase.verifyTrue(all(output.history.PayloadCRCValid));
            testCase.verifyTrue(all(output.history.FeedbackAccepted));
            testCase.verifyEqual(output.metrics.BER,0);
        end

        function grayConstellationsAndPHY(testCase)
            cfg = sdr.ofdm.config();
            cfg.Simulation.CFOHz = -8500;
            cfg.Simulation.SampleClockOffsetPPM = -80;
            cfg.Simulation.SNRdB = 55;
            cfg.Simulation.NumFrames = 2;
            for order = [2 4 16 64 256 1024]
                [points,labels] = sdr.ofdm.constellation(order);
                testCase.verifyEqual(mean(abs(points).^2),1,'AbsTol',1e-12);
                testCase.verifyEqual(sdr.ofdm.demodulate(points,order),labels(:));
                distance = abs(points-points.');
                nearest = min(distance(distance>0));
                [a,b] = find(abs(distance-nearest)<1e-10);
                testCase.verifyEqual(sum(labels(:,a)~=labels(:,b),1),ones(1,numel(a)));
                cfg.ModulationOrder = order;
                if order==1024, cfg.Simulation.SampleClockOffsetPPM = 0; end
                output = ofdmBench(cfg);
                testCase.verifyEqual(output.metrics.Frames,2);
                testCase.verifyEqual(output.metrics.BER,0);
            end
            testCase.verifyEqual(height(sdr.ofdm.mcsTable()),32);
        end

        function detectsCorruptionAndRejectsStaleFeedback(testCase)
            bytes = uint8('123456789');
            message = false(8,numel(bytes));
            for bit = 1:8
                message(bit,:) = bitget(bytes,9-bit)~=0;
            end
            checksum = sdr.ofdm.crc16(message(:));
            testCase.verifyEqual((2.^(15:-1:0))*double(checksum),hex2dec('31C3'));
            cfg = sdr.ofdm.adaptiveConfig();
            packet = struct('Type',2,'Sequence',17,'MCS',3,'SNRdB',27.4,'ACK',true);
            packet.SourceAddress = 2;
            packet.DestinationAddress = 1;
            bits = sdr.ofdm.encodeControl(packet);
            [decoded,valid] = sdr.ofdm.decodeControl(bits);
            testCase.verifyTrue(valid);
            testCase.verifyEqual(decoded,packet);
            for k = 1:numel(bits)
                bad = bits;
                bad(k) = ~bad(k);
                [~,valid] = sdr.ofdm.decodeControl(bad);
                testCase.verifyFalse(valid);
            end
            % Reserved MCS 31, with a correct CRC, must still be rejected.
            bad = bits;
            bad(46:50) = true;
            bad(62:77) = sdr.ofdm.crc16(bad(1:61));
            [~,valid] = sdr.ofdm.decodeControl(bad);
            testCase.verifyFalse(valid);
            state = struct('MCS',0,'MissedFeedback',0);
            state = sdr.ofdm.updateFeedback(state,bits,17,cfg.Adaptive);
            testCase.verifyEqual(state.MCS,3);
            state = sdr.ofdm.updateFeedback(state,bits,18,cfg.Adaptive);
            testCase.verifyFalse(state.FeedbackAccepted);
            testCase.verifyEqual(state.MCS,3);
            state = sdr.ofdm.updateFeedback(state,bits,19,cfg.Adaptive);
            testCase.verifyEqual(state.MCS,0);
        end

        function checksHysteresisAndNegativeACK(testCase)
            cfg = sdr.ofdm.adaptiveConfig();
            p = cfg.Adaptive;
            % These fixed SNR values test this fixture's transition boundaries.
            p.ThresholdsSNRdB = [11 15 19 24 29 33];
            testCase.verifyEqual(sdr.ofdm.recommendMCS(20,1,p),1);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(22,1,p),2);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(18,2,p),1);
            testCase.verifyEqual(sdr.ofdm.recommendMCS(NaN,3,p),0);
            packet = struct('Type',2,'Sequence',5,'MCS',3,'SNRdB',40,'ACK',false);
            state = struct('MCS',2,'MissedFeedback',0);
            state = sdr.ofdm.updateFeedback(state,sdr.ofdm.encodeControl(packet),5,p);
            testCase.verifyTrue(state.FeedbackAccepted);
            testCase.verifyEqual(state.MCS,3);
        end

        function exchangesBothDirectionsAndTimesOut(testCase)
            cfg = sdr.ofdm.adaptiveConfig();
            cfg.Adaptive.SNRSmoothingSeconds = 0; % Isolate legacy immediate fallback and timeout behavior.
            cfg.Adaptive.ForwardSNRdB = [40 40 40 40 40 40];
            cfg.Adaptive.ThresholdsSNRdB = [12 23 31]; % Retain legacy timeout scenario.
            cfg.Adaptive.ReverseSNRdB = 40;
            cfg.Adaptive.DropFeedbackCycles = [3 4];
            before = rng;
            a = ofdmAdaptiveBench(cfg);
            testCase.verifyEqual(rng,before);
            b = ofdmAdaptiveBench(cfg);
            testCase.verifyEqual(a,b);
            testCase.verifyEqual(a.history.TxMCS,[0;3;3;3;0;3]);
            testCase.verifyEqual(a.history.FeedbackAccepted,[true;true;false;false;true;true]);
            testCase.verifyTrue(all(a.history.PayloadCRCValid));
            testCase.verifyEqual(a.history.RxMCS,a.history.TxMCS);
            testCase.verifyEqual(a.metrics.BER,0);
            % Good forward channel alone cannot increase MCS.
            cfg.Adaptive.DropFeedbackCycles = [];
            cfg.Adaptive.ReverseSNRdB = -30;
            lost = ofdmAdaptiveBench(cfg);
            testCase.verifyEqual(lost.history.TxMCS,zeros(6,1));
            testCase.verifyFalse(any(lost.history.FeedbackAccepted));
            cfg.Adaptive.ForwardSNRdB = [40 40 8 8];
            cfg.Adaptive.ReverseSNRdB = 40;
            faded = ofdmAdaptiveBench(cfg);
            testCase.verifyEqual(faded.history.TxMCS(3),3);
            testCase.verifyFalse(faded.history.PayloadCRCValid(3));
            testCase.verifyEqual(faded.history.TxMCS(4),0);
            cfg.Mode = "pluto";
            testCase.verifyError(@() ofdmAdaptiveBench(cfg),'sdr:ofdm:AdaptiveMode');
        end
    end
end
