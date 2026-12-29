function output = ofdmStreamBench(cfg)
%OFDMSTREAMBENCH Experimental fixed 64-QAM streaming, without ACM or GUI.
% RF is enabled only by explicit cfg.Mode="pluto". Not a real-time guarantee.
arguments
    cfg (1,1) struct
end
assert(any(string(cfg.Mode)==["simulation","pluto"]),'sdr:ofdm:StreamMode', ...
    'Select simulation or explicit pluto mode.');
if isfield(cfg,'StreamBackend') && string(cfg.StreamBackend)=="native"
    output = sdr.ofdm.runNativeStream(cfg);
    return;
end
cfg.ModulationOrder = 64;
seconds = 10;
if isfield(cfg,'StreamSeconds'), seconds = cfg.StreamSeconds; end
validateattributes(seconds,{'numeric'},{'scalar','positive','finite','<=',600});
blockSamples = 32768*cfg.Radio.OversamplingFactor;
if isfield(cfg,'StreamBlockSamples'), blockSamples = cfg.StreamBlockSamples; end
sourceFile = "";
if isfield(cfg,'StreamWaveformFile'), sourceFile = string(cfg.StreamWaveformFile); end
backend = "stream";
if isfield(cfg,'StreamBackend'), backend = string(cfg.StreamBackend); end
assert(isscalar(backend) && any(backend==["stream","cyclic"]), ...
    'sdr:ofdm:StreamBackend','Select stream or cyclic backend.');
assert(backend~="cyclic" || strlength(sourceFile)>0, ...
    'sdr:ofdm:CyclicNeedsFile','Cyclic backend requires a prepared waveform file.');
rxProcessing = "inline";
if isfield(cfg,'StreamRxProcessing'), rxProcessing = string(cfg.StreamRxProcessing); end
assert(isscalar(rxProcessing) && any(rxProcessing==["inline","deferred"]), ...
    'sdr:ofdm:StreamRxProcessing','Select inline or deferred RX processing.');
deferredLimit = 64;
if isfield(cfg,'StreamDeferredBlocks'), deferredLimit = cfg.StreamDeferredBlocks; end
validateattributes(deferredLimit,{'numeric'},{'scalar','integer','positive','<=',256});
assert(rxProcessing~="deferred" || deferredLimit*blockSamples<=2^24, ...
    'sdr:ofdm:StreamDeferredSize','Deferred RX storage must not exceed 2^24 samples.');
pendingIQ = cell(1,0);
pendingMeta = cell(1,0);
pendingTotal = 0;
pendingWrite = 1;
if rxProcessing=="deferred"
    pendingIQ = cell(1,deferredLimit);
    pendingMeta = cell(1,deferredLimit);
end
stream = sdr.ofdm.FixedFrameStream(cfg,blockSamples,SourceFile=sourceFile);
onBlock = @(iq,meta)stream.accept(iq,meta);
if rxProcessing=="deferred", onBlock = @deferBlock; end
if backend=="cyclic"
    first = stream.cyclicWaveform();
else
    first = stream.nextBlock();
end
clock = tic;
if string(cfg.Mode)=="pluto"
    radio = cfg.Radio;
    % The transport sees hardware-rate IQ; PHY keeps cfg.SampleRateHz.
    radio.SampleRateHz = cfg.SampleRateHz*cfg.Radio.OversamplingFactor;
    radio.OversamplingFactor = 1;
    radio.CaptureSamples = blockSamples;
    radio.CaptureBackground = false;
    radio.FlushFrames = 0;
    radio.MaxReadAttempts = 1;
    [~,hardware] = sdr.plutoCapture(first,radio,Backend=backend, ...
        Profile=stream.Profile,MaxSeconds=seconds, ...
        OnBlock=onBlock,NextWaveform=@()stream.nextBlock());
else
    % Deterministic block loopback validates framing/FIR state, not RF timing.
    count = 12;
    if isfield(cfg,'StreamSimulationBlocks'), count = cfg.StreamSimulationBlocks; end
    validateattributes(count,{'numeric'},{'scalar','integer','positive','<=',10000});
    block = first;
    if backend=="cyclic", block = stream.nextBlock(); end
    for k = 1:count
        onBlock(block,struct('SubmittedSamples',k*blockSamples,'Discontinuity',false));
        if k<count, block = stream.nextBlock(); end
    end
    hardware = struct('HardwareUsed',false,'TxStopped',true,'ReadCalls',count, ...
        'StreamContinuityProven',false);
