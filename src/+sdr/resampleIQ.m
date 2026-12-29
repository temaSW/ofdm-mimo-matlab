function [output, coefficients] = resampleIQ(input, p, q, options)
%RESAMPLEIQ Flat-passband integer IQ conversion; optional periodic TX edges.
arguments
    input (:,1) double
    p (1,1) double {mustBeInteger,mustBePositive}
    q (1,1) double {mustBeInteger,mustBePositive}
    options.Periodic (1,1) logical = false
end
persistent ratios filters
if isempty(ratios)
    assert(~isempty(which('resample')), 'sdr:ResampleMissing', ...
        'Oversampled Pluto operation requires Signal Processing Toolbox resample.');
    ratios = zeros(0,2);
    filters = {};
end
signal = input;
if options.Periodic
    assert(mod(numel(input)*p,q)==0,'sdr:ResamplePeriod', ...
        'A repeated waveform must have an integer output period.');
    % Use the actual neighbouring periods, rather than zero-padding a TX seam.
    signal = repmat(input,3,1);
end
index = find(all(ratios==[p q],2),1);
if isempty(index)
    [output,coefficients] = resample(signal,p,q,24,8);
    if size(ratios,1)==8
        ratios = ratios(2:end,:);
        filters = filters(2:end);
    end
    ratios(end+1,:) = [p q];
    filters{end+1} = coefficients;
else
    coefficients = filters{index};
    output = resample(signal,p,q,coefficients);
end
if options.Periodic
    period = numel(input)*p/q;
    output = output(period+(1:period));
end
end
