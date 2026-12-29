function output = muTDDModel(cfg)
%MUTDDMODEL Run the synchronous reciprocal-CSI model without radio access.
assert(~isfield(cfg.MU,"Duplex") || cfg.MU.Duplex=="tdd", ...
    'sdr:ofdm:MUConfig','Use muFDDModel for FDD.');
output = sdr.ofdm.muModel(cfg);
end
