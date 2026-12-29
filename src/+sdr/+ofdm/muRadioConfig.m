function cfg = muRadioConfig()
%MURADIOCONFIG Inert configuration for bounded two-radio reciprocity qualification.
cfg = sdr.ofdm.muConfig();
cfg.Name = "ofdm_mu_reciprocity";
cfg.Mode = "simulation";
antenna = sdr.ofdm.config("antennas");
cfg.Radio = antenna.Radio;
cfg.Radio.CenterFrequencyHz = 2.482e9;
cfg.Radio.TxGainDb = -10;
cfg.Radio.RxGainDb = 25;
cfg.Radio.Normalization = "rms";
cfg.Radio.RMSAmplitude = .08;
cfg.Radio.PeakAmplitude = .4;
cfg.Radio.RateConversion = "pluto";
% Synthetic IDs for simulation. Bind physical radios explicitly before RF.
cfg.Radio.RadioID = "sn:0000000000000001";
cfg.PeerRadioID = "sn:0000000000000002";
cfg.Testbed.Connection = "antennas";
cfg.Testbed.DistanceMeters = NaN;
cfg.MURadio = struct('Repeats',1,'TxSeconds',.5,'CaptureSeconds',5, ...
    'SeparableResidualLimit',.1,'MinimumTrainingSNRdB',15,'ChannelTimingBackoff',4);
end
