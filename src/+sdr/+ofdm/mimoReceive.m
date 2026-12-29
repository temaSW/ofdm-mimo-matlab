function decoded = mimoReceive(iq,cfg)
%MIMORECEIVE Decode from received IQ and public training; no payload oracle.
sdr.ofdm.validateMIMOConfig(cfg);
validateattributes(iq,{'double','single'},{'2d','finite','ncols',2});
iq = double(iq);
decoded = struct('HeaderValid',false,'PayloadCRCValid',false,'Header',struct(), ...
    'Bits',false(0,1),'Symbols',complex(zeros(0,2,0)), ...
    'Channel',complex(zeros(0,2,2)),'NoiseVariance',0, ...
    'PostEqualizationSINRdB',[-120 -120],'ConditionNumber',zeros(0,1), ...
    'ChannelUsable',false,'CFOHz',0,'StartSample',0, ...
    'PilotPhaseRadians',zeros(0,1),'TimingErrorSamples',zeros(0,1), ...
    'DecisionEVMPct',[0 0],'InputSpectrumDb',zeros(0,2), ...
    'SymbolInputSpectrumDb',zeros(0,2,0),'FrequencyHz',zeros(0,1));
decoded.NoiseGateSigma = 0;
if isfield(cfg.MIMO,'NoiseGateSigma'), decoded.NoiseGateSigma = cfg.MIMO.NoiseGateSigma; end
if isempty(iq), return; end
ref = sdr.ofdm.training(cfg);
hc = sdr.ofdm.controlConfig(cfg);
hc.NumDataSymbols = max(4,ceil(95/numel(ref.DataBins)));
hc.MaxFrames = 8;
headerLayout = sdr.ofdm.training(hc);
best = -Inf; bestComplete = false; headerFrame = struct();
for rx = 1:2
    found = sdr.ofdm.receive(iq(:,rx),hc);
    for frame = found.Frames
        [packet,valid] = sdr.ofdm.decodeMIMOHeader(frame.Bits);
        if ~valid || ~sdr.ofdm.matchesControlAddress(packet,cfg), continue; end
        payloadEnd = frame.StartSample+headerLayout.FrameLength ...
            +2*(cfg.LongPrefix+2*cfg.Nfft) ...
            +packet.NumDataSymbols*(cfg.Nfft+cfg.CyclicPrefix)-1;
        complete = payloadEnd<=size(iq,1);
        if (complete && ~bestComplete) ...
                || (complete==bestComplete && frame.TrainingSNRdB>best)
            decoded.Header = packet; headerFrame = frame;
            best = frame.TrainingSNRdB; bestComplete = complete;
        end
    end
end
if isempty(fieldnames(headerFrame)), return; end
decoded.HeaderValid = true;
decoded.CFOHz = headerFrame.CFOHz;
decoded.StartSample = headerFrame.StartSample;
% The on-air header, not the caller's payload settings, determines DATA shape.
cfg.NumDataSymbols = decoded.Header.NumDataSymbols;
entries = sdr.ofdm.mcsTable();
cfg.ModulationOrder = entries.Order(decoded.Header.MCS+1);
ref = sdr.ofdm.training(cfg); headerRef = sdr.ofdm.training(hc);
trainingLength = cfg.LongPrefix+2*cfg.Nfft;
trainingStart = headerFrame.StartSample+headerRef.FrameLength;
dataStart = trainingStart+2*trainingLength;
requiredEnd = dataStart+cfg.NumDataSymbols*ref.SymbolLength-1;
if trainingStart<1 || requiredEnd>size(iq,1), return; end
n = (0:size(iq,1)-1).';
corrected = iq.*exp(-1j*2*pi*decoded.CFOHz/cfg.SampleRateHz*n);
H = complex(zeros(numel(ref.ActiveBins),2,2));
noise = zeros(2,2);
for tx = 1:2
    start = trainingStart+(tx-1)*trainingLength+cfg.LongPrefix-cfg.TimingBackoff;
    first = fftshift(fft(corrected(start:start+cfg.Nfft-1,:),[],1),1)/sqrt(cfg.Nfft);
    second = fftshift(fft(corrected(start+cfg.Nfft:start+2*cfg.Nfft-1,:),[],1),1)/sqrt(cfg.Nfft);
    H(:,:,tx) = (first(ref.ActiveBins,:)+second(ref.ActiveBins,:)) ...
        ./ (2*cfg.MIMO.TxScale*ref.LongGrid(ref.ActiveBins));
    noise(tx,:) = mean(abs(first(ref.ActiveBins,:)-second(ref.ActiveBins,:)).^2,1)/2;
