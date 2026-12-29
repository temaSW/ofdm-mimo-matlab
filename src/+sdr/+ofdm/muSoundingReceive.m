function decoded = muSoundingReceive(iq,cfg)
%MUSOUNDINGRECEIVE Coherent 2x2 LTF estimate with one capture-wide CFO.
% Packet decoding locates a sounding pair; raw shared-reference IQ estimates H.
validateattributes(iq,{'double','single'},{'2d','finite'});
assert(size(iq,2)==2,'sdr:ofdm:MUSoundingIQ','Expected two simultaneous RX columns.');
[~,known] = sdr.ofdm.muSounding(cfg);
control = known.ControlConfig;
ref = sdr.ofdm.training(control);
backoff = 0;
if isfield(cfg,'MURadio') && isfield(cfg.MURadio,'ChannelTimingBackoff')
    backoff = cfg.MURadio.ChannelTimingBackoff;
end
assert(isnumeric(backoff) && isscalar(backoff) && isreal(backoff) ...
    && isfinite(backoff) && backoff==fix(backoff) ...
    && backoff>=0 && backoff<=cfg.CyclicPrefix, ...
    'sdr:ofdm:MUChannelBackoff','Channel timing backoff must be an integer from zero to CP.');
control.MaxFrames = max(2,ceil(size(iq,1)/ref.FrameLength));
decoded = struct('Valid',false,'H',complex(zeros(numel(ref.ActiveBins),2,2)), ...
    'NoiseVariance',NaN(2,2),'CFOHz',NaN,'StartSample',NaN, ...
    'PacketStartSamples',[NaN NaN],'DetectionRX',0,'TrainingSNRdB',NaN(2,2), ...
    'SamplesPerPeriod',known.PeriodSamples,'EstimationBackoffSamples',backoff, ...
    'EstimationLongStarts',[NaN NaN], ...
    'Failure',"No complete CRC-valid sounding pair.");
if size(iq,1)<known.PeriodSamples-cfg.GuardSamples, return; end
iq = double(iq);
for branch = 1:2
    found = sdr.ofdm.receive(iq(:,branch),control);
    first = struct('Start',{},'CFO',{});
    secondStarts = zeros(0,1);
    for frame = found.Frames
        [packet,valid] = sdr.ofdm.decodeControl(frame.Bits);
        if ~valid || packet.Type~=1 || ~sdr.ofdm.matchesControlAddress(packet,control)
            continue;
        end
        if packet.Sequence==known.Sequences(1)
            first(end+1) = struct('Start',frame.StartSample,'CFO',frame.CFOHz); %#ok<AGROW>
        elseif packet.Sequence==known.Sequences(2)
            secondStarts(end+1,1) = frame.StartSample; %#ok<AGROW>
        end
    end
    for candidate = first
        start = candidate.Start;
        expectedSecond = start+ref.FrameLength;
        % Shared timing is derived from the first packet, not independently per TX.
        if isempty(secondStarts) || min(abs(secondStarts-expectedSecond))>cfg.CyclicPrefix/2
            continue;
        end
        longStarts = start+numel(ref.Short)+control.LongPrefix ...
            +[0 ref.FrameLength]-backoff;
        if min(longStarts)<1 || max(longStarts)+2*cfg.Nfft-1>size(iq,1), continue; end
        n = (0:size(iq,1)-1).';
        rough = iq.*exp(-1j*2*pi*candidate.CFO/cfg.SampleRateHz*n);
        correlation = 0;
        for tx = 1:2
            a = rough(longStarts(tx)+(0:cfg.Nfft-1),:);
            b = rough(longStarts(tx)+cfg.Nfft+(0:cfg.Nfft-1),:);
            correlation = correlation+sum(conj(a).*b,'all');
        end
        commonCFOHz = candidate.CFO+angle(correlation)*cfg.SampleRateHz/(2*pi*cfg.Nfft);
        corrected = iq.*exp(-1j*2*pi*commonCFOHz/cfg.SampleRateHz*n);
        for tx = 1:2
            a = fftshift(fft(corrected(longStarts(tx)+(0:cfg.Nfft-1),:),[],1),1)/sqrt(cfg.Nfft);
            b = fftshift(fft(corrected(longStarts(tx)+cfg.Nfft+(0:cfg.Nfft-1),:),[],1),1)/sqrt(cfg.Nfft);
            activeA = a(ref.ActiveBins,:); activeB = b(ref.ActiveBins,:);
            h = ((activeA+activeB)/2)./ref.LongGrid(ref.ActiveBins);
            variance = mean(abs(activeA-activeB).^2,1)/2;
            signal = mean(abs((activeA+activeB)/2).^2,1);
            decoded.H(:,:,tx) = h;
            decoded.NoiseVariance(:,tx) = variance.';
            decoded.TrainingSNRdB(:,tx) = ...
                (10*log10(max(signal-variance/2,realmin)./max(variance,realmin))).';
        end
        decoded.Valid = true;
        decoded.CFOHz = commonCFOHz;
        decoded.StartSample = start;
        decoded.PacketStartSamples = [start expectedSecond];
        decoded.EstimationLongStarts = longStarts;
        decoded.DetectionRX = branch;
        decoded.Failure = "";
        return;
    end
end
end
