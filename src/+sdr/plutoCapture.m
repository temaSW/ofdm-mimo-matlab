function [iq, meta] = plutoCapture(waveform, radio, options)
%PLUTOCAPTURE Transmit a repeated waveform and capture one contiguous RX block.
%   Explicit hardware operation for a Pluto with a documented RF connection.
%   A missing Connection retains the conservative direct-cable limits.
%   TX power never changes automatically. RX can use explicit hardware AGC.
%   In live mode NextWaveform can replace the repeated IQ between RX blocks.
%   Driver calls can block;
%   finite read counts are not a hard wall-clock watchdog.
arguments
    waveform {mustBeNumeric, mustBeVector, mustBeFinite, mustBeNonempty}
    radio (1,1) struct
    options.Backend (1,1) string {mustBeMember(options.Backend,["repeat","stream","cyclic"])} = "repeat"
    options.Profile = []
    options.OnBlock = []
    options.ShouldStop = []
    options.NextWaveform = []
    options.ReferenceRMSAmplitude (1,1) double = NaN
    options.MaxSeconds (1,1) double {mustBePositive,mustBeFinite} = 300
end
assert(~isfield(radio,'RateConversion') || string(radio.RateConversion)~="pluto", ...
    'sdr:PlutoNativeFIROnly','Pluto FIR conversion requires native transport, not the legacy SDK adapter.');
profile = options.Profile;
if isempty(profile), profile = sdr.PerformanceProfile(); end
isLive = ~isempty(options.OnBlock);
cyclic = options.Backend=="cyclic";
streaming = options.Backend=="stream" || cyclic;
assert(~streaming || (isLive && (cyclic || ~isempty(options.NextWaveform))), ...
    'sdr:PlutoStreamCallbacks','Streaming requires OnBlock and NextWaveform callbacks.');
assert((isempty(options.OnBlock) || isa(options.OnBlock,'function_handle')) && ...
    (isempty(options.ShouldStop) || isa(options.ShouldStop,'function_handle')) && ...
    (isempty(options.NextWaveform) || (isLive && isa(options.NextWaveform,'function_handle'))) && ...
    options.MaxSeconds <= 3600, 'sdr:PlutoInvalidLiveOptions', ...
    'Callbacks must be function handles; live duration must not exceed 3600 seconds.');

required = {'RadioID', 'CenterFrequencyHz', 'SampleRateHz', 'TxGainDb', ...
    'RxGainDb', 'PeakAmplitude', 'CaptureSamples', 'FlushFrames', ...
    'MaxReadAttempts', 'CableLossDb'};
assert(all(isfield(radio, required)), 'sdr:PlutoMissingSettings', ...
    'Radio settings must contain all fields of the OFDM radio configuration.');
explicitBandwidth = isfield(radio,'RFBandwidthHz');
if explicitBandwidth
    assert(~isLive && ~streaming,'sdr:PlutoBurstFiltersOnly', ...
        'Explicit support-package RF bandwidth is supported only by a standalone burst capture.');
    sdr.plutoRatePlan(radio);
    assert(~isempty(regexp(string(radio.RadioID),'^sn:[0-9a-fA-F]+$','once')), ...
        'sdr:PlutoFilterSerial','Explicit burst RF bandwidth requires a Pluto serial RadioID.');
end
connection = "cable";
if isfield(radio,'Connection')
    connection = string(radio.Connection);
end
assert(isscalar(connection) && any(connection == ["cable","antennas"]), ...
    'sdr:PlutoInvalidConnection', 'Connection must explicitly be cable or antennas.');
rxGainSource = "Manual";
if isfield(radio,'RxGainSource')
    rxGainSource = string(radio.RxGainSource);
end
assert(isscalar(rxGainSource) && ...
    any(rxGainSource == ["Manual","AGC Slow Attack","AGC Fast Attack"]), ...
    'sdr:PlutoInvalidGainSource', 'Select Manual, AGC Slow Attack or AGC Fast Attack.');
captureBackground = false;
if isfield(radio,'CaptureBackground')
    validateattributes(radio.CaptureBackground, {'logical'}, {'scalar'});
    captureBackground = radio.CaptureBackground;
end
assert(~explicitBandwidth || ~captureBackground,'sdr:PlutoBurstFiltersOnly', ...
    'Explicit burst filters and paired background capture are separate operations.');
