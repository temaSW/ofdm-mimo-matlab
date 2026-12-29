function [out,grid,rx,header] = rsmaDataReceive(iq,cfg,user,minSequence,qpc,trainingOnly,layout,confirmed)
%RSMADATARECEIVE Acquire one UE IQ frame and apply version-specific SIC.
% No transmitted symbols, precoder or channel truth enter this receiver.
% The third output carries the validated prefix to the DATA-only stage.
% The optional fourth output describes the prefix only, never payload CRC.
if nargout>3, header=struct('Reason',"NoHeader",'CFOHz',NaN); end
grid=[]; rx=[]; beginTick=[];
if nargin<8, confirmed=[]; end
if nargin<6, trainingOnly=false; end
if nargin<5, qpc=[]; end
if ~isempty(qpc), beginTick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
validateattributes(iq,{'double','single'},{'column','finite'});
validateattributes(user,{'numeric'},{'scalar','integer','>=',1,'<=',2});
if nargin<7, layout=sdr.ofdm.rsmaFrameLayout(cfg); end
ref=layout.Reference; p=cfg.RSMA; plans={};
validateattributes(p.Sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
validateattributes(p.SessionToken,{'uint32'},{'size',[1 4]});
out=struct('Valid',false,'HeaderValid',false,'CommonCRCValid',false, ...
    'PrivateCRCValid',false,'CommonBits',false(0,1),'PrivateBits',false(0,1), ...
    'UserCommonBits',false(0,1),'UserMessage',false(0,1), ...
    'ActiveStreams',false(1,3),'ModulationOrders',[],'EffectiveChannel',[],'DataLTF',[], ...
    'PhysicalCSI',[],'Sequence',NaN, ...
    'SIC',[],'CFOHz',NaN,'PilotPhaseRadians',[],'PilotSlopeRadiansPerCarrier',[], ...
    'UsablePilots',[],'DataTimingBackoff',layout.DataTimingBackoff, ...
    'NoiseVariance',NaN,'StartSample',NaN,'EndSample',NaN,'Failure',"No complete RSMA header.");
if nargout>3
    [found,header.LTF]=sdr.ofdm.receive(iq,layout.Control,[],confirmed);
else
    found=sdr.ofdm.receive(iq,layout.Control,[],confirmed);
end
if isempty(found.Frames), return; end
frame=found.Frames(1);
out.StartSample=frame.StartSample;
if nargout>3, header.CFOHz=frame.CFOHz; header.Reason="ShortHeader"; end
if numel(frame.Bits)<layout.HeaderBitCount, return; end
bits=frame.Bits(1:layout.HeaderBitCount);
if layout.PhysicalSymbols>0
    seq=unpack(bits(33:48));
    crc=sdr.ofdm.checkCRC16(bits);
    identity=crc && unpack(bits(1:16))==layout.Magic ...
        && unpack(bits(17:24))==layout.WireVersion && unpack(bits(25:28))==cfg.DeviceAddress ...
        && unpack(bits(29:32))==cfg.PeerAddress ...
        && isequal(uint32(unpack(reshape(bits(49:176),32,4))),p.SessionToken);
    valid=identity;
    if nargin>=4
        % Skip missed frames, but never accept an old or foreign grant.
        offset=seq-cfg.Fast.Sequence;
        valid=valid && offset>=0 && mod(offset,2)==0 && offset<2*cfg.Fast.MaxCycles && seq>=minSequence;
        if valid, p.Sequence=seq; end
    else
        valid=valid && seq==p.Sequence;
    end
    first=177;
else
    [packet,valid]=sdr.ofdm.decodeControl(bits(1:77));
    valid=valid && sdr.ofdm.checkCRC16(bits) && packet.Type==1 ...
        && packet.Sequence==p.Sequence && packet.SourceAddress==cfg.DeviceAddress ...
        && packet.DestinationAddress==cfg.PeerAddress ...
        && unpack(bits(78:93))==layout.Magic && unpack(bits(94:101))==layout.Version ...
        && isequal(uint32(unpack(reshape(bits(102:229),32,4))),p.SessionToken);
    first=230;
end
if ~valid
    if nargout>3
        header.Reason="Identity";
        if layout.PhysicalSymbols>0
            if ~crc, header.Reason="CRC";
            elseif identity, header.Reason="Sequence";
            end
        end
    end
    out.Failure="RSMA header identity/session/version/CRC mismatch."; return;
end
if nargout>3, header.Reason="Schedule"; end
active=logical(bits(first:first+2)).';
width=3+2*(layout.Version==4);
mcs=unpack(reshape(bits(first+3:first+2+3*width),width,3));
pos=first+3+3*width;
if layout.PhysicalSymbols>0
    ns=8+24*double(bits(pos));
    if ismember(layout.WireVersion,[9 10]) && ~bits(pos), ns=256; end
elseif layout.Version>=3
    ns=32*double(bits(pos));
else
    ns=unpack(bits(pos:pos+15));
end
if layout.Version==4
    if any(mcs(~active)~=0), out.Failure="Invalid disabled MCS field."; return; end
    t=sdr.ofdm.rsmaMCS32();
    orders=t.M(mcs+1); rates=t.R(mcs+1);
    out.MCS=mcs; out.MCS(~active)=-1;
else
    if any(mcs>5), out.Failure="Unsupported RSMA schedule."; return; end
    orders=[2 4 16 64 256 1024]; orders=orders(mcs+1);
end
if ~any(active) || ns~=cfg.NumDataSymbols
    out.Failure="Unsupported RSMA schedule."; return;
end
if layout.Version>=2
    if layout.Version~=4, rates=unpack(reshape(bits(end-45:end-16),10,3))/1024; end
    if any(rates==0), out.Failure="Invalid NR code rate."; return; end
    out.NRCodeRates=rates;
    plans=cell(1,3);
    for source=find(active)
        try
            plans{source}=sdr.ofdm.rsmaNRPlan(numel(ref.DataPositions)*ns,orders(source),rates(source));
        catch exception
            if ~strcmp(exception.identifier,'sdr:ofdm:RSMATBSize'), rethrow(exception); end
            out.Failure="Invalid NR transport block length."; return;
        end
    end
end
out.HeaderValid=true; out.ActiveStreams=active; out.ModulationOrders=orders; out.Sequence=p.Sequence;
out.StartSample=frame.StartSample;
out.EndSample=frame.StartSample+layout.FrameSamples-1;
if trainingOnly
    assert((cfg.Mode=="simulation" || sdr.ofdm.rsmaFDMAEnabled(cfg)) && layout.PhysicalSymbols==4,'sdr:ofdm:RSMAEarlyCSI', ...
        'Prefix reception requires embedded CSI and an enabled FDMA profile.');
    out.EndSample=frame.StartSample+layout.PrefixSamples-1;
end
if numel(iq)<out.EndSample
    if nargout>3, header.Reason="Incomplete"; end
    out.Failure="Incomplete RSMA DATA."; return;
end
if ~isempty(qpc)
    qpc.mark('HeaderEnd',p.Sequence);
    qpc.mark('DataRX',p.Sequence,user,0,0,beginTick);
end
% Estimate the residual from raw repeated symbols. Their lag is constant
% even when the FFT window wraps into the cyclic prefix.
offset=frame.StartSample-1+layout.HeaderSamples;
training=reshape(double(iq(offset+(1:layout.TrainingSymbols*ref.SymbolLength))), ...
    ref.SymbolLength,layout.TrainingSymbols);
pairs=2*find([true(1,layout.PhysicalSymbols/2) active]);
cross=sum(conj(training(layout.FFTRows,pairs-1)).*training(layout.FFTRows,pairs),'all');
lagSeconds=ref.SymbolLength/cfg.SampleRateHz;
residual=cross*exp(-1j*2*pi*frame.CFOHz*lagSeconds);
out.CFOHz=frame.CFOHz+angle(residual)/(2*pi*lagSeconds);
tones=sdr.ofdm.rsmaDataFFT(training,layout,cfg.SampleRateHz,out.CFOHz,offset);
if nargout>=2, grid=single(tones); end
if layout.PhysicalSymbols>0
    first=tones(:,[1 3]); second=tones(:,[2 4]);
    h=(first+second)./(2*ref.LongGrid(ref.ActiveBins));
    n=mean(abs(first-second).^2,'all')/2;
    if all(isfinite(h),'all') && any(abs(h(:))>eps) && isfinite(n)
        out.PhysicalCSI=struct('H',h,'Noise',max(realmin,n));
    end
    tones=tones(:,layout.PhysicalSymbols+1:end);
end
if nargout>3
    header.Reason="Accepted";
    if layout.PhysicalSymbols>0 && isempty(out.PhysicalCSI), header.Reason="PhysicalCSI"; end
end
rx=struct('Frame',out,'User',user,'Token',p.SessionToken,'WireVersion',layout.WireVersion, ...
    'StreamLTF',tones,'Plans',{plans});
if trainingOnly
    if ~isempty(qpc), qpc.mark('FFTEnd',p.Sequence); end
    out.Failure="Training only. Payload not decoded.";
    return
end
dataStart=frame.StartSample+layout.PrefixSamples;
payload=iq(dataStart:dataStart+layout.PayloadSamples-1);
[out,dataTones]=sdr.ofdm.rsmaDataPayload(payload,cfg,user,p.Sequence,layout,rx,qpc,true);
if nargout>=2, grid=[grid single(dataTones)]; end
end

function values=unpack(bits)
values=(2.^((size(bits,1)-1):-1:0))*double(bits);
end
