function r=rsmaFDMADecode(bits,c,u)
%RSMAFDMADECODE Check the outer CRC before reusing the kind-163 parser.
r=[];
compressed=isfield(c.Fast,'CIR8LDPC') && c.Fast.CIR8LDPC;
grouped=isfield(c.RSMA,'GroupPeriod');
if grouped && ~sdr.ofdm.rsmaGroupAllowed(c), return; end
count=numel(c.ActiveCarriers);
if compressed, count=8; end
n=385+4*count*c.MU.CSIQuantizationBits+6*compressed;
if (c.Mode~="simulation" && ~sdr.ofdm.rsmaFDMAEnabled(c)) || ~sdr.ofdm.muFastEmbeddedCSI(c) || numel(bits)<n, return; end
bits=bits(:); bits=bits(1:n);
if any(bits~=0 & bits~=1), return; end
bits=logical(bits);
if ~sdr.ofdm.checkCRC16(bits) || double(bits(78:85)).'*(2.^(7:-1:0))'~=165+compressed+grouped ...
        || double(bits(214:229)).'*(2.^(15:-1:0))'~=n, return; end
tag=double(bits(n-31:n-16)).'*(2.^(15:-1:0))';
base=bits(1:n-32-6*compressed);
if grouped
    if tag~=c.RSMA.Sequence || double(bits(230:233)).'*[8;4;2;1]~=c.RSMA.GroupPeriod, return; end
    window=reshape([2 1]*double(reshape(bits(234:297),2,[])),2,16).';
    if any(window>2,'all'), return; end
    % The outer CRC covered the complete window. Parse the shared CSI and identity below.
    base(230:297)=false;
elseif tag~=65535 && tag+2~=c.RSMA.Sequence
    return
end
base(78:85)=logical(bitget(uint8(163),8:-1:1)).';
base(214:229)=logical(bitget(uint16(numel(base)+16),16:-1:1)).';
v=sdr.ofdm.rsmaFeedbackDecode([base;sdr.ofdm.crc16(base)],c,u,true,count);
if isempty(v), return; end
if compressed
    delay=double(bits(n-37:n-32)).'*(2.^(5:-1:0))';
    v.H=exp(-2j*pi*c.ActiveCarriers*(delay+(0:7))/64)*v.H;
end
if grouped
    r=struct('Sequence',tag,'H',v.H,'Noise',v.Noise,'Window',window);
    return
elseif tag==65535
    if any(v.State) || ~all(isnan(v.EVM)), return; end
    tag=NaN;
end
r=struct('Sequence',c.RSMA.Sequence,'H',v.H,'Noise',v.Noise, ...
    'StatusSequence',tag,'State',v.State,'EVM',v.EVM);
end
