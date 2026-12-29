function cfg = config(profile)
%CONFIG Parameters for the custom OFDM measurement waveform.
arguments
    profile (1,1) string {mustBeMember(profile,["cable","antennas"])} = "cable"
end
cfg.Name = "ofdm_loopback";
cfg.Mode = "simulation";
cfg.Seed = 317;
cfg.SampleRateHz = 1e6;
cfg.Nfft = 64;
cfg.CyclicPrefix = 16;
cfg.NumDataSymbols = 32;
cfg.ModulationOrder = 4;
cfg.PayloadScrambling = true;
cfg.DataAddressing = true;
cfg.DeviceAddress = 1;
cfg.PeerAddress = 2;
cfg.ActiveCarriers = [-26:-1, 1:26].';
cfg.PilotCarriers = [-21; -7; 7; 21];
cfg.ShortPeriod = 16;
cfg.ShortRepeats = 10;
cfg.LongPrefix = 32;
cfg.GuardSamples = 128;
cfg.TimingBackoff = 4;
cfg.DetectionThreshold = 0.65;
cfg.TrainingThreshold = 0.4;
cfg.IQCalibration = true;
cfg.CompensateIQ = true;
cfg.IQTrainingCopies = 3;
cfg.ProtectIQTraining = true;
cfg.IQTrainingMaxNMSE = 0.01;
cfg.MaxFrames = 32;
cfg.Simulation = struct('SNRdB', 28, 'CFOHz', 8500, ...
    'DelaySamples', 137, 'SampleClockOffsetPPM', 80, ...
    'ChannelTaps', [1; 0; 0; 0.25*exp(0.7j); 0; 0.1j], ...
    'PhaseRadians', 0.8, 'NumFrames', 5);
cfg.Radio = struct('RadioID', "usb:0", 'CenterFrequencyHz', 2.45e9, ...
    'Connection',profile, ...
    'SampleRateHz', cfg.SampleRateHz, 'OversamplingFactor',4, ...
    'TxGainDb', -50, 'RxGainDb', 55, ...
    'RxGainSource', "Manual", ...
    'PeakAmplitude', 0.15, 'CaptureSamples', 131072, ...
    'Normalization',"auto",'RMSAmplitude',0.0225, ...
    'FlushFrames', 2, 'MaxReadAttempts', 8, 'CableLossDb', 0);
cfg.Testbed = struct('Connection',profile,'DistanceMeters',NaN, ...
    'AntennaBandDescription',"",'ExternalLossKnown',false);
if profile == "antennas"
    cfg.Name = "ofdm_antennas";
    cfg.Radio.TxGainDb = 0;
    cfg.Radio.CenterFrequencyHz = 2.482e9;
    cfg.Radio.RxGainDb = 55;
    cfg.Radio.PeakAmplitude = 0.8;
    cfg.Radio.RMSAmplitude = 0.12;
    cfg.Radio.CaptureSamples = 1e6;
    cfg.Radio.MaxReadAttempts = 2;
    cfg.MaxFrames = 256;
    cfg.Testbed.DistanceMeters = 0.1;
    cfg.Testbed.AntennaBandDescription = "2.4 GHz (reported by user)";
end
end
