function c=rsmaFDMARadioConfig(opt)
%RSMAFDMARADIOCONFIG Inert antenna profile. No USB scan or RF startup.
arguments
    opt.DataSymbols (1,1) double {mustBeMember(opt.DataSymbols,[32 256])}=32
    opt.ProtectPrivate (1,1) logical=false
    opt.BalanceCommon (1,1) logical=false
    opt.AsyncUSB (1,1) logical=true
    opt.SeparateUSBCores (1,1) logical=false
    opt.TxKernelBuffers (1,1) double {mustBeMember(opt.TxKernelBuffers,[4 8])}=8
    opt.PipelineDepth (1,1) double {mustBeMember(opt.PipelineDepth,[1 3])}=1
    opt.AsyncUEData (1,1) logical=true
    opt.GroupedData (1,1) logical=false
    opt.IndependentBS (1,1) logical=false
    opt.ContinuousUE (1,1) logical=false
    opt.DurationSeconds (1,1) double=3
    opt.ComputeThreads (1,1) double {mustBeInteger,mustBeInRange(opt.ComputeThreads,1,64)}=2
    opt.UplinkFrequencyHz (1,1) double {mustBeReal}=2462e6
    opt.Mode (1,1) string {mustBeMember(opt.Mode,["simulation","pluto"])}="simulation"
    opt.RadioProfile=""
end
pairs=sdr.ofdm.rsmaFDMACarriers();
mustBeMember(opt.UplinkFrequencyHz,pairs(:,2));
base=sdr.ofdm.muFastThreeRadioConfig();
if opt.Mode=="pluto" && isstruct(opt.RadioProfile)
    % The lab menu has already resolved the radio roles and the runtime.
    base=opt.RadioProfile.cfg;
    root=string(opt.RadioProfile.Root);
elseif opt.Mode=="pluto"
    path=string(opt.RadioProfile);
    if path=="", path=string(getenv('SDR_FDMA_PROFILE')); end
    assert(strlength(path)>0 && isfile(path),'sdr:ofdm:FDMAProfile', ...
        'Set SDR_FDMA_PROFILE to the qualified three-radio MAT file before selecting RF.');
    [ok,info]=fileattrib(path);
    assert(ok,'sdr:ofdm:FDMAProfile','Cannot resolve the selected profile.');
    root=string(fileparts(info.Name));
    s=load(path,'cfg'); base=s.cfg;
end
% A permit covers two report blocks, K+2 idle pushes and the tail guard.
permitSeconds=((opt.TxKernelBuffers+4)*base.Fast.BlockSamples ...
    +base.Fast.ULArbitration.TailGuardSamples)/base.SampleRateHz;
c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(base, ...
    DurationSeconds=opt.DurationSeconds,CycleIntervalSeconds=max(.05,permitSeconds)));
c.Fast.RSMAFDMA=true;
if opt.DataSymbols==256
    assert(opt.PipelineDepth==3,'sdr:ofdm:PipelineConfig','Long DATA requires pipeline depth 3.');
    c.NumDataSymbols=256;
    c.Fast.AsyncUEData=opt.AsyncUEData;
    c.Fast.MaxTXBlocks=6*c.Fast.MaxCycles+4;
    c.RSMA.Goodput.DataSymbols=256;
    % Configurations saved without this field retain the DATA 32 curves.
    c.RSMA.Goodput.BLERSymbols=256;
    % Per-UE initial fraction of power leaking through a ZF null.
    % Remove this field to reproduce the original nominal-CSI search.
    c.RSMA.Goodput.ZFLeakageFraction=[1e-4 1e-4];
end
assert(~opt.BalanceCommon || opt.ProtectPrivate,'sdr:ofdm:PrivateProtection', ...
    'BalanceCommon requires ProtectPrivate for both BS and UEs.');
if opt.ProtectPrivate
    % Per-UE margin relative to MarginDB(2), then a QPSK ceiling and a
    % break-even test for carrying the remaining payload in Common.
    c.RSMA.Goodput.PrivateProtection=struct('ReliefDB',2,'ExtraDB',3, ...
        'LossWeight',2,'QPSKLossDB',3);
    if opt.BalanceCommon, c.RSMA.Goodput.PrivateProtection.BalanceCommon=true; end
