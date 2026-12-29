function limits=muFastLimits(cfg)
%MUFASTLIMITS Explicit streaming limits; legacy diagnostics keep their budgets.
sdr.ofdm.muFastExchangeCaptureConfig(cfg);
enabled=false;
sdr.ofdm.muFastEmbeddedCSI(cfg);
assert(isscalar(string(cfg.MU.Precoder)) && any(string(cfg.MU.Precoder)==["zf","rzf"]), ...
    'sdr:ofdm:MUConfig','Select zf or rzf.');
validateattributes(cfg.MU.Alpha,{'numeric'},{'scalar','real','finite','nonnegative'});
if isfield(cfg.MU,'AlphaMode')
    mode=string(cfg.MU.AlphaMode);
    assert(isscalar(mode) && any(mode==["absolute","relative"]), ...
        'sdr:ofdm:MUAlphaMode','Select absolute or relative RZF alpha.');
end
if isfield(cfg.MU,'RankFallbackEnabled')
    validateattributes(cfg.MU.RankFallbackEnabled,{'logical'},{'scalar'});
end
sdr.ofdm.muFastRXClipping(cfg);
feedbackCopies=sdr.ofdm.muFastFeedbackCopies(cfg);
parallelSettings=sdr.ofdm.muFastParallelUEConfig(cfg);
validateattributes(cfg.MU.InitialMCS,{'double'},{'scalar','real','finite','integer','>=',0,'<=',5});
validateattributes(cfg.MU.AdaptMCS,{'logical'},{'scalar'});
if cfg.MU.AdaptMCS
    sdr.ofdm.recommendMCS(0,cfg.MU.InitialMCS,cfg.Adaptive);
end
txKernelBuffers=1; % Archived configurations without the field retain TX1.
if isfield(cfg.Fast,'TxKernelBuffers')
    maxTX=4;
    if sdr.ofdm.rsmaFDMAEnabled(cfg), maxTX=8; end
    validateattributes(cfg.Fast.TxKernelBuffers,{'double'},{'scalar','real','finite','integer','>=',1,'<=',maxTX});
    txKernelBuffers=cfg.Fast.TxKernelBuffers;
end
% Scheduling reserve grows with the kernel queue; not an RF latency bound.
minimumTXLeadSeconds=(txKernelBuffers+1)*cfg.Fast.BlockSamples/cfg.SampleRateHz;
validateattributes(cfg.Fast.TXLeadSeconds,{'double'},{'scalar','real','finite','>=',minimumTXLeadSeconds});
if isfield(cfg.Fast,'SerializedIO'), validateattributes(cfg.Fast.SerializedIO,{'logical'},{'scalar'}); end
if isfield(cfg.Fast,'Live')
    validateattributes(cfg.Fast.Live.Enabled,{'logical'},{'scalar'});
    enabled=cfg.Fast.Live.Enabled;
end
limits=struct('Enabled',enabled,'MaxCycles',3,'MaxSeconds',20, ...
    'MaxTXBlocks',20,'HistoryPackets',200,'StartupSeconds',10,'StopGraceSeconds',2, ...
    'NativeMaxSeconds',cfg.Fast.MaxSeconds,'TxKernelBuffers',txKernelBuffers, ...
    'MinimumTXLeadSeconds',minimumTXLeadSeconds);
limits.RXDrainBlocks=[];
if isfield(cfg.Fast,'RXDrainBlocks')
    count=cfg.Fast.RXDrainBlocks;
    assert(isa(count,'double') && isscalar(count) && isreal(count) && isfinite(count) ...
        && count==fix(count) && count>=1 && count<=8, ...
        'sdr:ofdm:MUFastRXDrain','RXDrainBlocks must be an integer from1 through8.');
    limits.RXDrainBlocks=count;
