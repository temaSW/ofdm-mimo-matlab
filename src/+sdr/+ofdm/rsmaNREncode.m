function symbols=rsmaNREncode(bits,plan,scramble)
%RSMANRENCODE Shared by the transmitter and the verified SIC reconstruction.
validateattributes(bits,{'logical'},{'column','numel',plan.TransportBits});
info=plan.Info;
tb=nrCRCEncode(int8(bits),info.CRC);
blocks=nrCodeBlockSegmentLDPC(tb,info.BGN);
encoded=nrLDPCEncode(blocks,info.BGN);
map=sdr.ofdm.rsmaNRRateMap(plan);
if isempty(map)
    coded=nrRateMatchLDPC(encoded,plan.CodedBits,0,plan.Modulation,1);
else
    coded=encoded(map.Order);
end
if scramble, coded=int8(sdr.ofdm.scrambleBits(logical(coded))); end
symbols=nrSymbolModulate(coded,plan.Modulation);
end
