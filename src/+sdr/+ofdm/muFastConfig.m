function cfg = muFastConfig()
%MUFASTCONFIG Inert persistent two-radio MU-FDD experiment configuration.
cfg = sdr.ofdm.muFDDRadioConfig();
cfg.Name = "ofdm_mu_fdd_fast";
cfg.MURadio.RxGainsDb = [15 15;25 5]; % Back off the overloaded UE RX2 only.
cfg.MU.Precoder = "zf"; % RF baseline does not assume calibrated RZF noise units.
cfg.MU.PrecoderNormalization = "equal-stream-power";
cfg.MU.RankFallbackEnabled = false; % Keep both users scheduled despite poor conditioning.
cfg.MU.CSIQuantizationBits = 8; % Two addressed CSI reports fit one 8192-sample block.
cfg.MU.MaxCSIAgeSeconds = Inf; % Observe age; no fixed freshness cutoff by default.
cfg.MU.AdaptMCS = true; % Existing per-UE SINR thresholds and feedback policy.
cfg.Fast = struct('MaxCycles',3,'MaxSeconds',20,'MaxTXBlocks',20, ...
    'PacketTimeoutSeconds',.5,'Sequence',100,'SessionToken',uint32([1 2 3 4]), ...
    'TXLeadSeconds',3*4096/cfg.SampleRateHz,'BlockSamples',4096,'TxKernelBuffers',2, ...
    'UseNativeMock',false,'ProfilePHY',false,'ProfileMATLAB',false);
cfg.Fast.PreambleDetector = "stf"; % MATLAB STF/CFO with local paired LTF verification.
cfg.Fast.ComputeThreads = 3; % Match owner processing and readiness; avoid small-FFT thread overhead.
cfg.Fast.AsyncTelemetry = true; % Prepare parallel UE GUI data outside the RX owner.
cfg.Fast.Readiness = sdr.ofdm.muFastReadinessConfig();
cfg.Fast.RecoverPacketLoss = true; % A protocol loss abandons a packet, not native I/O.
cfg.Fast.EmbeddedCSI = false; % Experimental DATA LTF / ACK CSI without sounding.
cfg.Fast.ParallelUE = struct('Enabled',false); % Two persistent pure-IQ workers, one SDR owner.
cfg.Fast.GrantTagVersion = 1; % Distinguish sounding from the common DATA header.
cfg.Fast.RXBacklog=struct('Enabled',true,'HighWaterBlocks',24,'KeepBlocks',4);
cfg.Fast.Nodes = []; % Resolve current legacy RadioID fields unless explicitly mapped.
cfg.Fast.SerializedIO = false; % Opt-in diagnostic I/O gate; streaming rate is not qualified.
cfg.Fast.ModelClocks = []; % Explicit model-only RX clocks; no hardware calibration.
cfg.Fast.FeedbackSlots = struct('Version',1,'UserOrder',[1 2],'MinGuardSamples',0, ...
    'CSIStartAfterPilotSeconds',.025,'ACKStartAfterDATASeconds',.025, ...
    'ModelReadyDelaySeconds',[0 0]); % Nominal model timing, not measured USB bounds.
cfg.Fast.Diagnostic=struct('Enabled',false,'TailSeconds',.15, ...
    'MaxTailBlocks',64,'MaxCaptureBlocks',256);
end
