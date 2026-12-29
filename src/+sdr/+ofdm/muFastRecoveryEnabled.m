function enabled=muFastRecoveryEnabled(cfg)
%MUFASTRECOVERYENABLED Old saved configurations retain stop-on-timeout.
enabled=false;
if isfield(cfg,'Fast') && isfield(cfg.Fast,'RecoverPacketLoss')
    validateattributes(cfg.Fast.RecoverPacketLoss,{'logical'},{'scalar'});
    enabled=cfg.Fast.RecoverPacketLoss;
    if enabled
        assert(isfield(cfg.Fast,'GrantTagVersion') && isequal(cfg.Fast.GrantTagVersion,1), ...
            'sdr:ofdm:MUFastRecoveryConfig','Packet recovery requires version1 tagged sounding grants.');
    end
end
end
