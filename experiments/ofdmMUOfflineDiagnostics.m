function output = ofdmMUOfflineDiagnostics(cfg)
%OFDMMUOFFLINEDIAGNOSTICS Analyze saved RF IQ without device discovery or I/O.
assert(isscalar(string(cfg.Mode)) && string(cfg.Mode)=="simulation", ...
    'sdr:ofdm:MUOfflineMode','Offline diagnostics require simulation mode.');
assert(isfield(cfg,'DiagnosticFile') && isfile(cfg.DiagnosticFile), ...
    'sdr:ofdm:MUOfflineFile','Supply an existing RF artifact.');
saved = load(cfg.DiagnosticFile,'result');
source = saved.result;
selected = [1 2];
if isfield(cfg,'DiagnosticDirections'), selected = cfg.DiagnosticDirections; end
assert(isnumeric(selected) && isrow(selected) && ~isempty(selected) ...
    && all(ismember(selected,[1 2])) && numel(unique(selected))==numel(selected), ...
    'sdr:ofdm:MUOfflineCapture','Select distinct directions 1 and/or 2.');
assert(numel(source.output.Captures)>=max(selected) ...
    && all(~cellfun(@isempty,source.output.Captures(1,selected))), ...
    'sdr:ofdm:MUOfflineCapture','Requested directions must be present in the source artifact.');
