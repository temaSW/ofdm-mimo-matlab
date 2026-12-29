function settings=muFastIOProfileConfig(cfg)
%MUFASTIOPROFILECONFIG Bounded, opt-in host I/O diagnostics; never starts I/O.
arguments
    cfg (1,1) struct
end
settings=struct('Enabled',false,'SlowSeconds',.002,'ServiceGapSeconds',.02, ...
    'MaxRecords',2048,'MaxFeedbackRecords',2048,'MaxCaptureBlocks',128, ...
    'CaptureCycles',[],'CapturePreBlocks',2,'CapturePostBlocks',24,'CaptureMaxWindows',32);
if isfield(cfg,'Fast') && isfield(cfg.Fast,'IOProfile')
    custom=cfg.Fast.IOProfile;
    assert(isstruct(custom) && isscalar(custom),'sdr:ofdm:MUFastIOProfileConfig', ...
        'Fast.IOProfile must be a scalar struct.');
    names=fieldnames(custom);
    assert(all(ismember(names,fieldnames(settings))),'sdr:ofdm:MUFastIOProfileConfig', ...
        'Unknown Fast.IOProfile setting.');
    for k=1:numel(names), settings.(names{k})=custom.(names{k}); end
end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
for name=["SlowSeconds","ServiceGapSeconds"]
    validateattributes(settings.(name),{'double'},{'scalar','real','finite','nonnegative'});
end
for name=["MaxRecords","MaxFeedbackRecords"]
    validateattributes(settings.(name),{'double'},{'scalar','real','finite','integer','>=',0,'<=',16384});
end
validateattributes(settings.MaxCaptureBlocks,{'double'}, ...
    {'scalar','real','finite','integer','>=',0,'<=',256});
cycles=settings.CaptureCycles;
assert(isa(cycles,'double') && isreal(cycles) && (isempty(cycles) || isvector(cycles)) ...
    && all(isfinite(cycles)) && all(cycles>=1 & cycles<=flintmax/2 & cycles==fix(cycles)) ...
    && numel(cycles)<=256 && numel(unique(cycles))==numel(cycles), ...
    'sdr:ofdm:MUFastIOProfileConfig','CaptureCycles must contain distinct positive integer cycles.');
if isfield(cfg,'Fast') && isfield(cfg.Fast,'MaxCycles')
    assert(all(cycles<=cfg.Fast.MaxCycles),'sdr:ofdm:MUFastIOProfileConfig', ...
        'CaptureCycles exceeds Fast.MaxCycles.');
end
settings.CaptureCycles=cycles(:).';
validateattributes(settings.CapturePreBlocks,{'double'}, ...
    {'scalar','real','finite','integer','>=',0,'<=',64});
validateattributes(settings.CapturePostBlocks,{'double'}, ...
    {'scalar','real','finite','integer','>=',1,'<=',128});
validateattributes(settings.CaptureMaxWindows,{'double'}, ...
    {'scalar','real','finite','integer','>=',1,'<=',256});
end