end
transportSeconds = toc(clock);
deferredSeconds = 0;
dropped = max(0,pendingTotal-deferredLimit);
retained = min(pendingTotal,deferredLimit);
retainedSamples = 0;
if rxProcessing=="deferred"
    decodeTimer = tic;
    oldest = 1;
    if pendingTotal>deferredLimit, oldest = pendingWrite; end
    for k = 1:retained
        index = mod(oldest+k-2,deferredLimit)+1;
        meta = pendingMeta{index};
        if k==1 && dropped>0, meta.Discontinuity = true; end
        stream.accept(pendingIQ{index},meta);
        retainedSamples = retainedSamples+numel(pendingIQ{index});
    end
    deferredSeconds = toc(decodeTimer);
end
elapsed = toc(clock);
output.metrics = stream.metrics(elapsed);
output.metrics.TransportWallSeconds = transportSeconds;
output.metrics.DeferredDecodeSeconds = deferredSeconds;
output.metrics.DeferredDroppedBlocks = dropped;
output.metrics.DeferredRetainedBlocks = retained;
output.metrics.ReceptionStatisticsComplete = dropped==0;
if dropped>0
    output.metrics.PER = NaN;
    output.metrics.PERAvailable = false;
    output.metrics.LostOrPendingFrames = NaN;
end
output.hardware = hardware;
output.performance = stream.Profile.snapshot();
iqSeconds = hardware.ReadCalls*blockSamples/outputRate(cfg);
output.metrics.SubmittedIQDurationSeconds = iqSeconds;
output.metrics.ExpectedRXSampleCount = hardware.ReadCalls*blockSamples;
if isfield(hardware,'ValidSamples')
    output.metrics.ValidRXSampleCount = hardware.ValidSamples;
    output.metrics.ValidRXIQDurationSeconds = hardware.ValidIQDurationSeconds;
end
if backend=="cyclic"
    % Device repetitions are not counted by host submissions or RX samples.
    output.metrics.SubmittedIQDurationSeconds = NaN;
    output.metrics.SubmittedFrames = NaN;
    output.metrics.SubmittedUniqueFrames = NaN;
    output.metrics.UniqueFramesMissing = NaN;
end
rxSeconds = 0;
if isfield(output.performance.TotalSeconds,'RxBlockProcessing')
    rxSeconds = output.performance.TotalSeconds.RxBlockProcessing;
end
output.metrics.HostProcessingSecondsPerIQSecond = ...
    (output.performance.TotalSeconds.TxBlockGeneration+rxSeconds)/iqSeconds;
output.metrics.PostDecodeSecondsPerRetainedIQSecond = NaN;
if rxProcessing=="deferred"
    output.metrics.HostProcessingSecondsPerIQSecond = NaN;
    if retainedSamples>0
        output.metrics.PostDecodeSecondsPerRetainedIQSecond = ...
            rxSeconds/(retainedSamples/outputRate(cfg));
    end
end
output.frames = stream.Records;
output.ModulationOrder = 64;
output.MeasurementKind = string(cfg.Mode);
output.GUIEnabled = false;
output.AdaptiveEnabled = false;
output.ReceiverProcessing = rxProcessing;
output.WaveformFile = stream.WaveformFileInfo;
if isfield(output.WaveformFile,'SourceSnapshot')
    output.WaveformFile = rmfield(output.WaveformFile,'SourceSnapshot');
end
output.TransportBackend = backend;
output.LogicalSampleRateHz = cfg.SampleRateHz;
output.HardwareSampleRateHz = outputRate(cfg);
output.BERDefinition = "Unavailable: receiver does not know transmitted payload bits. CRC pass is not a BER measurement.";
output.EVMDefinition = "Decision-directed, normalized to unit average constellation power; unique CRC-valid frames only.";
output.Note = "Experimental sequential host TX/RX; no hard-real-time guarantee. Simulation timing is host execution only; deferred RX statistics cover retained blocks.";
if backend=="cyclic"
    output.Note = "One hardware transmitRepeat period, continuous non-burst RX; no dynamic ACM or hard-real-time guarantee. TX underflow is unavailable. Deferred PHY covers retained IQ only.";
end
output.RepetitionMetricsDefinition = "DecodedPayloadBitsPerSecond includes repetitions. Goodput counts unique sequence only. PER is unavailable for cyclic file payload.";

    function deferBlock(iq,meta)
        bufferTimer = tic;
        pendingIQ{pendingWrite} = iq;
        pendingMeta{pendingWrite} = meta;
        pendingWrite = mod(pendingWrite,deferredLimit)+1;
        pendingTotal = pendingTotal+1;
        stream.Profile.stop('RxDeferredBuffering',bufferTimer);
    end
end

function rate = outputRate(cfg)
rate = cfg.SampleRateHz*cfg.Radio.OversamplingFactor;
end