assert(~captureBackground || rxGainSource == "Manual", ...
    'sdr:PlutoBackgroundNeedsManualGain', ...
    'A zero/OFDM power comparison requires identical fixed manual RX gain.');
assert(~isLive || ~captureBackground, 'sdr:PlutoLiveBackground', ...
    'Live streaming and paired background capture are separate operations.');
assert((ischar(radio.RadioID) || isstring(radio.RadioID)) && ...
    isscalar(string(radio.RadioID)) && strlength(string(radio.RadioID)) > 0, ...
    'sdr:PlutoInvalidID', 'RadioID must be a nonempty scalar string.');
range(radio.CenterFrequencyHz, 325e6, 3.8e9, 'CenterFrequencyHz');
range(radio.SampleRateHz, 65105, 61.44e6, 'SampleRateHz');
oversampling = 1; % Legacy configurations retain their original hardware rate.
if isfield(radio,'OversamplingFactor')
    oversampling = radio.OversamplingFactor;
end
assert(isnumeric(oversampling) && isscalar(oversampling) && ...
    any(oversampling == [1 2 4]), 'sdr:PlutoInvalidOversampling', ...
    'OversamplingFactor must be 1, 2 or 4.');
assert(~streaming || oversampling==1,'sdr:PlutoStreamRate', ...
    'Streaming accepts hardware-rate IQ; convert rates in the stream processor.');
deviceRadio = radio;
deviceRadio.SampleRateHz = radio.SampleRateHz*oversampling;
deviceRadio.CaptureSamples = radio.CaptureSamples*oversampling;
range(deviceRadio.SampleRateHz,65105,61.44e6,'HardwareSampleRateHz');
integerRange(deviceRadio.CaptureSamples,2,16777216,'HardwareCaptureSamples');
range(radio.TxGainDb, -89.75, 0, 'TxGainDb');
range(radio.RxGainDb, -10, 73, 'RxGainDb');
range(radio.PeakAmplitude, eps, 1, 'PeakAmplitude');
range(radio.CableLossDb, 0, 120, 'CableLossDb');
integerRange(radio.CaptureSamples, 2, 16777216, 'CaptureSamples');
integerRange(radio.FlushFrames, 0, 16, 'FlushFrames');
integerRange(radio.MaxReadAttempts, 1, 32, 'MaxReadAttempts');
assert(mod(radio.CaptureSamples, 2) == 0, 'sdr:PlutoInvalidCaptureSize', ...
    'CaptureSamples must be even.');
liveBlockLimit = 262144;
if streaming, liveBlockLimit = 16777216; end
assert(~isLive || (radio.CaptureSamples>=8192 && radio.CaptureSamples<=liveBlockLimit), ...
    'sdr:PlutoInvalidLiveBlock','Live blocks must contain 8192 to %d samples.',liveBlockLimit);
assert((1+double(captureBackground)) * (radio.FlushFrames + radio.MaxReadAttempts) * ...
    radio.CaptureSamples/radio.SampleRateHz <= 10, ...
    'sdr:PlutoCaptureTooLong', 'Total requested RX sample duration must not exceed 10 seconds.');
safeTxGainLimit = 0;
if connection == "cable"
    assert(radio.CableLossDb >= 20 || ...
        (radio.TxGainDb <= -40 && radio.PeakAmplitude <= 0.2), ...
        'sdr:PlutoUnsafeDirectCable', ...
        'For a direct cable use TxGainDb <= -40 and PeakAmplitude <= 0.2.');
    if radio.CableLossDb < 20
        safeTxGainLimit = -40;
    end
else
    assert(radio.PeakAmplitude <= 0.8, 'sdr:PlutoUnsafeAntennaLevel', ...
        'The current antenna bench limits digital peak amplitude to 0.8.');
end

% The adapter uses the qualified tuning range and never modifies firmware.
if radio.CenterFrequencyHz < 1.3e9
    minRxGain = -1;
    maxRxGain = 73;
else
    minRxGain = -3;
    maxRxGain = 71;
end
assert(radio.RxGainDb >= minRxGain && radio.RxGainDb <= maxRxGain, ...
    'sdr:PlutoInvalidRxGain', 'RX gain is outside the range for this center frequency.');
