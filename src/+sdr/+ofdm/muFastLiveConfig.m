function cfg=muFastLiveConfig(cfg,options)
%MUFASTLIVECONFIG Inert bounded streaming profile; opening it never starts I/O.
arguments
    cfg (1,1) struct = struct()
    options.DurationSeconds (1,1) double {mustBeFinite,mustBeGreaterThanOrEqual(options.DurationSeconds,.1),mustBeLessThanOrEqual(options.DurationSeconds,600)} = 10
    options.CycleIntervalSeconds (1,1) double {mustBeFinite,mustBeGreaterThanOrEqual(options.CycleIntervalSeconds,.05),mustBeLessThanOrEqual(options.CycleIntervalSeconds,60)} = .2
end
if isempty(fieldnames(cfg)), cfg=sdr.ofdm.muFastConfig(); end
if ~isfield(cfg.Fast,'RXClipping'), cfg.Fast.RXClipping=struct('Mode',"observe"); end
cfg.Name="ofdm_mu_fast_live";
cfg.Fast.Live=struct('Enabled',true,'DurationSeconds',options.DurationSeconds, ...
    'UpdateSeconds',.2,'HistoryPackets',200,'Directory',"");
cfg.Fast.MaxSeconds=options.DurationSeconds;
cfg.Fast.MaxCycles=ceil(options.DurationSeconds/options.CycleIntervalSeconds)+1;
copies=sdr.ofdm.muFastFeedbackCopies(cfg);
parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
blocksPerCycle=4;
if copies>1 || parallelSettings.Enabled, blocksPerCycle=6*copies; end % Asynchronous replies need separate native bursts.
cfg.Fast.MaxTXBlocks=blocksPerCycle*cfg.Fast.MaxCycles+4;
if isfield(cfg.Fast,'Deployment') && isfield(cfg.Fast.Deployment,'Transport') ...
        && string(cfg.Fast.Deployment.Transport)=="radio"
    cfg.Fast.MaxTXBlocks=8*cfg.Fast.MaxCycles+8; % DATA may span two blocks plus RF control frames.
end
cfg.Fast.CycleStartIntervalSeconds=options.CycleIntervalSeconds;
cfg.Fast.RecoverPacketLoss=true; cfg.Fast.GrantTagVersion=1;
if ~isfield(cfg.Fast.Diagnostic,'SequenceCapture')
    cfg.Fast.Diagnostic.SequenceCapture=struct('Enabled',true,'PreBlocks',2, ...
        'PostBlocks',24,'MaxWindows',32,'Cycles',[]);
end
if isfield(cfg.Fast,'SteadyTest'), cfg.Fast.SteadyTest.Enabled=false; end
if isfield(cfg.Fast,'DiagnosticDropACK'), cfg.Fast.DiagnosticDropACK.Enabled=false; end
sdr.ofdm.muFastLimits(cfg); sdr.ofdm.muFastNodes(cfg);
end
