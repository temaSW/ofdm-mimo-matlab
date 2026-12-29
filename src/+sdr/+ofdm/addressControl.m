function packet = addressControl(packet,cfg)
%ADDRESSCONTROL Address the two logical endpoints of the self-reception link.
local = 1; peer = 2;
if isfield(cfg,'DeviceAddress'), local = cfg.DeviceAddress; end
if isfield(cfg,'PeerAddress'), peer = cfg.PeerAddress; end
validateattributes(local,{'numeric'},{'scalar','integer','>=',0,'<=',15});
validateattributes(peer,{'numeric'},{'scalar','integer','>=',0,'<=',15});
assert(local~=peer,'sdr:ofdm:Address','Device and peer addresses must differ.');
packet.SourceAddress = local;
packet.DestinationAddress = peer;
if packet.Type==2
    packet.SourceAddress = peer;
    packet.DestinationAddress = local;
end
end