end
noiseVariance = mean(noise(:));
decoded.NoiseVariance = noiseVariance; decoded.Channel = H;
channelOK = true;
equalizerWeights = complex(zeros(numel(ref.ActiveBins),2,2));
carrierSINRdB = zeros(numel(ref.ActiveBins),2);
for k = 1:numel(ref.ActiveBins)
    [~,sinr,valid,singular,weights] = sdr.ofdm.mimoEqualize( ...
        zeros(2,1),reshape(H(k,:,:),2,2),noiseVariance,cfg);
    equalizerWeights(k,:,:) = reshape(weights,1,2,2);
    carrierSINRdB(k,:) = sinr.';
    decoded.ConditionNumber(k,1) = min(1/eps,singular(1)/max(singular(2),realmin));
    channelOK = channelOK && valid;
end
decoded.ChannelUsable = channelOK;
if ~channelOK, return; end
symbols = complex(zeros(numel(ref.DataBins),2,cfg.NumDataSymbols));
inputPower = zeros(cfg.Nfft,2,cfg.NumDataSymbols);
% LTF channel and noise estimates are fixed for the frame. Pilot phase/timing
% correction changes Y only, so the same unbiased MMSE/ZF matrix applies to
% every data symbol without repeating SVD, validation, or matrix solves.
dataWeights = equalizerWeights(ref.DataPositions,:,:);
sinrLinear = 10.^(carrierSINRdB(ref.DataPositions,:)/10);
fitBasis = [ones(numel(cfg.PilotCarriers),1),cfg.PilotCarriers];
timingShift = 0;
for symbol = 1:cfg.NumDataSymbols
    start = dataStart+(symbol-1)*ref.SymbolLength+cfg.CyclicPrefix ...
        -cfg.TimingBackoff+timingShift;
    if start<1 || start+cfg.Nfft-1>size(corrected,1), return; end
    Y = fftshift(fft(corrected(start:start+cfg.Nfft-1,:),[],1),1)/sqrt(cfg.Nfft);
    % Measure actual DATA windows before CFO/phase/equalizer corrections.
    % Average linear periodograms; dB/Hz uses normalized digital IQ, not dBm.
    rawFFT = fftshift(fft(iq(start:start+cfg.Nfft-1,:),[],1),1);
    inputPower(:,:,symbol) = abs(rawFFT).^2/(cfg.SampleRateHz*cfg.Nfft);
    pilotRatio = complex(zeros(numel(cfg.PilotCarriers),1));
    for pilot = 1:numel(cfg.PilotCarriers)
        tx = mod(pilot-1,2)+1; k = ref.PilotPositions(pilot);
        predicted = sqrt(2)*cfg.MIMO.TxScale*reshape(H(k,:,tx),2,1)*ref.Pilots(pilot,symbol);
        measured = Y(cfg.PilotCarriers(pilot)+cfg.Nfft/2+1,:).';
        pilotRatio(pilot) = (predicted'*measured)/max(sum(abs(predicted).^2),realmin);
    end
    fit = fitBasis\unwrap(angle(pilotRatio));
    decoded.PilotPhaseRadians(symbol,1) = fit(1);
    decoded.TimingErrorSamples(symbol,1) = -fit(2)*cfg.Nfft/(2*pi);
    Y = Y.*exp(-1j*(fit(1)+fit(2)*((-cfg.Nfft/2:cfg.Nfft/2-1).')));
    dataY = Y(ref.DataBins,:);
    symbols(:,:,symbol) = [ ...
        dataWeights(:,1,1).*dataY(:,1)+dataWeights(:,1,2).*dataY(:,2), ...
        dataWeights(:,2,1).*dataY(:,1)+dataWeights(:,2,2).*dataY(:,2)];
    if abs(decoded.TimingErrorSamples(symbol))>0.75
        timingShift = timingShift+round(decoded.TimingErrorSamples(symbol));
        timingShift = max(-cfg.CyclicPrefix/2,min(cfg.CyclicPrefix/2,timingShift));
    end
end
decoded.Symbols = symbols;
decoded.InputSpectrumDb = 10*log10(max(mean(inputPower,3),realmin));
decoded.SymbolInputSpectrumDb = 10*log10(max(inputPower,realmin));
decoded.FrequencyHz = (-cfg.Nfft/2:cfg.Nfft/2-1).'*cfg.SampleRateHz/cfg.Nfft;
% Harmonic mean penalizes poor subcarriers without hiding a weak stream.
decoded.PostEqualizationSINRdB = 10*log10(1./mean(1./sinrLinear,1));
bits = sdr.ofdm.demodulate(symbols,cfg.ModulationOrder);
if cfg.PayloadScrambling, bits = sdr.ofdm.scrambleBits(bits); end
decoded.Bits = bits;
decoded.PayloadCRCValid = sdr.ofdm.checkCRC16(bits) ...
    && sdr.ofdm.matchesDataIdentity(bits,decoded.Header,cfg);
for stream = 1:2
    x = reshape(symbols(:,stream,:),[],1);
    decisions = sdr.ofdm.modulate(sdr.ofdm.demodulate(x,cfg.ModulationOrder),cfg.ModulationOrder);
    decoded.DecisionEVMPct(stream) = 100*sqrt(mean(abs(x-decisions).^2));
end
end
