function owners = muFastOwnerProfiles(cfg)
%MUFASTOWNERPROFILES Resolve inert native profiles for exclusive transport owners.
% No discovery, build, context creation or radio I/O is performed here.
mode = string(cfg.Mode);
assert(isscalar(mode) && any(mode==["simulation","pluto"]), ...
    'sdr:ofdm:MUFastMode','Explicit simulation or pluto mode required.');
assert(islogical(cfg.Fast.UseNativeMock) && isscalar(cfg.Fast.UseNativeMock), ...
    'sdr:ofdm:MUFastConfig','UseNativeMock must be a scalar logical.');
assert(isnumeric(cfg.Fast.BlockSamples) && isscalar(cfg.Fast.BlockSamples) ...
    && isreal(cfg.Fast.BlockSamples) && cfg.Fast.BlockSamples==4096, ...
    'sdr:ofdm:MUFastConfig','Owner profiles require 4096-sample native blocks.');
limits=sdr.ofdm.muFastLimits(cfg);
validateattributes(cfg.Radio.PeakAmplitude,{'double'},{'scalar','real','finite','positive','<=',.4});
validateattributes(cfg.Radio.RMSAmplitude,{'double'},{'scalar','real','finite','positive','<=',.08});
validateattributes(cfg.Radio.TxGainDb,{'double'},{'scalar','real','finite','>=',-40,'<=',0});
faults = struct([]);
if isfield(cfg.Fast,'MockFaults') && ~isempty(cfg.Fast.MockFaults)
    assert(mode=="simulation" && cfg.Fast.UseNativeMock, ...
        'sdr:ofdm:MUFastMockFault','Fault injection is restricted to explicit native mock.');
    faults = cfg.Fast.MockFaults;
end
nodes = sdr.ofdm.muFastNodes(cfg);
ul=sdr.ofdm.muFastULConfig(cfg);
assert(nodes.Topology=="paired" || (mode=="simulation" && cfg.Fast.UseNativeMock) || ul.Enabled, ...
    'sdr:ofdm:MUFastTopology','Independent owners are restricted to native mock qualification.');
assert(~cfg.Fast.UseNativeMock || mode=="simulation", ...
    'sdr:ofdm:MUFastMode','Native mock is restricted to simulation.');
gains = cfg.MURadio.RxGainsDb;
assert(isnumeric(gains) && isreal(gains) && isequal(size(gains),[2 2]) ...
    && all(isfinite(gains) & gains>=0 & gains<=45,'all'), ...
    'sdr:ofdm:MUFastConfig','RX gains must be finite and within [0,45] dB.');

% The configured device order does not determine process/UE ordering.
order = zeros(1,numel(nodes.Devices));
order(1) = find([nodes.Devices.OwnerID]==nodes.BSOwnerID,1); count = 1;
for user = 1:2
    index = find([nodes.Devices.OwnerID]==nodes.UEs(user).OwnerID,1);
    if ~any(order(1:count)==index), count = count+1; order(count) = index; end
end
devices = nodes.Devices(order);
ownerRadio = resolveOwnerRadio(cfg,devices);
base = sdr.ofdm.mimoConfig(); base.Radio = cfg.Radio; base.FeedbackRadio = cfg.Radio;
prototype = sdr.ofdm.mimoNativeConfig(base,Role="loopback",LowLatency=true, ...
    BlockSamples=cfg.Fast.BlockSamples,MaxSeconds=limits.NativeMaxSeconds,RxCapacity=32,TxCapacity=2);
prototype.TxKernelBuffers=limits.TxKernelBuffers;
if isfield(cfg.Fast,'ContinuousUE') && isequal(cfg.Fast.ContinuousUE,true)
    % Retain TX stalls of at least two block periods on the same clock as the owners.
    prototype.TxGapThresholdSeconds=2*prototype.BlockSamples/prototype.SampleRateHz;
end
if sdr.ofdm.rsmaFDMAEnabled(cfg) && limits.TxKernelBuffers==8 && ...
        numel(devices)==3 && nodes.Topology=="independent" && ...
        ~(isfield(cfg.Fast,'SeparateUSBCores') && cfg.Fast.SeparateUSBCores)
    prototype.PrioritizeUSB=1;
end
[~,prototype]=sdr.ofdm.muFastRXClipping(cfg,prototype);
if mode=="pluto"
    fir = sdr.plutoFIR(4); prototype.FIRFactor = 4; prototype.FIRConfig = fir.Config;
