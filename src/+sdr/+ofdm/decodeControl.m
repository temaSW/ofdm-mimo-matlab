function [packet, valid] = decodeControl(bits)
%DECODECONTROL Reject invalid CRC, version, packet type and reserved MCS.
packet = struct('Type',0,'Sequence',0,'MCS',0,'SNRdB',NaN,'ACK',false, ...
    'SourceAddress',0,'DestinationAddress',0);
valid = false;
if numel(bits)<69 || any(bits(:)~=0 & bits(:)~=1)
    return;
end
bits = logical(bits(:));
version = [4 2 1]*double(bits(17:19));
if version==2
    widths = [16 3 2 4 4 16 5 10 1];
    count = 77;
elseif version==1
    % Old saved IQ/configurations retain the original unaddressed format.
    widths = [16 3 2 16 5 10 1];
    count = 69;
else
    return;
end
if numel(bits)<count || ~sdr.ofdm.checkCRC16(bits(1:count))
    return;
end
values = zeros(size(widths));
offset = 0;
for field = 1:numel(widths)
    values(field) = (2.^(widths(field)-1:-1:0))*double(bits(offset+(1:widths(field))));
    offset = offset+widths(field);
end
if values(1)~=hex2dec('A731') || ~any(values(3)==[1 2])
    return;
end
if version==2
    source = values(4);
    destination = values(5);
    payload = values(6:9);
else
    source = 1; destination = 2;
    if values(3)==2, source = 2; destination = 1; end
    payload = values(4:7);
end
if payload(2)>5, return; end
packet = struct('Type',values(3),'Sequence',payload(1),'MCS',payload(2), ...
    'SNRdB',payload(3)/10-32,'ACK',logical(payload(4)), ...
    'SourceAddress',source,'DestinationAddress',destination);
valid = true;
end
