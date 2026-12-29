function [iq,hardware] = plutoCyclicCapture(waveform,radio,options)
%PLUTOCYCLICCAPTURE One finite RX window with hardware cyclic TX, one IIO owner.
% Simulation is the safe default; hardware FIR loading is explicit in radio.
arguments
    waveform (:,1) double {mustBeFinite,mustBeNonempty}
    radio (1,1) struct
    options.Mode (1,1) string {mustBeMember(options.Mode,["simulation","pluto"])} = "simulation"
    options.MaxSeconds (1,1) double {mustBePositive,mustBeFinite,mustBeLessThanOrEqual(options.MaxSeconds,10)} = 3
    options.KernelBuffers (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(options.KernelBuffers,64)} = 16
    options.ReferenceRMSAmplitude (1,1) double = NaN
end
plan = sdr.plutoRatePlan(radio);
factor = plan.HostOversamplingFactor;
count = radio.CaptureSamples*factor;
validateattributes(count,{'numeric'},{'scalar','integer','even','>=',8192,'<=',1048576});
assert(count*options.KernelBuffers<=2^24,'sdr:CyclicStorage','Finite RX kernel storage exceeds 2^24 samples.');
if options.Mode=="pluto"
    assert(startsWith(string(radio.RadioID),"sn:"),'sdr:NativeSerial', ...
        'Native cyclic hardware capture requires an explicit Pluto serial.');
end
assert(mod(numel(waveform),2)==0 && numel(waveform)*factor<=2^24, ...
    'sdr:CyclicPeriod','Cyclic TX period must have an even bounded size.');
txFilter = 1; rxFilter = 1;
if factor>1
    [waveform,txFilter] = sdr.resampleIQ(waveform,factor,1,Periodic=true);
    [~,rxFilter] = sdr.resampleIQ(zeros(64*factor,1),1,factor);
end
peak = max(abs(waveform));
assert(peak>0,'sdr:CyclicPeriod','Cyclic TX period must not be zero.');
[waveform,txLevel] = sdr.normalizePlutoTX(waveform,radio,Periodic=true, ...
    ReferenceRMSAmplitude=options.ReferenceRMSAmplitude);
build = sdr.buildNativeTransport();
previousPath = getenv('PATH'); restorePath = onCleanup(@()setenv('PATH',previousPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(previousPath)],string(pathsep))));
native = struct('BlockSamples',count,'SampleRateHz',plan.HardwareSampleRateHz, ...
    'PeakAmplitude',radio.PeakAmplitude,'MaxSeconds',options.MaxSeconds, ...
    'RxCapacity',1,'TxCapacity',1,'Mock',double(options.Mode=="simulation"), ...
    'Direction','both','URI','','Serial',char(erase(string(radio.RadioID),'sn:')), ...
    'Connection',char(radio.Connection),'CenterFrequencyHz',radio.CenterFrequencyHz, ...
    'TxGainDb',radio.TxGainDb,'RxGainDb',radio.RxGainDb, ...
    'RxGainSource',char(plan.RxGainSource),'RFBandwidthHz',plan.RFBandwidthHz, ...
    'RxBlockLimit',1,'RxKernelBuffers',options.KernelBuffers);
if plan.HardwareFIREnabled
    fir = sdr.plutoFIR(plan.OversamplingFactor);
    native.FIRConfig = fir.Config; native.FIRFactor = fir.Factor;
end
cleanup = onCleanup(@stopSafely);
sdr.nativeTransport('startCyclic',native,waveform);
clock = tic; raw = complex(zeros(0,1)); block = struct();
while toc(clock)<options.MaxSeconds
    [raw,block] = sdr.nativeTransport('read');
    if ~isempty(raw), break; end
    status = sdr.nativeTransport('stats');
    if ~isempty(status.Error) || ~status.Running, break; end
    pause(0.002);
end
hardware = sdr.nativeTransport('stop'); clear cleanup;
hardware.TxStopped = true;
hardware.HardwareUsed = options.Mode=="pluto";
hardware.Backend = "native-cyclic";
hardware.MeasurementKind = options.Mode;
hardware.Block = block;
hardware.Requested = radio;
hardware.NativeBuild = build;
hardware.LogicalSampleRateHz = radio.SampleRateHz;
hardware.HardwareSampleRateHz = plan.HardwareSampleRateHz;
hardware.HostTxFilter = txFilter; hardware.HostRxFilter = rxFilter;
hardware.RadioRatePlan = plan;
hardware.TxNormalization = txLevel;
hardware.TxPeakAmplitude = max(abs(waveform));
hardware.TxRMSAmplitude = sqrt(mean(abs(waveform).^2));
if plan.HardwareFIREnabled, hardware.HardwareFIRProfile = fir; end
hardware.CaptureDurationSeconds = numel(raw)/plan.HardwareSampleRateHz;
hardware.StreamContinuityProven = false;
hardware.PeriodUploadCount = hardware.PushedBlocks;
hardware.Note = "Finite RX window; repeated known TX payload, no new-data ACM/PER/goodput claim. Overflow at capture and Stop are separate.";
assert(isempty(hardware.Error),'sdr:CyclicTransport','Native cyclic capture failed: %s',hardware.Error);
assert(numel(raw)==count,'sdr:CyclicCapture','A complete finite RX block was not received.');
hardware.RxClippedFraction = mean(abs(real(raw))>=0.98 | abs(imag(raw))>=0.98);
hardware.RxADCClippedFraction = mean(real(raw)>=2047/2048 | real(raw)<=-1 ...
    | imag(raw)>=2047/2048 | imag(raw)<=-1);
if factor>1
    iq = resample(raw,1,factor,rxFilter);
else
    iq = raw;
end
clear restorePath;
end

function stopSafely()
try
    sdr.nativeTransport('stop');
catch exception
    if ~contains(exception.message,'Transport is not active')
        warning('sdr:CyclicStop','Cleanup: %s',exception.message);
    end
end
end
