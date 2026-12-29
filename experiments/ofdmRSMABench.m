function output = ofdmRSMABench(cfg)
%OFDMRSMABENCH Run the offline RSMA resource-grid model without radio access.
output = sdr.ofdm.rsmaModel(cfg);
end
