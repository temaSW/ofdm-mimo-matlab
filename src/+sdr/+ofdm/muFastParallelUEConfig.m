function settings=muFastParallelUEConfig(cfg)
%MUFASTPARALLELUECONFIG Validate bounded, opt-in scalar PHY workers.
settings=struct('Enabled',false,'OptimizedIO',true,'CompactFeedback',true,'RXCapacity',32,'TXCapacity',4, ...
    'StartupTimeoutSeconds',120,'StopTimeoutSeconds',15,'SnapshotSeconds',.2, ...
    'ComputeThreads',1,'MockDelaySeconds',[0 0],'MockFailureAfterBlocks',[0 0]);
if isfield(cfg.Fast,'ParallelUE')
    custom=cfg.Fast.ParallelUE;
    assert(isstruct(custom) && isscalar(custom),'sdr:ofdm:MUParallelConfig','ParallelUE must be a scalar struct.');
    names=fieldnames(custom);
    assert(all(ismember(names,fieldnames(settings))),'sdr:ofdm:MUParallelConfig','Unknown ParallelUE setting.');
    for k=1:numel(names), settings.(names{k})=custom.(names{k}); end
end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
validateattributes(settings.OptimizedIO,{'logical'},{'scalar'});
validateattributes(settings.CompactFeedback,{'logical'},{'scalar'});
for name=["RXCapacity","TXCapacity"]
    validateattributes(settings.(name),{'double'},{'scalar','integer','>=',1,'<=',64});
end
validateattributes(settings.StartupTimeoutSeconds,{'double'},{'scalar','finite','>=',1,'<=',240});
validateattributes(settings.StopTimeoutSeconds,{'double'},{'scalar','finite','>=',1,'<=',30});
validateattributes(settings.SnapshotSeconds,{'double'},{'scalar','finite','>=',.1,'<=',2});
validateattributes(settings.ComputeThreads,{'double'},{'scalar','integer','>=',1,'<=',8});
validateattributes(settings.MockDelaySeconds,{'double'},{'size',[1 2],'finite','nonnegative','<=',2});
validateattributes(settings.MockFailureAfterBlocks,{'double'},{'size',[1 2],'finite','integer','nonnegative'});
assert(string(cfg.Mode)=="simulation" || ~any([settings.MockDelaySeconds settings.MockFailureAfterBlocks]), ...
    'sdr:ofdm:MUParallelConfig','PHY delay/failure injection is simulation-only.');
if settings.Enabled
    nodes=sdr.ofdm.muFastNodes(cfg);
    assert(nodes.Topology=="paired",'sdr:ofdm:MUParallelConfig','Parallel logical UE require one shared UE owner.');
    steady=sdr.ofdm.muFastSteadySchedule(cfg);
    assert(~steady.Enabled,'sdr:ofdm:MUParallelConfig','Parallel UE do not support the diagnostic steady-attempt runner.');
    assert(~(isfield(cfg.Fast,'ProfileMATLAB') && cfg.Fast.ProfileMATLAB), ...
        'sdr:ofdm:MUParallelConfig','Use per-worker timing instead of the owner MATLAB profiler.');
end
end
