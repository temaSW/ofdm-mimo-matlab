function report = muFastReadiness(cfg,options)
%MUFASTREADINESS Observe correct, fast CRC/PHY over a stable offline interval.
% Injected clocks/probes are for deterministic tests and marked in the report.
% A blocking toolbox call cannot be preempted; budgets are checked between calls.
arguments
    cfg (1,1) struct
    options.ProbeFcn = []
    options.NowFcn = []
    options.PauseFcn = []
end
settings = sdr.ofdm.muFastReadinessConfig();
if isfield(cfg,'Fast') && isfield(cfg.Fast,'Readiness')
    settings = cfg.Fast.Readiness;
end
validateSettings(settings);
computeGuard=sdr.ofdm.muFastComputeGuard(cfg); %#ok<NASGU>
callbacks = {options.ProbeFcn,options.NowFcn,options.PauseFcn};
for k=1:numel(callbacks)
    assert(isempty(callbacks{k}) || isa(callbacks{k},'function_handle'), ...
        'sdr:ofdm:MUFastReadinessOptions','Callbacks must be empty or function handles.');
end
priorRng = rng;
restoreRng = onCleanup(@()rng(priorRng));
clock = tic;
nowFcn = @()toc(clock); pauseFcn = @pause;
if ~isempty(options.NowFcn), nowFcn = options.NowFcn; end
if ~isempty(options.PauseFcn), pauseFcn = options.PauseFcn; end
probeFcn = @()realProbe(cfg);
if ~isempty(options.ProbeFcn), probeFcn = options.ProbeFcn; end
epoch = nowFcn(); validateClock(epoch);
template = struct('Index',0,'StartSeconds',0,'EndSeconds',0, ...
    'CRCMaxSeconds',NaN,'PHYSeconds',NaN,'FullCycleSeconds',NaN, ...
    'MaxPushSeconds',NaN,'StreamedPilot',struct(),'Correct',false,'Good',false, ...
    'StableSeconds',0,'Consecutive',0,'Error',"");
rows = repmat(template,settings.MaxProbes,1);
report = struct('Ready',false,'Error',"",'ProcessID',feature('getpid'), ...
    'SessionToken',cfg.Fast.SessionToken,'Sequence',cfg.Fast.Sequence, ...
    'ElapsedSeconds',0,'StartedUTC',datetime('now','TimeZone','UTC'), ...
    'FinishedUTC',NaT('TimeZone','UTC'),'ReadyUTC',NaT('TimeZone','UTC'), ...
    'Thresholds',settings,'Configuration',cfg,'Probes',struct([]), ...
    'PHYSemantics','Streaming active pilot pushes plus BS CSI push; every push including prefix/idle/DATA/ACK is bounded separately. Two full rolling cycles precede stable probes; Live branches are retained.', ...
    'RollingWarmup',{{}}, ...
    'ACMWarmup',{{}}, ...
    'Injected',any(~cellfun(@isempty,callbacks)),'HardwareUsed',false);
consecutive = 0; stableStart = NaN; previous = epoch; count = 0;
if sdr.ofdm.muFastEmbeddedCSI(cfg)
    report.PHYSemantics='Embedded DATA/ACK bootstrap and MU pairs; every idle/prefix/DATA/ACK push is bounded. Physical CSI is checked for both UE; selected payload CRC and identity are checked. No separate sounding.';
end
report.DiagnosticLossSuppressedForProbe=isfield(cfg.Fast,'DiagnosticDropACK') ...
    && isfield(cfg.Fast.DiagnosticDropACK,'Enabled') && cfg.Fast.DiagnosticDropACK.Enabled;