assert(mod(radio.TxGainDb * 4, 1) == 0 && mod(radio.RxGainDb, 1) == 0, ...
    'sdr:PlutoInvalidGainStep', 'TX gain step is 0.25 dB; RX gain step is 1 dB.');
waveform = double(waveform(:));
assert(numel(waveform) >= 2 && numel(waveform) <= 16777216 && ...
    mod(numel(waveform), 2) == 0, 'sdr:PlutoInvalidWaveformSize', ...
    'Repeated waveform must contain an even number of 2 to 16777216 samples.');
peak = max(abs(waveform));
assert(peak > 0, 'sdr:PlutoZeroWaveform', 'Waveform must not be identically zero.');
txFilter = 1;
rxFilter = 1;
if oversampling>1
    [waveform,txFilter] = sdr.resampleIQ(waveform,oversampling,1,Periodic=true);
    [~,rxFilter] = sdr.resampleIQ(zeros(64*oversampling,1),1,oversampling);
    peak = max(abs(waveform));
end
assert(numel(waveform)<=16777216,'sdr:PlutoInvalidWaveformSize', ...
    'Oversampled repeated waveform exceeds the hardware buffer limit.');
txLevel = struct('Mode',"pre-normalized", ...
    'ReferenceRMSAmplitude',options.ReferenceRMSAmplitude);
if cyclic
    assert(oversampling==1 && peak<=radio.PeakAmplitude+eps, ...
        'sdr:PlutoStreamPeak','Cyclic input must already be peak-bounded hardware-rate IQ.');
elseif streaming
    waveform = validateStreamBlock(waveform,radio);
else
    [waveform,txLevel] = sdr.normalizePlutoTX(waveform,radio,Periodic=true, ...
        ReferenceRMSAmplitude=options.ReferenceRMSAmplitude);
end
assert(~isempty(which('comm.SDRRxPluto')) && ~isempty(which('comm.SDRTxPluto')), ...
    'sdr:PlutoSupportMissing', 'Install the Pluto radio support package before hardware capture.');

meta.StartedUTC = datetime('now', 'TimeZone', 'UTC');
meta.Requested = radio;
meta.OversamplingFactor = oversampling;
meta.LogicalSampleRateHz = radio.SampleRateHz;
meta.HardwareSampleRateHz = deviceRadio.SampleRateHz;
meta.HostTxFilter = txFilter;
meta.HostRxFilter = rxFilter;
meta.UseCustomFilter = false;
meta.RFConnection = connection;
meta.RxGainSource = rxGainSource;
meta.RxGainDbIsFixed = rxGainSource == "Manual";
meta.Software = sdr.checkEnvironment();
meta.TxPeakAmplitude = max(abs(waveform));
meta.TxRMSAmplitude = sqrt(mean(abs(waveform).^2));
meta.TxWaveformSamples = numel(waveform);
meta.TxNormalization = txLevel;
meta.LastTxNormalization = txLevel;
meta.ReadLog = struct('IsFlush', {}, 'Valid', {}, 'Overflow', {}, 'Samples', {});
if explicitBandwidth
    % The support-package USB context is exclusive: configure before opening it.
    meta.FilterReadbackBeforeInitialization = sdr.plutoFilterBandwidth(radio,CheckSampleRate=false);
end
timer = tic;
tx = sdrtx('Pluto', 'RadioID', char(radio.RadioID), ...
    'CenterFrequency', radio.CenterFrequencyHz, ...
    'BasebandSampleRate', deviceRadio.SampleRateHz, 'Gain', radio.TxGainDb, ...
    'UseCustomFilter',false);
profile.stop('TxConstructor',timer);
txCleanup = onCleanup(@() releaseSafely(tx, 'TX'));
burstOptions = {};
if ~streaming, burstOptions = {'NumFramesInBurst',2}; end
timer = tic;
rx = sdrrx('Pluto', 'RadioID', char(radio.RadioID), ...
    'CenterFrequency', radio.CenterFrequencyHz, ...
    'BasebandSampleRate', deviceRadio.SampleRateHz, 'GainSource', char(rxGainSource), ...
    'UseCustomFilter',false, ...
    'OutputDataType', 'double', ...
    'SamplesPerFrame', deviceRadio.CaptureSamples, ...
    'EnableBurstMode', ~streaming, burstOptions{:});
