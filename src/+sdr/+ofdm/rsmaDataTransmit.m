function [wave,meta] = rsmaDataTransmit(cfg,weights,userMessages,qpc)
%RSMADATATRANSMIT Three-stream OFDM IQ with independent effective LTFs.
% Optional input: two logical columns in a cell row, common prefix first.
if nargin<4, qpc=[]; end
if ~isempty(qpc), qpc.mark('DataBegin',cfg.RSMA.Sequence); end
layout=sdr.ofdm.rsmaFrameLayout(cfg); ref=layout.Reference; p=cfg.RSMA;
validateattributes(weights,{'double'},{'finite','size',[numel(ref.ActiveBins) 2 3]});
validateattributes(p.Sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
validateattributes(p.SessionToken,{'uint32'},{'size',[1 4]});
active=reshape(any(abs(weights)>0,[1 2]),1,3);
assert(any(active),'sdr:ofdm:RSMAStreams','At least one stream must be enabled.');
if layout.Version==4
    assert(isfield(p,'MCS'),'sdr:ofdm:RSMAMCS','Missing selected MCS indices.');
    validateattributes(p.MCS,{'double'},{'size',[1 3],'integer','>=',-1,'<=',31});
    assert(isequal(p.MCS>=0,active),'sdr:ofdm:RSMAMCS','MCS and stream activity disagree.');
    mcs=max(0,p.MCS); % Disabled streams have a zero wire field and a clear activity bit.
    indexWidth=5;
    t=sdr.ofdm.rsmaMCS32();
    p.ModulationOrders=t.M(mcs+1); p.NRCodeRates=t.R(mcs+1);
else
    validateattributes(p.ModulationOrders,{'numeric'},{'size',[1 3]});
    orders=[2 4 16 64 256 1024];
    indexWidth=3;
    [supported,mcs]=ismember(p.ModulationOrders,orders); mcs=mcs-1;
    assert(all(supported),'sdr:ofdm:RSMAOrders','Unsupported stream modulation.');
end
validateattributes(cfg.Radio.RMSAmplitude,{'numeric'},{'scalar','real','finite','positive','<=',.08});
maximumPeak=.2;
if string(cfg.Radio.Connection)=="antennas", maximumPeak=.4;
else
    assert(all(cfg.Radio.TxGainDb<=-40),'sdr:ofdm:RSMACableGain', ...
        'Direct cable requires TX gain <= -40 dB.');
end
validateattributes(cfg.Radio.PeakAmplitude,{'numeric'},{'scalar','real','finite','positive','<=',maximumPeak});
if layout.PhysicalSymbols>0
    header=[pack(layout.Magic,16);pack(layout.WireVersion,8);pack([cfg.DeviceAddress cfg.PeerAddress],4); ...
        pack(p.Sequence,16);pack(p.SessionToken,32);active(:);pack(mcs,indexWidth);cfg.NumDataSymbols==32];
else
    header=sdr.ofdm.encodeControl(struct('Type',1,'Sequence',p.Sequence,'MCS',1, ...
        'SNRdB',0,'ACK',false,'SourceAddress',cfg.DeviceAddress,'DestinationAddress',cfg.PeerAddress));
    header=[header;pack(layout.Magic,16);pack(layout.Version,8);pack(p.SessionToken,32); ...
        active(:);pack(mcs,indexWidth)];
    if layout.Version>=3
        header=[header;true]; % Long Live DATA, 32 symbols.
    else
        header=[header;pack(cfg.NumDataSymbols,16)];
    end
end
if ismember(layout.Version,[2 3]), header=[header;pack(1024*p.NRCodeRates,10)]; end
header=[header;sdr.ofdm.crc16(header)];
assert(numel(header)==layout.HeaderBitCount,'sdr:ofdm:RSMAHeader','Header layout mismatch.');
headerWave=sdr.ofdm.transmit(layout.Control,[header;false( ...
    numel(ref.DataBins)*layout.Control.NumDataSymbols-numel(header),1)]);
headerWave=headerWave(1:layout.HeaderSamples);
ns=cfg.NumDataSymbols;
grid=complex(zeros(cfg.Nfft,ns+6,3)); references=cell(1,3);
plans=cell(1,3); useful=zeros(1,3);
for source=find(active)
    count=log2(p.ModulationOrders(source))*numel(ref.DataBins)*ns;
    assert(count>=layout.PayloadIdentityBits+16,'sdr:ofdm:RSMAFrameConfig', ...
        'Each enabled stream must hold sequence, stream ID, session and CRC.');
    bodyLength=count-16;
    if layout.Version>=2
        plans{source}=sdr.ofdm.rsmaNRPlan(numel(ref.DataBins)*ns,p.ModulationOrders(source),p.NRCodeRates(source));
        bodyLength=plans{source}.TransportBits;
    end
    useful(source)=bodyLength-layout.PayloadIdentityBits;
end
share=sdr.ofdm.rsmaCommonShares(useful,layout.WireVersion==10);
assert(all(share==fix(share)),'sdr:ofdm:RSMACommonSize','Common payload must have integer shares.');
if nargin<3 || (nargin==4 && isempty(userMessages))
    userMessages=testMessages(cfg,active,useful,layout.PayloadIdentityBits,share(1));
end
assert(iscell(userMessages) && isequal(size(userMessages),[1 2]), ...
    'sdr:ofdm:RSMAMessage','Expected two user messages.');
for u=1:2
    validateattributes(userMessages{u},{'logical'},{'size',[share(u)+useful(u+1) 1]});
end
payload={[userMessages{1}(1:share(1));userMessages{2}(1:share(2))], ...
    userMessages{1}(share(1)+1:end),userMessages{2}(share(2)+1:end)};
for source=find(active)
    body=[pack(p.Sequence,16);pack(source-1,2);pack(p.SessionToken,32);payload{source}];
    if layout.Version>=2
        plan=plans{source};
        bits=body;
        if ~isempty(qpc), qpc.mark('EncodeBegin',p.Sequence,0,0,source); end
        symbols=reshape(sdr.ofdm.rsmaNREncode(bits,plan,cfg.PayloadScrambling),[],ns);
        if ~isempty(qpc), qpc.mark('EncodeEnd',p.Sequence,0,0,source); end
        references{source}=struct('Bits',bits,'Symbols',symbols,'Plan',plan);
    else
        bits=[body;sdr.ofdm.crc16(body)];
        symbols=reshape(sdr.ofdm.modulatePayload(bits,p.ModulationOrders(source),cfg),[],ns);
        references{source}=struct('Bits',bits,'Symbols',symbols);
    end
    grid(ref.ActiveBins,2*source-1:2*source,source)=repmat(ref.LongGrid(ref.ActiveBins),1,2);
    grid(ref.DataBins,7:end,source)=symbols;
end
enabled=find(active); pilotOwners=enabled(mod(0:numel(cfg.PilotCarriers)-1,numel(enabled))+1);
for pilot=1:numel(pilotOwners)
    grid(cfg.PilotCarriers(pilot)+cfg.Nfft/2+1,7:end,pilotOwners(pilot))=ref.Pilots(pilot,:);
end
txgrid=complex(zeros(cfg.Nfft,ns+6,2));
if ~isempty(qpc), qpc.mark('MapBegin',p.Sequence); end
txgrid(ref.ActiveBins,:,:)=sdr.ofdm.rsmaTransmit(grid(ref.ActiveBins,:,:),weights);
if layout.PhysicalSymbols>0
    physical=complex(zeros(cfg.Nfft,4,2));
    for antenna=1:2
        physical(ref.ActiveBins,2*antenna-1:2*antenna,antenna)=repmat(ref.LongGrid(ref.ActiveBins),1,2);
    end
    txgrid=cat(2,physical,txgrid);
end
time=ifft(ifftshift(txgrid,1),[],1)*sqrt(cfg.Nfft);
time=[time(end-cfg.CyclicPrefix+1:end,:,:);time];
wave=[[headerWave zeros(numel(headerWave),1)];reshape(time,[],2);zeros(layout.TailSamples,2)];
scale=min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(wave).^2,2))), ...
    cfg.Radio.PeakAmplitude/max(abs(wave(:))))*(1-8*eps);
