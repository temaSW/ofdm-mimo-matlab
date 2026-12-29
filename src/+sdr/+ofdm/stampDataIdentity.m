function body = stampDataIdentity(body,sequence,cfg)
%STAMPDATAIDENTITY Put sequence and optional endpoint addresses before CRC.
validateattributes(sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
minimum = 16+8*double(isfield(cfg,'DataAddressing') && cfg.DataAddressing);
assert(numel(body)>minimum,'sdr:ofdm:StreamPayload','DATA must hold identity and payload.');
body(1:16) = bitget(uint16(sequence),16:-1:1)~=0;
if isfield(cfg,'DataAddressing') && cfg.DataAddressing
    packet = sdr.ofdm.addressControl(struct('Type',1),cfg);
    body(17:20) = bitget(uint8(packet.SourceAddress),4:-1:1)~=0;
    body(21:24) = bitget(uint8(packet.DestinationAddress),4:-1:1)~=0;
end
end
