function report=rsmaFeedbackDecode(bits,cfg,u,status,tones)
%RSMAFEEDBACKDECODE Return empty on identity, schedule, format or CRC failure.
report=[]; bits=bits(:);
if numel(bits)<245 || any(bits~=0 & bits~=1), return; end
bits=logical(bits); n=unpack(bits(214:229));
if nargin<5, tones=numel(cfg.ActiveCarriers); end
width=cfg.MU.CSIQuantizationBits;
kind=unpack(bits(78:85)); embedded=sdr.ofdm.muFastEmbeddedCSI(cfg);
if embedded
    if ~status || ~ismember(kind,[163 164]), return; end
elseif kind~=161+status
    return
end
hasCSI=~status || kind==163;
expected=245+68*status+(56+4*tones*width)*hasCSI;
if n~=expected || numel(bits)<n ...
        || ~sdr.ofdm.checkCRC16(bits(1:n)) ...
        || ~isequal(uint32(unpack(reshape(bits(86:213),32,4))),cfg.RSMA.SessionToken)
    return
end
[p,ok]=sdr.ofdm.decodeControl(bits(1:77));
if ~ok || p.Type~=2 || p.ACK || p.SourceAddress~=cfg.MU.UserAddresses(u) ...
        || p.DestinationAddress~=cfg.DeviceAddress || p.Sequence~=cfg.RSMA.Sequence+32768*status
    return
end
if status
    state=unpack(reshape(bits(230:233),2,2));
    evm=double(typecast(uint32(unpack(reshape(bits(234:297),32,2))),'single'));
    if any(state>2 | evm<0 | isinf(evm)), return; end
    report=struct('State',state,'EVM',evm);
end
if hasCSI
    first=230+68*status;
    if unpack(bits(first:first+7))~=width, report=[]; return; end
    body=[bits(1:77);logical(bitget(uint8(2),8:-1:1)).';bits(86:213); ...
        logical(bitget(uint16(tones),16:-1:1)).';bits(first:n-32)];
    [~,h,valid]=sdr.ofdm.muDecodeCSI([body;sdr.ofdm.crc16(body)],tones,cfg.RSMA.SessionToken);
    if ~valid || (embedded && ~any(h(:))), report=[]; return; end
    if ~status, report=struct(); end
    report.H=h; report.Noise=2^((unpack(bits(n-31:n-16))-32768)/256);
end
report.Packet=p;
end

function x=unpack(bits)
x=2.^((size(bits,1)-1):-1:0)*double(bits);
end
