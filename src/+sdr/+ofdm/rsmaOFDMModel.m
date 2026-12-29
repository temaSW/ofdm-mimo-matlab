function output = rsmaOFDMModel(cfg)
%RSMAOFDMMODEL Offline two-UE multipath IQ experiment.
assert(isscalar(string(cfg.Mode)) && string(cfg.Mode)=="simulation", ...
    'sdr:ofdm:RSMAModelOnly','RSMA IQ model supports simulation only.');
layout=sdr.ofdm.rsmaFrameLayout(cfg); ref=layout.Reference; p=cfg.RSMA;
validateattributes(p.ChannelTaps,{'double'},{'finite','nonempty','size',[NaN 2 2]});
assert(size(p.ChannelTaps,1)<=cfg.CyclicPrefix+1,'sdr:ofdm:RSMAChannelLength', ...
    'Channel memory must fit the cyclic prefix.');
validateattributes(p.CFOHz,{'numeric'},{'real','finite','size',[1 2]});
validateattributes(p.DelaySamples,{'numeric'},{'integer','nonnegative','finite','size',[1 2]});
response=fftshift(fft(p.ChannelTaps,cfg.Nfft,1),1);
channel=response(ref.ActiveBins,:,:);
design=sdr.ofdm.rsmaDesign(channel,p);
txCfg=cfg;
if layout.Version==4
    if ~design.Transmit
        metrics=struct('CSISumSE',0,'CommonBER',[NaN NaN],'PrivateBER',[NaN NaN], ...
            'PrivateBERBeforeSIC',[NaN NaN],'CommonCRCValid',[false false], ...
            'PrivateCRCValid',[false false],'Valid',[false false], ...
            'Served',[false false],'UserBits',[0 0]);
        output=struct('design',design,'tx',[],'txIQ',[],'rxIQ',{{[],[]}}, ...
            'decoded',{{[],[]}},'metrics',metrics);
        return
    end
    txCfg.RSMA.MCS=design.MCS;
end
[wave,tx]=sdr.ofdm.rsmaDataTransmit(txCfg,design.Weights);
stream=RandStream('mt19937ar','Seed',mod(double(cfg.Seed)+1,2^32));
noise=reshape(p.NoiseVariance,1,[])+zeros(1,2);
rxIQ=cell(1,2); decoded=cell(1,2);
commonBER=[NaN NaN]; privateBER=commonBER; beforeBER=commonBER;
for u=1:2
    channelIQ=complex(zeros(size(wave,1),1));
    for antenna=1:2
        channelIQ=channelIQ+filter(p.ChannelTaps(:,u,antenna),1,wave(:,antenna));
    end
    iq=[zeros(p.DelaySamples(u),1);channelIQ;zeros(cfg.GuardSamples,1)];
    indices=(0:numel(iq)-1).';
    iq=iq.*exp(1j*2*pi*p.CFOHz(u)/cfg.SampleRateHz*indices);
    iq=iq+(randn(stream,size(iq))+1j*randn(stream,size(iq)))*sqrt(noise(u)/2)*tx.TxScale;
    rxIQ{u}=iq;
    decoded{u}=sdr.ofdm.rsmaDataReceive(iq,cfg,u);
    d=decoded{u};
    if ~isempty(d.SIC)
        if tx.ActiveStreams(1), commonBER(u)=mean(d.CommonBits~=tx.Reference{1}.Bits); end
        if ~isempty(d.PrivateBits)
            privateBER(u)=mean(d.PrivateBits~=tx.Reference{u+1}.Bits);
        end
        if tx.ActiveStreams(u+1) && layout.Version==1
            bits=sdr.ofdm.demodulate(d.SIC.PrivateBeforeSIC,p.ModulationOrders(u+1));
            if cfg.PayloadScrambling, bits=sdr.ofdm.scrambleBits(bits); end
            beforeBER(u)=mean(bits~=tx.Reference{u+1}.Bits);
        end
    end
end
metrics=struct('CSISumSE',design.Rates.SumSE,'CommonBER',commonBER, ...
    'PrivateBER',privateBER,'PrivateBERBeforeSIC',beforeBER, ...
    'CommonCRCValid',cellfun(@(d)d.CommonCRCValid,decoded), ...
    'PrivateCRCValid',cellfun(@(d)d.PrivateCRCValid,decoded), ...
    'Valid',cellfun(@(d)d.Valid,decoded));
if layout.Version==4
    metrics.Served=design.UserBits>0;
    metrics.UserBits=design.UserBits.*metrics.Valid;
end
output=struct('design',design,'tx',tx,'txIQ',wave,'rxIQ',{rxIQ}, ...
    'decoded',{decoded},'metrics',metrics);
end
