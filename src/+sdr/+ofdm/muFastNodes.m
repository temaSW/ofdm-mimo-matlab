function nodes = muFastNodes(cfg)
%MUFASTNODES Validate inert device ownership and logical UE channel assignments.
% RXChannel/TXChannel are physical channel numbers, not IQ array columns.
% IQ columns follow the corresponding sorted device RXChannels/TXChannels.
identifier = 'sdr:ofdm:MUFastNodes';
assert(isstruct(cfg) && isscalar(cfg),identifier,'Expected a scalar configuration.');
explicit = isfield(cfg,'Fast') && isstruct(cfg.Fast) && isscalar(cfg.Fast) ...
    && isfield(cfg.Fast,'Nodes') && ~isempty(cfg.Fast.Nodes);
if explicit
    input = cfg.Fast.Nodes;
else
    assert(isfield(cfg,'Radio') && isstruct(cfg.Radio) && isscalar(cfg.Radio) ...
        && isfield(cfg.Radio,'RadioID') && isfield(cfg,'PeerRadioID'), ...
        identifier,'Default nodes require BS RadioID and PeerRadioID.');
    input = struct('BSOwnerID',"bs", ...
        'Devices',struct('OwnerID',{"bs","uepair"}, ...
        'RadioID',{cfg.Radio.RadioID,cfg.PeerRadioID}), ...
        'UEs',struct('UEID',{1,2},'OwnerID',{"uepair","uepair"}, ...
        'RXChannel',{1,2},'TXChannel',{1,2}));
end
assert(isstruct(input) && isscalar(input) ...
    && all(isfield(input,{'BSOwnerID','Devices','UEs'})), ...
    identifier,'Nodes require BSOwnerID, Devices and UEs.');
bsOwner = textScalar(input.BSOwnerID,identifier);
assert(isstruct(input.Devices) && isvector(input.Devices) ...
    && any(numel(input.Devices)==[2 3]) ...
    && all(isfield(input.Devices,{'OwnerID','RadioID'})), ...
    identifier,'Provide the BS and one or two UE devices.');
assert(isstruct(input.UEs) && isvector(input.UEs) && numel(input.UEs)==2 ...
    && all(isfield(input.UEs,{'UEID','OwnerID','RXChannel','TXChannel'})), ...
    identifier,'Provide exactly two UE assignments.');
devices = repmat(struct('OwnerID',"",'RadioID',"",'Role',"", ...
    'UEIDs',[],'RXChannels',[],'TXChannels',[]),1,numel(input.Devices));
for index = 1:numel(devices)
    devices(index).OwnerID = textScalar(input.Devices(index).OwnerID,identifier);
    radioID = lower(textScalar(input.Devices(index).RadioID,identifier));
    assert(~isempty(regexp(char(radioID),'^sn:[A-Za-z0-9_.-]+$','once')), ...
        identifier,'Each device requires an explicit serial-bound sn: RadioID.');
    devices(index).RadioID = radioID;
end
ownerIDs = [devices.OwnerID];
assert(numel(unique(ownerIDs))==numel(devices),identifier,'Device OwnerID values must be unique.');
assert(numel(unique([devices.RadioID]))==numel(devices),identifier,'A radio can have only one transport owner.');
assert(nnz(ownerIDs==bsOwner)==1,identifier,'BSOwnerID must name one configured device.');
ues = repmat(struct('UEID',0,'OwnerID',"",'RXChannel',0,'TXChannel',0),1,2);
for index = 1:2
    entry = input.UEs(index);
    assert(channelNumber(entry.UEID),identifier,'UEID must be 1 or 2.');
    assert(channelNumber(entry.RXChannel) && channelNumber(entry.TXChannel), ...
        identifier,'Physical RX/TX channel numbers must be 1 or 2.');
    owner = textScalar(entry.OwnerID,identifier);
    assert(any(ownerIDs==owner) && owner~=bsOwner, ...
        identifier,'Each UE must reference a configured non-BS owner.');
    ues(index) = struct('UEID',double(entry.UEID),'OwnerID',owner, ...
        'RXChannel',double(entry.RXChannel),'TXChannel',double(entry.TXChannel));
end
assert(isequal(sort([ues.UEID]),[1 2]),identifier,'Assign UE IDs 1 and 2 exactly once.');
[~,order] = sort([ues.UEID]); ues = ues(order);
for index = 1:numel(devices)
    owner = devices(index).OwnerID;
    if owner==bsOwner
        devices(index).Role = "bs";
        devices(index).RXChannels = [1 2]; devices(index).TXChannels = [1 2];
    else
        assigned = ues([ues.OwnerID]==owner);
        assert(~isempty(assigned),identifier,'Unused device owners are not allowed.');
        rx = [assigned.RXChannel]; tx = [assigned.TXChannel];
        assert(numel(unique(rx))==numel(rx) && numel(unique(tx))==numel(tx), ...
            identifier,'UEs sharing a device require distinct RX and distinct TX channels.');
        devices(index).Role = "ue"; devices(index).UEIDs = [assigned.UEID];
        devices(index).RXChannels = sort(rx); devices(index).TXChannels = sort(tx);
    end
end
topology = "independent";
if ues(1).OwnerID==ues(2).OwnerID, topology = "paired"; end
nodes = struct('BSOwnerID',bsOwner,'Devices',devices,'UEs',ues,'Topology',topology);
end

function value = textScalar(input,identifier)
assert((isstring(input) && isscalar(input) && ~ismissing(input)) ...
    || (ischar(input) && isrow(input)),identifier,'Expected nonempty scalar text.');
value = string(input);
assert(strlength(value)>0 && value==strip(value),identifier,'Text identifiers cannot be empty or padded.');
end

function valid = channelNumber(value)
valid = isnumeric(value) && isscalar(value) && isreal(value) ...
    && isfinite(value) && any(value==[1 2]);
end
