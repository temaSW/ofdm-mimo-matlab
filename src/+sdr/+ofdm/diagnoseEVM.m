function report = diagnoseEVM(iq,cfg)
%DIAGNOSEEVM Forensic error localisation; known payload is NOT used by RX.
[~,reference] = sdr.ofdm.transmit(cfg);
training = sdr.ofdm.training(cfg);
decoded = sdr.ofdm.receive(iq,cfg);
frames = decoded.Frames;
count = numel(frames);
assert(count>=3,'sdr:ofdm:DiagnosisFrames', ...
    'At least three decoded frames are needed for a robust repeat template.');
symbolEVM = zeros(cfg.NumDataSymbols,count);
carrierEVM = zeros(numel(training.DataBins),count);
quietBefore = NaN(count,1);
quietAfter = NaN(count,1);
nullPower = zeros(cfg.NumDataSymbols,count);
for k = 1:count
    error = frames(k).Symbols-reference.Symbols;
    symbolEVM(:,k) = 100*sqrt(mean(abs(error).^2,1)).';
    carrierEVM(:,k) = 100*sqrt(mean(abs(error).^2,2));
    nullBins = abs((-cfg.Nfft/2:cfg.Nfft/2-1).')>=max(abs(cfg.ActiveCarriers))+2;
    nullPower(:,k) = mean(frames(k).InputPSD(nullBins,:),1).';
    first = frames(k).StartSample;
    settling = min(32,floor((cfg.GuardSamples-1)/3));
    before = first-cfg.GuardSamples+settling:first-settling-1;
    after = first+training.FrameLength-cfg.GuardSamples+settling: ...
        first+training.FrameLength-settling-1;
    if min(before)>=1
        quietBefore(k) = mean(abs(iq(before)).^2);
    end
    if max(after)<=numel(iq)
        quietAfter(k) = mean(abs(iq(after)).^2);
    end
end
frameEVM = sqrt(mean(symbolEVM.^2,1)).';
report.frames = table((1:count).',[frames.StartSample].',frameEVM, ...
    median(symbolEVM,1).',max(symbolEVM,[],1).', ...
    [frames.TrainingSNRdB].',[frames.CFOHz].', ...
    max(abs(cat(1,frames.TimingErrorSamples)),[],2), ...
    quietBefore,quietAfter,10*log10(mean(nullPower,1)).', ...
    'VariableNames',{'Frame','StartSample','EVMPercent','MedianSymbolEVM', ...
    'MaxSymbolEVM','TrainingSNRdB','CFOHz','MaxTimingSamples', ...
    'QuietBeforePower','QuietAfterPower','NullPSDDb'});
report.symbolEVMPercent = symbolEVM;
report.carrierEVMPercent = carrierEVM;
report.nullPSDDb = 10*log10(nullPower);
report.decoded = decoded;
report.frames.ImageRatioPercent = 100*sqrt( ...
    sum(abs(cat(2,frames.ImageChannel)).^2,1)./ ...
    sum(abs(cat(2,frames.Channel)).^2,1)).';
% Remove the repeated useful waveform only for offline noise localisation.
% Use a robust template; no payload decisions are fed back to receive().
valid = [frames.StartSample]>=1 & ...
    [frames.StartSample]+training.FrameLength-1<=numel(iq);
indices = find(valid);
assert(numel(indices)>=3,'sdr:ofdm:DiagnosisFrames', ...
    'At least three complete frames are needed for a robust repeat template.');
periods = complex(zeros(training.FrameLength,numel(indices)));
base = [];
scales = complex(zeros(1,numel(indices)));
for k = 1:numel(indices)
    frame = frames(indices(k));
    n = (frame.StartSample:frame.StartSample+training.FrameLength-1).';
    x = iq(n).*exp(-2j*pi*median([frames.CFOHz])*n/cfg.SampleRateHz);
    if isempty(base)
        base = x;
    end
    scale = (base'*x)/(base'*base);
    scales(k) = scale;
    periods(:,k) = x/scale;
end
template = median(real(periods),2)+1j*median(imag(periods),2);
residual = periods-template;
report.residualIQ = residual;
report.templateIQ = template;
report.residualFrameIndices = indices;
report.frameScales = scales;
report.templateCFOHz = median([frames.CFOHz]);
boundaries = [1,numel(training.Short)+cfg.LongPrefix+1, ...
    numel(training.Short)+cfg.LongPrefix+cfg.Nfft+1, ...
    numel(training.Short)+cfg.LongPrefix+2*cfg.Nfft+cfg.LongPrefix+1, ...
    training.PayloadOffset+1,training.FrameLength-cfg.GuardSamples+1];
labels = {'STF','LTF1','LTF2','IQLTF','Payload','Guard'};
for k = 1:numel(labels)
    lo = boundaries(k);
    if k<numel(labels)
        hi = boundaries(k+1)-1;
    else
        hi = training.FrameLength;
    end
    values = NaN(count,1);
    values(indices) = 10*log10(mean(abs(residual(lo:hi,:)).^2,1)).';
    report.frames.([labels{k} 'ResidualDb']) = values;
end
end
