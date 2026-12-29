function [decoded,headerLTF] = receive(iq, cfg, profile, confirmed)
% A confirmed RSMA header carries [first long sample, coarse CFO Hz, score].
% The optional second output measures the first LTF pair before header CRC.
if nargout>1, headerLTF=[NaN NaN NaN]; end
headerOnly=nargin>=4;
if ~headerOnly, confirmed=[]; end
if nargin<3, profile = []; end
receiveTimer = tic;
receiveCleanup = onCleanup(@()recordTime(profile,'PHYReceive',receiveTimer));
%RECEIVE Acquire and track custom OFDM frames using only training and pilots.
% Payload reference bits are deliberately not an input to the receiver.
validateattributes(iq, {'double','single'}, {'column','finite'});
ref = sdr.ofdm.training(cfg);
order = 4;
if isfield(cfg,'ModulationOrder')
    order = cfg.ModulationOrder;
end
sdr.ofdm.constellation(order);
channelEstimator = "ltf";
if isfield(cfg,'ChannelEstimator'), channelEstimator = string(cfg.ChannelEstimator); end
assert(isscalar(channelEstimator) && any(channelEstimator==["ltf","cp-ls"]), ...
    'sdr:ofdm:ChannelEstimator','Select ltf or cp-ls channel estimation.');
useIQCorrection = ref.HasIQTraining && ...
    (~isfield(cfg,'CompensateIQ') || cfg.CompensateIQ);
iq = double(iq);
decoded.Frames = struct('StartSample',{},'CFOHz',{},'TrainingScore',{}, ...
    'TrainingSNRdB',{},'TrainingRMSAmplitude',{}, ...
    'IQTrainingState',{},'IQTrainingNMSE',{},'IQTrainingCopiesUsed',{}, ...
    'IQCorrectionApplied',{}, ...
    'Channel',{},'ImageChannel',{},'Symbols',{},'Bits',{},'PilotPhaseRadians',{}, ...
    'InputPSD',{},'EqualizedCarriers',{}, ...
    'TimingErrorSamples',{},'TimingShiftSamples',{},'SampleClockOffsetPPM',{});
decoded.AcquisitionMetric = [];
decoded.AcquisitionCandidates = zeros(0,1);
decoded.CoarseCFOHz = zeros(0,1);
decoded.TrainingScores = zeros(0,1);
lag = cfg.ShortPeriod;
window = 6*lag;
if numel(iq) < ref.FrameLength-cfg.GuardSamples
    return;
end
if isempty(confirmed)
    detectionTimer = tic;
    product = conj(iq(1:end-lag)).*iq(lag+1:end);
    correlation = conv(product, ones(window,1), 'valid');
    energy1 = conv(abs(iq(1:end-lag)).^2, ones(window,1), 'valid');
    energy2 = conv(abs(iq(lag+1:end)).^2, ones(window,1), 'valid');
    metric = abs(correlation).^2./max(energy1.*energy2, eps);
    decoded.AcquisitionMetric = metric;
    present = metric > cfg.DetectionThreshold;
    candidates = find(diff([false; present]) == 1);
    decoded.AcquisitionCandidates = candidates;
    recordTime(profile,'STFDetection',detectionTimer);
    decoded.CoarseCFOHz = NaN(size(candidates));
    decoded.TrainingScores = NaN(size(candidates));
else
    assert(isequal(size(confirmed),[1 3]) && all(isfinite(confirmed)) && ...
        confirmed(1)>=1 && confirmed(1)==fix(confirmed(1)) && ...
        confirmed(3)>=cfg.TrainingThreshold && cfg.TimingBackoff==0, ...
        'sdr:ofdm:HeaderSync','Expected one confirmed long-training pair.');
    candidates=1;
end
lastEnd = 0;