profile.stop('RxConstructor',timer);
rxCleanup = onCleanup(@() releaseSafely(rx, 'RX'));
if rxGainSource == "Manual"
    rx.Gain = radio.RxGainDb;
end

% Capture applied settings and identity before starting repeated transmission.
timer = tic;
meta.TxInfo = info(tx);
profile.stop('TxInfoInitialization',timer);
timer = tic;
meta.RxInfo = info(rx);
profile.stop('RxInfoInitialization',timer);
meta.RxFramesPerBurst = 2;
meta.Backend = options.Backend;
if streaming, meta.RxFramesPerBurst = 0; end
assert(isfield(meta.TxInfo, 'Gain') && isfinite(meta.TxInfo.Gain) && ...
    meta.TxInfo.Gain <= safeTxGainLimit && ...
    abs(meta.TxInfo.Gain-radio.TxGainDb) <= 0.25, ...
    'sdr:PlutoTxGainUnconfirmed', ...
    'Unable to confirm requested TX gain %.2f dB. Applied TX info: %s', ...
    radio.TxGainDb,jsonencode(meta.TxInfo));
assert(isfield(meta.TxInfo, 'BasebandSampleRate') && ...
    isfield(meta.RxInfo, 'BasebandSampleRate') && ...
    abs(meta.TxInfo.BasebandSampleRate - meta.RxInfo.BasebandSampleRate) <= 1 && ...
    abs(meta.TxInfo.BasebandSampleRate-deviceRadio.SampleRateHz)<=1, ...
    'sdr:PlutoRateMismatch', 'Applied TX and RX sample rates do not match.');
txTimer = tic;
if isLive
    drawnow;
end
if shouldStop(options.ShouldStop)
    release(tx);
    release(rx);
    iq = complex(zeros(0,1));
    meta.TxStopped = true;
    meta.AcceptedBlocks = 0;
    meta.StoppedBeforeTX = true;
    return;
end
if captureBackground
    % Keep LO, attenuation and RX gain fixed while removing baseband data.
    transmitRepeat(tx,complex(zeros(size(waveform))));
    [background,meta.BackgroundReadLog] = readContiguousBlock(rx,deviceRadio,[],profile);
    meta.BackgroundIQ = decimateIQ(background,oversampling,rxFilter);
    meta.TxInfoAfterRxInit = info(tx);
end
if ~streaming || cyclic
    timer = tic;
    transmitRepeat(tx, waveform);
    profile.stop('TxRepeatSubmission',timer);
end
meta.TxRepeatSubmissions = double(~streaming || cyclic);
meta.AcceptedBlocks = 0;
meta.WaveformUpdates = 0;
raw = complex(zeros(0,1));
meta.RxClippedFraction = 0;
meta.RxADCClippedFraction = 0;
if streaming
    [iq,raw,streamMeta] = streamBlocks(tx,rx,waveform,deviceRadio,options,profile);
    fields = fieldnames(streamMeta);
    for k = 1:numel(fields), meta.(fields{k}) = streamMeta.(fields{k}); end
