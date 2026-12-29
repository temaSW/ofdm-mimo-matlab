classdef TestMIMOConfig < matlab.unittest.TestCase
    %TESTMIMOCONFIG Explicit two-channel model contract without SDR access.
    methods (Test)
        function nativeMockRolesPreserveSampleAndChannelContract(testCase)
            cfg = sdr.ofdm.mimoConfig();
            sender = sdr.ofdm.mimoNativeConfig(cfg,Role="sender");
            receiver = sdr.ofdm.mimoNativeConfig(cfg,Role="receiver");
            both = sdr.ofdm.mimoNativeConfig(cfg);
            testCase.verifyEqual(sender.Mock,1);
            testCase.verifyEqual(receiver.Mock,1);
            testCase.verifyEqual(both.ChannelSchemaVersion,2);
            testCase.verifyEqual(sender.TxChannels,[1 2]);
            testCase.verifyEqual(sender.RxChannels,1);
            testCase.verifyEqual(receiver.TxChannels,1);
            testCase.verifyEqual(receiver.RxChannels,[1 2]);
            testCase.verifyEqual(both.TxChannels,both.RxChannels);
            testCase.verifyEqual(sender.SampleRateHz,cfg.SampleRateHz);
            testCase.verifyNumElements(sender.PeakAmplitude,2);
            testCase.verifyNumElements(receiver.RxGainDb,2);
            cfg.Mode = "pluto";
            testCase.verifyError(@()sdr.ofdm.mimoNativeConfig(cfg),'sdr:ofdm:MIMOConfig');
        end

        function sisoStreamingAndDisplayRejectMIMOBeforeAccess(testCase)
            cfg = sdr.ofdm.mimoConfig();
            testCase.verifyError(@()sdr.ofdm.runNativeStream(cfg),'sdr:NativeMIMOProtocol');
            path = string(tempname)+".bin";
            testCase.verifyError(@()sdr.ofdm.ViewerSnapshot(path,cfg,Create=true), ...
                'sdr:ofdm:ViewerSnapshotMIMO');
            testCase.verifyFalse(isfile(path));
        end

        function defaultsAreModelOnlyAndIndependentFromSISO(testCase)
            before = rng;
            cfg = sdr.ofdm.mimoConfig();
            sdr.ofdm.validateMIMOConfig(cfg);
            testCase.verifyEqual(cfg.Mode,"simulation");
            testCase.verifyEqual(cfg.MIMO.NumStreams,2);
            testCase.verifyEqual(cfg.MIMO.TxChannels,[1 2]);
            testCase.verifyEqual(cfg.MIMO.RxChannels,[1 2]);
            testCase.verifyFalse(cfg.IQCalibration);
            testCase.verifyFalse(cfg.CompensateIQ);
            testCase.verifyEqual(rng,before);
            legacy = sdr.ofdm.config();
            testCase.verifyFalse(isfield(legacy,'MIMO'));
            testCase.verifyEqual(legacy.Mode,"simulation");
        end

        function rejectsHardwareBeforeCreatingWaveform(testCase)
            cfg = sdr.ofdm.mimoConfig();
            cfg.Mode = "pluto";
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(cfg)));
            testCase.verifyTrue(rejected(@()sdr.ofdm.mimoTransmit(cfg)));
            testCase.verifyTrue(rejected(@()sdr.ofdm.mimoReceive(complex(zeros(4096,2)),cfg)));
            testCase.verifyTrue(rejected(@()ofdmMIMOBench(cfg)));
        end

        function rejectsInconsistentChannelAndTrainingContracts(testCase)
            cfg = sdr.ofdm.mimoConfig();
            bad = cfg; bad.MIMO.NumStreams = 1;
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.TxChannels = [1 1];
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.RxChannels = 1;
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.TxChannels = [2 1];
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.RxChannels = [2 1];
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.ChannelTaps = ones(2,2);
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.ChannelTaps = complex(ones(2,2,2),NaN(2,2,2));
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.MIMO.Equalizer = "unsupported";
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.IQCalibration = true;
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
            bad = cfg; bad.CompensateIQ = true;
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
        end

        function rejectsInvalidDimensionsAndBitCount(testCase)
            cfg = sdr.ofdm.mimoConfig();
            testCase.verifyTrue(rejected(@()sdr.ofdm.mimoTransmit(cfg,false(10,1),0)));
            testCase.verifyTrue(rejected(@()sdr.ofdm.mimoReceive(complex(zeros(1000,1)),cfg)));
            testCase.verifyTrue(rejected(@()sdr.ofdm.mimoImpair(complex(zeros(1000,3)),cfg)));
            bad = cfg; bad.Simulation.SampleClockOffsetPPM = Inf;
            testCase.verifyTrue(rejected(@()sdr.ofdm.validateMIMOConfig(bad)));
        end
    end
end

function yes = rejected(action)
yes = false;
try
    action();
catch
    yes = true;
end
end
