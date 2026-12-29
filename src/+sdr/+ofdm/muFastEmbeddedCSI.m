function enabled=muFastEmbeddedCSI(cfg)
%MUFASTEMBEDDEDCSI Explicit DATA training/ACK CSI protocol version selection.
enabled=false;
if isfield(cfg.Fast,'EmbeddedCSI')
    validateattributes(cfg.Fast.EmbeddedCSI,{'logical'},{'scalar'});
    enabled=cfg.Fast.EmbeddedCSI;
end
end