elseif isLive
    liveTimer = tic;
    maxBlocks = min(100000,ceil(options.MaxSeconds*radio.SampleRateHz/radio.CaptureSamples)+1);
    logs = cell(1,maxBlocks);
    iq = complex(zeros(0,1));
    liveRadio = deviceRadio;
    while toc(liveTimer)<options.MaxSeconds && ~shouldStop(options.ShouldStop) ...
            && meta.AcceptedBlocks<maxBlocks
        timer = tic;
        [block,readLog] = readContiguousBlock(rx,liveRadio,options.ShouldStop,profile);
        profile.stop('RxCaptureIncludingFlush',timer);
        if isempty(block)
            break;
        end
        clipped = mean(abs(real(block))>=0.98 | abs(imag(block))>=0.98);
        assert(clipped<=1e-3,'sdr:PlutoClipping', ...
            'Live RX clipping exceeded 0.1%%; the radio session is being stopped.');
        meta.RxClippedFraction = max(meta.RxClippedFraction,clipped);
        meta.RxADCClippedFraction = max(meta.RxADCClippedFraction,hardRailFraction(block));
        raw = block;
        timer = tic;
        block = decimateIQ(block,oversampling,rxFilter);
        profile.stop('RxResampling',timer);
        meta.AcceptedBlocks = meta.AcceptedBlocks+1;
        logs{meta.AcceptedBlocks} = readLog;
        blockMeta = struct('Block',meta.AcceptedBlocks,'ElapsedSeconds',toc(liveTimer), ...
            'ReadLog',readLog,'ClippedFraction',clipped, ...
            'RMS',sqrt(mean(abs(block).^2)),'Peak',max(abs(block)));
        timer = tic;
        options.OnBlock(block,blockMeta);
        profile.stop('OnBlockIncludingGUI',timer);
        iq = block;
        liveRadio.FlushFrames = 0;
        if ~isempty(options.NextWaveform) && toc(liveTimer)<options.MaxSeconds ...
                && ~shouldStop(options.ShouldStop)
            next = options.NextWaveform();
            if isempty(next)
                break;
            end
            % Stop the old repeat and discard RX buffers across the slot change.
            timer = tic;
            [next,txLevel] = prepareNextWaveform(next,oversampling,radio, ...
                options.ReferenceRMSAmplitude);
            meta.LastTxNormalization = txLevel;
            profile.stop('TxWaveformPreparation',timer);
            timer = tic;
            release(tx);
            profile.stop('TxSlotRelease',timer);
            timer = tic;
            release(rx);
            profile.stop('RxSlotRelease',timer);
            if shouldStop(options.ShouldStop) || toc(liveTimer)>=options.MaxSeconds
                break;
            end
            timer = tic;
            transmitRepeat(tx,next);
            profile.stop('TxRepeatSubmission',timer);
            meta.WaveformUpdates = meta.WaveformUpdates+1;
            liveRadio.FlushFrames = radio.FlushFrames;
        end
    end
    if meta.AcceptedBlocks>0
        meta.ReadLog = [logs{1:meta.AcceptedBlocks}];
    end
    meta.LiveSeconds = toc(liveTimer);
else
    [raw,meta.ReadLog] = readContiguousBlock(rx,deviceRadio,[],profile);
    meta.AcceptedBlocks = 1;
end
% Stop TX before postprocessing or returning control to the caller.
meta.RxInfoAtCaptureEnd = info(rx); % Snapshot only; AGC gain varies during reception.
timer = tic;
release(tx); % A normal-path stop failure must propagate, not become a warning.
profile.stop('TxFinalRelease',timer);
meta.TxStopped = true;
clear txCleanup;
meta.TxSessionSeconds = toc(txTimer);
timer = tic;
release(rx);
profile.stop('RxFinalRelease',timer);
clear rxCleanup;
if explicitBandwidth
    clear tx rx;
    meta.FilterReadbackAfterStop = sdr.plutoFilterBandwidth(radio,Apply=false);
end
if ~isLive
    iq = decimateIQ(raw,oversampling,rxFilter);
    meta.RxClippedFraction = mean(abs(real(raw))>=0.98 | abs(imag(raw))>=0.98);
    meta.RxADCClippedFraction = hardRailFraction(raw);
end
assert(all(isfinite(iq)), 'sdr:PlutoNonfiniteCapture', 'RX returned nonfinite samples.');
meta.ReadAttempts = numel(meta.ReadLog);
meta.ValidReadCount = sum([meta.ReadLog.Valid]);
meta.OverflowReadCount = sum([meta.ReadLog.Overflow]);
meta.RxPeakAmplitude = max([0;abs(iq)]);
meta.RxRMSAmplitude = sqrt(mean(abs(iq).^2));
meta.RawRxPeakAmplitude = max([0;abs(raw)]);
meta.RawRxRMSAmplitude = sqrt(mean(abs(raw).^2));
meta.CaptureDurationSeconds = numel(iq)/radio.SampleRateHz;
meta.FinishedUTC = datetime('now', 'TimeZone', 'UTC');
meta.Performance = profile.snapshot();
assert(meta.RxClippedFraction <= 1e-3, 'sdr:PlutoClipping', ...
    'More than 0.1%% of RX samples are near an ADC rail; reduce RX gain or TX level.');
end

function [waveform,txLevel] = prepareNextWaveform(waveform,factor,radio,referenceRMS)
validateattributes(waveform,{'numeric'},{'vector','finite','nonempty'});
assert(numel(waveform)>=2 && mod(numel(waveform),2)==0 && ...
    numel(waveform)*factor<=16777216,'sdr:PlutoInvalidWaveformSize', ...
    'Updated waveform must have an even length within the hardware buffer limit.');
