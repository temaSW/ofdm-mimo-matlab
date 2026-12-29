function muFastULTailProcess(directory)
%MUFASTULTAILPROCESS One isolated CSI submission with native generation drain.
% This diagnostic never runs the independent exchange or accepts a second TX.
saved=load(fullfile(directory,'config.mat'));
cfg=saved.cfg; native=saved.native; root=string(saved.RootDirectory);
assert(root==string(fileparts(directory)), 'sdr:ofdm:MUULTail','Tail job must be a direct child of its root.');
assert(string(saved.Action)=="tail" && string(saved.Mode)=="pluto" && cfg.Mode=="pluto" ...
    && ~cfg.Fast.UseNativeMock && native.Mock==0, ...
    'sdr:ofdm:MUULTail','Tail qualification requires explicit RF mode.');
nodes=sdr.ofdm.muFastNodes(cfg); owner=nodes.Devices([nodes.Devices.OwnerID]==string(saved.OwnerID));
assert(isscalar(owner) && owner.Role=="ue" && isscalar(owner.UEIDs) ...
    && isequal(owner.TXChannels,1) && isequal(owner.RXChannels,1) ...
    && strcmpi(string(native.Serial),erase(owner.RadioID,"sn:")), ...
    'sdr:ofdm:MUULTail','Isolated physical channel-1 UE required.');
fdma=sdr.ofdm.rsmaFDMAEnabled(cfg);
blocks=1+double(fdma);
assert(string(native.Direction)=="both" && native.MaxSeconds<=5 && native.BlockSamples==4096 ...
    && native.TXPermitMode==1 && native.TXPermitMaxBlocks==blocks ...
    && saved.TailGuardSamples==4096, 'sdr:ofdm:MUULTail','Bounded isolated permit job required.');
