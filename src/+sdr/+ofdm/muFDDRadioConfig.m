function cfg = muFDDRadioConfig()
%MUFDDRADIOCONFIG Inert bounded FDD sounding/CSI radio qualification profile.
cfg = sdr.ofdm.muFDDConfig();
base = sdr.ofdm.muRadioConfig();
cfg.Name = "ofdm_mu_fdd_radio";
cfg.Radio = base.Radio;
cfg.PeerRadioID = base.PeerRadioID;
cfg.Testbed = base.Testbed;
cfg.MURadio = base.MURadio;
% Rows: BS, logical UE pair; columns: RX1, RX2.
cfg.MURadio.RxGainsDb = [15 15;25 25];
cfg.MURadio.TxSeconds = .125;
cfg.MURadio.MaximumSessionSeconds = 20;
cfg.MURadio.MaximumTotalTxSeconds = .375;
end
