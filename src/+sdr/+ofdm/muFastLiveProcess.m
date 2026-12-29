function muFastLiveProcess(directory,workers)
%MUFASTLIVEPROCESS Isolated coordinator; GUI opening never invokes this entry.
if nargin<2, workers={}; end
saved=load(fullfile(directory,'config.mat'),'cfg','Mode','SaveResults');
cfg=saved.cfg;
if isfield(cfg.Fast,'RuntimeRoot') && strlength(string(cfg.Fast.RuntimeRoot))>0
    runtime=sdr.nativeIIOPaths(Root=string(cfg.Fast.RuntimeRoot));
    previousRuntime=getenv('SDR_LIBIIO_ROOT');
    setenv('SDR_LIBIIO_ROOT',char(runtime.Root));
    restoreRuntime=onCleanup(@()setenv('SDR_LIBIIO_ROOT',previousRuntime));
end
limits=sdr.ofdm.muFastLimits(cfg);
assert(limits.Enabled,'sdr:ofdm:MUFastLive','An explicit live configuration is required.');
if isfield(saved,'Mode')
    assert(string(saved.Mode)==string(cfg.Mode),'sdr:ofdm:MUFastMode','Mode/configuration mismatch.');
end
cfg.Fast.Live.Directory=string(directory);
cfg.Fast.Live.AnchorTick=double(System.Diagnostics.Stopwatch.GetTimestamp());
saveResults=true; if isfield(saved,'SaveResults'), saveResults=saved.SaveResults; end
message=struct('Error',"",'ArtifactPath',"",'Output',struct(),'Cancelled',false);
try
    if stopped()
        message.Cancelled=true;
        sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),message); return;
    end
    runner=@run;
    result=sdr.runExperiment(runner,cfg,SaveResults=saveResults);
    message.ArtifactPath=result.artifactPath;
    raw=result.output; message.Error=sdr.ofdm.muFastLiveError(raw);
    message.Cancelled=stopped();
    compact=struct();
    if isfield(raw,'WorkerRun'), compact.WorkerRun=raw.WorkerRun; end
    if isfield(raw,'WorkerPreparation')
        prepared=raw.WorkerPreparation;
        if iscell(prepared)
            compact.WorkerPreparation=cellfun(@preparationSummary,prepared,'UniformOutput',false);
        else
            compact.WorkerPreparation=preparationSummary(prepared);
        end
    end
    if isfield(raw,'metrics'), compact.Metrics=raw.metrics; end
    if isfield(raw,'ModelOnly') && ~isfield(raw,'metrics')
        compact.Metrics=struct('HardwareUsed',false,'NativeStartCount',raw.NativeStartCount, ...
            'PersistentEngines',raw.PersistentEngines,'ModelOnly',true);
    end
    for role=["BS","UE"]
        if ~isfield(raw,role)
            key=role+"Snapshot";
            if isfield(raw,key), compact.(role)=raw.(key); end
            continue;
        end
        node=raw.(role);
        if isfield(node,'LiveSnapshot'), compact.(role)=node.LiveSnapshot;
        elseif isfield(node,'Role'), compact.(role)=node; end
    end
    if isfield(raw,'UEs')
        compact.UEs=cell(size(raw.UEs));
        for user=1:numel(raw.UEs)
            node=raw.UEs{user}; snapshot=struct();
            if isfield(node,'LiveSnapshot'), snapshot=node.LiveSnapshot; end
            compact.UEs{user}=snapshot;
        end
    end
    message.Output=compact;
catch exception
    message.Error=string(getReport(exception,'extended','hyperlinks','off'));
end
sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),message);
    function output=run(configuration)
        preflight=[];
        if configuration.Mode=="pluto" && isfield(configuration.Fast,'FDMADiagnostic')
            preflight=sdr.ofdm.rsmaFDMAStartLO(configuration,@stopped);
        end
        if isfield(configuration.Fast,'FDMADiagnostic') && configuration.Fast.FDMADiagnostic
            assert(configuration.Mode=="pluto" && sdr.ofdm.rsmaFDMAEnabled(configuration), ...
                'sdr:ofdm:FDMAProfile','Tail diagnostics require the physical FDMA profile.');
            sdr.ofdm.muFastULConfig(configuration);
            output=ofdmMUULTailBench(configuration,StopFile=fullfile(directory,'stop'));
            output.TxLOPreflight=preflight;
            return
        end
        deployment=sdr.ofdm.muFastDeploymentConfig(configuration);
        if deployment.Transport=="radio"
            radioWorkers={}; if numel(workers)>=6, radioWorkers=workers(4:6); end
            output=sdr.ofdm.muFastDeploymentBench(configuration,radioWorkers,fullfile(directory,'stop'));
        elseif configuration.Mode=="simulation" && ~configuration.Fast.UseNativeMock
            parallelSettings=sdr.ofdm.muFastParallelUEConfig(configuration);
            if parallelSettings.Enabled
                output=sdr.ofdm.muFastParallelModel(configuration, ...
                    UpdateFcn=@(snapshot)sdr.ofdm.muFastLivePublish(configuration,snapshot),CancelFcn=@stopped);
            else
                output=sdr.ofdm.muFastLiveModel(configuration, ...
                    UpdateFcn=@(snapshot)sdr.ofdm.muFastLivePublish(configuration,snapshot),CancelFcn=@stopped);
                output.metrics=struct('HardwareUsed',false,'NativeStartCount',output.NativeStartCount, ...
                    'PersistentEngines',output.PersistentEngines,'ModelOnly',true, ...
                    'Cancelled',output.Cancelled,'WallElapsedSeconds',output.WallElapsedSeconds);
            end
        else
            argumentsForBench={};
            if ~isempty(workers)
                nodes=sdr.ofdm.muFastNodes(configuration);
                if nodes.Topology=="independent"
                    bindings=struct('OwnerID',{},'Worker',{});
                    for ownerIndex=1:2
                        bindings(ownerIndex)=struct('OwnerID',nodes.UEs(ownerIndex).OwnerID,'Worker',workers{ownerIndex+1});
                    end
                    argumentsForBench={'Workers',bindings};
                else
                    argumentsForBench={'Worker',workers{1}};
                end
            end
            output=ofdmMUFastBench(configuration,argumentsForBench{:},StopFile=fullfile(directory,'stop'));
            if ~isempty(preflight), output.TxLOPreflight=preflight; end
            if ~isempty(workers) && (strlength(sdr.ofdm.muFastLiveError(output))>0 ...
                    || sdr.ofdm.muFastUSBTraceEnabled(configuration))
                % Capture complete owner streams before the artifact is saved.
                if nodes.Topology=="independent"
                    output.WorkerLogs=cell(1,2);
                    for logIndex=1:2
                        workers{logIndex+1}.close();
                        output.WorkerLogs{logIndex}=workers{logIndex+1}.processLogs();
                    end
                else
                    workers{1}.close(); output.WorkerLogs=workers{1}.processLogs();
                end
            end
        end
    end
    function yes=stopped(), yes=isfile(fullfile(directory,'stop')); end
end
function summary=preparationSummary(prepared)
summary=struct();
for key=["Host","ProcessID","Prepared"]
    if isfield(prepared,key), summary.(key)=prepared.(key); end
end
if isfield(prepared,'Readiness') && isfield(prepared.Readiness,'ElapsedSeconds')
    summary.ReadinessSeconds=prepared.Readiness.ElapsedSeconds;
end
end
