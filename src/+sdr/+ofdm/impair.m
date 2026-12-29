function iq = impair(waveform, cfg)
%IMPAIR Deterministic multipath, sample-clock error, delay, CFO and AWGN.
p = cfg.Simulation;
stream = RandStream('mt19937ar', 'Seed', cfg.Seed+1);
validateattributes(p.SampleClockOffsetPPM, {'numeric'}, ...
    {'scalar','real','finite','>=',-1000,'<=',1000});
validateattributes(p.DelaySamples, {'numeric'}, {'scalar','integer','nonnegative'});
x = filter(p.ChannelTaps, 1, repmat(waveform, p.NumFrames, 1));
% Positive ppm means the incoming waveform is stretched in receiver samples.
positions = (0:floor((numel(x)-1)*(1+p.SampleClockOffsetPPM*1e-6))).' ...
    /(1+p.SampleClockOffsetPPM*1e-6);
x = interpolateClock(x,positions);
x = [zeros(p.DelaySamples,1); x; zeros(cfg.GuardSamples,1)];
n = (0:numel(x)-1).';
x = x.*exp(1j*(2*pi*p.CFOHz/cfg.SampleRateHz*n+p.PhaseRadians));
signalPower = mean(abs(x).^2);
noise = (randn(stream,size(x)) + 1j*randn(stream,size(x))) ...
    *sqrt(signalPower*10^(-p.SNRdB/10)/2);
iq = x + noise;
end

function y = interpolateClock(x, positions)
% Windowed-sinc interpolation avoids linear-interpolation spectral droop.
center = floor(positions);
y = complex(zeros(size(positions)));
weightSum = zeros(size(positions));
for offset = -16:16
    index = center + offset;
    distance = positions-index;
    weight = sincLocal(distance).*sincLocal(distance/17);
    valid = index >= 0 & index < numel(x);
    y(valid) = y(valid) + weight(valid).*x(index(valid)+1);
    weightSum = weightSum + weight;
end
y = y./weightSum;
end

function y = sincLocal(x)
y = ones(size(x));
nonzero = x ~= 0;
y(nonzero) = sin(pi*x(nonzero))./(pi*x(nonzero));
end
