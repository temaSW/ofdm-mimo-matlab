function output = ofdmBench(cfg)
%OFDMBENCH One OFDM chain for deterministic simulation or Pluto RF capture.
[waveform, reference] = sdr.ofdm.transmit(cfg);
backend = "legacy";
if isfield(cfg,'BenchBackend'), backend = string(cfg.BenchBackend); end
assert(isscalar(backend) && any(backend==["legacy","native-cyclic"]), ...
    'sdr:ofdm:BenchBackend','Select legacy or native-cyclic bench backend.');
if backend=="native-cyclic"
    [iq,hardware] = sdr.plutoCyclicCapture(waveform,sdr.ofdm.autoTXRadio(cfg),Mode=string(cfg.Mode), ...
        ReferenceRMSAmplitude=sqrt(numel(cfg.ActiveCarriers)/cfg.Nfft));
elseif cfg.Mode == "simulation"
    iq = sdr.ofdm.impair(waveform,cfg);
    hardware = struct('HardwareUsed',false);
elseif cfg.Mode == "pluto"
    assert(cfg.Radio.SampleRateHz == cfg.SampleRateHz, ...
        'sdr:ofdm:SampleRate', 'DSP and radio sample rates must match.');
    [iq,hardware] = sdr.plutoCapture(waveform,sdr.ofdm.autoTXRadio(cfg), ...
        ReferenceRMSAmplitude=sqrt(numel(cfg.ActiveCarriers)/cfg.Nfft));
else
    error('sdr:ofdm:Mode','Supported modes: simulation or pluto.');
end
decoded = sdr.ofdm.receive(iq,cfg);
frames = decoded.Frames;
errors = 0;
evmPower = 0;
frameBER = zeros(numel(frames),1);
frameEVM = zeros(numel(frames),1);
for k = 1:numel(frames)
    bitErrors = nnz(frames(k).Bits ~= reference.Bits);
    symbolErrorPower = mean(abs(frames(k).Symbols(:)-reference.Symbols(:)).^2);
    errors = errors + bitErrors;
    evmPower = evmPower + symbolErrorPower;
    frameBER(k) = bitErrors/numel(reference.Bits);
    frameEVM(k) = 100*sqrt(symbolErrorPower);
end
output.metrics = struct('Frames',numel(frames), ...
    'ComparedBits',numel(frames)*numel(reference.Bits), 'BitErrors',errors, ...
    'BER',errors/(numel(frames)*numel(reference.Bits)), ...
    'EVMPercent',100*sqrt(evmPower/numel(frames)), ...
    'MERdB',-10*log10(evmPower/numel(frames)), ...
    'MeanTrainingSNRdB',mean([frames.TrainingSNRdB]), ...
    'MeanCFOHz',mean([frames.CFOHz]), ...
    'MeanSampleClockOffsetPPM',mean([frames.SampleClockOffsetPPM]), ...
    'RxRMS',sqrt(mean(abs(iq).^2)), 'RxPeak',max(abs(iq)), ...
    'TxPAPRDb',reference.PAPRDb);
output.synchronized = ~isempty(frames);
output.frameMetrics = table((1:numel(frames)).', [frames.StartSample].', ...
    frameBER,frameEVM,'VariableNames',{'Frame','StartSample','BER','EVMPercent'});
output.iq = iq;
output.waveform = waveform;
output.reference = reference;
output.decoded = decoded;
output.hardware = hardware;
end
