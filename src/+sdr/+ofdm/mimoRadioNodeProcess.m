function mimoRadioNodeProcess(jobDirectory)
%MIMORADIONODEPROCESS Finite two-RX DATA probe and IQ-derived SISO feedback.
% A coordinator explicitly supplies the mode, native profile and antenna setup.
result = struct('Error',"",'output',struct('HardwareUsed',false, ...
    'NativeStarted',false,'TxStopped',true,'NativeStatistics',struct(), ...
    'NativeBuild',struct(),'Decoded',struct(),'Feedback',struct(), ...
    'FeedbackEnqueued',0,'ReadBlocks',0,'RawIQ',complex(zeros(0,2)), ...
    'BlockIndices',zeros(0,1),'GoObserved',false,'PHYWarmupSeconds',0));
resources = containers.Map('KeyType','char','ValueType','any');
resources('Active') = false; resources('PreviousPath') = getenv('PATH');
cleanup = onCleanup(@()releaseResources(resources));
try
    saved = load(fullfile(jobDirectory,'config.mat'));
    required = {'Mode','native','phy','feedbackControl','feedbackPeak','repeatFB','runSeconds'};
    assert(all(isfield(saved,required)),'sdr:ofdm:RadioProbeConfig','Incomplete probe job.');
    mode = string(saved.Mode); native = saved.native; phy = saved.phy;
    assert(isscalar(mode) && any(mode==["simulation","pluto"]), ...
        'sdr:ofdm:RadioProbeMode','Select an explicit simulation or pluto mode.');
    assert(isfield(native,'Mock') && isa(native.Mock,'double') && isreal(native.Mock) ...
        && isscalar(native.Mock) && native.Mock==double(mode=="simulation"), ...
        'sdr:ofdm:RadioProbeMode','Mode and explicit native Mock disagree.');
    assert(native.BlockSamples==8192 && isequal(native.RxChannels(:),[1;2]) ...
        && isequal(native.TxChannels,1) && string(native.Direction)=="both", ...
        'sdr:ofdm:RadioProbeConfig','Receiver probe requires 8192 samples, RX1/RX2 and TX1.');
    validateattributes(native.MaxSeconds,{'double'},{'scalar','real','finite','positive','<=',5});
    validateattributes(native.SampleRateHz,{'double'},{'scalar','real','finite','positive'});
    validateattributes(native.RxCapacity,{'double'},{'scalar','real','integer','>=',1,'<=',64});
    validateattributes(native.TxCapacity,{'double'},{'scalar','real','integer','>=',1,'<=',16});
    validateattributes(native.PeakAmplitude,{'double'},{'vector','real','finite','positive','<=',0.8});
    validateattributes(saved.runSeconds,{'double'},{'scalar','real','finite','positive','<=',3});
    validateattributes(saved.feedbackPeak,{'double'},{'scalar','real','finite','positive','<=',0.8});
    validateattributes(saved.repeatFB,{'double'},{'scalar','real','integer','positive','<=',8});
    assert(saved.feedbackPeak<=min(native.PeakAmplitude), ...
        'sdr:ofdm:RadioProbeConfig','Feedback peak exceeds the configured TX guard.');
    sdr.ofdm.validateMIMOConfig(phy);
    control = saved.feedbackControl;
    assert(control.ModulationOrder==2 && ~control.IQCalibration && ~control.CompensateIQ, ...
        'sdr:ofdm:RadioProbeConfig','Feedback PHY must be explicit BPSK without image training.');
    controlRef = sdr.ofdm.training(control);
    controlBits = numel(controlRef.DataBins)*control.NumDataSymbols;
    assert(controlBits>=77 && controlRef.FrameLength<=native.BlockSamples, ...
        'sdr:ofdm:RadioProbeConfig','Feedback does not fit one native block.');
    if mode=="pluto"
        assert(strcmp(native.Connection,'antennas') && ~isempty(native.Serial), ...
            'sdr:ofdm:RadioProbeConfig','This probe requires explicit antenna mode and serial.');
    end
    warmClock = tic;
    warmModelPHY(phy,control,controlBits);
    result.output.PHYWarmupSeconds = toc(warmClock);
    build = sdr.buildNativeTransport(); result.output.NativeBuild = build;
    setenv('PATH',char(strjoin([build.RuntimeDirectories,string(resources('PreviousPath'))],string(pathsep))));
    capability = sdr.nativeTransport('capabilities');
    assert(capability.ChannelSchemaVersion==2 && capability.MaxChannelsPerDirection>=2, ...
        'sdr:ofdm:RadioProbeSchema','Loaded native MEX lacks the two-channel contract.');
    sdr.nativeTransport('start',native); resources('Active') = true;
    result.output.NativeStarted = true; result.output.HardwareUsed = mode=="pluto";
    result.output.TxStopped = false;
    sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'ready.mat'), ...
        struct('PID',feature('getpid'),'Serial',string(native.Serial),'HardwareUsed',mode=="pluto"));
    window = complex(zeros(0,2)); windowIndices = zeros(0,1);
    feedbackBlock = []; lastFeedback = -Inf;
    receivedAfterAttempt = 0; successful = false; clock = tic; goClock = [];
    while toc(clock)<native.MaxSeconds
        if isfile(fullfile(jobDirectory,'stop')), break; end
        if isempty(goClock) && isfile(fullfile(jobDirectory,'go'))
            goClock = tic; result.output.GoObserved = true;
            window = complex(zeros(0,2)); windowIndices = zeros(0,1);
            receivedAfterAttempt = 0;
        end
        if ~isempty(goClock) && toc(goClock)>=saved.runSeconds, break; end
        [iq,meta] = sdr.nativeTransport('read');
        if ~isempty(iq)
            result.output.ReadBlocks = result.output.ReadBlocks+1;
            assert(size(iq,2)==2 && size(iq,1)==native.BlockSamples, ...
                'sdr:ofdm:RadioProbeShape','Native RX block shape changed.');
            if ~isempty(goClock)
                if ~isempty(windowIndices) && meta.Index~=windowIndices(end)+1
                    window = complex(zeros(0,2)); windowIndices = zeros(0,1);
                    receivedAfterAttempt = 0;
                end
                window = [window;iq]; windowIndices(end+1,1) = meta.Index; %#ok<AGROW>
                if size(window,1)>4*native.BlockSamples
                    window = window(end-4*native.BlockSamples+1:end,:);
                    windowIndices = windowIndices(end-3:end);
                end
                receivedAfterAttempt = receivedAfterAttempt+1;
                if ~successful && receivedAfterAttempt>=4
                    decoded = sdr.ofdm.mimoReceive(window,phy);
                    receivedAfterAttempt = 0;
                    result.output.Decoded = decoded;
                    result.output.RawIQ = window; result.output.BlockIndices = windowIndices;
                    if decoded.HeaderValid
                        snr = min(decoded.PostEqualizationSINRdB);
                        if ~isfinite(snr), snr = -32; end
                        feedbackPacket = struct('Type',2,'Sequence',decoded.Header.Sequence, ...
                            'MCS',decoded.Header.MCS,'SNRdB',snr,'ACK',decoded.PayloadCRCValid);
                        feedbackPacket = sdr.ofdm.addressControl(feedbackPacket,phy);
                        encoded = sdr.ofdm.encodeControl(feedbackPacket);
                        wave = sdr.ofdm.transmit(control,[encoded;false(controlBits-numel(encoded),1)]);
                        feedbackRadio = phy.Radio;
                        feedbackRadio.PeakAmplitude = saved.feedbackPeak;
                        [wave,feedbackLevel] = sdr.normalizePlutoTX(wave,feedbackRadio);
                        result.output.FeedbackNormalization = feedbackLevel;
                        feedbackBlock = [wave;zeros(native.BlockSamples-numel(wave),1)];
                        successful = decoded.PayloadCRCValid;
                        result.output.Feedback = feedbackPacket;
                    end
                end
            end
        end
        % Reserve one submission for a later positive ACK after initial NACKs.
        feedbackLimit = saved.repeatFB-double(~successful);
        if ~isempty(feedbackBlock) && result.output.FeedbackEnqueued<feedbackLimit ...
                && toc(clock)-lastFeedback>=0.04
            if sdr.nativeTransport('enqueue',feedbackBlock)
                result.output.FeedbackEnqueued = result.output.FeedbackEnqueued+1;
                lastFeedback = toc(clock);
            end
        end
        status = sdr.nativeTransport('stats');
        assert(isempty(status.Error),'sdr:ofdm:RadioProbeNative','Native receiver failed: %s',status.Error);
        if ~status.Running, break; end
        if isempty(iq), pause(0.001); end
    end
    sdr.nativeTransport('quiesce');
    result.output.NativeStatistics = sdr.nativeTransport('stop');
    resources('Active') = false; result.output.TxStopped = true;
