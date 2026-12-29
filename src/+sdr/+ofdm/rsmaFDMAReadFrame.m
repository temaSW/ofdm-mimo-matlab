function [r,crc]=rsmaFDMAReadFrame(f,c,u,control)
%RSMAFDMAREADFRAME Recover soft-coded reports before CRC and identity checks.
r=[]; crc=false;
if isfield(control,'ULPlan')
    % Rotate real BPSK onto the NR diagonal. Descramble only the soft bits.
    if any(~isfinite(f.Symbols),'all'), return; end
    precision=min(25,10^(f.TrainingSNRdB/10))*ones(size(f.Symbols,1),1);
    [bits,ok]=sdr.ofdm.rsmaNRDecode(f.Symbols*exp(1j*pi/4),precision,...
        control.ULPlan,control.PayloadScrambling);
    if ~ok || bits(end), return; end
    bits=bits(1:end-1);
else
    bits=f.Bits(1:385+4*numel(c.ActiveCarriers)*c.MU.CSIQuantizationBits);
end
if nargout>1, crc=sdr.ofdm.checkCRC16(bits); end
if isfield(c.RSMA,'PendingULSequences')
    % Select a permitted slot, then apply the full CRC/session/address checks.
    [packet,ok]=sdr.ofdm.decodeControl(bits(1:77));
    if ~ok || ~any(c.RSMA.PendingULSequences{u}==packet.Sequence-32768), return; end
    c.RSMA.Sequence=packet.Sequence-32768;
end
r=sdr.ofdm.rsmaFDMADecode(bits,c,u);
end
