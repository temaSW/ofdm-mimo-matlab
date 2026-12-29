classdef TestMIMOStreamACM < matlab.unittest.TestCase
    %TESTMIMOSTREAMACM IQ feedback, ordered updates and fixed policy without RF.
    methods (Test)
        function recommendationsUseWorstStreamAndHysteresis(testCase)
            cfg = sdr.ofdm.mimoRealtimeConfig(); cfg.Adaptive.SNRSmoothingSeconds = 0;
            acm = sdr.ofdm.MIMOStreamACM(cfg);
            d = struct('Header',struct('MCS',1),'PostEqualizationSINRdB',[5 40]);
            [mcs,sinr] = acm.recommend(d,0);
            testCase.verifyEqual(mcs,0); testCase.verifyEqual(sinr,5);
            d.PostEqualizationSINRdB = [45 44];
            testCase.verifyEqual(acm.recommend(d,1),5);
            d.PostEqualizationSINRdB = [23 40];
            testCase.verifyEqual(acm.recommend(d,2),1);
            d.PostEqualizationSINRdB = [24 40];
            testCase.verifyEqual(acm.recommend(d,3),2);
        end
        function smoothingUsesTimeAndResetsWithNewSession(testCase)
            cfg = sdr.ofdm.mimoRealtimeConfig(); cfg.Adaptive.SNRSmoothingSeconds = .5;
            acm = sdr.ofdm.MIMOStreamACM(cfg);
            d = struct('Header',struct('MCS',1),'PostEqualizationSINRdB',[45 45]);
            acm.recommend(d,0);
            d.PostEqualizationSINRdB = [5 40];
            [~,smoothed] = acm.recommend(d,.1);
            testCase.verifyEqual(smoothed,5+40*exp(-.1/.5),'AbsTol',1e-12);
            fresh = sdr.ofdm.MIMOStreamACM(cfg);
            [mcs,sinr] = fresh.recommend(d,0);
            testCase.verifyEqual(sinr,5); testCase.verifyEqual(mcs,0);
        end
        function acceptsNewNACKButRejectsInvalidForeignUnknownAndOldFeedback(testCase)
            cfg = sdr.ofdm.mimoRealtimeConfig(); acm = sdr.ofdm.MIMOStreamACM(cfg);
            for seq = 0:3, acm.noteTransmitted(seq); end
            packet = feedback(cfg,2,5,true); bits = sdr.ofdm.encodeControl(packet);
            corrupt = bits; corrupt(end) = ~corrupt(end);
            testCase.verifyFalse(acm.acceptFeedback(corrupt));
            foreign = packet; foreign.DestinationAddress = mod(packet.DestinationAddress+1,16);
            testCase.verifyFalse(acm.acceptFeedback(sdr.ofdm.encodeControl(foreign)));
            unknown = feedback(cfg,9,0,false);
            testCase.verifyFalse(acm.acceptFeedback(sdr.ofdm.encodeControl(unknown)));
            testCase.verifyEqual(acm.CurrentMCS,1);
            testCase.verifyTrue(acm.acceptFeedback(bits));
            testCase.verifyEqual(acm.CurrentMCS,5);
            [ok,reason] = acm.acceptFeedback(bits);
            testCase.verifyFalse(ok); testCase.verifyEqual(reason,"duplicate");
            older = feedback(cfg,1,0,false);
            [ok,reason] = acm.acceptFeedback(sdr.ofdm.encodeControl(older));
            testCase.verifyFalse(ok); testCase.verifyEqual(reason,"stale");
            testCase.verifyEqual(acm.CurrentMCS,5);
            nack = feedback(cfg,3,0,false);
            testCase.verifyTrue(acm.acceptFeedback(sdr.ofdm.encodeControl(nack)));
            testCase.verifyEqual(acm.CurrentMCS,0);
            testCase.verifyEqual(acm.MCSChanges,2);
        end
        function fixedModeHoldsConfiguredModulation(testCase)
            cfg = sdr.ofdm.mimoRealtimeConfig(); cfg.MIMO.AdaptMCS = false;
            cfg.MIMO.InitialMCS = 2; cfg.ModulationOrder = 16;
            sdr.ofdm.validateMIMORealtimeConfig(cfg);
            acm = sdr.ofdm.MIMOStreamACM(cfg); acm.noteTransmitted(0);
            testCase.verifyTrue(acm.acceptFeedback(sdr.ofdm.encodeControl(feedback(cfg,0,5,true))));
            testCase.verifyEqual(acm.CurrentMCS,2); testCase.verifyEqual(acm.MCSChanges,0);
            d = struct('Header',struct('MCS',2),'PostEqualizationSINRdB',[-120 40]);
            testCase.verifyEqual(acm.recommend(d,0),2);
        end
        function realDataAndFeedbackIQDriveUpAndDownWithoutPayloadOracle(testCase)
            cfg = sdr.ofdm.mimoRealtimeConfig(); cfg.Adaptive.SNRSmoothingSeconds = 0;
            cfg.TimingBackoff = 0;
            cfg.Simulation.CFOHz = 0; cfg.Simulation.SampleClockOffsetPPM = 0;
            cfg.Simulation.DelaySamples = 137; cfg.Simulation.PhaseRadians = .2;
            cfg.MIMO.ChannelTaps = reshape([1 .15j;.2 .9],1,2,2);
            sender = sdr.ofdm.MIMOStreamACM(cfg); receiver = sdr.ofdm.MIMOStreamACM(cfg);
            table = sdr.ofdm.mcsTable(); orders = zeros(1,3); crc = false(1,3);
            for cycle = 1:3
                tx = cfg; tx.ModulationOrder = table.Order(sender.CurrentMCS+1);
                orders(cycle) = tx.ModulationOrder;
                snrs = [65 14 65]; tx.Simulation.SNRdB = snrs(cycle);
                [wave,truth] = sdr.ofdm.mimoTransmit(tx,[],cycle-1);
                iq = sdr.ofdm.mimoImpair(wave,tx);
                rx = cfg; rx.Seed = 9853; rx.ModulationOrder = 2;
                decoded = sdr.ofdm.mimoReceive(iq,rx);
                testCase.assertTrue(decoded.HeaderValid);
                testCase.verifyEqual(decoded.Header.MCS,sender.CurrentMCS);
                crc(cycle) = decoded.PayloadCRCValid;
                if crc(cycle), testCase.verifyEqual(decoded.Bits,truth.Bits); end
                [next,sinr] = receiver.recommend(decoded,cycle);
                control = sdr.ofdm.controlConfig(cfg); ref = sdr.ofdm.training(control);
                bits = sdr.ofdm.encodeControl(feedback(cfg,cycle-1,next,crc(cycle),sinr));
                fbIQ = sdr.ofdm.transmit(control,[bits;false(numel(ref.DataBins)*control.NumDataSymbols-numel(bits),1)]);
                fb = sdr.ofdm.receive(fbIQ,control);
                testCase.assertNotEmpty(fb.Frames);
                sender.noteTransmitted(cycle-1);
                testCase.verifyTrue(sender.acceptFeedback(fb.Frames(1).Bits));
            end
            testCase.verifyEqual(orders(1:2),[4 1024]);
            testCase.verifyLessThan(orders(3),1024);
            testCase.verifyFalse(crc(2),'Noisy 1024-QAM must NACK and still update MCS.');
            testCase.verifyTrue(crc(3));
        end
    end
end

function packet = feedback(cfg,seq,mcs,ack,snr)
if nargin<5, snr = 20; end
packet = sdr.ofdm.addressControl(struct('Type',2,'Sequence',seq,'MCS',mcs, ...
    'SNRdB',snr,'ACK',ack),cfg);
end
