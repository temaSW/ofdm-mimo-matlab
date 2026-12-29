function [burst,rx]=rsmaFDMAReport(y,c,u,pending,link)
%RSMAFDMAREPORT Build the uplink using only prefix IQ and prior status.
burst=[];
[early,~,rx]=sdr.ofdm.rsmaDataReceive(y(1:link.Head),c,u,c.RSMA.Sequence,[],true,link.Layout);
if ~early.HeaderValid || early.Sequence~=c.RSMA.Sequence || early.StartSample<1
    rx=[]; return
end
if isempty(early.PhysicalCSI), return; end
bits=sdr.ofdm.rsmaFDMAEncode(c,u,early.PhysicalCSI,pending);
base=sdr.ofdm.rsmaFDMABase(bits,c,link);
burst=upfirdn(base,2*link.Filter,2,1);
burst=burst*min(c.Radio.RMSAmplitude/sqrt(mean(abs(burst).^2)),c.Radio.PeakAmplitude/max(abs(burst)));
end
