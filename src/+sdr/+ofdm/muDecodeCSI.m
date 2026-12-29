function [packet,channel,valid,reason] = muDecodeCSI(bits,numTones,sessionToken)
%MUDECODECSI Validate exact CSI extension length, combined CRC and legacy ACK.
packet = struct(); channel = []; valid = false;
if nargout>=4, reason="Short"; end
if numel(bits)<157, return; end
if any(bits(:)~=0 & bits(:)~=1)
    if nargout>=4, reason="NonBinary"; end
    return;
end
bits = logical(bits(:));
version = unpack(bits(78:85)); offset = 0;
if nargin==3
    validateattributes(sessionToken,{'uint32'},{'size',[1 4]});
    if version~=2
        if nargout>=4, reason="Version"; end
        return;
    end
    if numel(bits)<285
        if nargout>=4, reason="Length"; end
        return;
    end
    receivedToken = uint32(unpack(reshape(bits(86:213),32,4)));
    if ~isequal(receivedToken,sessionToken)
        if nargout>=4, reason="Token"; end
        return;
    end
    offset = 128;
elseif version~=1
    if nargout>=4, reason="Version"; end
    return;
end
count = unpack(bits(offset+(86:101)));
width = unpack(bits(offset+(102:109)));
if count~=numTones
    if nargout>=4, reason="ToneCount"; end
    return;
end
if width<4 || width>16
    if nargout>=4, reason="Width"; end
    return;
end
lengthBits = 157+offset+4*count*width;
if numel(bits)<lengthBits
    if nargout>=4, reason="Length"; end
    return;
end
if ~sdr.ofdm.checkCRC16(bits(1:lengthBits))
    if nargout>=4, reason="CRC"; end
    return;
end
[packet,ok] = sdr.ofdm.decodeControl(bits(1:77));
if ~ok || packet.Type~=2
    if nargout>=4, reason="Control"; end
    return;
end
scale = double(typecast(uint32(unpack(bits(offset+(110:141)))),'single'));
if ~isfinite(scale) || scale<=0
    if nargout>=4, reason="Scale"; end
    return;
end
codes = unpack(reshape(bits(142+offset:lengthBits-16),width,[]));
limit = 2^(width-1)-1;
if any(codes>2*limit)
    if nargout>=4, reason="Codes"; end
    return;
end
values = reshape((codes-limit)*scale/limit,2*count,2);
channel = reshape(complex(values(:,1),values(:,2)),count,2);
valid = true;
if nargout>=4, reason="Valid"; end
end

function values = unpack(bits)
values = (2.^((size(bits,1)-1):-1:0))*double(bits);
end
