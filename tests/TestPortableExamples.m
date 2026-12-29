classdef TestPortableExamples < matlab.unittest.TestCase
    %TESTPORTABLEEXAMPLES Exercise the exported entry points without RF.
    methods (Test)
        function runFromAnotherFolder(t)
            root = fileparts(fileparts(mfilename('fullpath')));
            t.applyFixture(matlab.unittest.fixtures.WorkingFolderFixture);
            before = rng;
            cfg = sdr.ofdm.config();
            t.assertEqual(cfg.Mode,"simulation");
            result = sdr.runExperiment(@ofdmBench,cfg);
            t.verifyEqual(rng,before);
            t.verifyFalse(result.metadata.environment.HardwareProbed);
            t.verifyEqual(result.output.metrics.Frames,cfg.Simulation.NumFrames);
            t.verifyEqual(result.output.metrics.BER,0);
            paths = [result.metadata.sourceSnapshot.path];
            t.verifyFalse(any(contains(paths,root)));
            t.verifyEqual(nnz(paths==fullfile("experiments","ofdmBench.m")),1);
            t.verifyTrue(all(isfile(fullfile(root,paths))));
        end

        function mimoWithFeedback(t)
            cfg = sdr.ofdm.mimoConfig();
            t.assertEqual(cfg.Mode,"simulation");
            result = ofdmMIMOBench(cfg);
            t.verifyFalse(result.metrics.HardwareUsed);
            t.verifyEqual(result.metrics.PayloadsDelivered,5);
            t.verifyEqual(result.metrics.FeedbackAccepted,6);
        end

        function sharedTelemetryUsesProvidedFolder(t)
            tmp = t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            tx = sdr.ofdm.rsmaSpeedLiveMap(tmp.Folder,0,2,true);
            rx = sdr.ofdm.rsmaSpeedLiveMap(tmp.Folder,0,2,false);
            frames = struct('Start',100,'Ticks',[0 100;0 200],'MCS',ones(2,3), ...
                'AgeSeconds',[0 0],'Source',[0 1],'Depth',zeros(2), ...
                'Accepted',true(2),'UserBits',[100 200;300 400],'Rebuilt',[0 0]);
            tx.frame(frames,1);
            tx.frame(frames,2);
            ack = struct('StatusSequence',1,'State',[2 2]);
            tx.report(2,{ack,ack},220);
            view = rx.read(1);
            t.verifyEqual(view.Ack,[1 1]);
            t.verifyEqual(view.Bits,[100 200;0 0]);
            rx.stop();
            t.verifyTrue(tx.stopping());
        end

        function continuousProfileWithoutDeployment(t)
            old = getenv('SDR_FDMA_PROFILE');
            t.addTeardown(@()setenv('SDR_FDMA_PROFILE',old));
            setenv('SDR_FDMA_PROFILE','');
            c = sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true, ...
                ProtectPrivate=true,BalanceCommon=true,DurationSeconds=3,ComputeThreads=1);
            t.assertEqual(c.Mode,"simulation");
            t.verifyEqual(sdr.ofdm.rsmaFrameLayout(c).WireVersion,10);
            t.verifyTrue(c.Fast.EarlyCSIOrder);
            t.verifyEqual(c.RSMA.Goodput.BLERSymbols,256);
            t.verifyFalse(sdr.ofdm.rsmaFDMAQualifiedIDs([c.Fast.Nodes.Devices.RadioID]));
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(Mode="pluto"), ...
                'sdr:ofdm:FDMAProfile');
            q = sdr.ofdm.rsmaLiveModel(c,10);
            t.verifyEqual(q.metrics.CSI,[4 4]);
            t.verifyEqual(q.metrics.Status,[9 9]);
            t.verifyGreaterThan(q.metrics.UserBits,[0 0]);
            c.Fast.UseNativeMock = true;
            c.Fast.MockIQ = true;
            sdr.ofdm.rsmaLiveValidate(c);
            profiles = sdr.ofdm.muFastOwnerProfiles(c);
            t.verifyEqual(arrayfun(@(p) p.Native.Mock,profiles),ones(size(profiles)));
        end
    end
end
