function output = ofdmMIMORealtimeBench(cfg,options)
%OFDMMIMOREALTIMEBENCH Bounded MIMO stream with separate native and PHY owners.
% This is process-based streaming, not a hard-real-time scheduling guarantee.
% OnUpdate receives warming/running/stopping/final telemetry snapshots.
% ShouldStop is polled before discovery and every service/warmup loop.
arguments
    cfg (1,1) struct = sdr.ofdm.mimoRealtimeConfig()
    options.OnUpdate (1,1) function_handle = @(snapshot)[]
    options.ShouldStop (1,1) function_handle = @()false
    options.UpdateIntervalSeconds (1,1) double {mustBeFinite,mustBePositive} = 0.2
end
sdr.ofdm.validateMIMORealtimeConfig(cfg); % Reject before files, builds or USB.
roles = ["sender","receiver"];
nodes = 1:2;
if isfield(cfg,'StreamNode') && string(cfg.StreamNode)~="pair"
    nodes = find(roles==string(cfg.StreamNode));
end
emptyNode = struct('IO',struct(),'PHY',struct(),'Error',"");
output = struct('Config',cfg,'StartedUTC',datetime('now','TimeZone','UTC'), ...
    'Error',"",'StoppedByUser',false,'Sender',emptyNode,'Receiver',emptyNode,'USBInventory',struct([]), ...
    'metrics',struct('DataCRCFrames',0,'FeedbackAccepted',0,'NativeRXDrops',0, ...
    'IPCDrops',0,'AllStopped',true,'HardwareUsed',false,'NativeNeverStarted',true));
output.metrics = metrics(output,cell(2,2));
observer = containers.Map('KeyType','char','ValueType','any');
observer('Options') = options; observer('LastUpdate') = -Inf; observer('Clock') = tic;
observer('Directories') = strings(1,0); observer('ReadyWorkers') = 0;
observer('Nodes') = nodes;
try
    notifyObserver(observer,"warming",[],true);
    stopRequested = shouldStop(options);
catch exception
    output.Error = string(getReport(exception,'extended','hyperlinks','off'));
    output = notifyFinal(observer,output); return;
end
if stopRequested
    output.StoppedByUser = true;
    output = notifyFinal(observer,output); return;
end
try
mode = string(cfg.Mode);
serials = [erase(string(cfg.Radio.RadioID),"sn:"),erase(string(cfg.PeerRadioID),"sn:")];
uris = ["",""];
if mode=="pluto"
    % Resolve current USB addresses once, before any worker opens a context.
    radios = sdr.scanNativeUSB(); output.USBInventory = radios;
    for node = nodes
        selected = find(string({radios.Serial})==serials(node));
        assert(isscalar(selected),'sdr:ofdm:MIMORealtimeDiscovery', ...
            'Expected exactly one USB radio with serial %s.',serials(node));
        uris(node) = string(radios(selected).URI);
        assert(startsWith(uris(node),"usb:"),'sdr:ofdm:MIMORealtimeDiscovery', ...
            'Selected device is not exposed through native USB.');
    end
    if numel(nodes)==2
        assert(uris(1)~=uris(2),'sdr:ofdm:MIMORealtimeDiscovery','USB devices must be distinct.');
    end
end
phy = cfg; phy.Mode = "simulation";
duration = cfg.StreamSeconds+cfg.StreamTailSeconds; grace = 2;
native = cell(1,2);
for node = nodes
    native{node} = sdr.ofdm.mimoNativeConfig(phy,Role=roles(node), ...
        MaxSeconds=duration+grace,RxCapacity=64,TxCapacity=4);
    native{node}.Mock = double(mode=="simulation");
    native{node}.Serial = char(serials(node)); native{node}.URI = char(uris(node));
    native{node}.IPCSessionID = 1;
    % Fault injection is simulation-only and is rejected before discovery.
    mockFaultFields = ["StreamMockFaultSender","StreamMockFaultReceiver"];
    if isfield(cfg,mockFaultFields(node))
        native{node}.MockFault = cfg.(mockFaultFields(node));
    end
    if mode=="pluto"
        fir = sdr.plutoFIR(4);
        native{node}.FIRConfig = fir.Config; native{node}.FIRFactor = 4;
        native{node}.RxKernelBuffers = 16;
    end
