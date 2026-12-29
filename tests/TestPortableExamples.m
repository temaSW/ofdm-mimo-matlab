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

        function continuousProfileWithoutDeployment(t)
            old = getenv('SDR_FDMA_PROFILE');
            t.addTeardown(@()setenv('SDR_FDMA_PROFILE',old));
            setenv('SDR_FDMA_PROFILE','');
            c = sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true, ...
                DurationSeconds=1,ComputeThreads=1);
            t.assertEqual(c.Mode,"simulation");
            t.verifyFalse(sdr.ofdm.rsmaFDMAQualifiedIDs([c.Fast.Nodes.Devices.RadioID]));
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(Mode="pluto"), ...
                'sdr:ofdm:FDMAProfile');
            q = sdr.ofdm.rsmaLiveModel(c,10);
            t.verifyEqual(q.metrics.CSI,[4 4]);
            t.verifyGreaterThan(q.metrics.UserBits,[0 0]);
        end
    end
end
