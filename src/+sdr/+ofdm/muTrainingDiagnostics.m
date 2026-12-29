function out = muTrainingDiagnostics(iq,cfg,longStarts,cfoHz,quietStart)
%MUTRAININGDIAGNOSTICS Separate repeated-LTF mismatch from background power.
validateattributes(iq,{'double','single'},{'2d','finite'});
assert(size(iq,2)==2,'sdr:ofdm:MUDiagnosticIQ','Two simultaneous RX columns required.');
validateattributes(longStarts,{'double'},{'size',[1 2],'integer','positive'});
validateattributes(cfoHz,{'double'},{'scalar','real','finite'});
validateattributes(quietStart,{'double'},{'scalar','integer','positive'});
ref = sdr.ofdm.training(cfg);
nfft = cfg.Nfft; active = ref.ActiveBins;
assert(max(longStarts)+2*nfft-1<=size(iq,1) && quietStart+8*nfft-1<=size(iq,1), ...
    'sdr:ofdm:MUDiagnosticWindow','Training and quiet windows must fit the capture.');
indices = quietStart+(0:8*nfft-1).';
quietRaw = double(iq(indices,:));
quiet = quietRaw.*exp(-1j*2*pi*cfoHz/cfg.SampleRateHz*(indices-1));
quietBins = fftshift(fft(reshape(quiet,nfft,8,2),[],1),1)/sqrt(nfft);
quietRawBins = fftshift(fft(reshape(quietRaw,nfft,8,2),[],1),1)/sqrt(nfft);
out.QuietSpectrum = reshape(mean(abs(quietBins).^2,2),nfft,2);
out.RawQuietSpectrum = reshape(mean(abs(quietRawBins).^2,2),nfft,2);
out.RawQuietFinePSD = abs(fftshift(fft(quietRaw,[],1),1)).^2 ...
    /(cfg.SampleRateHz*size(quietRaw,1));
out.QuietMeanIQ = mean(quietRaw,1);
out.QuietRawPower = mean(abs(quietRaw).^2,1);
out.QuietDCFraction = abs(out.QuietMeanIQ).^2./max(out.QuietRawPower,realmin);
out.QuietActivePower = mean(out.QuietSpectrum(active,:),1);
out.H = complex(zeros(numel(active),2,2));
out.TrainingSpectrum = zeros(nfft,2,2);
out.DifferenceSpectrum = zeros(nfft,2,2);
for tx = 1:2
    indices = longStarts(tx)+(0:nfft-1).';
    a = double(iq(indices,:)).*exp(-1j*2*pi*cfoHz/cfg.SampleRateHz*(indices-1));
    indices = indices+nfft;
    b = double(iq(indices,:)).*exp(-1j*2*pi*cfoHz/cfg.SampleRateHz*(indices-1));
    a = fftshift(fft(a,[],1),1)/sqrt(nfft);
    b = fftshift(fft(b,[],1),1)/sqrt(nfft);
    av = (a+b)/2;
    delta = (a-b)/sqrt(2);
    out.TrainingSpectrum(:,:,tx) = (abs(a).^2+abs(b).^2)/2;
    out.DifferenceSpectrum(:,:,tx) = abs(delta).^2;
    out.TotalLTFPower(:,tx) = mean(out.TrainingSpectrum(active,:,tx),1).';
    out.QuietSubtractedSignalPower(:,tx) = out.TotalLTFPower(:,tx)-out.QuietActivePower.';
    out.DifferenceNoise(:,tx) = mean(abs(delta(active,:)).^2,1).';
    signal = real(mean(conj(a(active,:)).*b(active,:),1));
    out.CoherentSignalPower(:,tx) = signal.';
    out.LegacySNRdB(:,tx) = (10*log10(max(signal,realmin) ...
        ./max(out.DifferenceNoise(:,tx).',realmin))).';
    out.QuietReferencedSNRdB(:,tx) = (10*log10(max(signal,realmin) ...
        ./max(out.QuietActivePower,realmin))).';
    out.DifferenceAboveQuietdB(:,tx) = ...
        10*log10(out.DifferenceNoise(:,tx)./max(out.QuietActivePower.',realmin));
    cross = sum(conj(a(active,:)).*b(active,:),1);
    phase = angle(cross);
    out.RepeatPhaseRadians(:,tx) = phase.';
    out.RepeatCoherence(:,tx) = (abs(cross)./sqrt( ...
        sum(abs(a(active,:)).^2,1).*sum(abs(b(active,:)).^2,1))).';
    alignedNoise = mean(abs(a(active,:)-b(active,:).*exp(-1j*phase)).^2,1)/2;
    out.PhaseAlignedSNRdB(:,tx) = (10*log10(max(mean(abs(av(active,:)).^2,1) ...
        -alignedNoise/2,realmin)./max(alignedNoise,realmin))).';
    out.H(:,:,tx) = av(active,:)./ref.LongGrid(active);
end
end
