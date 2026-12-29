function report = inspectCapture(iq, cfg)
%INSPECTCAPTURE Forensic known-waveform diagnostics, never used by the decoder.
% Coherent folding can expose a weak periodic frame below the STF threshold.
validateattributes(iq, {'double','single'}, {'column','finite','nonempty'});
[waveform, reference] = sdr.ofdm.transmit(cfg);
iq = double(iq);
period = reference.FrameLength;
report.DurationSeconds = numel(iq)/cfg.SampleRateHz;
report.FramePeriods = numel(iq)/period;
report.RMS = sqrt(mean(abs(iq).^2));
report.Peak = max(abs(iq));
report.NearRailFraction = mean(abs(real(iq))>=0.98 | abs(imag(iq))>=0.98);
report.DCPowerFraction = abs(mean(iq))^2/max(mean(abs(iq).^2),realmin);
centered = iq-mean(iq);
if numel(iq)>period
    first = centered(1:end-period);
    second = centered(period+1:end);
    report.RepeatCoherence = abs(sum(conj(first).*second))^2 ...
        /max(sum(abs(first).^2)*sum(abs(second).^2),realmin);
else
    report.RepeatCoherence = NaN;
end

% Bound forensic cost independently of the total recording duration.
sampleCount = min(numel(centered),131072);
x = centered(1:sampleCount);
n = (0:sampleCount-1).';
bins = mod(n,period)+1;
counts = accumarray(bins,1,[period,1]);
counts = max(counts,1);
referenceFFT = fft(waveform);
referenceEnergy = sum(abs(waveform).^2);
report.FoldCFOHz = (-200:5:200).';
report.FoldMatchScores = zeros(size(report.FoldCFOHz));
report.BestFoldedFrame = complex(zeros(period,1));
report.BestFoldCFOHz = NaN;
report.BestFoldedScore = 0;
report.BestFoldedLagSamples = NaN;
for k = 1:numel(report.FoldCFOHz)
    corrected = x.*exp(-1j*2*pi*report.FoldCFOHz(k)/cfg.SampleRateHz*n);
    folded = accumarray(bins,corrected,[period,1],@sum)./counts;
    correlation = ifft(fft(folded).*conj(referenceFFT));
    scores = abs(correlation).^2 ...
        /max(sum(abs(folded).^2)*referenceEnergy,realmin);
    [score,lagIndex] = max(scores);
    report.FoldMatchScores(k) = score;
    if score>report.BestFoldedScore
        report.BestFoldedScore = score;
        report.BestFoldCFOHz = report.FoldCFOHz(k);
        report.BestFoldedLagSamples = lagIndex-1;
        report.BestFoldedFrame = folded;
    end
end

fftSize = min(4096,2^floor(log2(numel(iq))));
segments = floor(numel(iq)/fftSize);
window = 0.5-0.5*cos(2*pi*(0:fftSize-1).' / max(fftSize-1,1));
spectrum = fftshift(fft(reshape(centered(1:fftSize*segments),fftSize,segments) ...
    .*window,[],1),1);
report.FrequencyHz = (-fftSize/2:fftSize/2-1).'/fftSize*cfg.SampleRateHz;
report.PSD = mean(abs(spectrum).^2,2)/(cfg.SampleRateHz*sum(window.^2));
report.PSDDb = 10*log10(max(report.PSD,realmin));
end
