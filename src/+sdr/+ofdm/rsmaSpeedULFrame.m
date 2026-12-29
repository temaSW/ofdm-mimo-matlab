function [reports,ticks]=rsmaSpeedULFrame(c,link,seq,waves)
%RSMASPEEDULFRAME Combine only matching slots, then decode the actual IQ.
mix=complex(zeros(16384,2)); c.RSMA.Sequence=seq;
grouped=isfield(c.Fast,'FeedbackEvery') && c.Fast.FeedbackEvery>1;
if grouped, c.RSMA.GroupPeriod=c.Fast.FeedbackEvery; end
present=~cellfun(@isempty,waves);
for u=find(present)
    ix=4096+37*u+(1:8192);
    mix(ix,:)=mix(ix,:)+waves{u}*[1 .6j];
end
ticks(1)=double(System.Diagnostics.Stopwatch.GetTimestamp());
reports=sdr.ofdm.rsmaFDMAReceive(mix,c,link.Control,link.CentersHz,link.Filter);
ticks(2)=double(System.Diagnostics.Stopwatch.GetTimestamp());
assert(isequal(~cellfun(@isempty,reports),present),'sdr:ofdm:SpeedUL','Unexpected FDMA loss.');
for u=find(present)
    assert(reports{u}.Sequence==seq);
    if ~grouped, reports{u}=rmfield(reports{u},{'H','Noise','EVM'}); end
end
end
