function muFastUEProcess(directory)
%MUFASTUEPROCESS Prepare and reuse one MATLAB host; every RF job rechecks PHY.
persistent preparedIdentity
saved = load(fullfile(directory,'config.mat'));
if isfield(saved,'Action') && string(saved.Action)=="tail"
    sdr.ofdm.muFastULTailProcess(directory); return;
end
root=string(directory); stopFile="";
if isfield(saved,'RootDirectory')
    root=string(saved.RootDirectory);
    assert(root==string(fileparts(directory)),'sdr:ofdm:MUFastOwner','Owner job must be a direct child of its control root.');
end
if isfield(saved,'StopFile'), stopFile=string(saved.StopFile); end
exitGuard=onCleanup(@()workerExit(root,directory));
if ~isfield(saved,'Action'), saved.Action='run'; end
assert(any(string(saved.Action)==["prepare","run"]),'sdr:ofdm:MUFastAction','Unknown worker action.');
assert(isscalar(string(saved.Mode)) && any(string(saved.Mode)==["simulation","pluto"]) ...
    && isnumeric(saved.native.Mock) && isscalar(saved.native.Mock) ...
    && any(saved.native.Mock==[0 1]) && saved.native.Mock==double(string(saved.Mode)=="simulation"), ...
    'sdr:ofdm:MUFastMode','Mode and native Mock must agree.');
computeGuard=sdr.ofdm.muFastComputeGuard(saved.cfg); %#ok<NASGU>
limits=sdr.ofdm.muFastLimits(saved.cfg);
assert(string(saved.native.Direction)=="both" && saved.native.TxKernelBuffers==limits.TxKernelBuffers ...
    && saved.native.RxKernelBuffers==2 ...
    && saved.native.MaxSeconds<=limits.NativeMaxSeconds,'sdr:ofdm:MUFastConfig','Bounded persistent two-direction job required.');
nodes=sdr.ofdm.muFastNodes(saved.cfg);
ownerID=nodes.UEs(1).OwnerID;
if isfield(saved,'OwnerID'), ownerID=string(saved.OwnerID); end
owner=nodes.Devices([nodes.Devices.OwnerID]==ownerID);
assert(isscalar(owner) && owner.Role=="ue",'sdr:ofdm:MUFastOwner','Worker must own one configured UE device.');
if nodes.Topology=="independent"
    ul=sdr.ofdm.muFastULConfig(saved.cfg);
    assert((string(saved.Mode)=="simulation" && saved.cfg.Fast.UseNativeMock && saved.native.Mock==1) || ul.Enabled, ...
        'sdr:ofdm:MUFastTopology','Independent owners require explicit native mock.');
end
if cancelled()
    output=struct('Error',"Cancelled before readiness.",'Prepared',false,'Readiness',struct(), ...
        'OwnerID',ownerID,'NativeStarted',false,'NativeStartCount',0);
    sdr.ofdm.viewerMailbox("write",fullfile(directory,'result.mat'),output); return;
end
priorPath=getenv('PATH'); restore=onCleanup(@()setenv('PATH',priorPath));
build=sdr.buildNativeTransport();
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
sdr.ofdm.muFastCheckTXKernel(limits.TxKernelBuffers);
sdr.ofdm.muFastCheckRXClipping(saved.cfg);
processID=feature('getpid');
identity=struct('Configuration',saved.cfg,'Native',saved.native,'OwnerID',ownerID, ...
    'UEIDs',owner.UEIDs,'ProcessID',processID);
reused=~isempty(preparedIdentity) && isequaln(preparedIdentity,identity);
readiness=sdr.ofdm.muFastReadiness(saved.cfg);
output=struct('Error',readiness.Error,'Prepared',readiness.Ready,'Readiness',readiness, ...
    'ProcessID',processID,'PreparedJobReused',reused,'NativeStarted',false,'NativeStartCount',0, ...
    'OwnerID',ownerID,'OwnerBinding',identity);