phy = source.config; phy.Mode = "simulation";
[~,known] = sdr.ofdm.muSounding(phy);
control = known.ControlConfig;
training = sdr.ofdm.training(control);
directions = cell(1,2);
for direction = selected
    cap = source.output.Captures{1,direction};
    iq = cap.Receiver.IQ;
    offset = 0; pairs = cell(0,1); scans = cell(0,1);
    commonBackoffs = [0 4 8 12 16];
    shifts = -8:2:8;
    for pair = 1:32
        if size(iq,1)-offset<known.PeriodSamples, break; end
        found = sdr.ofdm.muSoundingReceive(iq(offset+1:end,:),phy);
        if ~found.Valid, break; end
        packetStarts = offset+found.PacketStartSamples;
        baseLong = packetStarts+numel(training.Short)+control.LongPrefix;
        quietStart = packetStarts(2)+known.FrameLength+256;
        if quietStart+8*phy.Nfft-1>size(iq,1), break; end
        starts = baseLong-found.EstimationBackoffSamples;
        pairs{end+1,1} = sdr.ofdm.muTrainingDiagnostics( ...
            iq,control,starts,found.CFOHz,quietStart); %#ok<AGROW>
        timing = zeros(2,2,numel(commonBackoffs));
        for b = 1:numel(commonBackoffs)
            m = sdr.ofdm.muTrainingDiagnostics( ...
                iq,control,baseLong-commonBackoffs(b),found.CFOHz,quietStart);
            timing(:,:,b) = m.LegacySNRdB;
        end
        shiftSNR = zeros(2,numel(shifts));
        for b = 1:numel(shifts)
            m = sdr.ofdm.muTrainingDiagnostics( ...
                iq,control,starts+[0 shifts(b)],found.CFOHz,quietStart);
            shiftSNR(:,b) = m.LegacySNRdB(:,2);
        end
        scans{end+1,1} = struct('CommonBackoffSNRdB',timing, ...
            'TX2ShiftSNRdB',shiftSNR,'PacketStarts',packetStarts,'CFOHz',found.CFOHz); %#ok<AGROW>
        offset = offset+found.StartSample-1+known.PeriodSamples;
    end
    assert(~isempty(pairs),'sdr:ofdm:MUOfflineCapture','No complete training pair found.');
    fields = {'TotalLTFPower','QuietSubtractedSignalPower','DifferenceNoise','CoherentSignalPower','LegacySNRdB', ...
        'QuietReferencedSNRdB','DifferenceAboveQuietdB','RepeatPhaseRadians', ...
        'RepeatCoherence','PhaseAlignedSNRdB','QuietRawPower','QuietMeanIQ','QuietDCFraction'};
    medians = struct();
    for name = fields
        values = cellfun(@(x)x.(name{1}),pairs,'UniformOutput',false);
        medians.(name{1}) = median(cat(3,values{:}),3);
    end
    spectra = cellfun(@(x)x.RawQuietSpectrum,pairs,'UniformOutput',false);
    medians.RawQuietSpectrum = median(cat(3,spectra{:}),3);
    spectra = cellfun(@(x)x.RawQuietFinePSD,pairs,'UniformOutput',false);
    medians.RawQuietFinePSD = median(cat(3,spectra{:}),3);
    spectra = cellfun(@(x)x.TrainingSpectrum,pairs,'UniformOutput',false);
    medians.TrainingSpectrum = median(cat(4,spectra{:}),4);
    spectra = cellfun(@(x)x.DifferenceSpectrum,pairs,'UniformOutput',false);
    medians.DifferenceSpectrum = median(cat(4,spectra{:}),4);
    gainDifference = diff(cap.Sender.AppliedTxGainsDb);
    medians.TX2ToTX1PowerdB = 10*log10(medians.CoherentSignalPower(:,2) ...
        ./medians.CoherentSignalPower(:,1));
    medians.TX2ToTX1AfterGainCorrectiondB = medians.TX2ToTX1PowerdB-gainDifference;
    h = cellfun(@(x)x.H,pairs,'UniformOutput',false);
    channels = cat(4,h{:});
    correlations = zeros(size(channels,1),size(channels,4));
    conditions = correlations;
    rawCorrelations = correlations;
    rawConditions = correlations;
    for pair = 1:size(channels,4)
        for k = 1:size(channels,1)
            matrix = reshape(channels(k,:,:,pair),2,2);
            raw = matrix;
            % Compare user directions: rows in DL, columns in UL.
            if direction==1, raw = raw.'; end
            rawCorrelations(k,pair) = abs(raw(:,1)'*raw(:,2)) ...
                /max(norm(raw(:,1))*norm(raw(:,2)),eps);
            rawConditions(k,pair) = cond(raw*diag(1./max(vecnorm(raw),eps)));
            matrix = diag(10.^(-cap.Receiver.Stats.AppliedRxGainsDb/20)) ...
                *matrix*diag(10.^(-cap.Sender.AppliedTxGainsDb/20));
            if direction==1, matrix = matrix.'; end
            correlations(k,pair) = abs(matrix(:,1)'*matrix(:,2)) ...
                /max(norm(matrix(:,1))*norm(matrix(:,2)),eps);
            matrix = matrix*diag(1./max(vecnorm(matrix),eps));
            conditions(k,pair) = cond(matrix);
        end
    end
    directions{direction} = struct('Pairs',{pairs},'TimingScans',{scans}, ...
        'Medians',medians,'CommonBackoffs',commonBackoffs,'TX2Shifts',shifts, ...
        'DirectionCorrelation',correlations,'UnitColumnCondition',conditions, ...
        'RawUserDirectionCorrelation',rawCorrelations,'RawUnitUserCondition',rawConditions);
end
ref = sdr.ofdm.training(control);
digital = zeros(1,2);
for tx = 1:2
    start = known.SlotStartSamples(tx)+numel(ref.Short)+control.LongPrefix;
    digital(tx) = mean(abs(source.output.TxPeriod(start+(0:2*phy.Nfft-1),tx)).^2);
end
output = struct('Directions',{directions},'SourceArtifact',string(cfg.DiagnosticFile), ...
    'SourceMetadata',source.metadata,'SourceConfig',source.config, ...
    'SourceDigitalLTFPower',digital);
output.metrics = struct('HardwareUsed',false, ...
    'AnalysisOfHardwareIQ',logical(source.output.metrics.HardwareUsed), ...
    'PairsPerDirection',cellfun(@countPairs,directions), ...
    'NoNewRadioIO',true);
end

function count = countPairs(value)
count = 0;
if ~isempty(value), count = numel(value.Pairs); end
end
