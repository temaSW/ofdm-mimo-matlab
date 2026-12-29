function bits = muEncodeCSI(packet,channel,width,sessionToken)
%MUENCODECSI Legacy ACK/MCS followed by versioned, CRC-protected DL CSI.
validateattributes(width,{'numeric'},{'scalar','integer','>=',4,'<=',16});
validateattributes(channel,{'numeric'},{'2d','finite','nonempty'});
assert(size(channel,2)==2 && size(channel,1)<=65535,'sdr:ofdm:MUConfig','CSI must be tones-by-two.');
scale = single(max([abs(real(channel(:)));abs(imag(channel(:)))]));
if scale==0, scale = single(1); end
assert(isfinite(scale) && scale>0,'sdr:ofdm:MUConfig','Invalid CSI scale.');
limit = 2^(width-1)-1;
values = [real(channel(:)) imag(channel(:))];
codes = round(values/double(scale)*limit)+limit;
version = 1; tokenBits = false(0,1);
if nargin==4
    validateattributes(sessionToken,{'uint32'},{'size',[1 4]});
    version = 2; tokenBits = pack(sessionToken,32);
end
body = [sdr.ofdm.encodeControl(packet);pack(version,8);tokenBits;pack(size(channel,1),16); ...
    pack(width,8);pack(typecast(scale,'uint32'),32);pack(codes(:),width)];
bits = [body;sdr.ofdm.crc16(body)];
end

function bits = pack(values,width)
bits = false(width,numel(values));
for k = 1:width
    bits(k,:) = bitget(uint32(values(:)),width-k+1)~=0;
end
bits = bits(:);
end
