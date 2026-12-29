function link=rsmaFDMALink(c)
%RSMAFDMALINK Shared prefix length, half-rate BPSK and channelizer.
assert((c.Mode=="simulation" || sdr.ofdm.rsmaFDMAEnabled(c)) && c.SampleRateHz==1e6 && c.Nfft==64 && ...
    c.Fast.BlockSamples==4096,'sdr:ofdm:RSMAFDMAModel','Expected 1 MS/s FDMA.');
layout=sdr.ofdm.rsmaFrameLayout(c);
assert(ismember(layout.WireVersion,[8 9 10]),'sdr:ofdm:RSMAFDMA','Expected embedded adaptive DATA.');
link.DataSamples=ceil(layout.FrameSamples/c.Fast.BlockSamples)*c.Fast.BlockSamples;
link.Layout=layout;
link.Prefix=layout.PrefixSamples;
link.Head=link.Prefix+128;
control=sdr.ofdm.muFastFeedbackPlan(c).Control;
control.SampleRateHz=c.SampleRateHz/2;
if isfield(c.Fast,'CIR8LDPC') && c.Fast.CIR8LDPC
    assert(sdr.ofdm.rsmaFDMAEnabled(c) && ~isfield(c.Fast,'ULWaveformSchedule') ...
        && isequal(c.ActiveCarriers,[-26:-1 1:26]') && control.PayloadScrambling);
    control.NumDataSymbols=27;
    control.ULPlan=sdr.ofdm.rsmaNRPlan(1296,2,.5);
    assert(control.ULPlan.TransportBits==648);
end
ref=sdr.ofdm.training(control);
link.Control=control;
link.Capacity=numel(ref.DataBins)*control.NumDataSymbols;
link.CentersHz=c.SampleRateHz*[-.25 .25];
link.Filter=fir1(96,.5,kaiser(97,8)).';
link.BurstSamples=2*(ref.FrameLength-1)+numel(link.Filter);
end
