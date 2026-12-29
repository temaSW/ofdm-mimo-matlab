function cfg=rsmaLiveConfig(base,options)
%RSMALIVECONFIG Inert three-owner configuration with physical LTFs in DATA.
arguments
    base (1,1) struct=struct()
    options.DurationSeconds (1,1) double=3
    options.CycleIntervalSeconds (1,1) double {mustBeFinite,mustBeGreaterThanOrEqual(options.CycleIntervalSeconds,.05)}=.2
    options.EmbeddedCSI (1,1) logical=true
    options.RecordChannels (1,1) logical=false
    options.ProfileQPC (1,1) logical=false
end
if isempty(fieldnames(base)), base=sdr.ofdm.muFastThreeRadioConfig(); end
% The intermediate MU profile sends two feedback copies and has a 100 ms
% minimum. Budget shorter intervals only after installing the RSMA profile.
cfg=sdr.ofdm.muFastThreeRadioFullConfig(base,DurationSeconds=options.DurationSeconds, ...
    CycleIntervalSeconds=max(.1,options.CycleIntervalSeconds));
cfg.Mode="simulation"; cfg.Name="ofdm_rsma_live";
cfg.Fast.UseNativeMock=false; cfg.Fast.EmbeddedCSI=options.EmbeddedCSI; cfg.Fast.FeedbackCopies=1;
cfg.Fast.Live.HistoryPackets=8;
cfg.Fast.RecordRSMAChannels=options.RecordChannels;
cfg.Fast.ProfileRSMAQPC=options.ProfileQPC;
assert(~options.ProfileQPC || options.EmbeddedCSI,'sdr:ofdm:RSMAQPC','Profiling requires embedded CSI.');
cfg.MU.AdaptMCS=false; cfg.MU.MaxCSIAgeSeconds=.5;
cfg.Fast.PacketTimeoutSeconds=.45;
cfg.IQCalibration=false; cfg.CompensateIQ=false; cfg.TimingBackoff=0;
prototype=sdr.ofdm.rsmaOFDMConfig();
cfg.RSMA=prototype.RSMA;
cfg.RSMA.SessionToken=cfg.Fast.SessionToken; cfg.RSMA.Sequence=cfg.Fast.Sequence;
cfg.RSMA.DropUL=false(2,2); % CSI/status rows, UE columns. Either row drops the combined report.
cfg.RSMA.CorruptDATA=false(1,2);
if options.CycleIntervalSeconds<.1
    budget=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=options.DurationSeconds, ...
        CycleIntervalSeconds=options.CycleIntervalSeconds);
    cfg.Fast.CycleStartIntervalSeconds=budget.Fast.CycleStartIntervalSeconds;
    cfg.Fast.MaxCycles=budget.Fast.MaxCycles;
    cfg.Fast.MaxTXBlocks=budget.Fast.MaxTXBlocks;
end
end