end
stopRequested = shouldStop(options);
catch exception
    output.Error = string(getReport(exception,'extended','hyperlinks','off'));
    output = notifyFinal(observer,output); return;
end
if stopRequested
    output.StoppedByUser = true;
    output = notifyFinal(observer,output); return;
end
directory = string(tempname); mkdir(directory);
directories = [fullfile(directory,'sender'),fullfile(directory,'receiver')];
observer('Directories') = directories;
resources = containers.Map('KeyType','char','ValueType','any');
resources('Directory') = directory; resources('Directories') = directories(nodes);
resources('Workers') = {}; resources('Mappings') = {}; resources('Controls') = {};
cleanup = onCleanup(@()dispose(resources));
workers = cell(2,2); % Columns are I/O and PHY; rows are DATA sender/receiver.
goIssued = false;
try
    stopRequested = shouldStop(options);
    if ~stopRequested
    for node = nodes
        mkdir(directories(node));
        mappings = resources('Mappings'); controls = resources('Controls');
        mappings{end+1} = sdr.ofdm.NativeIQMailbox(fullfile(directories(node),'tx.bin'), ...
            native{node},"tx",Create=true,Role="producer"); %#ok<AGROW> Bounded startup ownership; retain each handle immediately.
        resources('Mappings') = mappings;
        mappings{end+1} = sdr.ofdm.NativeIQMailbox(fullfile(directories(node),'rx.bin'), ...
            native{node},"rx",Create=true,Role="consumer"); %#ok<AGROW>
        resources('Mappings') = mappings;
        controls{end+1} = sdr.ofdm.ViewerControl(fullfile(directories(node),'control.bin'),Create=true); %#ok<AGROW>
        resources('Controls') = controls;
        if mode=="simulation" && cfg.StreamMockAir
            airCfg = native{node}; airCfg.TxCapacity = 8; airCfg.RxCapacity = 8;
            mappings{end+1} = sdr.ofdm.NativeIQMailbox(fullfile(directories(node),'air-out.bin'), ...
                airCfg,"tx",Create=true,Role="producer"); %#ok<AGROW>
            resources('Mappings') = mappings;
        end
    end
    for node = nodes
        peer = "";
        if numel(nodes)==2, peer = directories(3-node); end
        saveJob(directories(node),peer,native{node},phy,roles(node),mode,duration,grace);
    end
    kinds = ["mimoio","mimophy"];
    for kind = 1:2
        for node = nodes
            notifyObserver(observer,"warming",[],false);
            stopRequested = stopRequested || shouldStop(options);
            if stopRequested, break; end
            workers{node,kind} = sdr.ofdm.SessionProcess(kinds(kind),node);
            owned = resources('Workers'); owned{end+1} = workers{node,kind}; resources('Workers') = owned; %#ok<AGROW>
            workers{node,kind}.submit(directories(node),@()requestStop(resources));
        end
        if stopRequested, break; end
    end
    waitClock = tic;
    while true
        stopRequested = stopRequested || shouldStop(options);
        if stopRequested, requestStop(resources); break; end
        readyWorkers = 0;
        for node = nodes
            for kind = 1:2
                names = ["io-ready.mat","phy-ready.mat"];
                readyWorkers = readyWorkers+double(~isempty(sdr.ofdm.viewerMailbox("read",fullfile(directories(node),names(kind)))));
                if workers{node,kind}.finished()
                    workers{node,kind}.check();
                    error('sdr:ofdm:MIMORealtimeReady','Worker stopped before the common start barrier: %s', ...
                        workerError(directories(node),kind));
                end
            end
        end
        observer('ReadyWorkers') = readyWorkers;
        notifyObserver(observer,"warming",[],false);
        if readyWorkers==2*numel(nodes), break; end
        assert(toc(waitClock)<180,'sdr:ofdm:MIMORealtimeReady','Workers did not become ready within 180 seconds.');
        pause(0.01);
    end
    % No native context exists until all local workers are ready.
    stopRequested = stopRequested || shouldStop(options);
    if ~stopRequested
    for node = nodes, touch(fullfile(directories(node),'go')); end
    goIssued = true;
    clock = tic;
    while ~allFinished(workers(nodes,2))
        stopRequested = stopRequested || shouldStop(options);
        if stopRequested, requestStop(resources); break; end
        notifyObserver(observer,"running",[],false);
        if isfile(fullfile(directories(1),'stop')) || isfile(fullfile(directories(2),'stop')), break; end
        for node = nodes
            if workers{node,1}.finished() && ~workers{node,2}.finished()
                requestStop(resources); break;
            end
        end
        assert(toc(clock)<duration+grace+30,'sdr:ofdm:MIMORealtimeTimeout','Streaming workers exceeded the bounded session.');
        pause(0.01);
    end
    end
    end
    output.StoppedByUser = stopRequested;
    requestStop(resources);
    clock = tic;
    stopTimeout = 30; if ~goIssued, stopTimeout = 180; end
    while ~allFinished(workers) && toc(clock)<stopTimeout
        notifyObserver(observer,"stopping",[],false); pause(0.01);
    end
    assert(allFinished(workers),'sdr:ofdm:MIMORealtimeStop','Workers did not stop within %.0f seconds.',stopTimeout);
    for node = nodes
        for kind = 1:2
            if ~isempty(workers{node,kind}), workers{node,kind}.check(); end
        end
    end
