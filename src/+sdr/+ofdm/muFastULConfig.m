function settings=muFastULConfig(cfg)
%MUFASTULCONFIG Explicit independent host arbitration, separate from legacy slots.
settings=struct('Enabled',false,'Mode',"",'TimeoutSeconds',.5,'TailGuardSamples',4096, ...
    'StrictRXContinuity',true, ...
    'Transport',"mat", ...
    'QualificationArtifact',"");
if ~isfield(cfg.Fast,'ULArbitration')
    assert(~sdr.ofdm.rsmaFDMAEnabled(cfg),'sdr:ofdm:FDMAProfile','Missing FDMA permit configuration.');
    return
end
input=cfg.Fast.ULArbitration;
assert(isstruct(input) && isscalar(input),'sdr:ofdm:MUULConfig','Scalar arbitration config required.');
names=fieldnames(input);
for k=1:numel(names)
    assert(isfield(settings,names{k}),'sdr:ofdm:MUULConfig','Unknown arbitration setting.');
    settings.(names{k})=input.(names{k});
end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
assert((isstring(settings.Transport) && isscalar(settings.Transport)) ...
    || (ischar(settings.Transport) && isrow(settings.Transport)), ...
    'sdr:ofdm:MUULConfig','Control transport requires scalar text.');
settings.Transport=string(settings.Transport);
assert(any(settings.Transport==["mat","mapped"]),'sdr:ofdm:MUULConfig','Unknown control transport.');
fdma=sdr.ofdm.rsmaFDMAEnabled(cfg);
if fdma && cfg.Mode=="pluto"
    assert(settings.Enabled && settings.Mode=="host-permit-v1" && settings.Transport=="mapped" ...
        && settings.StrictRXContinuity && cfg.Radio.Connection=="antennas" && ~cfg.Fast.UseNativeMock, ...
        'sdr:ofdm:FDMAProfile','FDMA requires guarded independent antenna owners.');
end
if ~settings.Enabled, return; end
assert(any(string(settings.Mode)==["host-permit-v1","rf-poll-v1"]),'sdr:ofdm:MUULConfig','Explicit permit mode required.');
if string(settings.Mode)=="rf-poll-v1"
    deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
    assert(deployment.Transport=="radio",'sdr:ofdm:MUULConfig','RF polls require radio deployment.');
end
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent" && ~sdr.ofdm.muFastParallelUEConfig(cfg).Enabled, ...
    'sdr:ofdm:MUULConfig','Host permits require independent scalar owners.');
sdr.ofdm.muFastFeedbackCopies(cfg); % Each copy receives a separate drained generation.
validateattributes(settings.TimeoutSeconds,{'double'},{'scalar','positive','finite','<=',2});
validateattributes(settings.StrictRXContinuity,{'logical'},{'scalar'});
validateattributes(settings.TailGuardSamples,{'double'},{'scalar','integer','>=',4096,'<=',32768});
assert(isfield(cfg.Fast,'OwnerRadio'),'sdr:ofdm:MUULConfig','Explicit per-owner radio profiles required.');
if cfg.Mode=="pluto"
    if fdma
        identity=sdr.ofdm.rsmaFDMABackend(cfg,nodes);
    else
        path=string(settings.QualificationArtifact);
        assert(isscalar(path) && isfile(path),'sdr:ofdm:MUULQualification','A measured tail qualification artifact is required.');
        saved=load(path,'qualification');
        assert(isfield(saved,'qualification'),'sdr:ofdm:MUULQualification','Missing tail qualification record.');
        q=saved.qualification;
        assert(~isfield(q,'FDMA'),'sdr:ofdm:MUULQualification','Unexpected FDMA tail profile.');
        assert(q.Passed && isequal(q.RadioIDs,[nodes.Devices.RadioID]) ...
            && q.FiniteWindowOnly ...
            && q.SampleRateHz==cfg.SampleRateHz && q.BlockSamples==cfg.Fast.BlockSamples ...
            && q.DownlinkFrequencyHz==cfg.MU.DownlinkFrequencyHz ...
            && q.UplinkFrequencyHz==cfg.MU.UplinkFrequencyHz ...
            && q.TxKernelBuffers==cfg.Fast.TxKernelBuffers ...
            && isequaln(q.OwnerRadio,cfg.Fast.OwnerRadio) ...
            && q.TailGuardSamples<=settings.TailGuardSamples, ...
            'sdr:ofdm:MUULQualification','RF profile does not match the measured tail qualification.');
        identity=q.BackendIdentity;
    end
    build=sdr.buildNativeTransport();
    assert(strcmpi(hashFile(build.Source),identity.SourceSHA256) ...
        && strcmpi(hashFile(build.Binary),identity.MexSHA256) ...
        && strcmpi(hashFile(fullfile(fileparts(build.Source),'nativeIOGate.h')),identity.IOGateSHA256), ...
        'sdr:ofdm:MUULQualification','Native source or binary differs from the verified backend.');
    if endsWith(string(build.DLLDirectory),fullfile('mu_runtime_fdma_async','MinGW64'))
        assert(isfield(identity,'AsyncUSBSHA256') && strcmpi( ...
            hashFile(fullfile(fileparts(build.Source),'nativeAsyncUSB.h')),identity.AsyncUSBSHA256), ...
            'sdr:ofdm:MUULQualification','Async USB source differs from the verified backend.');
    end
    dlls=identity.RuntimeDLLs;
    assert(any(strcmpi(string({dlls.Path}),fullfile(build.DLLDirectory,'libiio.dll'))), ...
        'sdr:ofdm:MUULQualification','Runtime selection differs from the verified backend.');
    for k=1:numel(dlls)
        assert(strcmpi(hashFile(dlls(k).Path),dlls(k).SHA256), ...
            'sdr:ofdm:MUULQualification','Runtime DLL differs from the verified backend.');
    end
end
end
function value=hashFile(path)
bytes=System.IO.File.ReadAllBytes(char(path));
algorithm=System.Security.Cryptography.SHA256.Create();
digest=uint8(algorithm.ComputeHash(bytes)); algorithm.Dispose();
value=upper(string(reshape(dec2hex(digest,2).',1,[])));
end
