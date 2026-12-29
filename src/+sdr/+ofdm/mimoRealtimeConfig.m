function cfg = mimoRealtimeConfig(options)
%MIMOREALTIMECONFIG Bounded streaming MIMO DATA and independent SISO feedback.
% Creating this configuration never discovers devices or starts radio I/O.
arguments
    options.Node (1,1) string {mustBeMember(options.Node,["pair","sender","receiver"])} = "pair"
end
cfg = sdr.ofdm.mimoConfig();
cfg.Name = "ofdm_mimo_realtime";
cfg.Mode = "simulation";
% Synthetic IDs for simulation. Bind physical radios explicitly before RF.
cfg.Radio.RadioID = "sn:0000000000000001";
cfg.PeerRadioID = "sn:0000000000000002";
cfg.Radio.Connection = "antennas";
cfg.Testbed.Connection = "antennas";
cfg.Radio.CenterFrequencyHz = 2.482e9;
cfg.Radio.SampleRateHz = 1e6;
cfg.Radio.TxGainDb = 0;
cfg.Radio.RxGainDb = 45;
cfg.Radio.RxGainSource = "Manual";
cfg.Radio.Normalization = "rms";
cfg.Radio.RMSAmplitude = 0.12;
cfg.Radio.PeakAmplitude = 0.8;
cfg.Radio.OversamplingFactor = 4;
cfg.Radio.RateConversion = "pluto";
cfg.FeedbackRadio = cfg.Radio;
cfg.FeedbackRadio.CenterFrequencyHz = 2.442e9;
cfg.FaultDiagnostics = struct('Enabled',true,'RXRingBlocks',8,'MaxIQBytes',1048576);
cfg.MIMO.AdaptMCS = true;
cfg.MIMO.InitialMCS = 1;
cfg.ModulationOrder = 4;
cfg.Adaptive.SNRSmoothingSeconds = 0.5;
cfg.StreamSeconds = 5;
cfg.StreamDataIntervalSeconds = 0.04;
cfg.StreamTailSeconds = 1;
cfg.StreamPHYDelaySeconds = 0;
cfg.StreamMockAir = true;
cfg.StreamNode = options.Node;
if options.Node~="pair", cfg.StreamMockAir = false; end
end
