function [packet,valid] = decodeMIMOHeader(bits)
%DECODEMIMOHEADER Reject legacy, corrupt, unsupported and truncated headers.
packet = struct(); valid = false;
if numel(bits)<95 || any(bits(:)~=0 & bits(:)~=1), return; end
bits = logical(bits(:));
if ~isequal(bits(17:19),[false;true;true]) ...
        || ~sdr.ofdm.checkCRC16(bits(1:95)), return; end
body = bits(1:61); body(17:19) = [false;true;false];
[packet,valid] = sdr.ofdm.decodeControl([body;sdr.ofdm.crc16(body)]);
if ~valid, return; end
packet.NumStreams = [2 1]*double(bits(62:63));
packet.NumDataSymbols = (2.^(15:-1:0))*double(bits(64:79));
valid = packet.Type==1 && packet.NumStreams==2 ...
    && packet.NumDataSymbols>=2 && packet.NumDataSymbols<=512;
end