build=sdr.buildNativeTransport(); priorPath=getenv('PATH');
restore=onCleanup(@()setenv('PATH',priorPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
cap=sdr.nativeTransport('capabilities');
assert(isfield(cap,'SupportsTXPermitFence') && cap.SupportsTXPermitFence, ...
    'sdr:ofdm:MUULTail','Native generation drain support is required.');
user=owner.UEIDs; waveCfg=cfg; waveCfg.Radio=saved.OwnerRadio;
if fdma
    link=sdr.ofdm.rsmaFDMALink(cfg);
    payload=sdr.ofdm.rsmaFDMAWave(cfg,user,struct('H',saved.KnownChannel,'Noise',.001),[],link);
    [~,count]=sdr.ofdm.rsmaFDMATailDecode(payload,cfg,user);
    valid=count==1;
else
    [wave,control]=sdr.ofdm.muFDDFeedbackWaveform(waveCfg,saved.KnownChannel,user, ...
        cfg.Fast.Sequence,cfg.Fast.SessionToken,false);
    ref=sdr.ofdm.training(control);
    assert(ref.FrameLength<=4096,'sdr:ofdm:MUULTail','CSI must fit one complete native block.');
    payload=wave(1:4096,user);
    decoded=sdr.ofdm.receive(payload,control); valid=false;
    for frame=decoded.Frames
        [packet,~,crc]=sdr.ofdm.muDecodeCSI(frame.Bits,numel(cfg.ActiveCarriers),cfg.Fast.SessionToken);
        valid=valid || (crc && packet.Sequence==cfg.Fast.Sequence ...
            && packet.SourceAddress==cfg.MU.UserAddresses(user));
    end
end
assert(valid,'sdr:ofdm:MUULTail','Prepared CSI must pass a local CRC check before RF.');
active=false; resources=containers.Map({'Active'},{false});
cleanup=onCleanup(@()emergencyStop(resources));
output=struct('Error',"",'OwnerID',owner.OwnerID,'UEID',user,'ProcessID',feature('getpid'), ...
    'NativeStarted',false,'NativeStartCount',0,'RequestedNativeProfile',native, ...
    'Stats',struct(),'InitialFence',struct(),'Fence',struct(),'Generation',1, ...
    'EnqueueTick',NaN,'CloseTick',NaN,'DrainTick',NaN,'GuardEndTick',NaN, ...
    'NativeStartTick',NaN,'RXBlocksDiscarded',0,'PayloadBlocks',0, ...
    'InitialStats',struct(),'RuntimeModules',struct([]), ...
    'ClockFrequencyHz',double(System.Diagnostics.Stopwatch.Frequency));
try
    assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled before readiness.');
    output.RuntimeModules=runtimeModules(build.DLLDirectory);
    sdr.ofdm.viewerMailbox("write",fullfile(directory,'ready.mat'), ...
        struct('OwnerID',owner.OwnerID,'ProcessID',feature('getpid'),'Ready',true));
    waiting=tic;
    while ~isfile(fullfile(directory,'go')) && ~cancelled() && toc(waiting)<120, pause(.005); end
    assert(~cancelled() && isfile(fullfile(directory,'go')), ...
        'sdr:ofdm:MUULTail','No RF go received.');
    sdr.nativeTransport('start',native); active=true; resources('Active')=true;
    output.NativeStarted=true; output.NativeStartCount=1; output.NativeStartTick=qpc();
    assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled during native startup; CSI payload withheld.');
    output.InitialStats=sdr.nativeTransport('stats');
    assert(contains(string(output.InitialStats.Model),"ANTSDR",'IgnoreCase',true) ...
        && string(output.InitialStats.Firmware)=="v0.38-dirty" ...
        && strcmpi(string(output.InitialStats.Serial),string(native.Serial)), ...
        'sdr:ofdm:MUULTail','Unexpected UE model, firmware or serial; no CSI payload permitted.');
    if fdma
        sdr.ofdm.rsmaRadioIdentity(output.InitialStats,native);
        assert(string(output.InitialStats.Model)=="Analog Devices ANTSDR Rev.C (Z7020-AD9361)", ...
            'sdr:ofdm:FDMAProfile','Expected ANTSDR E316.');
    end
    runClock=tic;
    output.InitialFence=waitFence(0);
    assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled before TX permit.');
    assert(sdr.nativeTransport('txpermit',1),'sdr:ofdm:MUULTail','Initial TX permit rejected.');
    command='enqueuePermit';
    if blocks==2, command='enqueuePermitPair'; end
    assert(~cancelled() && toc(runClock)<4.8,'sdr:ofdm:MUULTail','Cancelled before CSI enqueue.');
    assert(sdr.nativeTransport(command,payload,1),'sdr:ofdm:MUULTail','CSI burst rejected.');
    output.EnqueueTick=qpc(); output.PayloadBlocks=blocks;
    assert(sdr.nativeTransport('txclose',1),'sdr:ofdm:MUULTail','TX generation close rejected.');
    output.CloseTick=qpc(); output.Fence=waitFence(1); output.DrainTick=qpc();
    guardEnd=output.DrainTick+saved.TailGuardSamples/cfg.SampleRateHz*output.ClockFrequencyHz;
    while qpc()<guardEnd, service(); end
    output.GuardEndTick=qpc();
    sdr.ofdm.viewerMailbox("write",fullfile(directory,'drained.mat'), ...
        struct('OwnerID',owner.OwnerID,'Generation',1,'Fence',output.Fence, ...
        'DrainTick',output.DrainTick,'GuardEndTick',output.GuardEndTick, ...
        'ClockFrequencyHz',output.ClockFrequencyHz));
    while ~cancelled() && toc(runClock)<4.8, service(); end
    assert(cancelled(),'sdr:ofdm:MUULTail','BS did not stop the isolated probe before watchdog.');
catch exception
    output.Error=string(getReport(exception,'extended','hyperlinks','off'));
    touch(fullfile(root,'stop'));
end
if active
    try
        output.Stats=sdr.nativeTransport('stop'); active=false; resources('Active')=false;
    catch exception
        output.Error=output.Error+" Stop: "+string(exception.message);
    end
end
clear cleanup;
sdr.ofdm.viewerMailbox("write",fullfile(directory,'result.mat'),output);

    function fence=waitFence(generation)
        started=tic; fence=sdr.nativeTransport('txfence',generation);
        while ~fence.Drained && toc(started)<.5
            service(); fence=sdr.nativeTransport('txfence',generation);
        end
        assert(fence.Drained && fence.Running,'sdr:ofdm:MUULTail','TX generation did not drain.');
    end
    function service()
        if cancelled() && isfinite(output.GuardEndTick), return; end
        assert(~cancelled(),'sdr:ofdm:MUULTail','Cancelled during TX drain/guard.');
        for k=1:8
            [iq,~]=sdr.nativeTransport('read');
            if isempty(iq), break; end
            output.RXBlocksDiscarded=output.RXBlocksDiscarded+1;
        end
        status=sdr.nativeTransport('stats');
        assert(status.Running && strlength(string(status.Error))==0 && status.RxDroppedBlocks==0, ...
            'sdr:ofdm:MUULTail','UE native failure or lost RX blocks.');
        pause(.0005);
    end
    function yes=cancelled()
        yes=isfile(fullfile(directory,'stop')) || isfile(fullfile(root,'stop'));
        if isfield(saved,'StopFile'), yes=yes || isfile(saved.StopFile); end
    end
end
function emergencyStop(resources)
if resources('Active')
    try
        sdr.nativeTransport('stop'); resources('Active')=false;
    catch
    end
end
end
function tick=qpc()
tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
function touch(path)
fid=fopen(path,'w'); if fid>=0, fclose(fid); end
end
function records=runtimeModules(expectedDirectory)
process=System.Diagnostics.Process.GetCurrentProcess(); modules=process.Modules;
records=struct('Name',{},'Path',{}); matched=false;
for k=0:modules.Count-1
    item=modules.Item(k); name=string(item.ModuleName); path=string(item.FileName);
    if contains(lower(name),["libiio","libusb","libwinpthread"])
        records(end+1)=struct('Name',name,'Path',path); %#ok<AGROW>
    end
    if strcmpi(name,"libiio.dll")
        assert(strcmpi(path,fullfile(expectedDirectory,'libiio.dll')), ...
            'sdr:ofdm:MUULTail','Loaded libiio DLL differs from the recorded runtime.');
        matched=true;
    end
    if contains(lower(name),"libusb")
        assert(strcmpi(path,fullfile(expectedDirectory,name)), ...
            'sdr:ofdm:MUULTail','Loaded libusb DLL differs from the selected runtime.');
    end
end
assert(matched,'sdr:ofdm:MUULTail','Loaded libiio runtime identity is unavailable.');
end
