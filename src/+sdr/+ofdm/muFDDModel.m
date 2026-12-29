function output = muFDDModel(cfg)
%MUFDDMODEL Run the synchronous explicit-CSI FDD model without radio access.
assert(isfield(cfg.MU,"Duplex") && cfg.MU.Duplex=="fdd", ...
    'sdr:ofdm:MUConfig','Use muFDDConfig.');
output = sdr.ofdm.muModel(cfg);
end
