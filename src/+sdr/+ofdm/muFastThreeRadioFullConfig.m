function cfg=muFastThreeRadioFullConfig(cfg,options)
%MUFASTTHREERADIOFULLCONFIG Restore full ACM/embedded policy on physical owners.
% Radio identity, amplitudes, runtime and measured tail qualification are retained.
arguments
    cfg (1,1) struct = struct()
    options.DurationSeconds (1,1) double = 600
    options.CycleIntervalSeconds (1,1) double = .2
end
if isempty(fieldnames(cfg)), cfg=sdr.ofdm.muFastThreeRadioConfig(); end
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent" && isfield(cfg.Fast,'OwnerRadio') ...
    && isfield(cfg.Fast,'ULArbitration') && cfg.Fast.ULArbitration.Enabled, ...
    'sdr:ofdm:MUThreeRadioProfile','Full mode requires explicit independent owners and host permits.');
cfg.MU.AdaptMCS=true;
% Migrate the unused legacy ZF alpha to the same RZF default as the entry point.
if cfg.MU.Precoder=="zf" && cfg.MU.Alpha==.001 ...
        && (~isfield(cfg.MU,'AlphaMode') || cfg.MU.AlphaMode=="absolute")
    cfg.MU.AlphaMode="relative";
end
cfg.MU.PrecoderNormalization="equal-stream-power";
cfg.MU.RankFallbackEnabled=false;
cfg.MU.InitialMCS=1;
cfg.MU.MaxCSIAgeSeconds=Inf;
cfg.Adaptive.ThresholdsSNRdB=[12 16 22 28 34 40];
cfg.Adaptive.HysteresisDb=2;
cfg.Adaptive.SNRSmoothingSeconds=.5;
cfg.Adaptive.FeedbackTimeoutCycles=2;
% Packet delivery closes the gap between training SINR and payload quality.
policy=struct('CRCOuterLoopEnabled',true,'CRCOuterLoopTargetPER',.01, ...
    'CRCOuterLoopNACKStepDb',3,'CRCOuterLoopMaxMarginDb',12);
for name=string(fieldnames(policy)).'
    if ~isfield(cfg.Adaptive,name), cfg.Adaptive.(name)=policy.(name); end
end
cfg.Fast.EmbeddedCSI=true;
cfg.Fast.FeedbackCopies=2;
cfg.Fast.ParallelUE=struct('Enabled',false);
% Separate-sounding capture cannot observe DATA-v2 embedded CSI correctly.
if isfield(cfg.Fast,'ExchangeCapture'), cfg.Fast.ExchangeCapture.Enabled=false; end
cfg.Fast.Diagnostic.Enabled=false;
if isfield(cfg.Fast,'IOProfile'), cfg.Fast.IOProfile.Enabled=false; end
cfg.Fast.ProfilePHY=false;
cfg.Fast.ProfileMATLAB=false;
cfg=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=options.DurationSeconds, ...
    CycleIntervalSeconds=options.CycleIntervalSeconds);
% Full runtime/hash validation belongs to the prepared worker, before native.
% Inert GUI construction must not select a runtime in the caller's environment.
validation=cfg; validation.Mode="simulation";
sdr.ofdm.muFastULConfig(validation);
end
