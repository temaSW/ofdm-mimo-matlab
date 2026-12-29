function output = ofdmMIMOOfflineDiagnostics(cfg)
%OFDMMIMOOFFLINEDIAGNOSTICS Compare pure-IQ variants on saved finite RF probes.
% Known DATA is used only for scoring and explicitly marked holdout oracles.
arguments
    cfg (1,1) struct
end
assert(string(cfg.Mode)=="simulation",'Offline analysis requires simulation mode.');
output.Captures = struct([]);
for fileIndex = 1:numel(cfg.DiagnosticFiles)
    filename = cfg.DiagnosticFiles(fileIndex);
    saved = load(filename,'result'); run = saved.result;
    phy = run.config; phy.Mode = "simulation"; phy.MIMO.NoiseGateSigma = 0;
    iq = run.output.Receiver.output.RawIQ;
    assert(all(diff(run.output.Receiver.output.BlockIndices)==1),'IQ capture contains block gaps.');
    reference = run.output.Reference;
    decoded = sdr.ofdm.mimoReceive(iq,phy);
    assert(decoded.HeaderValid && ~isempty(decoded.Symbols),'Complete DATA required.');
    ref = sdr.ofdm.training(phy); hc = sdr.ofdm.controlConfig(phy);
    hc.NumDataSymbols = max(4,ceil(95/numel(ref.DataBins)));
    header = sdr.ofdm.training(hc);
    trainingStart = decoded.StartSample+header.FrameLength;
    dataStart = trainingStart+2*(phy.LongPrefix+2*phy.Nfft);
    report = struct('File',filename,'SourceUTC',run.metadata.startedUTC, ...
        'SourceConfig',run.config, ...
        'BlockIndices',run.output.Receiver.output.BlockIndices, ...
        'StoredErrors',bitErrors(run.output.Receiver.output.Decoded.Bits,reference.Bits), ...
        'ReplayedErrors',nnz(decoded.Bits~=reference.Bits), ...
        'SINRdB',decoded.PostEqualizationSINRdB,'CFOHz',decoded.CFOHz, ...
        'NoiseVariance',decoded.NoiseVariance,'ConditionNumber',decoded.ConditionNumber);
    report.ReferenceAssisted = "Only Oracle uses known DATA for channel fitting; odd fit/even validation";
    H = decoded.Channel;
    report.TrainingLinkPower = squeeze(mean(abs(phy.MIMO.TxScale*H).^2,1));
    report.ColumnCorrelation = abs(sum(conj(H(:,:,1)).*H(:,:,2),2)) ...
        ./sqrt(sum(abs(H(:,:,1)).^2,2).*sum(abs(H(:,:,2)).^2,2));
    corrected = iq.*exp(-2j*pi*decoded.CFOHz/phy.SampleRateHz*(0:size(iq,1)-1).');
    report.LTFResidualCFOHz = zeros(2,2); report.LTFNoise = zeros(2,2);
    report.LTFAlignedNoise = zeros(2,2);
    for tx = 1:2
        start = trainingStart+(tx-1)*(phy.LongPrefix+2*phy.Nfft)+phy.LongPrefix-phy.TimingBackoff;
        first = fftshift(fft(corrected(start:start+phy.Nfft-1,:),[],1),1)/sqrt(phy.Nfft);
        second = fftshift(fft(corrected(start+phy.Nfft:start+2*phy.Nfft-1,:),[],1),1)/sqrt(phy.Nfft);
        first = first(ref.ActiveBins,:); second = second(ref.ActiveBins,:);
        phase = angle(sum(conj(first).*second,1));
        report.LTFResidualCFOHz(tx,:) = phase*phy.SampleRateHz/(2*pi*phy.Nfft);
        report.LTFNoise(tx,:) = mean(abs(first-second).^2,1)/2;
        report.LTFAlignedNoise(tx,:) = mean(abs(first-second.*exp(-1j*phase)).^2,1)/2;
    end
    variants = ["baseline","noTracking","noRetiming","perStreamPhase","smoothChannel","whitenNoise"];
    report.Variants = struct([]);
    for variant = variants
        h = H; noise = decoded.NoiseVariance; whitening = eye(2);
        if variant=="smoothChannel"
            basis = exp(-2j*pi*phy.ActiveCarriers/phy.Nfft*(-phy.TimingBackoff:phy.CyclicPrefix));
            h = reshape(basis*(basis\reshape(H,[],4)),size(H));
        elseif variant=="whitenNoise"
            perRX = mean(report.LTFNoise,1);
            whitening = diag(sqrt(mean(perRX)./perRX));
            for k = 1:size(h,1), h(k,:,:) = reshape(whitening*reshape(h(k,:,:),2,2),1,2,2); end
        end
        W = complex(zeros(size(h)));
        for k = 1:size(h,1)
            [~,~,~,~,weights] = sdr.ofdm.mimoEqualize(zeros(2,1),reshape(h(k,:,:),2,2),noise,phy);
            W(k,:,:) = reshape(weights*whitening,1,2,2);
        end
        symbols = complex(zeros(size(reference.Symbols))); shift = 0;
        phaseHistory = zeros(phy.NumDataSymbols,2); timing = zeros(phy.NumDataSymbols,1);
        if variant=="noRetiming"
            oracleY = complex(zeros(size(reference.Symbols)));
            dataPower = zeros(phy.Nfft,2);
        end
        for symbol = 1:phy.NumDataSymbols
            start = dataStart+(symbol-1)*ref.SymbolLength+phy.CyclicPrefix-phy.TimingBackoff+shift;
            Y = fftshift(fft(corrected(start:start+phy.Nfft-1,:),[],1),1)/sqrt(phy.Nfft);
            if variant=="noRetiming", dataPower = dataPower+abs(Y).^2; end
            ratio = complex(zeros(numel(phy.PilotCarriers),1));
            for p = 1:numel(ratio)
                tx = mod(p-1,2)+1; k = ref.PilotPositions(p);
                predicted = sqrt(2)*phy.MIMO.TxScale*reshape(H(k,:,tx),2,1)*ref.Pilots(p,symbol);
                measured = Y(phy.PilotCarriers(p)+phy.Nfft/2+1,:).';
                ratio(p) = predicted'*measured/max(sum(abs(predicted).^2),realmin);
            end
            if variant=="perStreamPhase"
                owners = mod((0:numel(ratio)-1).',2)+1;
                fit = [double(owners==1),double(owners==2),phy.PilotCarriers]\unwrap(angle(ratio));
                phaseHistory(symbol,:) = fit(1:2).'; slope = fit(3);
            else
                fit = [ones(numel(ratio),1),phy.PilotCarriers]\unwrap(angle(ratio));
                phaseHistory(symbol,:) = fit(1); slope = fit(2);
            end
            if variant=="noTracking", phaseHistory(symbol,:) = 0; slope = 0; end
            timing(symbol) = -slope*phy.Nfft/(2*pi);
            Y = Y.*exp(-1j*slope*(-phy.Nfft/2:phy.Nfft/2-1).');
            if variant=="noRetiming"
                oracleY(:,:,symbol) = Y(ref.DataBins,:)*exp(-1j*phaseHistory(symbol,1));
            end
            for k = 1:numel(ref.DataBins)
                weights = reshape(W(ref.DataPositions(k),:,:),2,2);
                symbols(k,:,symbol) = (weights*Y(ref.DataBins(k),:).').'.*exp(-1j*phaseHistory(symbol,:));
            end
            if variant~="noRetiming" && abs(timing(symbol))>0.75
                shift = max(-phy.CyclicPrefix/2,min(phy.CyclicPrefix/2,shift+round(timing(symbol))));
            end
        end
        item = score(symbols,reference.Symbols,phy);
        item.Name = variant; item.PhaseRadians = phaseHistory; item.TimingErrorSamples = timing;
        if variant=="baseline"
            report.BaselineSymbolDifference = max(abs(symbols(:)-decoded.Symbols(:)));
            assert(report.BaselineSymbolDifference<1e-10,'Baseline reconstruction differs.');
        end
        if variant=="noRetiming"
            report.DataSpectrumDbHz = 10*log10(max(dataPower/phy.NumDataSymbols/phy.SampleRateHz,realmin));
            report.FrequencyHz = (-phy.Nfft/2:phy.Nfft/2-1).'*phy.SampleRateHz/phy.Nfft;
        end
        report.Variants = [report.Variants,item];
    end
    % Use the same pilot-only common phase/slope correction for both oracles.
    % Fit on odd symbols, validate on even symbols. Mirror terms distinguish
    % direct channel mismatch from a possible image channel; never decode here.
    fitSymbols = 1:2:phy.NumDataSymbols; holdout = 2:2:phy.NumDataSymbols;
    report.Oracle = struct([]);
    for mirror = [false true]
        recovered = complex(zeros(numel(ref.DataBins),2,numel(holdout)));
        residual = zeros(numel(ref.DataBins),1);
        fitCondition = residual; channelCondition = residual;
        for k = 1:numel(ref.DataBins)
            opposite = find(ref.DataCarriers==-ref.DataCarriers(k),1);
            X = reshape(reference.Symbols(k,:,:),2,[]);
            if mirror, X = [X;conj(reshape(reference.Symbols(opposite,:,:),2,[]))]; end %#ok<AGROW>
            Y = reshape(oracleY(k,:,:),2,[]);
            A = Y(:,fitSymbols)/X(:,fitSymbols);
            fitCondition(k) = cond(X(:,fitSymbols));
            prediction = A*X(:,holdout);
            residual(k) = sum(abs(Y(:,holdout)-prediction).^2,'all')/sum(abs(Y(:,holdout)).^2,'all');
            if mirror
                Ym = reshape(oracleY(opposite,:,:),2,[]);
                Xm = [reshape(reference.Symbols(opposite,:,:),2,[]);conj(reshape(reference.Symbols(k,:,:),2,[]))];
                Am = Ym(:,fitSymbols)/Xm(:,fitSymbols);
                fullA = [A;conj(Am(:,[3 4 1 2]))];
                channelCondition(k) = cond(fullA);
                estimate = pinv(fullA)*[Y(:,holdout);conj(Ym(:,holdout))];
                recovered(k,:,:) = reshape(estimate(1:2,:),1,2,[]);
            else
                channelCondition(k) = cond(A);
                recovered(k,:,:) = reshape(pinv(A)*Y(:,holdout),1,2,[]);
            end
        end
        item = score(recovered,reference.Symbols(:,:,holdout),phy);
        item.Name = "holdoutDirect"; if mirror, item.Name = "holdoutWithImage"; end
        item.ResidualNMSE = residual;
        item.FitConditionNumber = fitCondition;
        item.ChannelConditionNumber = channelCondition;
        report.Oracle = [report.Oracle,item];
    end
    output.Captures = [output.Captures,report];
    fprintf('\n%s: stored/replay errors %d/%d; SINR %.2f %.2f dB\n',filename, ...
        report.StoredErrors,report.ReplayedErrors,report.SINRdB);
    fprintf('LTF residual CFO (TX rows/RX cols):\n'); disp(report.LTFResidualCFOHz);
    fprintf('LTF noise raw/aligned:\n'); disp(report.LTFNoise); disp(report.LTFAlignedNoise);
    fprintf('Column correlation min/median/max: %.3f %.3f %.3f\n', ...
        min(report.ColumnCorrelation),median(report.ColumnCorrelation),max(report.ColumnCorrelation));
    fprintf('Received training power, RX rows/TX cols:\n'); disp(report.TrainingLinkPower);
    for item = [report.Variants,rmfield(report.Oracle,{'ResidualNMSE','FitConditionNumber','ChannelConditionNumber'})]
        fprintf('%s: BER %.5f / %.5f, EVM %.2f / %.2f %%\n',item.Name,item.BERPerStream,item.EVMPct);
    end
    for item = report.Oracle
        fprintf('%s: median holdout residual %.2f dB, fit cond %.2f, channel cond %.2f\n', ...
            item.Name,10*log10(median(item.ResidualNMSE)),median(item.FitConditionNumber),median(item.ChannelConditionNumber));
    end
end
output.metrics = struct('HardwareUsed',false,'CaptureCount',numel(output.Captures));
end

function errors = bitErrors(received,expected)
errors = NaN;
if numel(received)==numel(expected), errors = nnz(received(:)~=expected(:)); end
end

function item = score(symbols,truth,phy)
ref = sdr.ofdm.training(phy);
error = symbols-truth;
received = reshape(sdr.ofdm.demodulate(symbols,phy.ModulationOrder), ...
    numel(ref.DataCarriers)*log2(phy.ModulationOrder),2,[]);
expected = reshape(sdr.ofdm.demodulate(truth,phy.ModulationOrder),size(received));
item = struct('Name',"",'BERPerStream',mean(received~=expected,[1 3]), ...
    'EVMPct',100*sqrt(mean(abs(error).^2,[1 3])), ...
    'EVMPerSymbolPct',100*sqrt(mean(abs(error).^2,1)), ...
    'EVMPerCarrierPct',100*sqrt(mean(abs(error).^2,3)), ...
    'PhaseRadians',zeros(0,2),'TimingErrorSamples',zeros(0,1));
end
