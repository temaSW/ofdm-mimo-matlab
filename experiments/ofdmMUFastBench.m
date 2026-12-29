function output = ofdmMUFastBench(cfg,options)
%OFDMMUFASTBENCH Prepare/reuse MATLAB host, then run bounded persistent RF.
arguments
    cfg (1,1) struct
    options.Worker = []
    options.Workers = struct([])
    options.StopFile (1,1) string = ""
end
if isfield(cfg,'RSMA'), sdr.ofdm.rsmaLiveValidate(cfg); end
validateConfig(cfg);
computeGuard=sdr.ofdm.muFastComputeGuard(cfg); %#ok<NASGU>
limits=sdr.ofdm.muFastLimits(cfg);
if limits.Enabled && strlength(options.StopFile)>0 && isfile(options.StopFile)
    output=struct('Error',"",'Cancelled',true,'BS',struct(),'UE',struct(), ...
        'metrics',struct('NativeStartCount',[0 0],'AllStopped',true,'HardwareUsed',false));
    return;
end
deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
if deployment.Transport=="radio"
    assert(isempty(options.Worker),'sdr:ofdm:MUFastWorker','Radio deployment uses three node worker slots.');
    radioWorkers={}; if ~isempty(options.Workers), radioWorkers=options.Workers; end
    output=sdr.ofdm.muFastDeploymentBench(cfg,radioWorkers,options.StopFile); return;
end
traceEnabled=sdr.ofdm.muFastUSBTraceEnabled(cfg);
if cfg.Mode=="pluto" && traceEnabled
    assert(strcmp(getenv('LIBUSB_DEBUG'),'4'),'sdr:ofdm:MUFastUSBEnvironment', ...
        'Start a fresh MATLAB process with LIBUSB_DEBUG=4 before launching diagnostic MU-fast RF.');
end
nodes = sdr.ofdm.muFastNodes(cfg);
if cfg.Mode=="simulation" && ~cfg.Fast.UseNativeMock
    if isfield(cfg,'RSMA'), output=sdr.ofdm.rsmaLiveModel(cfg); return; end
    parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
    if parallelSettings.Enabled
        output=sdr.ofdm.muFastParallelModel(cfg,Realtime=false,CancelFcn=@externalStop);
    else
        output=sdr.ofdm.muFastSimulation(cfg);
    end
    return;
end
if nodes.Topology=="independent"
    assert(isempty(options.Worker),'sdr:ofdm:MUFastWorker','Use owner-bound Workers for independent UE.');
    output=sdr.ofdm.muFastOwnersBench(cfg,options.Workers,options.StopFile); return;
end
assert(isempty(options.Workers) && (strlength(options.StopFile)==0 || limits.Enabled), ...
    'sdr:ofdm:MUFastWorker','Paired mode uses the existing Worker lifecycle.');
