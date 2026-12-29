function cfg = mimoConfig()
%MIMOCONFIG Model-only two-stream OFDM DATA with an independent SISO return link.
cfg = sdr.ofdm.adaptiveConfig();
cfg.Name = "ofdm_mimo_model";
cfg.Mode = "simulation";
cfg.IQCalibration = false;
cfg.CompensateIQ = false;
cfg.MIMO = struct('NumStreams',2,'TxChannels',[1 2],'RxChannels',[1 2], ...
    'ChannelTaps',reshape([1 .2+.1j .3-.1j .9],1,2,2), ...
    'TxScale',1/sqrt(2),'Equalizer',"mmse",'RankTolerance',1e-3,'NoiseGateSigma',0, ...
    'InitialMCS',1,'AdaptMCS',true);
cfg.Simulation.SNRdB = 35;
cfg.Simulation.CFOHz = 3500;
cfg.Simulation.DelaySamples = 137;
cfg.Simulation.SampleClockOffsetPPM = 40;
cfg.Simulation.PhaseRadians = 0.3;
cfg.FeedbackSimulation = cfg.Simulation;
cfg.FeedbackSimulation.ChannelTaps = [1;0;0.12j];
cfg.FeedbackSimulation.CFOHz = -2500;
cfg.FeedbackSimulation.DelaySamples = 53;
cfg.FeedbackSimulation.SampleClockOffsetPPM = -20;
cfg.FeedbackSimulation.PhaseRadians = -0.2;
cfg.Adaptive.ForwardSNRdB = [35 35 24 24 35 35];
cfg.Adaptive.ReverseSNRdB = 35;
cfg.Adaptive.SNRSmoothingSeconds = 0;
sdr.ofdm.validateMIMOConfig(cfg);
end
