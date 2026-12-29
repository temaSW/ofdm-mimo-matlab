function d=rsmaFDMAComplete(y,c,u,link,rx,qpc)
%RSMAFDMACOMPLETE Finish a simulated slot after its fixed early-CSI window.
if nargin<6, qpc=[]; end
seq=c.RSMA.Sequence;
if isempty(rx)
    % A delayed preamble may have arrived after the report deadline.
    d=sdr.ofdm.rsmaDataReceive(y,c,u,seq,qpc,false,link.Layout);
    return
end
payload=y(rx.Frame.EndSample+(1:link.Layout.PayloadSamples));
d=sdr.ofdm.rsmaDataPayload(payload,c,u,seq,link.Layout,rx,qpc);
end
