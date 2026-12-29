function cfg=muFastRadioConfig(cfg,options)
%MUFASTRADIOCONFIG Select autonomous local owners; all peer coordination is RF.
arguments
    cfg (1,1) struct
    options.LocalOwners (1,:) string = "bs"
    options.ActiveUsers (1,2) logical = [true true]
    options.PollTimeoutSeconds (1,1) double = .5
    options.GuardSeconds (1,1) double = .05
end
cfg.Fast.EmbeddedCSI=true;
cfg.Fast.ParallelUE=struct('Enabled',false);
cfg.Fast.FeedbackCopies=1;
cfg.Fast.Deployment=struct('Transport',"radio",'LocalOwners',options.LocalOwners, ...
    'ActiveUsers',options.ActiveUsers,'PollTimeoutSeconds',options.PollTimeoutSeconds, ...
    'GuardSeconds',options.GuardSeconds);
assert(isfield(cfg.Fast,'ULArbitration') && cfg.Fast.ULArbitration.Enabled, ...
    'sdr:ofdm:MUDeployment','Use a three-radio profile with native permit/tail qualification.');
cfg.Fast.ULArbitration.Mode="rf-poll-v1";
cfg.Fast.MaxTXBlocks=min(100000,8*cfg.Fast.MaxCycles+8);
% The radio MAC has its own bounded fail-closed poll timeout.
cfg.Fast.PacketTimeoutSeconds=max(cfg.Fast.PacketTimeoutSeconds, ...
    2*options.PollTimeoutSeconds+2*options.GuardSeconds+1);
sdr.ofdm.muFastDeploymentConfig(cfg); sdr.ofdm.muFastLimits(cfg);
end
