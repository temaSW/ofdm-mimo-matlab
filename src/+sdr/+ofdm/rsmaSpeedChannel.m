function y=rsmaSpeedChannel(w,c,u,seq)
%RSMASPEEDCHANNEL Deterministic flat/multipath model, one padded DATA per slot.
p=c.RSMA;
stream=RandStream('mt19937ar','Seed',mod(double(c.Seed)+2*seq+u,2^32));
y=filter(p.ChannelTaps(:,u,1),1,w(:,1))+filter(p.ChannelTaps(:,u,2),1,w(:,2));
y=[zeros(p.DelaySamples(u),1);y(1:end-p.DelaySamples(u))];
y=y.*exp(2j*pi*p.CFOHz(u)*(0:numel(y)-1)'/c.SampleRateHz);
y=y+c.Radio.RMSAmplitude*sqrt(p.NoiseVariance(u)/2)*complex(randn(stream,size(y)),randn(stream,size(y)));
end
