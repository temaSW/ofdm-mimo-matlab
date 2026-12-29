function cfg = muFDDConfig()
%MUFDDCONFIG Explicit quantized DL CSI feedback over an independent UL.
cfg = sdr.ofdm.muConfig();
cfg.Name = "ofdm_mu_fdd_model";
cfg.MU.Duplex = "fdd";
cfg.MU.DownlinkFrequencyHz = 2.482e9;
cfg.MU.UplinkFrequencyHz = 2.442e9;
cfg.MU.UplinkChannelTaps = reshape([.8 .4j .3-.2j 1],1,2,2);
cfg.MU.CSIQuantizationBits = 12;
end
