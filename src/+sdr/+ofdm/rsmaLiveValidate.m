function rsmaLiveValidate(c)
%RSMALIVEVALIDATE Inert structural checks. Native profile validation runs in worker.
p=c.RSMA; f=c.Fast;
if isfield(f,'ContinuousUE')
    assert(isequal(f.ContinuousUE,true) && isfield(f,'IndependentBS') && ~f.RecordRSMAChannels, ...
        'sdr:ofdm:PipelineConfig','Continuous RX requires independent BS without channel dumps.');
    sdr.ofdm.rsmaDATAPacing(c);
    if isfield(f,'EarlyCSIOrder')
        validateattributes(f.EarlyCSIOrder,{'logical'},{'scalar'});
    end
    if isfield(f,'StartupIntervalsSeconds')
        v=f.StartupIntervalsSeconds;
        assert(isa(v,'double') && isreal(v) && isequal(size(v),[1 2]) && all(isfinite(v)) && ...
            v(1)<f.PacketTimeoutSeconds && v(1)>v(2) && v(2)>=f.CycleStartIntervalSeconds, ...
            'sdr:ofdm:DATAPacing','Expected decreasing DATA intervals for zero and one CSI pair.');
    end
elseif isfield(f,'DATAPacing') || isfield(f,'StartupIntervalsSeconds') || isfield(f,'EarlyCSIOrder')
    error('sdr:ofdm:DATAPacing','DATA pacing requires continuous RX.');
end
if isfield(f,'MockIQ')
    assert(isequal(f.MockIQ,true) && c.Mode=="simulation" && f.UseNativeMock && ...
        isfield(f,'ContinuousUE') && f.MaxSeconds<=5,'sdr:ofdm:MockIQ','Mock IQ requires bounded simulation.');
end
period=.075;
if isfield(f,'IndependentBS')
    [cycles,blocks,period]=sdr.ofdm.rsmaIndependentBudget(f.MaxSeconds,isfield(f,'ContinuousUE'));
    assert(isequal(f.IndependentBS,true) && isfield(f,'DecodersPerUE') && ...
        c.SampleRateHz==1e6 && f.BlockSamples==4096 && isfield(p,'Goodput') && ...
        f.Live.HistoryPackets>=48 && f.TXLeadSeconds==.06144 && f.MaxCycles==cycles && ...
        f.MaxTXBlocks==blocks,'sdr:ofdm:PipelineConfig','Invalid independent BS profile.');
end
if isfield(p,'GroupPeriod') || isfield(f,'DecodersPerUE')
    assert(isfield(f,'DecodersPerUE') && isequal(f.DecodersPerUE,2) && ...
        isfield(p,'GroupPeriod') && isequal(p.GroupPeriod,3) && ...
        c.NumDataSymbols==256 && isfield(f,'PipelineDepth') && f.AsyncUEData && ...
        f.Live.HistoryPackets>=32 && f.PacketTimeoutSeconds==.45 && c.MU.MaxCSIAgeSeconds==.5, ...
        'sdr:ofdm:PipelineConfig','Grouped DATA requires the dual decoder DATA 256 profile.');
end
assert(~isfield(p,'PendingULSequences'),'sdr:ofdm:PipelineConfig','Internal decoder state in configuration.');
if isfield(f,'PipelineDepth')
    assert(isequal(f.PipelineDepth,3) && sdr.ofdm.rsmaFDMAEnabled(c) && f.CIR8LDPC ...
        && f.TxKernelBuffers==8 && f.CycleStartIntervalSeconds==period ...
        && f.ULArbitration.StrictRXContinuity && ~isfield(f,'ULWaveformSchedule') ...
        && (~isfield(f,'FDMADiagnostic') || ~f.FDMADiagnostic) ...
        && (c.Mode=="simulation" || endsWith(f.RuntimeRoot,"mu_runtime_fdma_async")), ...
        'sdr:ofdm:PipelineConfig','Expected TX8 CIR8 FDMA with the configured DATA period.');
