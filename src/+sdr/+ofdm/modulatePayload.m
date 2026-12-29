function symbols = modulatePayload(bits,order,cfg)
%MODULATEPAYLOAD Map original payload bits, including optional PHY scrambling.
if isfield(cfg,'PayloadScrambling') && cfg.PayloadScrambling
    bits = sdr.ofdm.scrambleBits(bits(:));
end
symbols = sdr.ofdm.modulate(bits,order);
end