if ~readiness.Ready || string(saved.Action)=="prepare"
    if readiness.Ready, preparedIdentity=identity; else, signalStop(); end
    sdr.ofdm.viewerMailbox("write",fullfile(directory,'result.mat'),output);
    return;
end
parallelEngine=[]; parallelTelemetry=[];
parallelSettings=sdr.ofdm.muFastParallelUEConfig(saved.cfg);
if readiness.Ready && string(saved.Action)=="run" && parallelSettings.Enabled
    parallelEngine=sdr.ofdm.MUFastParallelUE(saved.cfg,CancelFcn=@cancelled);
    parallelCleanup=onCleanup(@()parallelEngine.close());
    if sdr.ofdm.muFastAsyncTelemetryEnabled(saved.cfg)
        parallelTelemetry=sdr.ofdm.MUFastTelemetry(saved.cfg,parallelEngine.Directory);
        telemetryCleanup=onCleanup(@()parallelTelemetry.close());
    end
    % Cold child MATLAB startup precedes ready/go and never ages RF readiness.
    readiness=sdr.ofdm.muFastReadiness(saved.cfg);
    assert(readiness.Ready,'sdr:ofdm:MUFastReadiness','PHY readiness expired during worker preparation.');
    output.Readiness=readiness;
end
sdr.ofdm.viewerMailbox("write",fullfile(directory,'ready.mat'), ...
    struct('Ready',true,'Readiness',readiness,'ProcessID',processID,'PreparedJobReused',reused, ...
    'OwnerID',ownerID,'OwnerBinding',identity));
clock=tic;
goPath=fullfile(directory,'go');
if root~=string(directory), goPath=fullfile(root,'go.mat'); end
while ~isfile(goPath) && ~cancelled() && toc(clock)<120
    if ~isempty(parallelEngine), parallelEngine.poll(toc(clock)); end
    pause(.005);
end
if ~cancelled()
    assert(isfile(goPath),'sdr:ofdm:MUFastReady','Timed out before go.');
    barrier=struct();
    if root~=string(directory)
        barrier=sdr.ofdm.viewerMailbox("read",goPath);
        match=find(string(barrier.OwnerIDs)==ownerID);
        assert(isscalar(match) && barrier.ReadyProcessIDs(match)==processID ...
            && isscalar(barrier.Tick) && isfinite(barrier.Tick) && barrier.Tick>0 ...
            && barrier.Tick<=double(System.Diagnostics.Stopwatch.GetTimestamp()) ...
            && isequal(barrier.SessionToken,saved.cfg.Fast.SessionToken) ...
            && barrier.Sequence==saved.cfg.Fast.Sequence ...
            && barrier.FrequencyHz==double(System.Diagnostics.Stopwatch.Frequency), ...
            'sdr:ofdm:MUFastOwner','Go barrier does not match prepared owner/process/session.');
    end
    output=sdr.ofdm.muFastRadioLoop(saved.cfg,saved.native,"ue",directory,readiness,ownerID,root,stopFile,parallelEngine,parallelTelemetry);
    output.PreparedJobReused=reused; output.ProcessID=processID;
    output.OwnerID=ownerID; output.OwnerBinding=identity; output.ControlPlaneGo=barrier;
end
preparedIdentity=identity;
if strlength(output.Error)>0, signalStop(); end
sdr.ofdm.viewerMailbox("write",fullfile(directory,'result.mat'),output);
    function yes=cancelled()
        yes=isfile(fullfile(directory,'stop')) || isfile(fullfile(root,'stop')) || isfile(stopFile);
    end
    function signalStop()
        if root~=string(directory)
            fid=fopen(fullfile(root,'stop'),'w'); if fid>=0, fclose(fid); end
        end
    end
end
function workerExit(root,directory)
% Each prepare/run job starts without result.mat; the coordinator removes it.
if root~=string(directory) && isfolder(root) && ~isfile(fullfile(directory,'result.mat'))
    fid=fopen(fullfile(root,'stop'),'w'); if fid>=0, fclose(fid); end
end
end
