function bits=rsmaFDMAEncode(c,u,csi,previous)
%RSMAFDMAENCODE Full CSI (165), CIR8 (166), or CIR8 with a status window (167).
assert((c.Mode=="simulation" || sdr.ofdm.rsmaFDMAEnabled(c)) && sdr.ofdm.muFastEmbeddedCSI(c) && c.RSMA.Sequence<32768, ...
    'sdr:ofdm:RSMAFDMA','Expected embedded FDMA.');
tag=65535;
r=struct('H',csi.H,'Noise',csi.Noise,'State',[0 0],'EVM',[NaN NaN]);
grouped=isfield(c.RSMA,'GroupPeriod');
if grouped
    assert(sdr.ofdm.rsmaGroupAllowed(c),'sdr:ofdm:SpeedMode','Invalid grouped feedback profile.');
    validateattributes(previous,{'double'},{'size',[16 2],'integer','>=',0,'<=',2});
    tag=c.RSMA.Sequence;
elseif ~isempty(previous)
    assert(previous.Sequence>=0 && previous.Sequence+2==c.RSMA.Sequence, ...
        'sdr:ofdm:RSMAFDMA','Status must refer to the preceding DATA.');
    tag=previous.Sequence; r.State=previous.State; r.EVM=previous.EVM;
end
kind=165; delay=false(0,1);
if isfield(c.Fast,'CIR8LDPC') && c.Fast.CIR8LDPC
    [~,start,r.H]=sdr.ofdm.rsmaCIRFeedback(r.H,c.ActiveCarriers,8);
    delay=logical(bitget(uint8(start),6:-1:1)).'; kind=166;
end
base=sdr.ofdm.rsmaFeedbackEncode(c,u,r);
if grouped
    % Replace the two states and EVM with cadence and 16 newest-first pairs.
    kind=167;
    states=reshape(uint8(previous.'),1,[]);
    base(230:233)=logical(bitget(uint8(c.RSMA.GroupPeriod),4:-1:1)).';
    base(234:297)=reshape(logical([bitget(states,2);bitget(states,1)]),[],1);
end
body=[base(1:end-16);delay;logical(bitget(uint16(tag),16:-1:1)).'];
body(78:85)=logical(bitget(uint8(kind),8:-1:1)).';
body(214:229)=logical(bitget(uint16(numel(body)+16),16:-1:1)).';
bits=[body;sdr.ofdm.crc16(body)];
end