end
owners = repmat(struct('OwnerID',"",'Role',"",'UEIDs',[], ...
    'Native',struct(),'GainSemantics',"",'Radio',struct()),1,numel(devices));
for index = 1:numel(devices)
    device = devices(index); native = prototype;
    if isfield(cfg.Fast,'SeparateUSBCores') && cfg.Fast.SeparateUSBCores
        assert(sdr.ofdm.rsmaFDMAEnabled(cfg) && limits.TxKernelBuffers==8 ...
            && numel(devices)==3 && nodes.Topology=="independent", ...
            'sdr:ofdm:FDMACores','Separate USB cores require three independent FDMA owners and TX8.');
        native.USBPlacementRole=index;
    end
    % Both BS and UE reached the 32-block limit in RSMA Live captures.
    if limits.Enabled && isfield(cfg,'RSMA') && cfg.Name=="ofdm_rsma_live"
        native.RxCapacity=64;
    end
    radio=cfg.Radio; radio.RadioID=device.RadioID;
    if index==1 && cfg.NumDataSymbols==256 && sdr.ofdm.rsmaFDMAEnabled(cfg)
        native.TxCapacity=6;
        if isfield(cfg.Fast,'IndependentBS'), native.TxCapacity=12; end
        if isfield(native,'TxGapThresholdSeconds') && isfield(cfg.Fast,'PipelineDepth')
            native.TxEnqueueTraceCapacity=cfg.Fast.MaxTXBlocks;
        end
    end
    native.TxChannels = device.TXChannels; native.RxChannels = device.RXChannels;
    native.Mock = double(mode=="simulation"); native.Direction = 'both';
    native.URI = ''; native.Serial = char(erase(device.RadioID,"sn:"));
    native.PeakAmplitude = repmat(cfg.Radio.PeakAmplitude,1,numel(native.TxChannels));
    native.TxGainDb = repmat(cfg.Radio.TxGainDb,1,numel(native.TxChannels));
    native.TxRFPorts = repmat({'A'},1,numel(native.TxChannels));
    native.RxRFPorts = repmat({'A_BALANCED'},1,numel(native.RxChannels));
    semantics = "legacy-physical";
    if device.Role=="bs"
        native.RxGainDb = gains(1,native.RxChannels);
        native.TxFrequencyHz = cfg.MU.DownlinkFrequencyHz;
        native.RxFrequencyHz = cfg.MU.UplinkFrequencyHz;
    else
        native.TxFrequencyHz = cfg.MU.UplinkFrequencyHz;
        native.RxFrequencyHz = cfg.MU.DownlinkFrequencyHz;
        if nodes.Topology=="paired"
            native.RxGainDb = gains(2,native.RxChannels);
        else
            % Mock values bind logical UE IDs; these are not per-device RF facts.
            native.RxGainDb = gains(2,device.UEIDs);
            semantics = "mock-logical-ue";
        end
    end
    if ~isempty(ownerRadio)
        entry=ownerRadio(index);
        native.RxGainDb=entry.RxGainDb;
        native.TxGainDb=entry.TxGainDb;
        native.PeakAmplitude=repmat(entry.PeakAmplitude,1,numel(native.TxChannels));
        radio.TxGainDb=entry.TxGainDb;
        radio.RxGainDb=entry.RxGainDb;
        radio.RMSAmplitude=entry.RMSAmplitude;
        radio.PeakAmplitude=entry.PeakAmplitude;
        semantics="owner-physical";
    end
    owners(index) = struct('OwnerID',device.OwnerID,'Role',device.Role, ...
        'UEIDs',device.UEIDs,'Native',native,'GainSemantics',semantics,'Radio',radio);
end
if ul.Enabled
    assert(owners(1).Radio.RMSAmplitude==cfg.Radio.RMSAmplitude ...
        && owners(1).Radio.PeakAmplitude==cfg.Radio.PeakAmplitude, ...
        'sdr:ofdm:MUULConfig','BS waveform levels must match the shared downlink configuration.');
    for index=2:numel(owners)
        owners(index).Native.TXPermitMode=1;
        owners(index).Native.TXPermitMaxBlocks=1+double(sdr.ofdm.rsmaFDMAEnabled(cfg));
    end
end
owners = injectFaults(owners,faults,cfg.Fast.BlockSamples);
end