end
if isfield(f,'AsyncUEData')
    validateattributes(f.AsyncUEData,{'logical'},{'scalar'});
    assert(~f.AsyncUEData || (isfield(f,'PipelineDepth') && c.NumDataSymbols==256), ...
        'sdr:ofdm:PipelineConfig','Async UE decoding requires pipelined DATA 256.');
end
if isfield(f,'ShortPipelineRX')
    validateattributes(f.ShortPipelineRX,{'logical'},{'scalar'});
    assert(~f.ShortPipelineRX || isfield(f,'PipelineDepth'), ...
        'sdr:ofdm:PipelineConfig','Short RX batches require the FDMA pipeline.');
end
if isfield(f,'ProfileRSMAQPC')
    validateattributes(f.ProfileRSMAQPC,{'logical'},{'scalar'});
    assert(~f.ProfileRSMAQPC || sdr.ofdm.muFastEmbeddedCSI(c), ...
        'sdr:ofdm:RSMAQPC','Profiling requires embedded CSI.');
end
if isfield(f,'ProfileUE1Prefix')
    validateattributes(f.ProfileUE1Prefix,{'logical'},{'scalar'});
    assert(~f.ProfileUE1Prefix || (isfield(f,'ContinuousUE') && ...
        isfield(f,'ProfileRSMAQPC') && f.ProfileRSMAQPC && ...
        (~isfield(f,'PreambleDetector') || string(f.PreambleDetector)=="stf")), ...
        'sdr:ofdm:PrefixTrace','UE1 prefix profiling requires continuous STF acquisition and QPC.');
end
if isfield(f,'ProfileUE2SIC')
    validateattributes(f.ProfileUE2SIC,{'logical'},{'scalar'});
    assert(~f.ProfileUE2SIC || (isfield(f,'ContinuousUE') && c.NumDataSymbols==256 && ...
        isfield(f,'ProfileRSMAQPC') && f.ProfileRSMAQPC), ...
        'sdr:ofdm:SICTrace','UE2 SIC profiling requires ContinuousUE DATA 256 and QPC.');
end
if isfield(f,'ProfileUE1LDPC')
    validateattributes(f.ProfileUE1LDPC,{'logical'},{'scalar'});
    assert(~f.ProfileUE1LDPC || (isfield(f,'ProfileRSMAQPC') && f.ProfileRSMAQPC ...
        && sdr.ofdm.rsmaFDMAEnabled(c)),'sdr:ofdm:RSMAQPC','UE1 LDPC profiling requires FDMA with QPC.');
end
if isfield(f,'RingFDMAUL')
    validateattributes(f.RingFDMAUL,{'logical'},{'scalar'});
    assert(~f.RingFDMAUL || (sdr.ofdm.rsmaFDMAEnabled(c) && f.BlockSamples==4096 ...
        && c.SampleRateHz==1e6 && isfield(f,'ProfileRSMAQPC') && f.ProfileRSMAQPC ...
        && ~(isfield(f,'CaptureFDMAUL') && f.CaptureFDMAUL)), ...
        'sdr:ofdm:FDMACapture','Ring capture requires FDMA, QPC and no continuous capture.');
end
if isfield(f,'CaptureFDMAUL')
    validateattributes(f.CaptureFDMAUL,{'logical'},{'scalar'});
    assert(~f.CaptureFDMAUL || (sdr.ofdm.rsmaFDMAEnabled(c) && f.MaxSeconds<=60 ...
        && isfield(f,'ProfileRSMAQPC') && f.ProfileRSMAQPC), ...
        'sdr:ofdm:FDMACapture','BS capture requires FDMA, QPC and at most 60 seconds.');
end
if isfield(f,'RecordRSMAChannels')
    validateattributes(f.RecordRSMAChannels,{'logical'},{'scalar'});
    assert(~f.RecordRSMAChannels || sdr.ofdm.muFastEmbeddedCSI(c), ...
        'sdr:ofdm:RSMAChannelLog','Channel logging requires embedded CSI.');
end
if ~isfield(p,'Goodput')
    validateattributes(p.ModulationOrders,{'double'},{'size',[1 3]});
    assert(all(ismember(p.ModulationOrders,[2 4 16 64 256 1024])),'sdr:ofdm:RSMAOrders','Invalid orders.');
