function bits=rsmaFeedbackEncode(cfg,u,report)
%RSMAFEEDBACKENCODE BPSK report. Legacy MU receivers reject RSMA kinds.
status=isfield(report,'State');
embedded=sdr.ofdm.muFastEmbeddedCSI(cfg);
assert(~embedded || status,'sdr:ofdm:RSMAUL','Embedded CSI travels with DATA status.');
kind=161+status;
packet=struct('Type',2,'Sequence',cfg.RSMA.Sequence+32768*status, ...
    'MCS',0,'SNRdB',0,'ACK',false,'SourceAddress',cfg.MU.UserAddresses(u), ...
    'DestinationAddress',cfg.DeviceAddress);
token=cfg.RSMA.SessionToken;
payload=false(0,1);
if status
    validateattributes(report.State,{'double'},{'size',[1 2],'integer','>=',0,'<=',2});
    validateattributes(report.EVM,{'double'},{'size',[1 2],'real'});
    payload=[pack(report.State,2);pack(typecast(single(report.EVM),'uint32'),32)];
    if embedded, kind=164; end % Status only if physical LTFs were erased.
end
if ~status || (embedded && isfield(report,'H'))
    if embedded, kind=163; end
    validateattributes(report.Noise,{'double'},{'scalar','finite','positive'});
    legacy=sdr.ofdm.muEncodeCSI(packet,report.H,cfg.MU.CSIQuantizationBits,token);
    noise=min(65535,max(0,round(256*log2(report.Noise))+32768));
    payload=[payload;legacy(230:end-16);pack(noise,16)];
end
body=[sdr.ofdm.encodeControl(packet);pack(kind,8);pack(token,32); ...
    pack(245+numel(payload),16);payload];
bits=[body;sdr.ofdm.crc16(body)];
end

function bits=pack(x,n)
bits=false(n,numel(x));
for k=1:n, bits(k,:)=bitget(uint32(x(:)),n+1-k)~=0; end
bits=bits(:);
end
