function [reports,counts]=rsmaFDMATailDecode(iq,c,u)
%RSMAFDMATAILDECODE Inspect the entire isolated capture for repeated bursts.
l=sdr.ofdm.rsmaFDMALink(c);
ctl=sdr.ofdm.rsmaULControl(l.Control,c);
ctl.MaxFrames=ceil(size(iq,1)/l.BurstSamples)+2;
band=filter(l.Filter,1,iq.*exp(-2j*pi*l.CentersHz(u)*(0:size(iq,1)-1)'/c.SampleRateHz),[],1);
counts=zeros(1,size(iq,2));
reports=repmat(struct('Valid',false,'Report',[]),1,2);
for b=1:size(iq,2)
    rx=sdr.ofdm.receive(band(1:2:end,b),ctl);
    for f=rx.Frames
        r=sdr.ofdm.rsmaFDMAReadFrame(f,c,u,ctl);
        if isempty(r), continue; end
        counts(b)=counts(b)+1;
        reports(u).Valid=true; reports(u).Report=r;
    end
end
end