for candidateIndex = 1:numel(candidates)
    if isempty(confirmed)
        candidate = candidates(candidateIndex);
        if candidate+window+lag <= lastEnd || numel(decoded.Frames) >= cfg.MaxFrames
            continue;
        end
        detectionTimer = tic;
        coarseHz = angle(correlation(candidate))*cfg.SampleRateHz/(2*pi*lag);
        decoded.CoarseCFOHz(candidateIndex) = coarseHz;
        % Search two matching long symbols after the short-training plateau.
        lo = candidate + 4*lag;
        % The forward-looking STF metric rises up to one window before the STF.
        hi = min(candidate + window+lag+numel(ref.Short)+cfg.LongPrefix, ...
            numel(iq)-2*cfg.Nfft+1);
        if hi < lo
            continue;
        end
        [bestScore,relativeStart]=sdr.ofdm.matchLongPair( ...
            iq(lo:hi+2*cfg.Nfft-1),ref.Long,coarseHz,cfg.SampleRateHz);
        decoded.TrainingScores(candidateIndex) = bestScore;
        recordTime(profile,'LTFSynchronization',detectionTimer);
        if bestScore < cfg.TrainingThreshold
            continue;
        end
        longStart = lo + relativeStart - 1 - cfg.TimingBackoff;
    else
        longStart=confirmed(1);
        coarseHz=confirmed(2);
    end
    if longStart<=lastEnd, continue; end
    dataStart = longStart + 2*cfg.Nfft + numel(ref.IQTraining) + cfg.CyclicPrefix;
    dataEnd = dataStart+(cfg.NumDataSymbols-1)*ref.SymbolLength+cfg.Nfft-1;
    if longStart < 1 || dataEnd+cfg.CyclicPrefix > numel(iq)
        continue;
    end
    decodeTimer = tic;
    % The two LTFs are separated by a fixed lag. Remove coarse phase
    % from their correlation once, then rotate just the samples in use.
    pair=longStart+(0:cfg.Nfft-1);
    cross=sum(conj(iq(pair)).*iq(pair+cfg.Nfft));
    residual=cross*exp(-1j*2*pi*coarseHz*cfg.Nfft/cfg.SampleRateHz);
    totalHz=coarseHz+angle(residual)*cfg.SampleRateHz/(2*pi*cfg.Nfft);
    base=longStart-1;
    region=(longStart:dataEnd+cfg.CyclicPrefix/2).';
    corrected=iq(region).*exp((-1j*2*pi*totalHz/cfg.SampleRateHz)*(region-1));
    long1 = fftshift(fft(corrected(1:cfg.Nfft)))/sqrt(cfg.Nfft);
    long2 = fftshift(fft(corrected(cfg.Nfft+1:2*cfg.Nfft)))/sqrt(cfg.Nfft);
    if ~headerOnly || nargout>1
        % Independent equal-variance noise and a constant channel over the two LTFs.
        ltfNoisePower = mean(abs(long1(ref.ActiveBins)-long2(ref.ActiveBins)).^2)/2;
        ltfMeanPower = mean(abs((long1(ref.ActiveBins)+long2(ref.ActiveBins))/2).^2);
        trainingSNRdB = 10*log10(max(ltfMeanPower-ltfNoisePower/2,realmin) ...
            /max(ltfNoisePower,realmin));
        trainingRMS = sqrt(max(ltfMeanPower-ltfNoisePower/2,realmin) ...
            *numel(ref.ActiveBins)/cfg.Nfft);
        if nargout>1 && isempty(decoded.Frames)
            % Active-tone signal and noise powers, SNR in dB. No RF calibration.
            signal=max(0,ltfMeanPower-ltfNoisePower/2);
            headerLTF=[signal ltfNoisePower trainingSNRdB];
            if signal==0 || ltfNoisePower==0, headerLTF(3)=NaN; end
        end
    end
    averageLong = (long1(ref.ActiveBins)+long2(ref.ActiveBins))/2;
    plainChannel = averageLong./ref.LongGrid(ref.ActiveBins);
    channel = plainChannel;
    imageChannel = complex(zeros(size(channel)));
    iqApplied = false;
    iqState = "off";
    iqQuality = struct('NMSE',NaN,'CopiesUsed',false(1,ref.IQTrainingCopies));
    if useIQCorrection
        copies = complex(zeros(numel(ref.ActiveBins),ref.IQTrainingCopies));
        for copy = 1:ref.IQTrainingCopies
            iqStart = 1+2*cfg.Nfft+cfg.LongPrefix ...
                +(copy-1)*(cfg.LongPrefix+cfg.Nfft);
            iqLong = fftshift(fft(corrected(iqStart:iqStart+cfg.Nfft-1)))/sqrt(cfg.Nfft);
            copies(:,copy) = iqLong(ref.ActiveBins);
        end
        protected = ~isfield(cfg,'ProtectIQTraining') || cfg.ProtectIQTraining;
        limit = 0.01;
        if isfield(cfg,'IQTrainingMaxNMSE')
            limit = cfg.IQTrainingMaxNMSE;
        end
        if protected
            [iqEstimate,iqQuality] = sdr.ofdm.selectIQTraining(copies,limit);
            iqState = "accepted";
            if ref.IQTrainingCopies==1
                iqState = "single";
            end
        else
            [iqEstimate,iqQuality] = sdr.ofdm.selectIQTraining(copies(:,1),limit);
            iqQuality.CopiesUsed = [true,false(1,ref.IQTrainingCopies-1)];
            iqState = "unchecked";
        end
        if iqQuality.Accepted
            channel = (averageLong-1j*iqEstimate)./(2*ref.LongGrid(ref.ActiveBins));
            imageChannel = (averageLong+1j*iqEstimate) ...
                ./(2*conj(flipud(ref.LongGrid(ref.ActiveBins))));
            iqApplied = true;
        else
            iqState = "fallback-inconsistent";
        end
    end
    if channelEstimator=="cp-ls"
        [channel,imageChannel] = projectChannel(channel,imageChannel,cfg);
    end
    determinant = channel.*conj(flipud(channel)) ...
        -imageChannel.*conj(flipud(imageChannel));
    if iqApplied && (any(abs(channel)<1e-8) || any(abs(determinant) < ...
            1e-3*abs(channel.*conj(flipud(channel)))))
        channel = plainChannel;
        imageChannel(:) = 0;
        iqApplied = false;
        iqState = "fallback-singular";
    end
    if any(abs(channel)<1e-8)
        continue;
    end
    symbols = zeros(numel(ref.DataBins),cfg.NumDataSymbols);
    if ~headerOnly
        inputPSD = zeros(cfg.Nfft,cfg.NumDataSymbols);
        equalizedCarriers = zeros(numel(ref.ActiveBins),cfg.NumDataSymbols);
        phaseHistory = zeros(1,cfg.NumDataSymbols);
        timingError = zeros(1,cfg.NumDataSymbols);
        timingShifts = zeros(1,cfg.NumDataSymbols);
    end
    timingShift = 0;
    payloadRef=ref; payloadCarriers=cfg.ActiveCarriers; payloadChannel=channel;
    if isfield(cfg,'SimULUseDC') && cfg.SimULUseDC
        [payloadRef,payloadCfg,payloadChannel]=sdr.ofdm.rsmaULDCGrid(ref,cfg,channel);
        payloadCarriers=payloadCfg.ActiveCarriers;
    end
    pilotFit = [ones(numel(cfg.PilotCarriers),1), cfg.PilotCarriers];
    firstSymbol=1;
    if (headerOnly || isfield(cfg,'ULPlan')) && ~iqApplied && ~isfield(cfg,'SimULUseDC') && cfg.NumDataSymbols>1
        % Short headers and FDMA bursts usually need no FFT timing correction.
        % If any symbol requests a shift, redo the burst with causal tracking.
        indices=dataStart+(0:cfg.Nfft-1)'+(0:cfg.NumDataSymbols-1)*ref.SymbolLength;
        grid=fftshift(fft(corrected(indices-base),[],1),1)/sqrt(cfg.Nfft);
        eq=grid(payloadRef.ActiveBins,:)./payloadChannel;
        ratios=eq(payloadRef.PilotPositions,:)./ref.Pilots;
        fits=pilotFit\unwrap(angle(ratios),[],1);
        errors=-fits(2,:)*cfg.Nfft/(2*pi);
        if all(abs(errors)<=.75)
            tracked=eq.*exp(-1j*(fits(1,:)+payloadCarriers*fits(2,:)))./max(mean(abs(ratios),1),eps);
            symbols=tracked(payloadRef.DataPositions,:);
            if ~headerOnly
                equalizedCarriers=tracked;
                phaseHistory=fits(1,:); timingError=errors;
                inputPSD=abs(fftshift(fft(iq(indices),[],1),1)).^2/(cfg.SampleRateHz*cfg.Nfft);
            end
            firstSymbol=cfg.NumDataSymbols+1;
        end
    end
    for s = firstSymbol:cfg.NumDataSymbols
        start = dataStart+(s-1)*ref.SymbolLength+timingShift;
        spectrum = fftshift(fft(corrected(start-base:start-base+cfg.Nfft-1)))/sqrt(cfg.Nfft);
        if ~headerOnly
            rawSpectrum = fftshift(fft(iq(start:start+cfg.Nfft-1)));
            inputPSD(:,s) = abs(rawSpectrum).^2/(cfg.SampleRateHz*cfg.Nfft);
        end
        active = spectrum(payloadRef.ActiveBins);
        if iqApplied
            % Invert the paired k / -k widely-linear channel using training only.
            equalized = (conj(flipud(channel)).*active ...
                -imageChannel.*conj(flipud(active)))./determinant;
        else
            equalized = active./payloadChannel;
        end
        pilotRatio = equalized(payloadRef.PilotPositions)./ref.Pilots(:,s);
        fit = pilotFit\unwrap(angle(pilotRatio));
        gain = max(mean(abs(pilotRatio)), eps);
        tracked = equalized.*exp(-1j*(fit(1)+fit(2)*payloadCarriers))/gain;
        symbols(:,s) = tracked(payloadRef.DataPositions);
        errorSamples = -fit(2)*cfg.Nfft/(2*pi);
        if ~headerOnly
            equalizedCarriers(:,s) = tracked;
            phaseHistory(s) = fit(1);
            timingError(s) = errorSamples;
            timingShifts(s) = timingShift;
        end
        % Retiming the next FFT prevents an accumulating integer-sample slip.
        if abs(errorSamples) > 0.75
            timingShift = timingShift + round(errorSamples);
            timingShift = max(-cfg.CyclicPrefix/2, min(cfg.CyclicPrefix/2,timingShift));
        end
    end
    if isfield(cfg,'ULWaveform')
        symbols=sdr.ofdm.rsmaULTransform(symbols,cfg.ULWaveform,true);
    end
    bits = sdr.ofdm.demodulate(symbols,order);
    if isfield(cfg,'PayloadScrambling') && cfg.PayloadScrambling
        bits = sdr.ofdm.scrambleBits(bits(:));
    end
    if headerOnly
        decoded.Frames=struct('StartSample',longStart-numel(ref.Short)-cfg.LongPrefix, ...
            'CFOHz',totalHz,'Bits',bits(:));
        return
    end
    drift = polyfit((0:cfg.NumDataSymbols-1)*ref.SymbolLength, ...
        timingError+timingShifts, 1);
    frame = struct('StartSample',longStart+cfg.TimingBackoff ...
        -numel(ref.Short)-cfg.LongPrefix, 'CFOHz',totalHz, ...
        'TrainingScore',bestScore, 'Channel',channel, ...
        'ImageChannel',imageChannel,'Symbols',symbols, ...
        'InputPSD',inputPSD,'EqualizedCarriers',equalizedCarriers, ...
        'TrainingSNRdB',trainingSNRdB,'TrainingRMSAmplitude',trainingRMS, ...
        'IQTrainingState',iqState,'IQTrainingNMSE',iqQuality.NMSE, ...
        'IQTrainingCopiesUsed',iqQuality.CopiesUsed,'IQCorrectionApplied',iqApplied, ...
        'Bits',bits(:), 'PilotPhaseRadians',phaseHistory, ...
        'TimingErrorSamples',timingError,'TimingShiftSamples',timingShifts, ...
        'SampleClockOffsetPPM',drift(1)*1e6);
    decoded.Frames(end+1) = frame;
    lastEnd = dataEnd;
    recordTime(profile,'PHYFrameDecode',decodeTimer);
end
end

function [channel,image] = projectChannel(channel,image,cfg)
% Project training-only estimates onto short channel impulse responses.
% A two-sided window retains timing backoff and short host-FIR precursors.
persistent keys bases
key = {cfg.Nfft,cfg.CyclicPrefix,cfg.ActiveCarriers};
if isempty(keys), keys = {}; bases = {}; end
index = find(cellfun(@(x)isequal(x,key),keys),1);
if isempty(index)
    lags = -cfg.CyclicPrefix:cfg.CyclicPrefix;
    count = min(numel(lags),numel(cfg.ActiveCarriers));
    lags = lags(1:count);
    basis = exp(-2j*pi*cfg.ActiveCarriers/cfg.Nfft*lags);
    [q,~] = qr(basis,0);
    if numel(keys)==8, keys = keys(2:end); bases = bases(2:end); end
    keys{end+1} = key; bases{end+1} = q; index = numel(keys);
end
q = bases{index};
channel = q*(q'*channel);
image = q*(q'*image);
end

function recordTime(profile,name,timer)
if ~isempty(profile), profile.stop(name,timer); end
end