end
if opt.PipelineDepth==3
    assert(opt.TxKernelBuffers==8 && opt.AsyncUSB,'sdr:ofdm:PipelineConfig','Expected async TX8.');
    c.Fast.PipelineDepth=3;
    c.Fast.CycleStartIntervalSeconds=.075;
    c.Fast.CIR8LDPC=true;
    c.Fast.Readiness.MaxSeconds=60;
end
c.Fast.SeparateUSBCores=opt.SeparateUSBCores;
if opt.GroupedData
    c.Fast.DecodersPerUE=2;
    c.RSMA.GroupPeriod=3;
    c.Fast.Live.HistoryPackets=32;
end
c.Fast.TxKernelBuffers=opt.TxKernelBuffers;
c.Fast.TXLeadSeconds=(opt.TxKernelBuffers+1)*c.Fast.BlockSamples/c.SampleRateHz;
if opt.IndependentBS
    assert(opt.GroupedData,'sdr:ofdm:PipelineConfig','Independent BS needs grouped DATA.');
    c.Fast.IndependentBS=true;
    [c.Fast.MaxCycles,c.Fast.MaxTXBlocks,c.Fast.CycleStartIntervalSeconds]= ...
        sdr.ofdm.rsmaIndependentBudget(opt.DurationSeconds,opt.ContinuousUE);
    % The preview and simulation must fit too. RF draws a fresh start and token.
    if c.Fast.Sequence+2*(c.Fast.MaxCycles-1)>32767
        c.Fast.Sequence=0;
        c.RSMA.Sequence=c.Fast.Sequence;
    end
    c.Fast.Live.HistoryPackets=48;
    % One complete DATA may still be queued ahead of the admitted frame.
    c.Fast.TXLeadSeconds=(opt.TxKernelBuffers+7)*c.Fast.BlockSamples/c.SampleRateHz;
end
if opt.ContinuousUE
    assert(opt.IndependentBS,'sdr:ofdm:PipelineConfig','Continuous RX needs independent BS.');
    c.Fast.ContinuousUE=true;
    c.Fast.DATAPacing=sdr.ofdm.rsmaDATAPacing(c);
    % Minimum DATA spacing with zero and one complete CSI pair.
    c.Fast.StartupIntervalsSeconds=[6 3]*c.Fast.CycleStartIntervalSeconds;
    c.Fast.EarlyCSIOrder=true;
end
% DATA 256 includes this limit in the joint power and MCS search.
c.RSMA.Goodput.MaxPrivateMCS=16;
c.Fast.ComputeThreads=opt.ComputeThreads;
c.Fast.ULArbitration.Transport="mapped";
c.Fast.ULArbitration.StrictRXContinuity=true;
c.Fast.ULArbitration.QualificationArtifact="";
c.MU.DownlinkFrequencyHz=pairs(pairs(:,2)==opt.UplinkFrequencyHz,1);
c.MU.UplinkFrequencyHz=opt.UplinkFrequencyHz;
c.Radio.CenterFrequencyHz=c.MU.DownlinkFrequencyHz;
c.Mode=opt.Mode;
if c.Mode=="pluto"
    c.Fast.RuntimeRoot=fullfile(root,'mu_runtime_libusb130');
    if opt.AsyncUSB
        c.Fast.RuntimeRoot=fullfile(root,'mu_runtime_fdma_async');
        assert(isfile(fullfile(c.Fast.RuntimeRoot,'fdma-backend.json')) && ...
            isfile(fullfile(c.Fast.RuntimeRoot,'MinGW64','libiio.dll')), ...
            'sdr:ofdm:FDMABackend','Missing qualified async USB runtime in %s.',c.Fast.RuntimeRoot);
    end
    assert(c.Radio.Connection=="antennas",'sdr:ofdm:FDMAProfile','Antenna profile required.');
end
sdr.ofdm.rsmaLiveValidate(c);
end
