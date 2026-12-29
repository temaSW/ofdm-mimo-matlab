function cfg = adaptiveConfig()
%ADAPTIVECONFIG Two-node TDD model, no hardware operations.
cfg = sdr.ofdm.config();
cfg.Name = "ofdm_adaptive";
cfg.Adaptive = struct('ForwardSNRdB',[10 10 18 18 27 27 34 34 12 12 8 8], ...
    'ReverseSNRdB',25,'DropFeedbackCycles',[], ...
    'ThresholdsSNRdB',[12 16 22 28 34 40],'HysteresisDb',2, ...
    'SNRSmoothingSeconds',0.5,'FeedbackTimeoutCycles',2,'TurnaroundSeconds',0.001);
cfg.Simulation.NumFrames = 1;
cfg.MaxFrames = 1;
end
