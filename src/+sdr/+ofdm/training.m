function ref = training(cfg)
%TRAINING Known preambles and pilots; does not generate or inspect payload.
persistent keys references
if isempty(keys)
    keys = {};
    references = {};
end
key = {cfg.Nfft,cfg.CyclicPrefix,cfg.ShortPeriod,cfg.NumDataSymbols, ...
    cfg.ShortRepeats,cfg.LongPrefix,cfg.TimingBackoff,cfg.GuardSamples, ...
    cfg.ActiveCarriers,cfg.PilotCarriers,[],[],cfg.SampleRateHz};
if isfield(cfg,'IQCalibration'), key{11} = cfg.IQCalibration; end
if isfield(cfg,'IQTrainingCopies'), key{12} = cfg.IQTrainingCopies; end
if isfield(cfg,'SimULPreamble')
    assert(cfg.Mode=="simulation" && cfg.Nfft==64 && cfg.ShortPeriod==16 && ...
        isequal(cfg.ActiveCarriers,[-26:-1 1:26]') && ~cfg.IQCalibration && ...
        isscalar(cfg.SimULPreamble) && ismember(cfg.SimULPreamble,1:4));
    key{14}=cfg.SimULPreamble;
end
for index = 1:numel(keys)
    if isequal(key,keys{index})
        ref = references{index};
        return;
    end
end
sdr.ofdm.validateNumerology(cfg);
stream = RandStream('mt19937ar', 'Seed', 113);
ref.ActiveBins = cfg.ActiveCarriers + cfg.Nfft/2 + 1;
ref.DataCarriers = setdiff(cfg.ActiveCarriers, cfg.PilotCarriers);
ref.DataBins = ref.DataCarriers + cfg.Nfft/2 + 1;
[~, ref.PilotPositions] = ismember(cfg.PilotCarriers, cfg.ActiveCarriers);
[~, ref.DataPositions] = ismember(ref.DataCarriers, cfg.ActiveCarriers);
ref.LongGrid = zeros(cfg.Nfft, 1);
ref.LongGrid(ref.ActiveBins) = 2*randi(stream, [0,1], numel(ref.ActiveBins), 1)-1;
ref.Long = ifft(ifftshift(ref.LongGrid))*sqrt(cfg.Nfft);
ref.HasIQTraining = isfield(cfg,'IQCalibration') && cfg.IQCalibration;
ref.IQTraining = complex(zeros(0,1));
ref.IQTrainingCopies = 0;
if ref.HasIQTraining
    ref.IQTrainingCopies = 1; % Saved configurations retain the single-jLTF format.
    if isfield(cfg,'IQTrainingCopies')
        assert(isscalar(cfg.IQTrainingCopies) && any(cfg.IQTrainingCopies==[1 3]), ...
            'sdr:ofdm:IQTrainingCopies','IQTrainingCopies must be 1 or 3.');
        ref.IQTrainingCopies = cfg.IQTrainingCopies;
    end
    % j*LTF separates direct and conjugate-image channels from real BPSK LTF.
    ref.IQTraining = repmat(1j*[ref.Long(end-cfg.LongPrefix+1:end);ref.Long], ...
        ref.IQTrainingCopies,1);
end
shortGrid = zeros(cfg.Nfft, 1);
shortCarriers = cfg.ActiveCarriers(mod(cfg.ActiveCarriers,4)==0);
shortGrid(shortCarriers + cfg.Nfft/2 + 1) = ...
    (2*randi(stream, [0,1], numel(shortCarriers), 1)-1) ...
    *sqrt(numel(ref.ActiveBins)/numel(shortCarriers));
if isfield(cfg,'SimULPreamble') && cfg.SimULPreamble>1
    % Fixed signs selected on the 2x oversampled crest alone, without IQ.
    stf=2*('101101111000'.'-'0')-1;
    ltf=2*('1111111000110010000010110010101010111101001010110110'.'-'0')-1;
    % Even-length Chu sequences mapped to occupied bins, excluding DC.
    if cfg.SimULPreamble==3, stf=exp(-1j*pi*11*(0:11)'.^2/12); end
    if cfg.SimULPreamble>=3, ltf=exp(-1j*pi*51*(0:51)'.^2/52); end
    shortGrid(shortCarriers+33)=stf*sqrt(52/12);
    ref.LongGrid(ref.ActiveBins)=ltf;
    ref.Long=ifft(ifftshift(ref.LongGrid))*sqrt(cfg.Nfft);
end
shortSymbol = ifft(ifftshift(shortGrid))*sqrt(cfg.Nfft);
ref.Short = repmat(shortSymbol(1:cfg.ShortPeriod), cfg.ShortRepeats, 1);
ref.Pilots = 2*randi(stream, [0,1], numel(cfg.PilotCarriers), cfg.NumDataSymbols)-1;
ref.SymbolLength = cfg.Nfft + cfg.CyclicPrefix;
ref.PayloadOffset = numel(ref.Short) + cfg.LongPrefix + 2*cfg.Nfft ...
    + numel(ref.IQTraining);
ref.FrameLength = ref.PayloadOffset + cfg.NumDataSymbols*ref.SymbolLength ...
    + cfg.GuardSamples;
if numel(keys)==8
    keys = keys(2:end);
    references = references(2:end);
end
keys{end+1} = key;
references{end+1} = ref;
end
