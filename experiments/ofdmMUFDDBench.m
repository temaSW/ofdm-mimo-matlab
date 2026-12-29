function output = ofdmMUFDDBench(cfg)
%OFDMMUFDDBENCH Run two independent UE decoders with explicit CSI feedback.
output = sdr.ofdm.muFDDModel(cfg);
end
