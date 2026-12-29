function bits = encodeControl(packet)
%ENCODECONTROL Addressed 77-bit header/feedback packet, followed by PHY padding.
% Magic16/version3/type2/source4/destination4/sequence16/MCS5/SNR10/ACK1/CRC16.
validateattributes(packet.Sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
validateattributes(packet.MCS,{'numeric'},{'scalar','integer','>=',0,'<=',5});
assert(any(packet.Type==[1 2]),'sdr:ofdm:Packet','Type 1=header, 2=feedback.');
validateattributes(packet.SNRdB,{'numeric'},{'scalar','real','finite'});
assert(isscalar(packet.ACK),'sdr:ofdm:Packet','ACK must be scalar.');
source = 1;
destination = 2;
if packet.Type==2, source = 2; destination = 1; end
if isfield(packet,'SourceAddress'), source = packet.SourceAddress; end
if isfield(packet,'DestinationAddress'), destination = packet.DestinationAddress; end
validateattributes(source,{'numeric'},{'scalar','integer','>=',0,'<=',15});
validateattributes(destination,{'numeric'},{'scalar','integer','>=',0,'<=',15});
snrCode = round(10*(min(70.3,max(-32,packet.SNRdB))+32));
values = [hex2dec('A731'),2,packet.Type,source,destination, ...
    packet.Sequence,packet.MCS,snrCode,logical(packet.ACK)];
widths = [16 3 2 4 4 16 5 10 1];
body = false(61,1);
offset = 0;
for field = 1:numel(values)
    for k = 1:widths(field)
        body(offset+k) = bitget(uint32(values(field)),widths(field)-k+1)~=0;
    end
    offset = offset+widths(field);
end
bits = [body;sdr.ofdm.crc16(body)];
end