else
    validateattributes(p.Goodput.TargetBLER,{'double'},{'scalar','finite','>=',.001,'<=',.1});
    validateattributes(p.Goodput.MarginDB,{'double'},{'size',[1 2],'real','finite','nonnegative'});
    if isfield(p.Goodput,'ZFLeakageFraction')
        validateattributes(p.Goodput.ZFLeakageFraction,{'double'}, ...
            {'size',[1 2],'real','finite','>=',0,'<=',1});
    end
    if isfield(p.Goodput,'MaxPrivateMCS')
        validateattributes(p.Goodput.MaxPrivateMCS,{'double'},{'scalar','integer','>=',0,'<=',31});
    end
    if isfield(p.Goodput,'MaxModulationOrder')
        validateattributes(p.Goodput.MaxModulationOrder,{'double'},{'scalar','real','finite','integer'});
        mustBeMember(p.Goodput.MaxModulationOrder,sdr.ofdm.rsmaMCS32().M);
    end
    assert(isempty(p.PowerFractions) && isempty(p.NRCodeRates) && isempty(p.ModulationOrders), ...
        'sdr:ofdm:RSMAAdaptive','Adaptive mode does not take manual stream overrides.');
end
if ~isempty(p.PowerFractions)
    validateattributes(p.PowerFractions,{'double'},{'size',[1 3],'finite','real','nonnegative'});
    assert(abs(sum(p.PowerFractions)-1)<1e-12,'sdr:ofdm:RSMAPower','Fractions must sum to one.');
end
assert(any(c.Mode==["simulation","pluto"]) && c.Name=="ofdm_rsma_live" ...
    && f.Live.Enabled && f.MaxSeconds<=600 && f.MaxSeconds==f.Live.DurationSeconds && f.FeedbackCopies==1 ...
    && f.GrantTagVersion==1 && ~c.MU.AdaptMCS && c.MU.Precoder=="zf" ...
    && isfinite(c.MU.MaxCSIAgeSeconds) && c.MU.MaxCSIAgeSeconds>0 ...
    && any(c.NumDataSymbols==[8 32 256]) && numel(c.ActiveCarriers)==52 && c.MU.CSIQuantizationBits==8 ...
    && f.ULArbitration.Enabled && f.ULArbitration.Mode=="host-permit-v1" ...
    && ~f.Diagnostic.Enabled && ~f.ProfilePHY && ~sdr.ofdm.muFastIOProfileConfig(c).Enabled ...
    && sdr.ofdm.muFastDeploymentConfig(c).Transport~="radio", ...
    'sdr:ofdm:RSMALive','Expected bounded RSMA three-owner profile.');
if c.Mode=="pluto"
    assert(~f.UseNativeMock && isfield(f,'RuntimeRoot') && isfolder(f.RuntimeRoot) && ~any(p.DropUL,'all') && ~any(p.CorruptDATA), ...
        'sdr:ofdm:RSMARuntime','Use explicit runtime and disable model impairments.');
end
c.Mode="simulation"; sdr.ofdm.muFastOwnerProfiles(c);
layout=sdr.ofdm.rsmaFrameLayout(c);
blocks=1+5*ismember(layout.WireVersion,[9 10]);
assert(ceil(layout.FrameSamples/f.BlockSamples)==blocks,'sdr:ofdm:RSMALive','Unexpected DATA block count.');
if layout.Version==4
    t=sdr.ofdm.rsmaGoodputTable(p.Goodput);
    sdr.ofdm.rsmaPrivateProtection(p.Goodput);
    for k=1:32
        sdr.ofdm.rsmaNRPlan(48*c.NumDataSymbols,t.M(k),t.R(k));
    end
elseif layout.Version>=2
    active=true(1,3);
    if ~isempty(p.PowerFractions), active=p.PowerFractions>0; end
    if sdr.ofdm.muFastEmbeddedCSI(c), active(1)=true; end % Common-only initial DATA.
    for source=find(active)
        sdr.ofdm.rsmaNRPlan(numel(layout.Reference.DataBins)*c.NumDataSymbols, ...
            p.ModulationOrders(source),p.NRCodeRates(source));
    end
end
end