function entries = resolveOwnerRadio(cfg,devices)
% Gains follow each owner's sorted physical channels; waveform limits are shared.
entries=struct([]);
if ~isfield(cfg.Fast,'OwnerRadio'), return; end
id='sdr:ofdm:MUFastOwnerRadio';
input=cfg.Fast.OwnerRadio;
fields={'OwnerID','RxGainDb','TxGainDb','RMSAmplitude','PeakAmplitude'};
assert(isstruct(input) && isvector(input) && numel(input)==numel(devices) ...
    && all(isfield(input,fields)) && numel(fieldnames(input))==numel(fields), ...
    id,'OwnerRadio requires one complete radio entry per owner.');
seen=strings(1,numel(input));
for index=1:numel(input)
    assert(textScalar(input(index).OwnerID),id,'OwnerID requires nonempty scalar text.');
    seen(index)=string(input(index).OwnerID);
end
assert(numel(unique(seen))==numel(seen) && all(ismember(seen,[devices.OwnerID])), ...
    id,'OwnerRadio must name each configured owner exactly once.');
entries=input;
for index=1:numel(devices)
    entry=input(seen==devices(index).OwnerID);
    assert(gainVector(entry.RxGainDb,numel(devices(index).RXChannels),0,45), ...
        id,'RxGainDb requires one finite gain within [0,45] per physical RX channel.');
    assert(gainVector(entry.TxGainDb,numel(devices(index).TXChannels),-40,0), ...
        id,'TxGainDb requires one finite gain within [-40,0] per physical TX channel.');
    assert(level(entry.RMSAmplitude,.08) && level(entry.PeakAmplitude,.4) ...
        && entry.RMSAmplitude<=entry.PeakAmplitude,id, ...
        'Shared waveform limits require 0<RMS<=0.08, RMS<=peak<=0.4.');
    if string(cfg.Radio.Connection)~="antennas"
        assert(all(entry.TxGainDb<=-40) && entry.PeakAmplitude<=.2,id, ...
            'Cable owner profiles require TX gain <= -40 dB and peak <= 0.2.');
    end
    entry.OwnerID=string(entry.OwnerID);
    entries(index)=entry;
end
end

function valid = gainVector(value,count,lower,upper)
valid=isa(value,'double') && isreal(value) && isrow(value) ...
    && numel(value)==count && all(isfinite(value) & value>=lower & value<=upper);
end

function valid = level(value,maximum)
valid=isa(value,'double') && isreal(value) && isscalar(value) ...
    && isfinite(value) && value>0 && value<=maximum;
end

function owners = injectFaults(owners,faults,blockSamples)
if isempty(faults), return; end
id = 'sdr:ofdm:MUFastMockFault';
assert(isstruct(faults) && isvector(faults) && all(isfield(faults, ...
    {'OwnerID','Operation','AfterBlocks','ReturnCode'})),id,'Malformed per-owner fault injection.');
seen = strings(1,numel(faults));
for index = 1:numel(faults)
    fault = faults(index);
    assert(textScalar(fault.OwnerID) && textScalar(fault.Operation),id,'Fault owner/operation require scalar text.');
    owner = string(fault.OwnerID); operation = string(fault.Operation);
    assert(nnz([owners.OwnerID]==owner)==1 && ~any(seen==owner), ...
        id,'Each fault must name one distinct configured owner.');
    assert(any(operation==["rx.refill","tx.push"]),id,'Unknown native mock fault operation.');
    assert(isnumeric(fault.AfterBlocks) && isscalar(fault.AfterBlocks) ...
        && isreal(fault.AfterBlocks) && isfinite(fault.AfterBlocks) ...
        && fault.AfterBlocks==fix(fault.AfterBlocks) && fault.AfterBlocks>=1 ...
        && fault.AfterBlocks<=1e6,id,'AfterBlocks must be an integer in [1,1000000].');
    target = find([owners.OwnerID]==owner,1); native = owners(target).Native;
    channels = numel(native.RxChannels);
    if operation=="tx.push", channels = numel(native.TxChannels); end
    expectedBytes = 4*blockSamples*channels;
    code = fault.ReturnCode;
    assert(isnumeric(code) && isscalar(code) && isreal(code) && isfinite(code) ...
        && code==fix(code) && ((code<0 && code>=-4095) || (code>=0 && code<expectedBytes)), ...
        id,'ReturnCode must be negative errno or a short transfer byte count.');
    native.MockFault = struct('Operation',char(operation), ...
        'AfterBlocks',double(fault.AfterBlocks),'ReturnCode',double(code));
    owners(target).Native = native; seen(index) = owner;
end
end

function valid = textScalar(value)
valid = (isstring(value) && isscalar(value) && ~ismissing(value)) ...
    || (ischar(value) && isrow(value));
if valid, valid = strlength(string(value))>0 && string(value)==strip(string(value)); end
end
