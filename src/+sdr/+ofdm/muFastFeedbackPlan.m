function plan = muFastFeedbackPlan(cfg)
%MUFASTFEEDBACKPLAN Separate local block layout from nominal RF slot timing.
% Missing version preserves archived contiguous waveforms, not new defaults.
control = sdr.ofdm.controlConfig(cfg);
ref = sdr.ofdm.training(control);
bits = 285+4*numel(cfg.ActiveCarriers)*cfg.MU.CSIQuantizationBits;
combined=isfield(cfg,'RSMA') && sdr.ofdm.muFastEmbeddedCSI(cfg);
if combined
    bits=bits+16+68; % RSMA noise, two stream states and two DD-EVM values.
end
control.NumDataSymbols = max(control.NumDataSymbols,ceil(bits/numel(ref.DataBins)));
control.MaxFrames = 4;
ref = sdr.ofdm.training(control);
blockSamples = cfg.Fast.BlockSamples;
plan = struct('Version',0,'Layout',"legacy-contiguous",'BlockSamples',blockSamples, ...
    'FrameSamples',ref.FrameLength,'BurstSamples',8192,'UserOrder',[1 2], ...
    'UserOffsetsSamples',[0 ref.FrameLength],'PaddingSamples',NaN, ...
    'InterFrameGuardSamples',0,'HardwareTimed',false, ...
    'NativeTimingPolicy',"local-burst-only",'LatePolicy',"drop", ...
    'CSIReference',"received-pilot-end",'ACKReference',"received-DATA-end", ...
    'CSIStartAfterPilotSamples',NaN,'ACKStartAfterDATASamples',NaN, ...
    'ModelReadyDelaySamples',[0 0],'Control',control);
if combined, plan.CSIReference=plan.ACKReference; end
if ~isfield(cfg.Fast,'FeedbackSlots'), return; end
s = cfg.Fast.FeedbackSlots;
id = 'sdr:ofdm:MUFastSlots';
assert(isstruct(s) && isscalar(s) && all(isfield(s, ...
    {'Version','UserOrder','MinGuardSamples','CSIStartAfterPilotSeconds', ...
    'ACKStartAfterDATASeconds','ModelReadyDelaySeconds'})),id,'Incomplete slot configuration.');
assert(isequal(s.Version,1),id,'Unsupported feedback layout version.');
assert(blockSamples==4096 && ref.FrameLength<=blockSamples,id, ...
    'Each feedback frame must fit one 4096-sample native block.');
assert(isnumeric(s.UserOrder) && isequal(size(s.UserOrder),[1 2]) ...
    && isequal(sort(s.UserOrder),[1 2]),id,'UserOrder must be a permutation of [1 2].');
validateattributes(s.MinGuardSamples,{'double'},{'scalar','integer','nonnegative'});
padding = blockSamples-ref.FrameLength;
assert(s.MinGuardSamples<=padding,id,'Requested guard does not fit the two-block layout.');
validateattributes(s.CSIStartAfterPilotSeconds,{'double'},{'scalar','real','finite','nonnegative','<=',1});
validateattributes(s.ACKStartAfterDATASeconds,{'double'},{'scalar','real','finite','nonnegative','<=',1});
validateattributes(s.ModelReadyDelaySeconds,{'double'},{'size',[1 2],'real','finite','nonnegative','<=',1});
plan.Version = 1; plan.Layout = "block-aligned";
plan.UserOrder = double(s.UserOrder);
plan.UserOffsetsSamples(s.UserOrder) = [0 blockSamples];
plan.PaddingSamples = padding; plan.InterFrameGuardSamples = padding;
if ~combined
    plan.CSIStartAfterPilotSamples = ceil(s.CSIStartAfterPilotSeconds*cfg.SampleRateHz);
end
plan.ACKStartAfterDATASamples = ceil(s.ACKStartAfterDATASeconds*cfg.SampleRateHz);
plan.ModelReadyDelaySamples = ceil(s.ModelReadyDelaySeconds*cfg.SampleRateHz);
end