if isempty(options.ProbeFcn)
    report.RollingWarmup=cell(1,2);
    try
        if isfield(cfg,'RSMA')
            warmCfg=cfg; warmCfg.Mode="simulation"; warmCfg.RSMA.DropUL(:)=false;
            warmCfg.RSMA.CorruptDATA(:)=false;
            cycles=1+sdr.ofdm.muFastEmbeddedCSI(warmCfg);
            % A two-cycle run exercises adaptive scheduling only once. Warm
            % repeated CSI-to-DATA transitions before starting the RX queue.
            if sdr.ofdm.rsmaFDMAEnabled(warmCfg), cycles=8; end
            warmCfg.Fast.MaxCycles=max(warmCfg.Fast.MaxCycles,cycles);
            probe=sdr.ofdm.rsmaLiveModel(warmCfg,cycles);
            expectedCSI=cycles; expectedStatus=cycles-double(sdr.ofdm.rsmaFDMAEnabled(warmCfg));
            if isfield(warmCfg.RSMA,'GroupPeriod')
                expectedCSI=ceil(cycles/warmCfg.RSMA.GroupPeriod);
                expectedStatus=(expectedCSI-1)*warmCfg.RSMA.GroupPeriod;
                assert(all(probe.metrics.UserBits>0) && all(probe.metrics.NACK==0), ...
                    'sdr:ofdm:RSMAWarm','Grouped ACK warmup failed.');
            end
            assert(all(probe.metrics.Status==expectedStatus) && all(probe.metrics.CSI==expectedCSI), ...
                'sdr:ofdm:RSMAWarm','RSMA IQ loop failed before native startup.');
            if isfield(warmCfg.RSMA,'Goodput')
                % Each owner has a separate MATLAB process. The BS encodes
                % DATA and both UEs re-encode decoded Common blocks for SIC.
                report.RSMAMCSWarmup=sdr.ofdm.rsmaWarmAdaptiveNR(warmCfg,nowFcn,epoch,settings);
            end
        end
        if cfg.MU.AdaptMCS
            report.ACMWarmup=cell(1,6);
            for mcs=0:5
                assert(nowFcn()-epoch<settings.MaxSeconds,'sdr:ofdm:MUFastWarm','ACM warm exceeded time budget.');
                warmCfg=cfg; warmCfg.MU.InitialMCS=mcs;
                measured=sdr.ofdm.muFastWarmPHY(warmCfg);
                report.ACMWarmup{mcs+1}=struct('MCS',mcs,'Measured',measured);
                assert(measured.Correct,'sdr:ofdm:MUFastWarm', ...
                    'ACM model cycle failed for MCS%d, precoder %s, alpha %g (%s). Check precoder scaling.', ...
                    mcs,warmCfg.MU.Precoder,warmCfg.MU.Alpha,stringField(warmCfg.MU,'AlphaMode',"absolute"));
            end
        end
        for warm=1:2
            assert(nowFcn()-epoch<settings.MaxSeconds,'sdr:ofdm:MUFastWarm','Readiness warm exceeded time budget.');
            measured=sdr.ofdm.muFastWarmPHY(cfg);
            report.RollingWarmup{warm}=measured;
            assert(measured.Correct,'sdr:ofdm:MUFastWarm','Rolling model cycle did not close correctly.');
        end
        exchange=sdr.ofdm.muFastExchangeCaptureConfig(cfg);
        if exchange.Enabled
            report.ExchangeCaptureWarmup=cell(1,2);
            for user=1:2
                report.ExchangeCaptureWarmup{user}=sdr.ofdm.muFastWarmExchangeCapture(cfg,user);
            end
        end
    catch exception
        report.Error=string(exception.identifier)+": "+string(exception.message);
        report.ElapsedSeconds=nowFcn()-epoch;
        report.FinishedUTC=datetime('now','TimeZone','UTC');
        return;
    end
end
for index=1:settings.MaxProbes
    before = nowFcn(); validateClock(before);
    assert(before>=previous,'sdr:ofdm:MUFastReadinessClock','Clock moved backwards.');
    if before-epoch>=settings.MaxSeconds, break; end
    row = template; row.Index = index; row.StartSeconds = before-epoch;
    try
        measured = probeFcn();
        validateattributes(measured.CRCMaxSeconds,{'double'},{'scalar','real','finite','nonnegative'});
        validateattributes(measured.PHYSeconds,{'double'},{'scalar','real','finite','nonnegative'});
        validateattributes(measured.Correct,{'logical'},{'scalar'});
        row.CRCMaxSeconds = measured.CRCMaxSeconds;
        row.PHYSeconds = measured.PHYSeconds;
        row.Correct = measured.Correct;
        if isfield(measured,'FullCycleSeconds')
            validateattributes(measured.FullCycleSeconds,{'double'},{'scalar','real','finite','nonnegative'});
            row.FullCycleSeconds = measured.FullCycleSeconds;
        end
        if isfield(measured,'MaxPushSeconds')
            validateattributes(measured.MaxPushSeconds,{'double'},{'scalar','real','finite','nonnegative'});
            row.MaxPushSeconds = measured.MaxPushSeconds;
        end
        if isfield(measured,'StreamedPilot'), row.StreamedPilot=measured.StreamedPilot; end
    catch exception
        row.Correct = false;
        row.Error = string(exception.identifier)+": "+string(exception.message);
    end
    after = nowFcn(); validateClock(after);
    assert(after>=before,'sdr:ofdm:MUFastReadinessClock','Clock moved backwards.');
    row.EndSeconds = after-epoch;
    row.Good = row.Correct && row.CRCMaxSeconds<=settings.MaxCRCCallSeconds ...
        && row.PHYSeconds<=settings.MaxPHYSeconds && row.EndSeconds<=settings.MaxSeconds ...
        && (isnan(row.MaxPushSeconds) || row.MaxPushSeconds<=settings.MaxPHYSeconds);
    if row.Good
        if consecutive==0, stableStart = before; end
        consecutive = consecutive+1;
        row.StableSeconds = after-stableStart;
    else
        consecutive = 0; stableStart = NaN;
    end
    row.Consecutive = consecutive; count = count+1; rows(count) = row;
    previous = after;
    if row.Good && consecutive>=settings.MinConsecutive && row.StableSeconds>=settings.MinStableSeconds
        report.Ready = true; report.ReadyUTC = datetime('now','TimeZone','UTC'); break;
    end
    remaining = settings.MaxSeconds-(after-epoch);
    if remaining<=0, break; end
    pauseFcn(min(settings.GapSeconds,remaining));
