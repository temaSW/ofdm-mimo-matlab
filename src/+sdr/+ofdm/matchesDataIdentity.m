function [valid,sequence] = matchesDataIdentity(bits,packet,cfg)
%MATCHESDATAIDENTITY Bind a CRC-checked DATA frame to its addressed header.
valid = false; sequence = NaN;
minimum = 32+8*double(isfield(cfg,'DataAddressing') && cfg.DataAddressing);
if numel(bits)<=minimum, return; end
sequence = (2.^(15:-1:0))*double(bits(1:16));
valid = sequence==packet.Sequence;
if isfield(cfg,'DataAddressing') && cfg.DataAddressing
    source = (2.^(3:-1:0))*double(bits(17:20));
    destination = (2.^(3:-1:0))*double(bits(21:24));
    valid = valid && source==packet.SourceAddress && destination==packet.DestinationAddress;
end
end
