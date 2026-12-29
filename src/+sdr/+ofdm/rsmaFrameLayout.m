function layout = rsmaFrameLayout(cfg)
%RSMAFRAMELAYOUT Shared versioned RSMA OFDM frame contract.
assert(~cfg.IQCalibration && ~cfg.CompensateIQ && cfg.TimingBackoff==0, ...
    'sdr:ofdm:RSMAFrameConfig','Use direct IQ and zero header timing backoff.');
validateattributes(cfg.NumDataSymbols,{'numeric'}, ...
    {'scalar','integer','>=',1,'<=',65535});
layout=struct('Magic',hex2dec('5253'),'Version',1,'HeaderBitCount',273, ...
    'TrainingSymbols',6,'PayloadIdentityBits',146);
adaptive=isfield(cfg.RSMA,'Goodput');
if adaptive || (isfield(cfg.RSMA,'NRCodeRates') && ~isempty(cfg.RSMA.NRCodeRates))
    live=isfield(cfg,'Fast') && cfg.Name=="ofdm_rsma_live" && cfg.Fast.Live.Enabled;
    assert(live || (string(cfg.Mode)=="simulation" && ~isfield(cfg,'Fast')), ...
        'sdr:ofdm:RSMANROffline','NR LDPC requires RSMA Live or the offline IQ model.');
    if adaptive
        long=isfield(cfg.RSMA.Goodput,'DataSymbols') && cfg.RSMA.Goodput.DataSymbols==256;
        assert(((~long && cfg.NumDataSymbols==32) || (long && cfg.NumDataSymbols==256)) ...
            && cfg.PayloadScrambling && ...
            (~long || (live && isfield(cfg.Fast,'PipelineDepth') && sdr.ofdm.rsmaFDMAEnabled(cfg))), ...
            'sdr:ofdm:RSMAAdaptive','Expected matching adaptive DATA length and scrambling.');
        layout.Version=4;
        layout.HeaderBitCount=264;
    else
        validateattributes(1024*cfg.RSMA.NRCodeRates,{'double'}, ...
            {'size',[1 3],'integer','positive','finite','<',1024});
        layout.Version=2;
        layout.HeaderBitCount=303;
        if live && cfg.NumDataSymbols==32
            % Compact only the symbol count, preserving all three 10-bit rates.
            layout.Version=3;
            layout.HeaderBitCount=288;
        end
    end
end
layout.Reference=sdr.ofdm.training(cfg);
% Receiver only. The control/header timing and frame length stay unchanged.
layout.DataTimingBackoff=cfg.CyclicPrefix/2;
if isfield(cfg.RSMA,'DataTimingBackoff')
    validateattributes(cfg.RSMA.DataTimingBackoff,{'double'}, ...
        {'scalar','real','finite','integer','>=',0,'<=',cfg.CyclicPrefix});
    layout.DataTimingBackoff=cfg.RSMA.DataTimingBackoff;
end
if adaptive
    assert(numel(layout.Reference.DataPositions)==48 && ...
        isequal(layout.Reference.DataPositions,cfg.RSMA.Goodput.DataPositions), ...
        'sdr:ofdm:RSMAAdaptive','Expected the calibrated 48 DATA positions.');
end
layout.Control=sdr.ofdm.controlConfig(cfg);
layout.Control.MaxFrames=1;
layout.PhysicalSymbols=0;
layout.WireVersion=layout.Version;
layout.TailSamples=cfg.GuardSamples;
if isfield(cfg,'Fast') && cfg.Name=="ofdm_rsma_live" && sdr.ofdm.muFastEmbeddedCSI(cfg)
    assert(ismember(cfg.NumDataSymbols,[8 32]) || (adaptive && long),'sdr:ofdm:RSMAFrameConfig', ...
        'Invalid embedded DATA length.');
    validateattributes([cfg.DeviceAddress cfg.PeerAddress],{'numeric'},{'size',[1 2],'integer','>=',0,'<=',15});
    layout.PhysicalSymbols=4;
    layout.TrainingSymbols=layout.TrainingSymbols+layout.PhysicalSymbols;
    layout.WireVersion=layout.Version+4;
    if adaptive && long
        policy=sdr.ofdm.rsmaPrivateProtection(cfg.RSMA.Goodput);
        layout.WireVersion=9+(~isempty(policy) && policy.BalanceCommon);
    end
    % One addressed RSMA header with one CRC. Preserve the full token.
    layout.HeaderBitCount=205+6*adaptive+30*ismember(layout.Version,[2 3]);
    layout.TailSamples=cfg.CyclicPrefix;
end
layout.Control.NumDataSymbols=max(layout.Control.NumDataSymbols, ...
    ceil(layout.HeaderBitCount/numel(layout.Reference.DataBins)));
headerRef=sdr.ofdm.training(layout.Control);
layout.HeaderSamples=headerRef.FrameLength;
if layout.PhysicalSymbols>0
    % Physical LTF starts with its own CP immediately after HEADER.
    layout.HeaderSamples=layout.HeaderSamples-layout.Control.GuardSamples;
end
n=layout.Reference.SymbolLength;
layout.PrefixSamples=layout.HeaderSamples+layout.TrainingSymbols*n;
layout.PayloadSamples=cfg.NumDataSymbols*n;
layout.FrameSamples=layout.PrefixSamples+layout.PayloadSamples+layout.TailSamples;
% Start inside the CP and wrap its samples to retain subcarrier phase.
backoff=layout.DataTimingBackoff;
layout.FFTRows=[cfg.CyclicPrefix+1:n-backoff cfg.CyclicPrefix-backoff+1:cfg.CyclicPrefix].';
% Pilots rotate only among enabled streams, so common-only and SDMA still track.
end