end
finish = nowFcn(); validateClock(finish);
assert(finish>=previous,'sdr:ofdm:MUFastReadinessClock','Clock moved backwards.');
report.ElapsedSeconds = finish-epoch;
report.FinishedUTC = datetime('now','TimeZone','UTC');
report.Probes = rows(1:count);
if ~report.Ready
    report.Error = "CRC/PHY readiness did not reach the required stable window within its time/probe budget.";
end
end

function value=stringField(input,name,fallback)
value=fallback;
if isfield(input,name), value=string(input.(name)); end
end

function validateSettings(settings)
assert(isstruct(settings) && isscalar(settings),'sdr:ofdm:MUFastReadinessConfig','Readiness settings must be a scalar struct.');
validateattributes(settings.MaxSeconds,{'double'},{'scalar','real','finite','positive','<=',120});
validateattributes(settings.MaxProbes,{'double'},{'scalar','integer','>=',2,'<=',4096});
validateattributes(settings.MinStableSeconds,{'double'},{'scalar','real','finite','positive','<=',120});
validateattributes(settings.MinConsecutive,{'double'},{'scalar','integer','>=',2,'<=',settings.MaxProbes});
validateattributes(settings.GapSeconds,{'double'},{'scalar','real','finite','>=',0,'<=',1});
validateattributes(settings.MaxCRCCallSeconds,{'double'},{'scalar','real','finite','positive','<=',1});
validateattributes(settings.MaxPHYSeconds,{'double'},{'scalar','real','finite','positive','<=',1});
end

function validateClock(value)
validateattributes(value,{'double'},{'scalar','real','finite'});
end

function measured = realProbe(cfg)
% Exercise the same toolbox APIs and complete independent UE/ACK pipeline.
persistent messages words
if isempty(messages)
    lengths = [61 1933]; messages = cell(1,2); words = cell(1,2);
    for k=1:2
        bits = mod((0:lengths(k)-1).',7)<3;
        messages{k} = bits; words{k} = [bits;referenceCRC(bits)];
    end
end
settings = crcConfig(Polynomial=[16 12 5 0],InitialConditions=0, ...
    DirectMethod=false,ReflectInputBytes=false,ReflectChecksums=false, ...
    FinalXOR=0,ChecksumsPerFrame=1);
maximum = 0; correct = true;
for k=1:2
    bits = messages{k}; expected = words{k};
    timer = tic; actual = crcGenerate(bits,settings); elapsed = toc(timer);
    maximum = max(maximum,elapsed); correct = correct && isequal(actual,expected);
    timer = tic; [decoded,errorDetected] = crcDetect(expected,settings); elapsed = toc(timer);
    maximum = max(maximum,elapsed); correct = correct && ~any(errorDetected) && isequal(decoded,bits);
    bad = expected; bad(1) = ~bad(1);
    timer = tic; [~,errorDetected] = crcDetect(bad,settings); elapsed = toc(timer);
    maximum = max(maximum,elapsed); correct = correct && any(errorDetected);
end
timer=tic; phy=sdr.ofdm.muFastWarmPHY(cfg,Probe=true); cycleSeconds=toc(timer);
measured = struct('CRCMaxSeconds',maximum,'PHYSeconds',phy.CriticalSeconds, ...
    'FullCycleSeconds',cycleSeconds,'MaxPushSeconds',phy.MaxPushSeconds, ...
    'StreamedPilot',struct('Correct',phy.Correct,'Users',phy.PilotUsers,'CSIUsers',phy.CSIUsers, ...
        'PushSeconds',phy.PushSeconds{1},'CriticalSeconds',phy.PilotSeconds, ...
        'TotalSeconds',phy.PilotTotalSeconds,'MaxPushSeconds',phy.PilotMaxPushSeconds, ...
        'PrefixSamples',phy.PrefixSamples,'LiveEnabled',phy.LiveEnabled, ...
        'Protocol',phy.Protocol,'DownlinkKinds',phy.DownlinkKinds,'ACKUsers',phy.ACKUsers), ...
    'Correct',logical(correct && phy.Correct));
end

function bits = referenceCRC(message)
% Fixed CRC-16/XMODEM reference, independent from Communications Toolbox.
state = uint16(0); polynomial = uint16(hex2dec('1021'));
for k=1:numel(message)
    feedback = xor(bitget(state,16)~=0,message(k)); state = bitshift(state,1);
    if feedback, state = bitxor(state,polynomial); end
end
bits = false(16,1);
for k=1:16, bits(k) = bitget(state,17-k)~=0; end
end
