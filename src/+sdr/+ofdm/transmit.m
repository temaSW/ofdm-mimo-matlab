function [waveform, reference] = transmit(cfg, bits, profile)
%TRANSMIT Build training, pilot-bearing BPSK/QAM data and a quiet guard.
if nargin<3, profile = []; end
totalTimer = tic;
stageTimer = tic;
ref = sdr.ofdm.training(cfg);
if isfield(cfg,'SimULUseDC') && cfg.SimULUseDC
    ref=sdr.ofdm.rsmaULDCGrid(ref,cfg);
end
order = 4;
if isfield(cfg,'ModulationOrder')
    order = cfg.ModulationOrder;
end
sdr.ofdm.constellation(order);
count = log2(order)*numel(ref.DataBins)*cfg.NumDataSymbols;
if nargin<2
    stream = RandStream('mt19937ar', 'Seed', cfg.Seed);
    bits = logical(randi(stream,[0,1],count,1));
else
    assert(isvector(bits) && numel(bits)==count && all(bits(:)==0 | bits(:)==1), ...
        'sdr:ofdm:Bits','Payload must exactly fill the OFDM data symbols.');
end
recordTime(profile,'TxPHYSetup',stageTimer);
stageTimer = tic;
reference.Bits = logical(bits(:));
symbols = sdr.ofdm.modulatePayload(reference.Bits,order,cfg);
reference.Symbols = reshape(symbols, numel(ref.DataBins), cfg.NumDataSymbols);
if isfield(cfg,'ULWaveform')
    reference.Symbols=sdr.ofdm.rsmaULTransform(reference.Symbols,cfg.ULWaveform,false);
end
recordTime(profile,'TxSymbolMapping',stageTimer);
stageTimer = tic;
grid = zeros(cfg.Nfft, cfg.NumDataSymbols);
grid(ref.DataBins,:) = reference.Symbols;
grid(cfg.PilotCarriers + cfg.Nfft/2 + 1,:) = ref.Pilots;
recordTime(profile,'TxCarrierGrid',stageTimer);
stageTimer = tic;
time = ifft(ifftshift(grid,1), [], 1)*sqrt(cfg.Nfft);
recordTime(profile,'TxIFFT',stageTimer);
stageTimer = tic;
payload = [time(end-cfg.CyclicPrefix+1:end,:); time];
waveform = [ref.Short; ref.Long(end-cfg.LongPrefix+1:end); ...
    ref.Long; ref.Long; ref.IQTraining; payload(:); zeros(cfg.GuardSamples,1)];
recordTime(profile,'TxPrefixAndAssembly',stageTimer);
stageTimer = tic;
reference.Bits = reference.Bits(:);
reference.FrameLength = numel(waveform);
reference.PAPRDb = 10*log10(max(abs(waveform).^2)/mean(abs(waveform).^2));
recordTime(profile,'TxReferenceMetadata',stageTimer);
recordTime(profile,'TxOFDMFormation',totalTimer);
end

function recordTime(profile,name,timer)
if ~isempty(profile), profile.stop(name,timer); end
end