catch exception
    output.Error = string(getReport(exception,'extended','hyperlinks','off'));
    requestStop(resources);
    clock = tic;
    stopTimeout = 30; if ~goIssued, stopTimeout = 180; end
    while ~allFinished(workers) && toc(clock)<stopTimeout, pause(0.01); end
end
names = ["Sender","Receiver"];
for node = nodes
    io = sdr.ofdm.viewerMailbox("read",fullfile(directories(node),'io-result.mat'));
    processed = sdr.ofdm.viewerMailbox("read",fullfile(directories(node),'phy-result.mat'));
    output.(names(node)) = struct('IO',struct(),'PHY',struct(),'Error',"");
    if ~isempty(io)
        output.(names(node)).IO = io.output;
        output.(names(node)).Error = output.(names(node)).Error+string(io.Error);
    end
    if ~isempty(processed)
        output.(names(node)).PHY = processed.output;
        output.(names(node)).Error = output.(names(node)).Error+string(processed.Error);
    end
    output.Error = output.Error+output.(names(node)).Error;
end
output.RequestedSender = native{1}; output.RequestedReceiver = native{2};
output.metrics = metrics(output,workers);
output.metrics.NativeNeverStarted = output.metrics.NativeNeverStarted ...
    && ~isfile(fullfile(directories(1),'io-started.mat')) ...
    && ~isfile(fullfile(directories(2),'io-started.mat'));
output = sdr.ofdm.mimoPostFaultAvailability(output,@checkAvailability);
output = notifyFinal(observer,output);
dispose(resources); clear cleanup;
% Native libiio/libusb writes to the host's stderr. EOF arrives on host close.
% Preserve bounded text before the SessionProcess objects leave this workspace.
for logNode = nodes
    for logKind = 1:2
        if isempty(workers{logNode,logKind}), continue; end
        logField = "IO"; if logKind==2, logField = "PHY"; end
        output.(names(logNode)).(logField).ProcessLogs = workers{logNode,logKind}.processLogs();
    end
end
    function report = checkAvailability(serial,initialURI,name)
        % All native/PHY jobs have finished before either USB context is probed.
        availabilityNode = 1+double(name=="Receiver");
        worker = workers{availabilityNode,1};
        probeDirectory = fullfile(directory,lower(name)+"-availability");
        mkdir(probeDirectory);
        ownedDirectories = resources('Directories');
        resources('Directories') = [ownedDirectories,probeDirectory];
        report = sdr.ofdm.checkMIMOAvailability(worker,probeDirectory,serial,initialURI, ...
            OnWait=@()notifyObserver(observer,"stopping",[],false));
    end
end

function yes = shouldStop(options)
yes = options.ShouldStop();
assert(islogical(yes) && isscalar(yes),'sdr:ofdm:MIMORealtimeObserver', ...
    'ShouldStop must return one logical scalar.');