wave=wave*scale;
meta=struct('Reference',{references},'Weights',weights,'ActiveStreams',active, ...
    'UserMessages',{userMessages},'CommonBitsPerUser',share(1),'UsefulBits',useful, ...
    'ModulationOrders',p.ModulationOrders,'HeaderBits',header,'Layout',layout, ...
    'PilotOwners',pilotOwners,'TxScale',scale,'FrameSamples',size(wave,1), ...
    'TxPeak',max(abs(wave(:))),'CombinedRMS',sqrt(mean(sum(abs(wave).^2,2))));
if layout.Version==4, meta.MCS=p.MCS; meta.NRCodeRates=p.NRCodeRates; end
if layout.WireVersion==10, meta.CommonBitsPerUser=share; end
end

function messages=testMessages(cfg,active,useful,identityBits,boundary)
% Keep the seeded payload positions of earlier IQ recordings, including
% the draws previously overwritten by the stream identity.
stream=RandStream('mt19937ar','Seed',mod(double(cfg.Seed)+double(cfg.RSMA.Sequence),2^32));
samples=repmat({false(0,1)},1,3);
for s=find(active)
    block=logical(randi(stream,[0 1],identityBits+useful(s),1));
    samples{s}=block(identityBits+1:end);
end
messages={[samples{1}(1:boundary);samples{2}],[samples{1}(boundary+1:end);samples{3}]};
end

function bits=pack(values,width)
bits=false(width,numel(values));
for k=1:width, bits(k,:)=bitget(uint32(values(:)),width-k+1)~=0; end
bits=bits(:);
end