end
if enabled
    limits.MaxCycles=10000; limits.MaxSeconds=600; limits.MaxTXBlocks=100000;
    live=cfg.Fast.Live;
    if isfield(live,'DurationSeconds')
        validateattributes(live.DurationSeconds,{'double'},{'scalar','finite','>=',.1,'<=',600});
        assert(live.DurationSeconds==cfg.Fast.MaxSeconds,'sdr:ofdm:MUFastLive', ...
            'Live duration and exchange window must agree.');
    end
    validateattributes(live.HistoryPackets,{'double'},{'scalar','integer','>=',4,'<=',200});
    validateattributes(live.UpdateSeconds,{'double'},{'scalar','finite','>=',.1,'<=',2});
    limits.HistoryPackets=live.HistoryPackets;
    limits.NativeMaxSeconds=cfg.Fast.MaxSeconds+limits.StartupSeconds+limits.StopGraceSeconds;
    assert(sdr.ofdm.muFastRecoveryEnabled(cfg),'sdr:ofdm:MUFastLive','Live requires packet recovery.');
    minimumIntervalSeconds=.1;
    if isfield(cfg,'RSMA') && sdr.ofdm.muFastEmbeddedCSI(cfg) && feedbackCopies==1 ...
            && ~parallelSettings.Enabled && isfield(cfg.Fast,'ULArbitration') ...
            && cfg.Fast.ULArbitration.Enabled && cfg.Fast.ULArbitration.Mode=="host-permit-v1"
        % Embedded RSMA sends one DATA and one combined report per UE.
        % The next cycle still waits for the reports or the existing timeout.
        minimumIntervalSeconds=.05;
        limits.MaxCycles=ceil(limits.MaxSeconds/minimumIntervalSeconds)+1;
        if isfield(cfg.Fast,'IndependentBS')
            assert(isequal(cfg.Fast.IndependentBS,true) && cfg.NumDataSymbols==256 && ...
                cfg.RSMA.GroupPeriod==3 && cfg.Fast.DecodersPerUE==2 && ...
                cfg.Fast.TXLeadSeconds>=.06144 && ...
                cfg.Fast.CycleStartIntervalSeconds==.024576 && sdr.ofdm.rsmaFDMAEnabled(cfg), ...
                'sdr:ofdm:PipelineConfig','Invalid fast DATA clock.');
            continuous=isfield(cfg.Fast,'ContinuousUE') && isequal(cfg.Fast.ContinuousUE,true);
            [limits.MaxCycles,~,minimumIntervalSeconds]= ...
                sdr.ofdm.rsmaIndependentBudget(cfg.Fast.MaxSeconds,continuous);
        end
    elseif string(cfg.Mode)=="simulation" && isfield(cfg.Fast,'UseNativeMock') ...
            && isequal(cfg.Fast.UseNativeMock,true)
        minimumIntervalSeconds=.05; % Legacy MU cadence harness.
    end
    validateattributes(cfg.Fast.CycleStartIntervalSeconds,{'double'},{'scalar','finite','>=',minimumIntervalSeconds,'<=',60});
end
validateattributes(cfg.Fast.MaxCycles,{'double'},{'scalar','integer','>=',1,'<=',limits.MaxCycles});
validateattributes(cfg.Fast.MaxSeconds,{'double'},{'scalar','finite','>=',.05,'<=',limits.MaxSeconds});
validateattributes(cfg.Fast.MaxTXBlocks,{'double'},{'scalar','integer','>=',1,'<=',limits.MaxTXBlocks});
if feedbackCopies>1 || parallelSettings.Enabled
    assert(cfg.Fast.MaxTXBlocks>=6*feedbackCopies*cfg.Fast.MaxCycles, ...
        'sdr:ofdm:MUFastBudget','TX block budget must cover all feedback copies.');
end
validateattributes(cfg.Fast.Sequence,{'double'},{'scalar','integer','>=',0,'<=',32760});
if enabled
    assert(cfg.Fast.Sequence+2*(cfg.Fast.MaxCycles-1)<=32767, ...
        'sdr:ofdm:MUFastSequence','The live session would wrap its grant/ACK sequence range.');
end
end