end
function notifyObserver(observer,state,output,force)
options = observer('Options'); now = toc(observer('Clock'));
if ~force && now-observer('LastUpdate')<options.UpdateIntervalSeconds, return; end
snapshot = struct('State',string(state),'ReadyWorkers',observer('ReadyWorkers'), ...
    'ExpectedWorkers',2*numel(observer('Nodes')), ...
    'ElapsedSeconds',now,'Sender',struct('IO',struct(),'PHY',struct()), ...
    'Receiver',struct('IO',struct(),'PHY',struct()),'Output',output);
directories = observer('Directories'); names = ["Sender","Receiver"];
for node = observer('Nodes')
    if isempty(directories), break; end
    snapshot.(names(node)).IO = readLive(fullfile(directories(node),'io-live.mat'));
    snapshot.(names(node)).PHY = readLive(fullfile(directories(node),'phy-live.mat'));
end
if ~isempty(output)
    snapshot.Sender.IO = output.Sender.IO; snapshot.Sender.PHY = output.Sender.PHY;
    snapshot.Receiver.IO = output.Receiver.IO; snapshot.Receiver.PHY = output.Receiver.PHY;
end
observer('LastUpdate') = now; %#ok<NASGU> Shared handle state persists across notifications.
options.OnUpdate(snapshot);
end
function value = readLive(path)
value = sdr.ofdm.viewerMailbox("read",path);
if isempty(value), value = struct();
elseif isstruct(value) && isfield(value,'output'), value = value.output; end
end
function output = notifyFinal(observer,output)
try
    notifyObserver(observer,"final",output,true);
catch exception
    output.Error = output.Error+string(getReport(exception,'extended','hyperlinks','off'));
end
end

function saveJob(directory,peer,native,phy,role,mode,duration,grace)
cfg = native; Mode = mode; Role = role; PeerDirectory = peer;
ProtocolSeconds = phy.StreamSeconds; TailSeconds = phy.StreamTailSeconds;
DataIntervalSeconds = phy.StreamDataIntervalSeconds; PHYDelaySeconds = phy.StreamPHYDelaySeconds;
DurationSeconds = duration; GraceSeconds = grace; StartTimeoutSeconds = 180;
ParentPID = feature('getpid');
% The receiver receives no generated payload bits or transmitter references.
if role=="receiver", phy.Seed = phy.Seed+1000; end
path = fullfile(directory,'config.mat');
save(path,'cfg','Mode','phy','Role','ProtocolSeconds','TailSeconds','DataIntervalSeconds', ...
    'PHYDelaySeconds','PeerDirectory','ParentPID','DurationSeconds','GraceSeconds','StartTimeoutSeconds','-v7');
if mode=="simulation" && phy.StreamMockAir
    MockAirOutgoingFile = fullfile(directory,'air-out.bin');
    MockAirIncomingFile = fullfile(peer,'air-out.bin'); MockAirCapacity = 8;
    save(path,'MockAirOutgoingFile','MockAirIncomingFile','MockAirCapacity','-append');
end
end
function value = metrics(output,workers)
value = struct('DataCRCFrames',0,'FeedbackAccepted',0,'NativeRXDrops',0, ...
    'IPCDrops',0,'AllStopped',allFinished(workers),'HardwareUsed',false, ...
    'GeneratedPackets',0,'TransmittedPackets',0,'DecodedHeaders',0, ...
    'PositiveACKs',0,'NegativeACKs',0,'ComparedBits',0,'BitErrors',0, ...
    'BER',NaN,'DeliveredBits',0,'GoodputBitsPerSecond',0, ...
    'HardRealTimeProven',false,'NativeNeverStarted',true,'CurrentMCS',output.Config.MIMO.InitialMCS,'MCSChanges',0);
if isfield(output.Receiver.PHY,'History')
    history = output.Receiver.PHY.History;
    value.DecodedHeaders = numel(history);
    for k = 1:numel(history)
        if history(k).PayloadCRCValid
            value.DeliveredBits = value.DeliveredBits+numel(history(k).Bits);
        end
    end
    value.GoodputBitsPerSecond = value.DeliveredBits/output.Config.StreamSeconds;
