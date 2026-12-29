function burst=rsmaFDMAWave(c,u,csi,previous,link)
%RSMAFDMAWAVE Translate a complete report to the owner's subband.
bits=sdr.ofdm.rsmaFDMAEncode(c,u,csi,previous);
base=sdr.ofdm.rsmaFDMABase(bits,c,link);
burst=upfirdn(base,2*link.Filter,2,1);
nodes=sdr.ofdm.muFastNodes(c);
radio=c.Fast.OwnerRadio([c.Fast.OwnerRadio.OwnerID]==nodes.UEs(u).OwnerID);
scale=min(radio.RMSAmplitude/sqrt(mean(abs(burst).^2)),radio.PeakAmplitude/max(abs(burst)));
burst=burst.*exp(2j*pi*link.CentersHz(u)*(0:numel(burst)-1)'/c.SampleRateHz)*scale*(1-8*eps);
assert(numel(burst)==link.BurstSamples && numel(burst)>4096 && numel(burst)<=8192, ...
    'sdr:ofdm:FDMAWave','Expected two native blocks.');
burst(end+1:8192,1)=0;
end
