function base=rsmaFDMABase(bits,c,link)
%RSMAFDMABASE Keep the real BPSK mapper and its single PHY scrambling pass.
control=sdr.ofdm.rsmaULControl(link.Control,c);
if isfield(control,'ULPlan')
    assert(numel(bits)==647 && link.Capacity==1296);
    symbols=sdr.ofdm.rsmaNREncode([bits;false],control.ULPlan,false);
    bits=real(symbols)<0;
end
base=sdr.ofdm.transmit(control,[bits;false(link.Capacity-numel(bits),1)]);
end
