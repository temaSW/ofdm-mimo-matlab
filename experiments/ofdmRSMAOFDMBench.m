function output = ofdmRSMAOFDMBench(cfg)
%OFDMRSMAOFDMBENCH Run RSMA IQ processing without radio I/O.
output=sdr.ofdm.rsmaOFDMModel(cfg);
end
