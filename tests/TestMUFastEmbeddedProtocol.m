classdef TestMUFastEmbeddedProtocol < matlab.unittest.TestCase
    methods (Test)
        function bootstrapThenMUWithoutPilot(testCase)
            cfg=configuration(); [bs,ue]=pair(cfg); dl=[1 .2j;.3 1]; ul=[.8 .1j;.25 1];
            for cycle=1:3
                [wave,packet]=bs.takeTX(); testCase.verifyEqual(packet.Kind,"DATA");
                testCase.verifyEqual(bs.Phase,"ack");
                ue.push(wave*dl.',cycle*.01);
                [feedback,reply]=ue.takeTX(); testCase.assertNotEmpty(feedback);
                testCase.verifyEqual(reply.Kind,"ACK");
                testCase.verifyEqual(reply.Sequence,cfg.Fast.Sequence+2*(cycle-1)+32768);
                bs.push(feedback*ul.',cycle*.01+.001);
            end
            testCase.verifyTrue(bs.Done); testCase.verifyTrue(ue.Done);
            testCase.verifyEqual(bs.snapshot().PacketStatistics,struct( ...
                'CompletedDataCycles',3,'MUCycles',2,'AbandonedPacketCycles',0));
            testCase.verifyEqual(bs.History{1}.Selected,[true false]);
            testCase.verifyTrue(bs.History{1}.Bootstrap);
            for cycle=2:3
                row=bs.History{cycle}; testCase.verifyFalse(row.Bootstrap);
                testCase.verifyEqual(row.Selected,[true true]);
                testCase.verifyEqual(row.ACK,[true true]);
                for user=1:2
                    testCase.verifyEqual(ue.Data{cycle}.Receivers{user}.Bits,row.Frame.Reference{user}.Bits);
                end
            end
        end
        function lostACKAndLostDATARecoverThroughDATAHeader(testCase)
            cfg=sdr.ofdm.muFastLiveConfig(configuration(),DurationSeconds=2,CycleIntervalSeconds=.2);
            cfg.Fast.MaxCycles=4;
            [bs,ue]=pair(cfg); dl=[1 .2j;.3 1];
            ue.push(bs.takeTX()*dl.',.01); bs.push(ue.takeTX(),.02);
            bs.poll(.2); ue.push(bs.takeTX()*dl.',.21); ue.takeTX(); % ACK physically lost.
            bs.poll(.8); testCase.verifyNumElements(bs.Failures,1);
            bs.takeTX(); bs.poll(1.4); % Entire DATA cycle3 physically lost.
            ue.push(bs.takeTX()*dl.',1.41); [feedback,reply]=ue.takeTX();
            testCase.assertNotEmpty(feedback);
            testCase.verifyEqual(reply.Sequence,cfg.Fast.Sequence+6+32768);
            bs.push(feedback,1.42); testCase.verifyTrue(bs.Done);
            state=ue.snapshot();
            testCase.verifyEqual(state.Users{1}.RecoveryCount,1);
            testCase.verifyEqual(bs.History{end}.ACK,[true true]);
        end
        function expiredCSIUsesSingleUserDATAAgain(testCase)
            cfg=configuration(); cfg.MU.MaxCSIAgeSeconds=.1;
            cfg.Fast.CycleStartIntervalSeconds=.2;
            [bs,ue]=pair(cfg); dl=[1 .2j;.3 1];
            ue.push(bs.takeTX()*dl.',.01); bs.push(ue.takeTX(),.02);
            testCase.verifyEqual(bs.Phase,"waiting"); bs.poll(.2);
            [wave,packet]=bs.takeTX(); testCase.verifyEqual(packet.Kind,"DATA");
            ue.push(wave*dl.',.21); bs.push(ue.takeTX(),.22);
            testCase.verifyTrue(bs.History{2}.Bootstrap);
            testCase.verifyEqual(bs.History{2}.Selected,[true false]);
        end
        function payloadNACKStillRefreshesCSI(testCase)
            cfg=configuration(); [bs,ue]=pair(cfg); dl=[1 .2j;.3 1];
            wave=bs.takeTX();
            [~,meta]=sdr.ofdm.muFastDataTransmit(cfg, ...
                repmat(reshape([1 0;0 0],1,2,2),numel(cfg.ActiveCarriers),1,1), ...
                [true false],[1 1],cfg.Fast.Sequence,cfg.Fast.SessionToken);
            firstPayload=meta.HeaderSamples+8*(cfg.Nfft+cfg.CyclicPrefix)+1;
            wave(firstPayload:end,:)=0;
            ue.push(wave*dl.',.01); bs.push(ue.takeTX(),.02);
            testCase.verifyEqual(bs.History{1}.ACK,[false false]);
            testCase.verifyEqual(bs.snapshot().PacketStatistics.CompletedDataCycles,1);
            ue.push(bs.takeTX()*dl.',.03); bs.push(ue.takeTX(),.04);
            testCase.verifyFalse(bs.History{2}.Bootstrap);
            testCase.verifyEqual(bs.History{2}.Selected,[true true]);
            testCase.verifyEqual(bs.History{2}.ACK,[true true]);
            testCase.verifyEqual(bs.snapshot().PacketStatistics,struct( ...
                'CompletedDataCycles',2,'MUCycles',1,'AbandonedPacketCycles',0));
        end
        function cachedCSIExpiringDuringBuildRecoversWithoutQueueingStaleDATA(testCase)
            bs=crossDeadline(true,.2);
            testCase.verifyEqual(bs.Error,""); testCase.verifyFalse(bs.Done);
            testCase.verifyEqual(bs.Phase,"waiting"); testCase.verifyEqual(bs.Cycle,3);
            testCase.verifyEqual(bs.DataFrames,1); testCase.verifyEmpty(bs.takeTX());
            testCase.verifyNumElements(bs.Failures,1);
            testCase.verifyEqual(bs.Failures{1}.Sequence,bs.Config.Fast.Sequence+2);
            testCase.verifyTrue(contains(bs.Failures{1}.Reason,"embedded DATA construction"));
            testCase.verifyGreaterThan(bs.Failures{1}.Current.CSIAgeSeconds,bs.Config.MU.MaxCSIAgeSeconds);
            testCase.verifyEqual(bs.snapshot().PacketStatistics,struct( ...
                'CompletedDataCycles',1,'MUCycles',0,'AbandonedPacketCycles',1));
            bs.poll(.4); [wave,packet]=bs.takeTX();
            testCase.verifyNotEmpty(wave); testCase.verifyEqual(packet.Kind,"DATA");
            testCase.verifyEqual(bs.snapshot().Selected,[true false]);
            testCase.verifyEqual(bs.DataFrames,2);
        end
        function expiredBuildWithImmediateRetryUsesBootstrap(testCase)
            bs=crossDeadline(true,0);
            testCase.verifyEqual(bs.Error,""); testCase.verifyEqual(bs.Cycle,3);
            testCase.verifyEqual(bs.Phase,"ack"); testCase.verifyEqual(bs.DataFrames,2);
            testCase.verifyEqual(bs.snapshot().Selected,[true false]);
            [wave,packet]=bs.takeTX(); testCase.verifyNotEmpty(wave);
            testCase.verifyEqual(packet.Kind,"DATA"); testCase.verifyEmpty(bs.takeTX());
            testCase.verifyEqual(bs.snapshot().PacketStatistics.AbandonedPacketCycles,1);
        end
        function expiredBuildWithoutRecoveryRemainsFatal(testCase)
            testCase.verifyError(@()crossDeadline(false,.2),'sdr:ofdm:MUFastStaleCSI');
        end
        function duplicateAndForeignACKCannotReplaceCachedCSI(testCase)
            cfg=configuration(); [bs,ue]=pair(cfg); dl=[1 .2j;.3 1];
            ue.push(bs.takeTX()*dl.',.01); first=ue.takeTX(); bs.push(first,.02);
            bs.takeTX(); bs.push(first,.03);
            testCase.verifyFalse(any([bs.snapshot().PartialReports.Valid]));
            testCase.verifyEqual(bs.Cycle,2);
            testCase.verifyError(@()sdr.ofdm.muFastEmbeddedCSI(withInvalid(cfg)), ...
                'MATLAB:invalidType');
        end
    end
end
function cfg=configuration()
cfg=sdr.ofdm.muFastConfig(); cfg.Fast.EmbeddedCSI=true;
cfg.Fast.MaxCycles=3; cfg.MU.AdaptMCS=false;
end
function [bs,ue]=pair(cfg)
bs=sdr.ofdm.MUFastState(cfg,'bs'); ue=sdr.ofdm.MUFastState(cfg,'ue');
bs.begin(0); ue.begin(0);
end
function cfg=withInvalid(cfg)
cfg.Fast.EmbeddedCSI=1;
end
function bs=crossDeadline(recovery,interval)
cfg=configuration(); cfg.Fast.RecoverPacketLoss=recovery;
cfg.MU.MaxCSIAgeSeconds=.25; cfg.Fast.CycleStartIntervalSeconds=interval;
clockValue=0; armed=false; calls=0;
bs=sdr.ofdm.MUFastState(cfg,'bs',@nowValue); ue=sdr.ofdm.MUFastState(cfg,'ue');
bs.begin(0); ue.begin(0); h=[1 .2j;.3 1];
ue.push(bs.takeTX()*h.',.01); feedback=ue.takeTX();
clockValue=.02;
if interval==0
    % receiveBS reads its clock once while advancing the completed bootstrap.
    armed=true; calls=-1; bs.push(feedback,.02);
else
    bs.push(feedback,.02); armed=true; bs.poll(.2);
end
armed=false; clockValue=.4;
    function value=nowValue()
        value=clockValue;
        if armed
            calls=calls+1;
            if calls==0
                value=.02;
            elseif calls==1
                value=.2;
            else
                value=.3;
            end
        end
    end
end
