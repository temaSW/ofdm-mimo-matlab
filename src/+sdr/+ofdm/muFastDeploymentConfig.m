function settings=muFastDeploymentConfig(cfg)
%MUFASTDEPLOYMENTCONFIG Inert host ownership and radio-only control contract.
settings=struct('Transport',"host",'LocalOwners',strings(1,0), ...
    'ActiveUsers',[true true],'PollTimeoutSeconds',.5,'GuardSeconds',.05);
if isfield(cfg.Fast,'Deployment')
    input=cfg.Fast.Deployment;
    assert(isstruct(input) && isscalar(input),'sdr:ofdm:MUDeployment','Scalar deployment required.');
    for name=string(fieldnames(input)).'
        assert(isfield(settings,name),'sdr:ofdm:MUDeployment','Unknown deployment setting.');
        settings.(name)=input.(name);
    end
end
settings.Transport=string(settings.Transport);
assert(isscalar(settings.Transport) && any(settings.Transport==["host","radio"]), ...
    'sdr:ofdm:MUDeployment','Select host or radio control.');
nodes=sdr.ofdm.muFastNodes(cfg);
settings.LocalOwners=reshape(string(settings.LocalOwners),1,[]);
if settings.Transport=="host" && isempty(settings.LocalOwners)
    settings.LocalOwners=[nodes.Devices.OwnerID];
end
assert(~isempty(settings.LocalOwners) && numel(unique(settings.LocalOwners))==numel(settings.LocalOwners) ...
    && all(ismember(settings.LocalOwners,[nodes.Devices.OwnerID])), ...
    'sdr:ofdm:MUDeployment','Select distinct configured local owners.');
validateattributes(settings.ActiveUsers,{'logical'},{'size',[1 2]});
assert(any(settings.ActiveUsers),'sdr:ofdm:MUDeployment','Enable at least one UE.');
validateattributes(settings.PollTimeoutSeconds,{'double'},{'scalar','finite','>=',.1,'<=',2});
validateattributes(settings.GuardSeconds,{'double'},{'scalar','finite','>=',.025,'<=',1});
if settings.Transport=="host"
    assert(numel(settings.LocalOwners)==numel(nodes.Devices) && all(settings.ActiveUsers), ...
        'sdr:ofdm:MUDeployment','Host control requires every owner and both UE on this PC.');
else
    validateattributes(cfg.Fast.PacketTimeoutSeconds,{'double'},{'scalar','real','finite','positive','<=',7});
    assert(isfield(cfg.Fast,'ULArbitration') && cfg.Fast.ULArbitration.Enabled ...
        && string(cfg.Fast.ULArbitration.Mode)=="rf-poll-v1", ...
        'sdr:ofdm:MUDeployment','Explicit RF permit/tail contract required.');
    minimumGuard=((cfg.Fast.TxKernelBuffers+3)*cfg.Fast.BlockSamples ...
        +cfg.Fast.ULArbitration.TailGuardSamples)/cfg.SampleRateHz;
    assert(settings.GuardSeconds>=minimumGuard,'sdr:ofdm:MUDeployment','RF guard is below the native queue/tail reserve.');
    assert(cfg.Fast.PacketTimeoutSeconds>=2*settings.PollTimeoutSeconds+2*settings.GuardSeconds+1, ...
        'sdr:ofdm:MUDeployment','PHY timeout must cover both bounded RF polls.');
    assert(nodes.Topology=="independent" && sdr.ofdm.muFastEmbeddedCSI(cfg) ...
        && ~sdr.ofdm.muFastParallelUEConfig(cfg).Enabled && sdr.ofdm.muFastFeedbackCopies(cfg)==1, ...
        'sdr:ofdm:MUDeployment','Radio control requires independent embedded UE and one gated feedback copy.');
    for device=nodes.Devices
        if device.Role=="ue" && ismember(device.OwnerID,settings.LocalOwners)
            assert(settings.ActiveUsers(device.UEIDs),'sdr:ofdm:MUDeployment','A local UE must be enabled.');
        end
    end
end
end