build = sdr.buildNativeTransport(); priorPath = getenv('PATH');
restore = onCleanup(@()setenv('PATH',priorPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
sdr.ofdm.muFastCheckTXKernel(limits.TxKernelBuffers);
sdr.ofdm.muFastCheckRXClipping(cfg);
bsDevice = nodes.Devices([nodes.Devices.OwnerID]==nodes.BSOwnerID);
ueDevice = nodes.Devices([nodes.Devices.Role]=="ue");
serials = erase([bsDevice.RadioID,ueDevice.RadioID],"sn:");
uris = strings(1,2); radios = struct([]);
if cfg.Mode=="pluto"
    radios = sdr.scanNativeUSB();
    roles=["BS","UE"];
    available=strjoin(string({radios.Serial}),", ");
    for k = 1:2
        match = find(strcmpi(string({radios.Serial}),serials(k)));
        assert(isscalar(match),'sdr:ofdm:MURadioIdentity', ...
            '%s SDR serial %s: expected one USB match, found %d. Available serials: %s.', ...
            roles(k),serials(k),numel(match),available);
        uris(k) = radios(match).URI;
    end
end
% New identity per physical run. Simulation/mock uses deterministic configured identity.
if cfg.Mode=="pluto"
    identifier = erase(string(char(java.util.UUID.randomUUID())),"-");
    cfg.Fast.SessionToken = uint32(hex2dec(reshape(char(identifier),8,4).')).';
    sequenceRange=30000;
    if limits.Enabled, sequenceRange=min(sequenceRange,32768-2*(cfg.Fast.MaxCycles-1)); end
    cfg.Fast.Sequence = double(mod(cfg.Fast.SessionToken(1),uint32(sequenceRange)));
end
bsNative = nativeProfile(1); ueNative = nativeProfile(2);
bsTracePreflight=struct();
if cfg.Mode=="pluto" && traceEnabled
    % Verify the parent BS before the peer can receive its RF go signal.
    bsTracePreflight=sdr.ofdm.muFastUSBTraceStart(bsNative);
    traceGuard=onCleanup(@()sdr.nativeUSBTrace('stop'));
    sdr.nativeUSBTrace('stop'); clear traceGuard;
end
directory = string(tempname);
ownedWorker = isempty(options.Worker);
worker = options.Worker;
if ownedWorker, worker = sdr.ofdm.SessionProcess("mufast"); end
assert(isa(worker,'sdr.ofdm.SessionProcess') && worker.marker('host-done')=="host-done-mufast-0.mat", ...
    'sdr:ofdm:MUFastWorker','Use an idle mufast SessionProcess.');
assert(strlength(worker.ActiveDirectory)==0 || worker.finished(), ...
    'sdr:ofdm:MUFastWorker','The supplied worker is busy.');
mkdir(directory);
cleanup = onCleanup(@()disposeJob(worker,directory,ownedWorker));
native = ueNative; Mode = cfg.Mode; Action = 'prepare';
StopFile=options.StopFile;
save(fullfile(directory,'config.mat'),'cfg','native','Mode','Action','StopFile');
output = struct('BS',struct(),'UE',struct(),'Error',"",'Radios',radios, ...
    'SessionToken',cfg.Fast.SessionToken,'InitialSequence',cfg.Fast.Sequence,'metrics',struct(), ...
    'WorkerPreparation',struct(),'WorkerRun',struct(),'BSReadiness',struct(),'UEReadiness',struct());
output.BSUSBTracePreflight=bsTracePreflight;
try
    worker.submit(directory,@()touch(fullfile(directory,'stop')));
    waitFinished(120);
    worker.check();
    prepared = sdr.ofdm.viewerMailbox("read",fullfile(directory,'result.mat'));
    output.WorkerPreparation = prepared;
    assert(~isempty(prepared) && prepared.Prepared && prepared.Readiness.Ready, ...
        'sdr:ofdm:MUFastReadiness','UE preparation failed.');
    output.WorkerPreparation.Host = worker.statistics();
    worker.release();
    markers = {'result.mat',worker.marker('host-entered'),worker.marker('host-done')};
    for k=1:numel(markers), delete(fullfile(directory,markers{k})); end
    Action = 'run'; save(fullfile(directory,'config.mat'),'cfg','native','Mode','Action','StopFile');
    worker.submit(directory,@()touch(fullfile(directory,'stop')));
    parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
    readyTimeout=70+double(parallelSettings.Enabled)*parallelSettings.StartupTimeoutSeconds;
    waitFor('ready.mat',readyTimeout); % Child PHY preparation completes before radio go.
    ready = sdr.ofdm.viewerMailbox("read",fullfile(directory,'ready.mat'));
    output.UEReadiness = ready.Readiness;
    output.BSReadiness = sdr.ofdm.muFastReadiness(cfg);
    assert(output.BSReadiness.Ready,'sdr:ofdm:MUFastReadiness','BS readiness failed: %s',output.BSReadiness.Error);
    assert(~externalStop(),'sdr:ofdm:MUFastCancelled','Cancelled before radio go.');
    touch(fullfile(directory,'go'));
    waitFor('started.mat',5);
    output.BS = sdr.ofdm.muFastRadioLoop(cfg,bsNative,"bs",directory,output.BSReadiness,"",directory,options.StopFile);
    output.Error = output.BS.Error;
catch exception
    expectedCancel=externalStop() && any(string(exception.identifier)== ...
        ["sdr:ofdm:MUFastCancelled","sdr:ofdm:MUFastReady","sdr:ofdm:MUFastReadiness"]);
    if ~expectedCancel, output.Error = string(getReport(exception,'extended','hyperlinks','off')); end
end
touch(fullfile(directory,'stop'));
parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
joinSeconds=6+double(parallelSettings.Enabled)*parallelSettings.StopTimeoutSeconds;
clock = tic;
while ~worker.finished() && toc(clock)<joinSeconds, pause(.005); end
if worker.finished()
    result = sdr.ofdm.viewerMailbox("read",fullfile(directory,'result.mat'));
    if ~isempty(result)
        output.UE = result;
        expectedCancel=limits.Enabled && externalStop() && isfield(result,'NativeStarted') ...
            && ~result.NativeStarted && startsWith(string(result.Error),"Cancelled");
        if ~expectedCancel
            output.Error = output.Error+result.Error;
        end
    else
        output.Error = output.Error+" UE result missing.";
    end
    try
        worker.check();
    catch exception
        output.Error = output.Error+string(exception.message);
    end
else
    output.Error = output.Error+" UE stop deadline exceeded.";
end
if ~isempty(worker.Process), output.WorkerRun = worker.statistics(); end
if worker.finished(), worker.release(); else, worker.close(); end
if ownedWorker, worker.close(); end
output.WorkerLogs = worker.processLogs();
output.metrics = summarize(output,cfg);
if limits.Enabled
    output.metrics.Cancelled=externalStop();
    noNative=true;
    for node={output.BS,output.UE}
        if isfield(node{1},'NativeStarted') && node{1}.NativeStarted, noNative=false; end
    end
    if externalStop() && noNative, output.metrics.AllStopped=true; end
end
clear cleanup;

    function result = nativeProfile(index)
        base = sdr.ofdm.mimoConfig(); base.Radio = cfg.Radio; base.FeedbackRadio = cfg.Radio;
        result = sdr.ofdm.mimoNativeConfig(base,Role="loopback",LowLatency=true,BlockSamples=cfg.Fast.BlockSamples,MaxSeconds=limits.NativeMaxSeconds, ...
            RxCapacity=32,TxCapacity=2);
        result.Mock = double(cfg.Mode=="simulation"); result.Direction = 'both';
        result.URI = char(uris(index)); result.Serial = char(serials(index));
        result.RxGainDb = cfg.MURadio.RxGainsDb(index,:);
        if index==1
            result.TxFrequencyHz = cfg.MU.DownlinkFrequencyHz; result.RxFrequencyHz = cfg.MU.UplinkFrequencyHz;
        else
            result.TxFrequencyHz = cfg.MU.UplinkFrequencyHz; result.RxFrequencyHz = cfg.MU.DownlinkFrequencyHz;
        end
        result.TxKernelBuffers = limits.TxKernelBuffers; result.RxKernelBuffers = 2;
        [~,result]=sdr.ofdm.muFastRXClipping(cfg,result);
        if cfg.Mode=="pluto"
            fir = sdr.plutoFIR(4); result.FIRFactor = 4; result.FIRConfig = fir.Config;
        end
    end
    function waitFinished(seconds)
        timer = tic;
        while ~worker.finished() && toc(timer)<seconds
            if externalStop(), touch(fullfile(directory,'stop')); end
            pause(.01);
        end
        assert(worker.finished(),'sdr:ofdm:MUFastReady','Worker preparation timed out.');
    end
    function waitFor(name,seconds)
        timer = tic;
        while ~isfile(fullfile(directory,name)) && ~worker.finished() && toc(timer)<seconds
            if externalStop(), touch(fullfile(directory,'stop')); end
            pause(.005);
        end
        assert(isfile(fullfile(directory,name)) && ~worker.finished(), ...
            'sdr:ofdm:MUFastReady','Worker did not reach %s.',name);
    end
    function yes=externalStop()
        yes=strlength(options.StopFile)>0 && isfile(options.StopFile);
    end
end

function metrics = summarize(output,cfg)
stopped = true; verified = true; hardware = false; starts = [0 0];
for role = 1:2
    node = output.BS; if role==2, node = output.UE; end
    if ~isfield(node,'Stats') || ~isfield(node.Stats,'Running')
        stopped = false; verified = false; continue;
    end
    stopped = stopped && ~node.Stats.Running;
    verified = verified && logical(node.Stats.FinalProfileVerified);
    hardware = hardware || logical(node.Stats.HardwareUsed);
    starts(role) = node.NativeStartCount;
end
packetMetrics=sdr.ofdm.muFastPacketMetrics(output.BS,cfg);
preparedReuse = isfield(output.WorkerRun,'Reused') && output.WorkerRun.Reused ...
    && isfield(output.WorkerPreparation,'Host') ...
    && output.WorkerPreparation.Host.ProcessID==output.WorkerRun.ProcessID ...
    && isfield(output.UE,'ProcessID') && output.UE.ProcessID==output.WorkerPreparation.ProcessID ...
    && isfield(output.UE,'PreparedJobReused') && output.UE.PreparedJobReused;
metrics = struct('PreparedWorkerReused',preparedReuse,'HardwareUsed',hardware,'NativeStartCount',starts,'PersistentSessions',all(starts==1), ...
    'AllStopped',stopped,'FinalProfilesVerified',verified, ...
    'MUDataTransmitted',hardware && packetMetrics.TransmittedMUCycles>0,'MaxCSIAgeSeconds',cfg.MU.MaxCSIAgeSeconds, ...
    'CSIAgeLimitEnabled',isfinite(cfg.MU.MaxCSIAgeSeconds), ...
    'HardwareIQTimestampsAvailable',false,'HardRealtimeProven',false,'FeedbackSlotTimingEnforced',false);
names=fieldnames(packetMetrics);
for k=1:numel(names), metrics.(names{k})=packetMetrics.(names{k}); end
end

function validateConfig(cfg)
assert(isscalar(string(cfg.Mode)) && any(cfg.Mode==["simulation","pluto"]),'sdr:ofdm:MUFastMode','Explicit supported mode required.');
deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
if deployment.Transport=="radio"
    sdr.ofdm.muFastValidateGUIConfig(cfg);
else
longRSMA=isfield(cfg,'RSMA') && ismember(cfg.NumDataSymbols,[32 256]);
fdma=longRSMA && sdr.ofdm.rsmaFDMAEnabled(cfg);
validPair=cfg.MU.DownlinkFrequencyHz==2.482e9 && cfg.MU.UplinkFrequencyHz==2.442e9;
if fdma
    validPair=ismember([cfg.MU.DownlinkFrequencyHz cfg.MU.UplinkFrequencyHz],sdr.ofdm.rsmaFDMACarriers(),'rows');
end
if fdma && validPair && cfg.Mode=="pluto"
    % Verify FDMA owners and deployed binaries before discovery.
    sdr.ofdm.muFastULConfig(cfg);
end
assert(cfg.SampleRateHz==1e6 && cfg.Nfft==64 && cfg.CyclicPrefix==16 && (cfg.NumDataSymbols==8 || longRSMA) ...
    && cfg.Fast.BlockSamples==4096 ...
    && validPair ...
    && cfg.Radio.Connection=="antennas" && cfg.Radio.Normalization=="rms" ...
    && cfg.Radio.RxGainSource=="Manual" && cfg.Radio.TxGainDb>=-40 && cfg.Radio.TxGainDb<=0 ...
    && cfg.Radio.RMSAmplitude>0 && cfg.Radio.RMSAmplitude<=.08 ...
    && cfg.Radio.PeakAmplitude>0 && cfg.Radio.PeakAmplitude<=.4, ...
    'sdr:ofdm:MUFastConfig','Use the bounded antenna profile.');
end
validateattributes(cfg.MU.MaxCSIAgeSeconds,{'double'},{'scalar','real','nonnan','positive'});
sdr.ofdm.muFastLimits(cfg);
packetTimeoutLimit=1;
if deployment.Transport=="radio", packetTimeoutLimit=7; end
validateattributes(cfg.Fast.PacketTimeoutSeconds,{'double'},{'scalar','real','finite','positive','<=',packetTimeoutLimit});
validateattributes(cfg.Fast.UseNativeMock,{'logical'},{'scalar'});
if isfield(cfg.Fast,'Diagnostic')
    d=cfg.Fast.Diagnostic;
    validateattributes(d.Enabled,{'logical'},{'scalar'});
    validateattributes(d.TailSeconds,{'double'},{'scalar','finite','>=',0,'<=',.15});
    validateattributes(d.MaxTailBlocks,{'double'},{'scalar','integer','>=',1,'<=',64});
    validateattributes(d.MaxCaptureBlocks,{'double'},{'scalar','integer','>=',8,'<=',256});
end
if cfg.Mode=="pluto" || cfg.Fast.UseNativeMock
    r=cfg.Fast.Readiness;
    assert(r.MinStableSeconds>=2 && r.MinConsecutive>=8 && r.MaxSeconds<=60 ...
        && r.MaxProbes<=2048 && r.MaxCRCCallSeconds<=.002 && r.MaxPHYSeconds<=.025, ...
        'sdr:ofdm:MUFastReadinessPolicy','Keep the measured readiness thresholds and stable window.');
end
if isfield(cfg.Fast,'ProfilePHY'), validateattributes(cfg.Fast.ProfilePHY,{'logical'},{'scalar'}); end
if isfield(cfg.Fast,'ProfileMATLAB'), validateattributes(cfg.Fast.ProfileMATLAB,{'logical'},{'scalar'}); end
assert(~cfg.Fast.UseNativeMock || cfg.Mode=="simulation",'sdr:ofdm:MUFastMode','Native mock is restricted to simulation.');
validateattributes(cfg.Fast.SessionToken,{'uint32'},{'size',[1 4]});
gains = cfg.MURadio.RxGainsDb;
assert(isnumeric(gains) && isequal(size(gains),[2 2]) && isreal(gains) ...
    && all(isfinite(gains) & gains>=0 & gains<=45,'all'), ...
    'sdr:ofdm:MUFastConfig','RX gains must be finite and within [0,45] dB.');
sdr.ofdm.muFastNodes(cfg); % Validate ownership before any discovery or native build.
sdr.ofdm.muFastSteadySchedule(cfg); % Reject invalid diagnostic schedules before discovery.
sdr.ofdm.muFastRecoveryEnabled(cfg);
sdr.ofdm.muFastModelClocks(cfg); % Model clock fields never qualify native RF timing.
sdr.ofdm.MUFastState(cfg,"bs"); % Pure configuration validation, no radio.
end

function disposeJob(worker,directory,ownedWorker)
try
    sdr.nativeTransport('stop');
catch
    % A prior stop or exception may already have released native.
end
if ~isfolder(directory), return; end
touch(fullfile(directory,'stop'));
if ownedWorker || ~worker.finished(), worker.close();
else, worker.release(); end
if isempty(worker.Process) || worker.ActiveDirectory~=directory
    files = dir(directory);
    for k = 1:numel(files)
        if ~files(k).isdir, delete(fullfile(directory,files(k).name)); end
    end
    rmdir(directory);
end
end

function touch(path)
fid = fopen(path,'w'); assert(fid>=0,'sdr:ofdm:MUFastFile','Cannot write control marker.'); fclose(fid);
end
