classdef TestMUFastLoop < matlab.unittest.TestCase
    methods (Test)
        function oneCycleClosesBothIndependentPayloadsAndACK(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.MU.Precoder = "zf";
            cfg.Fast.MaxCycles = 1;
            [bs,ue] = pair(cfg);
            dl = [1 .2j;.3 1]; ul = [.8 .1j;.25 1];
            driveCycle(bs,ue,dl,ul,0);
            testCase.verifyTrue(bs.Done); testCase.verifyTrue(ue.Done);
            testCase.verifyEqual(bs.Error,""); testCase.verifyEqual(ue.Error,"");
            testCase.assertNumElements(bs.History,1);
            row = bs.History{1};
            testCase.verifyEqual(row.Selected,[true true]);
            testCase.verifyEqual(row.ACK,[true true]);
            testCase.verifyLessThan(row.CSIAgeSeconds,cfg.MU.MaxCSIAgeSeconds);
            testCase.verifyEqual(row.Sequence,cfg.Fast.Sequence);
            for user = 1:2
                rx = ue.Data{1}.Receivers{user};
                testCase.verifyTrue(rx.Valid);
                testCase.verifyEqual(rx.Bits,row.Frame.Reference{user}.Bits);
            end
            testCase.verifyNotEqual(ue.Data{1}.Receivers{1}.Bits,ue.Data{1}.Receivers{2}.Bits);
        end
        function threeCyclesRejectOldACKAndKeepSequenceIdentity(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.MU.Precoder = "zf";
            cfg.Fast.MaxCycles = 3;
            [bs,ue] = pair(cfg);
            dl = [1 .2j;.3 1]; ul = [.8 .1j;.25 1];
            oldACK = [];
            for cycle = 1:3
                t = (cycle-1)*.006;
                sound = bs.takeTX();
                testCase.assertNotEmpty(sound);
                if ~isempty(oldACK)
                    bs.push(oldACK*ul.',t+.0001);
                    testCase.verifyFalse(bs.Done);
                    testCase.verifyEqual(bs.Phase,"csi");
                    testCase.verifyEmpty(bs.takeTX());
                end
                ue.push(sound*dl.',t+.001);
                csi = ue.takeTX(); testCase.assertNotEmpty(csi);
                bs.push(csi*ul.',t+.002);
                data = bs.takeTX(); testCase.assertNotEmpty(data);
                ue.push(data*dl.',t+.003);
                ack = ue.takeTX(); testCase.assertNotEmpty(ack);
                bs.push(ack*ul.',t+.004);
                oldACK = ack;
            end
            testCase.verifyTrue(bs.Done); testCase.verifyTrue(ue.Done);
            testCase.verifyEqual(bs.Error,""); testCase.verifyEqual(ue.Error,"");
            testCase.assertNumElements(bs.History,3);
            testCase.assertNumElements(ue.Data,3);
            for cycle = 1:3
                row = bs.History{cycle};
                testCase.verifyEqual(row.Sequence,cfg.Fast.Sequence+2*(cycle-1));
                testCase.verifyEqual(row.ACK,[true true]);
                for user = 1:2
                    testCase.verifyEqual(ue.Data{cycle}.Receivers{user}.Bits,row.Frame.Reference{user}.Bits);
                end
            end
        end
        function missingOneUEHeaderDoesNotSuppressOtherACK(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.MaxCycles = 1;
            [bs,ue] = pair(cfg); h = [1 .2j;.3 1];
            ue.push(bs.takeTX()*h.',.001);
            bs.push(ue.takeTX()*h.',.002);
            data = bs.takeTX()*h.'; data(:,1) = 0;
            ue.push(data,.003);
            bs.push(ue.takeTX()*h.',.004);
            testCase.verifyFalse(bs.Done);
            testCase.verifyEqual(bs.Phase,"ack");
            state = bs.snapshot();
            testCase.verifyEqual([state.PartialReports.Valid],[false true]);
            testCase.verifyTrue(state.PartialReports(2).ACK);
            testCase.verifyEmpty(ue.Data{1}.Receivers{1});
            testCase.verifyTrue(ue.Data{1}.Receivers{2}.Valid);
            bs.poll(.6);
            testCase.verifyTrue(bs.Done);
            testCase.verifyEqual(bs.Error,"");
            testCase.verifyNumElements(bs.Failures,1); % Bounded packet loss, not fatal I/O.
        end
        function staleCSIAdmissionDoesNotQueueDATA(testCase)
            % Explicit finite policy exercises the optional freshness cutoff.
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.RecoverPacketLoss=false; cfg.MU.MaxCSIAgeSeconds=.05; cfg.MU.Precoder = "zf";
            cfg.Fast.MaxCycles = 1;
            [bs,ue] = pair(cfg);
            dl = [1 .2j;.3 1]; ul = [.8 .1j;.25 1];
            sound = bs.takeTX(); ue.push(sound*dl.',.001);
            csi = ue.takeTX();
            bs.push(csi*ul.',cfg.MU.MaxCSIAgeSeconds-cfg.Fast.TXLeadSeconds+.001);
            testCase.verifyTrue(bs.Done);
            testCase.verifyNotEqual(bs.Error,"");
            testCase.verifyGreaterThan(bs.LastAgeSeconds,cfg.MU.MaxCSIAgeSeconds);
            testCase.verifyEmpty(bs.takeTX());
            testCase.verifyEqual(bs.TXBlocks,1);
            testCase.verifyEmpty(ue.Data);
        end
        function wrongSessionOrMissingCSIExpiresWithoutDATA(testCase)
            % Explicit finite policy exercises the optional freshness cutoff.
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.RecoverPacketLoss=false; cfg.MU.MaxCSIAgeSeconds=.05; cfg.Fast.MaxCycles = 1;
            bs = sdr.ofdm.MUFastState(cfg,"bs"); bs.begin(0);
            bs.takeTX();
            channels = {ones(52,2),ones(52,2)};
            wrong = sdr.ofdm.muFastFeedbackPair(cfg,channels,cfg.Fast.Sequence,uint32([9 8 7 6]),[false false]);
            bs.push(wrong*[1 .2;.3 1].',.001);
            testCase.verifyFalse(bs.Done);
            testCase.verifyEmpty(bs.takeTX());
            bs.poll(cfg.MU.MaxCSIAgeSeconds-cfg.Fast.TXLeadSeconds+.001);
            testCase.verifyTrue(bs.Done);
            testCase.verifyEmpty(bs.takeTX());
            testCase.verifyEmpty(bs.History);
            missing = sdr.ofdm.MUFastState(cfg,"bs"); missing.begin(0); missing.takeTX();
            missing.poll(cfg.MU.MaxCSIAgeSeconds-cfg.Fast.TXLeadSeconds+.001);
            testCase.verifyTrue(missing.Done); testCase.verifyEmpty(missing.takeTX());
        end
        function collinearUsersPreserveSUFallbackAndSeparateACK(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.MU.Precoder = "zf";
            cfg.MU.RankFallbackEnabled=true;
            cfg.Fast.MaxCycles = 1;
            [bs,ue] = pair(cfg);
            driveCycle(bs,ue,ones(2),[1 .2;.3 1],0);
            testCase.verifyTrue(bs.Done);
            row = bs.History{1};
            testCase.verifyEqual(nnz(row.Selected),1);
            testCase.verifyEqual(row.ACK,row.Selected);
            for user = 1:2
                testCase.verifyEqual(ue.Data{1}.Receivers{user}.Valid,row.Selected(user));
            end
            testCase.verifyFalse(all(row.Selected));
        end
        function buffersAndTXBudgetAreBounded(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.Fast.MaxCycles = 1;
            ue = sdr.ofdm.MUFastState(cfg,"ue"); ue.begin(0);
            ue.push(complex(zeros(30000,2)),.001);
            testCase.verifyLessThanOrEqual(size(ue.Buffer,1),16384);
            testCase.verifyEmpty(ue.takeTX());
            cfg.Fast.MaxTXBlocks = 1;
            [bs,peer] = pair(cfg);
            sound = bs.takeTX(); peer.push(sound*[1 .2;.3 1].',.001);
            csi = peer.takeTX(); bs.push(csi*[1 .2;.3 1].',.002);
            testCase.verifyError(@()bs.takeTX(),'sdr:ofdm:MUFastBudget');
        end
        function duplicateCSIInACKStageCannotCompleteCycle(testCase)
            cfg = sdr.ofdm.muFastConfig(); cfg.MU.Precoder = "zf";
            cfg.Fast.MaxCycles = 1;
            [bs,ue] = pair(cfg);
            dl = [1 .2j;.3 1]; ul = [.8 .1j;.25 1];
            sound = bs.takeTX(); ue.push(sound*dl.',.001);
            csi = ue.takeTX(); bs.push(csi*ul.',.002);
            data = bs.takeTX();
            bs.push(csi*ul.',.0025);
            testCase.verifyEqual(bs.Phase,"ack"); testCase.verifyFalse(bs.Done);
            testCase.verifyEmpty(bs.History);
            ue.push(data*dl.',.003);
            ack = ue.takeTX(); bs.push(ack*ul.',.004);
            testCase.verifyTrue(bs.Done); testCase.verifyEqual(bs.History{1}.ACK,[true true]);
        end
    end
end

function [bs,ue] = pair(cfg)
bs = sdr.ofdm.MUFastState(cfg,"bs"); ue = sdr.ofdm.MUFastState(cfg,"ue");
bs.begin(0); ue.begin(0);
end

function driveCycle(bs,ue,dl,ul,t)
sound = bs.takeTX(); ue.push(sound*dl.',t+.001);
csi = ue.takeTX(); bs.push(csi*ul.',t+.002);
data = bs.takeTX(); ue.push(data*dl.',t+.003);
ack = ue.takeTX(); bs.push(ack*ul.',t+.004);
end
