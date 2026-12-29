function bits = encodeMIMOHeader(packet)
%ENCODEMIMOHEADER Model protocol v3: v2 body, streams2, symbols16, CRC16.
assert(packet.Type==1 && packet.NumStreams==2, ...
    'sdr:ofdm:MIMOHeader','Expected a two-stream DATA header.');
validateattributes(packet.NumDataSymbols,{'numeric'}, ...
    {'scalar','integer','>=',2,'<=',512});
base = sdr.ofdm.encodeControl(packet);
body = base(1:61);
body(17:19) = [false;true;true];
body = [body;logical(bitget(uint8(packet.NumStreams),2:-1:1)).'; ...
    logical(bitget(uint16(packet.NumDataSymbols),16:-1:1)).'];
bits = [body;sdr.ofdm.crc16(body)];
end
