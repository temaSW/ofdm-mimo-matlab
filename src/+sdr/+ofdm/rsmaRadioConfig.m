function cfg = rsmaRadioConfig(base)
%RSMARADIOCONFIG Inert bounded DL-only RSMA experiment from explicit MU RF cfg.
cfg=base; cfg.Name="ofdm_rsma_radio"; cfg.Mode="simulation";
cfg.IQCalibration=false; cfg.CompensateIQ=false; cfg.TimingBackoff=0;
cfg.NumDataSymbols=16;
prototype=sdr.ofdm.rsmaOFDMConfig(); cfg.RSMA=prototype.RSMA;
cfg.RSMA.Sequence=base.Fast.Sequence;
cfg.RSMA.SessionToken=base.Fast.SessionToken;
cfg.RSMA.Radio=struct('BurstSeconds',.125,'CaptureSeconds',5, ...
    'ReadyTimeoutSeconds',90,'MaximumCSIHostAgeSeconds',30);
cfg.MURadio.SoundingSequences=cfg.RSMA.Sequence+[0 1];
end