catch exception
    result.Error = string(getReport(exception,'extended','hyperlinks','off'));
    touchStop(jobDirectory);
    if resources('Active')
        try
            result.output.NativeStatistics = sdr.nativeTransport('stop');
        catch
            % A rejected MEX command already performs native shutdown.
        end
        resources('Active') = false; result.output.TxStopped = true;
    end
end
releaseResources(resources); clear cleanup;
sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'result.mat'),result);
end

function warmModelPHY(phy,control,controlBits)
% Compile complete receive paths using independent ideal model packets only.
% None of these decoded bits, channels or feedback packets enters the RF loop.
model = phy; model.Seed = 7349; model.Mode = "simulation";
model.TimingBackoff = 0;
model.MIMO.ChannelTaps = reshape(eye(2),1,2,2);
model.Simulation.SNRdB = Inf; model.Simulation.CFOHz = 0;
model.Simulation.DelaySamples = 0; model.Simulation.SampleClockOffsetPPM = 0;
model.Simulation.PhaseRadians = 0; model.Simulation.NumFrames = 1;
modelWave = sdr.ofdm.mimoTransmit(model,[],0);
modelIQ = sdr.ofdm.mimoImpair(modelWave,model);
warmDecoded = sdr.ofdm.mimoReceive(modelIQ,model);
assert(warmDecoded.PayloadCRCValid,'sdr:ofdm:RadioProbeWarmup','Model MIMO warmup failed.');
dummy = struct('Type',2,'Sequence',0,'MCS',1,'SNRdB',30,'ACK',false);
dummy = sdr.ofdm.addressControl(dummy,phy);
bits = sdr.ofdm.encodeControl(dummy);
control.Seed = 7351; control.Mode = "simulation";
control.Simulation = model.Simulation; control.Simulation.ChannelTaps = 1;
control.TimingBackoff = 0; control.MaxFrames = 1;
controlWave = sdr.ofdm.transmit(control,[bits;false(controlBits-numel(bits),1)]);
controlIQ = sdr.ofdm.impair(controlWave,control);
controlDecoded = sdr.ofdm.receive(controlIQ,control);
assert(~isempty(controlDecoded.Frames),'sdr:ofdm:RadioProbeWarmup','Model SISO warmup failed.');
[warmPacket,warmValid] = sdr.ofdm.decodeControl(controlDecoded.Frames(1).Bits);
assert(warmValid && warmPacket.Type==2 && ~warmPacket.ACK, ...
    'sdr:ofdm:RadioProbeWarmup','Model feedback warmup failed.');
end

function touchStop(directory)
fid = fopen(fullfile(directory,'stop'),'w');
if fid>=0, fclose(fid); end
end

function releaseResources(resources)
if resources('Active')
    try
        sdr.nativeTransport('stop');
    catch
        % Preserve the original failure if shutdown was already complete.
    end
    resources('Active') = false;
end
setenv('PATH',resources('PreviousPath'));
end
