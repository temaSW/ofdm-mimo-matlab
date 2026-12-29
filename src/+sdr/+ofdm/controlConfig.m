function control = controlConfig(cfg)
%CONTROLCONFIG BPSK header/feedback capacity for the selected carrier map.
info = sdr.ofdm.validateNumerology(cfg);
control = cfg;
control.ModulationOrder = 2;
control.NumDataSymbols = max(4,ceil(77/info.NumDataCarriers));
end