waveform = double(waveform(:));
if factor>1
    waveform = sdr.resampleIQ(waveform,factor,1,Periodic=true);
end
peak = max(abs(waveform));
assert(peak>0,'sdr:PlutoZeroWaveform','Updated waveform must not be zero.');
[waveform,txLevel] = sdr.normalizePlutoTX(waveform,radio,Periodic=true, ...
    ReferenceRMSAmplitude=referenceRMS);
end

function fraction = hardRailFraction(raw)
% Pluto int16 samples contain sign-extended 12-bit codes, scaled by 2048.
fraction = mean(real(raw)>=2047/2048 | real(raw)<=-1 ...
    | imag(raw)>=2047/2048 | imag(raw)<=-1);
end

function iq = decimateIQ(raw,factor,coefficients)
iq = raw;
if factor>1
    iq = resample(raw,1,factor,coefficients);
end
end

function [iq,readLog] = readContiguousBlock(rx,radio,stopFcn,profile)
if nargin<3
    stopFcn = [];
end
iq = complex(zeros(0,1));
totalAttempts = radio.FlushFrames+radio.MaxReadAttempts;
readLog = repmat(struct('IsFlush',false,'Valid',false,'Overflow',false, ...
    'Samples',0),1,totalAttempts);
for attempt = 1:totalAttempts
    if shouldStop(stopFcn)
        readLog = readLog(1:attempt-1);
        return;
    end
    timer = tic;
    [block,valid,overflow] = rx();
    profile.stop('RxRead',timer);
    profile.count('RxReadCalls',1);
    profile.count('RxOverflowReads',double(overflow));
    profile.count('RxInvalidReads',double(~valid));
    isFlush = attempt <= radio.FlushFrames;
    readLog(attempt) = struct('IsFlush',isFlush,'Valid',logical(valid), ...
        'Overflow',logical(overflow),'Samples',numel(block));
    if ~isFlush && valid && ~overflow && numel(block)==radio.CaptureSamples
        iq = block(:);
        break;
    end
end

readLog = readLog(1:attempt);
assert(~isempty(iq), 'sdr:PlutoNoContiguousCapture', ...
    'No valid overflow-free RX block within read limit. ReadLog: %s',jsonencode(readLog));
end

function stopped = shouldStop(callback)
stopped = ~isempty(callback) && callback();
end

function range(value, lower, upper, name)
assert(isnumeric(value) && isreal(value) && isscalar(value) && ...
    isfinite(value) && value >= lower && value <= upper, ...
    'sdr:PlutoInvalidSetting', '%s must be finite and between %g and %g.', name, lower, upper);
end

function integerRange(value, lower, upper, name)
range(value, lower, upper, name);
assert(mod(value, 1) == 0, 'sdr:PlutoInvalidSetting', '%s must be an integer.', name);
end

function releaseSafely(object, label)
try
    release(object);
catch exception
    warning('sdr:PlutoReleaseFailed', '%s release failed: %s', label, exception.message);
end
end

function block = validateStreamBlock(block,radio)
validateattributes(block,{'double','single'},{'column','finite','nonempty'});
assert(numel(block)==radio.CaptureSamples && mod(numel(block),2)==0, ...
    'sdr:PlutoStreamBlockSize','TX/RX stream blocks must have a fixed matching size.');
assert(max(abs(block))<=radio.PeakAmplitude+eps,'sdr:PlutoStreamPeak', ...
    'Stream source must bound hardware IQ peak before submission.');
block = complex(real(double(block)),imag(double(block)));
end

