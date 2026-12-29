function [iq,metadata] = mimoImpair(waveform,cfg)
%MIMOIMPAIR FIR matrix channel, common CFO/SCO and independent receiver noise.
sdr.ofdm.validateMIMOConfig(cfg);
validateattributes(waveform,{'double','single'},{'2d','finite','ncols',2,'nonempty'});
taps = cfg.MIMO.ChannelTaps;
p = cfg.Simulation;
x = complex(zeros(size(waveform,1)+size(taps,1)-1,2));
for rx = 1:2
    for tx = 1:2
        x(:,rx) = x(:,rx)+conv(waveform(:,tx),taps(:,rx,tx));
    end
end
positions = (0:floor((size(x,1)-1)*(1+p.SampleClockOffsetPPM*1e-6))).' ...
    /(1+p.SampleClockOffsetPPM*1e-6);
y = complex(zeros(numel(positions),2)); weights = zeros(size(positions));
for offset = -16:16
    index = floor(positions)+offset;
    distance = positions-index;
    weight = localSinc(distance).*localSinc(distance/17);
    valid = index>=0 & index<size(x,1);
    y(valid,:) = y(valid,:)+weight(valid).*x(index(valid)+1,:);
    weights = weights+weight;
end
x = y./weights;
x = [zeros(p.DelaySamples,2);x;zeros(cfg.GuardSamples,2)];
n = (0:size(x,1)-1).';
x = x.*exp(1j*(2*pi*p.CFOHz/cfg.SampleRateHz*n+p.PhaseRadians));
signalPower = mean(abs(x(:)).^2);
noiseVariance = signalPower*10^(-p.SNRdB/10);
stream = RandStream('mt19937ar','Seed',cfg.Seed+1);
iq = x+sqrt(noiseVariance/2)*(randn(stream,size(x))+1j*randn(stream,size(x)));
metadata = struct('NoiseVariance',noiseVariance,'SignalPowerPerRX', ...
    mean(abs(x).^2,1),'SampleRateHz',cfg.SampleRateHz,'HardwareUsed',false);
end

function y = localSinc(x)
y = ones(size(x)); index = x~=0;
y(index) = sin(pi*x(index))./(pi*x(index));
end