end
if isfield(output.Receiver.PHY,'DataCRCFrames'), value.DataCRCFrames = output.Receiver.PHY.DataCRCFrames; end
if isfield(output.Sender.PHY,'FeedbackAccepted'), value.FeedbackAccepted = output.Sender.PHY.FeedbackAccepted; end
for field = ["GeneratedPackets","TransmittedPackets","PositiveACKs","NegativeACKs","CurrentMCS","MCSChanges"]
    if isfield(output.Sender.PHY,field), value.(field) = output.Sender.PHY.(field); end
end
% References are compared only after all receiver decisions and RF shutdown.
if isfield(output.Receiver.PHY,'History') && isfield(output.Sender.PHY,'References')
    history = output.Receiver.PHY.History; references = output.Sender.PHY.References;
    value.DecodedHeaders = numel(history);
    for k = 1:numel(history)
        if isempty(references), break; end
        match = find([references.Sequence]==history(k).Sequence,1);
        if isempty(match) || numel(history(k).Bits)~=numel(references(match).Bits), continue; end
        value.ComparedBits = value.ComparedBits+numel(history(k).Bits);
        value.BitErrors = value.BitErrors+nnz(history(k).Bits~=references(match).Bits);
    end
    if value.ComparedBits>0, value.BER = value.BitErrors/value.ComparedBits; end
    value.GoodputBitsPerSecond = value.DeliveredBits/output.Config.StreamSeconds;
end
for name = ["Sender","Receiver"]
    io = output.(name).IO;
    if ~isfield(io,'TxStopped')
        node = 1+double(name=="Receiver");
        if ~isempty(workers{node,1}), value.AllStopped = false; end
        continue;
    end
    value.NativeNeverStarted = value.NativeNeverStarted && ~io.NativeStarted;
    value.AllStopped = value.AllStopped && io.TxStopped;
    value.HardwareUsed = value.HardwareUsed || io.HardwareUsed;
    value.IPCDrops = value.IPCDrops+io.IPCDrops;
    if isfield(io.NativeStats,'RxDroppedBlocks')
        value.NativeRXDrops = value.NativeRXDrops+io.NativeStats.RxDroppedBlocks;
    end
end
end
function yes = allFinished(workers)
yes = true;
for k = 1:numel(workers)
    if ~isempty(workers{k}), yes = yes && workers{k}.finished(); end
end
end
function detail = workerError(directory,kind)
names = ["io-result.mat","phy-result.mat"];
value = sdr.ofdm.viewerMailbox("read",fullfile(directory,names(kind)));
detail = "no worker result";
if ~isempty(value), detail = string(value.Error); end
end
function requestStop(resources)
controls = resources('Controls');
for k = 1:numel(controls)
    if ~controls{k}.Closed, controls{k}.requestStop(); end
end
directories = resources('Directories');
for k = 1:numel(directories)
    if isfolder(directories(k)), touch(fullfile(directories(k),'stop')); end
end
end
function touch(path)
fid = fopen(path,'w');
assert(fid>=0,'sdr:ofdm:MIMORealtimeFile','Cannot write control marker.');
fclose(fid);
end
function dispose(resources)
requestStop(resources);
workers = resources('Workers'); alive = false;
for k = 1:numel(workers)
    workers{k}.close();
    alive = alive || (~isempty(workers{k}.Process) && ~workers{k}.Process.HasExited);
end
mappings = [resources('Mappings'),resources('Controls')];
for k = 1:numel(mappings), mappings{k}.close(); end
if alive
    warning('sdr:ofdm:MIMORealtimeCleanup','Worker is still exiting; preserving %s.',resources('Directory'));
    return;
end
directories = resources('Directories');
for k = 1:numel(directories)
    if ~isfolder(directories(k)), continue; end
    files = dir(directories(k));
    for n = 1:numel(files)
        if ~files(n).isdir, delete(fullfile(directories(k),files(n).name)); end
    end
    rmdir(directories(k));
end
if isfolder(resources('Directory')), rmdir(resources('Directory')); end
end