function [iq,raw,meta] = streamBlocks(tx,rx,waveform,radio,options,profile)
% Keep both objects locked; flags describe observed losses, not continuity.
cyclic = options.Backend=="cyclic";
clock = tic;
limit = min(100000,ceil(options.MaxSeconds*radio.SampleRateHz/radio.CaptureSamples)+1);
logs = cell(1,limit);
meta.AcceptedBlocks = 0;
meta.WaveformUpdates = 0;
meta.TxUnderflowCount = 0;
meta.StartupUnderflowCount = 0;
meta.RxClippedFraction = 0;
meta.RxADCClippedFraction = 0;
meta.SubmittedSamples = 0;
meta.ReadCalls = 0;
iq = complex(zeros(0,1));
raw = iq;
for k = 1:limit
    if toc(clock)>=options.MaxSeconds || shouldStop(options.ShouldStop), break; end
    underflow = false;
    if ~cyclic
        waveform = validateStreamBlock(waveform,radio);
        timer = tic;
        underflow = tx(waveform);
        profile.stop('TxStreamSubmission',timer);
        meta.SubmittedSamples = meta.SubmittedSamples+numel(waveform);
    end
    meta.TxUnderflowCount = meta.TxUnderflowCount+double(underflow);
    if k==1, meta.StartupUnderflowCount = double(underflow); end
    timer = tic;
    [block,valid,overflow] = rx();
    readSeconds = profile.stop('RxStreamRead',timer);
    profile.count('RxReadCalls',1);
    profile.count('RxOverflowReads',double(overflow));
    profile.count('RxInvalidReads',double(~valid));
    if ~cyclic, profile.count('TxUnderflowCalls',double(underflow)); end
    log = struct('IsFlush',false,'Valid',logical(valid),'Overflow',logical(overflow), ...
        'Samples',numel(block),'Underflow',logical(underflow), ...
        'UnderflowAvailable',~cyclic,'ReadSeconds',readSeconds,'ElapsedSeconds',toc(clock));
    meta.ReadCalls = k;
    logs{k} = log;
    clipped = 0;
    if valid
        raw = block(:);
        clipped = mean(abs(real(raw))>=0.98 | abs(imag(raw))>=0.98);
        meta.RxClippedFraction = max(meta.RxClippedFraction,clipped);
        meta.RxADCClippedFraction = max(meta.RxADCClippedFraction,hardRailFraction(raw));
        assert(clipped<=1e-3,'sdr:PlutoClipping','Stream RX clipping exceeded 0.1%%.');
        iq = raw;
        meta.AcceptedBlocks = meta.AcceptedBlocks+1;
    else
        block = complex(zeros(0,1));
    end
    observedSamples = meta.SubmittedSamples;
    if cyclic, observedSamples = k*radio.CaptureSamples; end
    blockMeta = struct('Block',k,'ElapsedSeconds',toc(clock),'ReadLog',log, ...
        'ClippedFraction',clipped,'Discontinuity',logical(overflow || ~valid || underflow), ...
        'Underflow',logical(underflow),'SubmittedSamples',observedSamples);
    timer = tic;
    options.OnBlock(block(:),blockMeta);
    profile.stop('StreamProcessing',timer);
    if toc(clock)>=options.MaxSeconds || shouldStop(options.ShouldStop), break; end
    if ~cyclic
        waveform = options.NextWaveform();
        if isempty(waveform), break; end
    end
end
meta.ReadLog = [logs{1:meta.ReadCalls}];
meta.LiveSeconds = toc(clock);
meta.StreamContinuityProven = false;
meta.TxUnderflowAvailable = ~cyclic;
if cyclic
    meta.TxUnderflowCount = NaN;
    meta.StartupUnderflowCount = NaN;
end
meta.ValidSamples = sum([meta.ReadLog.Samples].*double([meta.ReadLog.Valid]));
meta.ExpectedSamples = meta.ReadCalls*radio.CaptureSamples;
meta.ValidIQDurationSeconds = meta.ValidSamples/radio.SampleRateHz;
meta.ServicedIQPerLiveSecond = meta.ValidIQDurationSeconds/meta.LiveSeconds;
% Exclude the first call explicitly; elapsed-time cuts can include startup.
warm = meta.ReadLog(2:end);
meta.WarmReadCalls = numel(warm);
meta.WarmOverflowReadCount = sum([warm.Overflow]);
meta.WarmInvalidReadCount = sum(~[warm.Valid]);
meta.WarmServiceSeconds = 0;
meta.WarmIQDurationSeconds = 0;
if ~isempty(warm)
    meta.WarmServiceSeconds = meta.LiveSeconds-meta.ReadLog(1).ElapsedSeconds;
    meta.WarmIQDurationSeconds = sum([warm.Samples].*double([warm.Valid]))/radio.SampleRateHz;
end
end
