function [out,dataTones]=rsmaDataPayload(iq,cfg,user,seq,layout,rx,qpc,headerTraced)
%RSMADATAPAYLOAD Continue one validated prefix with only the DATA symbols.
% The owner and its local worker share a session and one request per slot.
if nargin<7, qpc=[]; end
traceJob=~isempty(qpc) && (nargin<8 || ~headerTraced);
if traceJob, beginTick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
out=rx.Frame; ref=layout.Reference; p=cfg.RSMA;
assert(out.HeaderValid && out.Sequence==seq && rx.User==user && ...
    isequal(rx.Token,p.SessionToken) && rx.WireVersion==layout.WireVersion && ...
    out.DataTimingBackoff==layout.DataTimingBackoff && isfinite(out.CFOHz) && ...
    iscolumn(iq) && numel(iq)==layout.PayloadSamples && all(isfinite(iq)), ...
    'sdr:ofdm:RSMAContinuation','DATA does not match the acquired prefix.');
p.Sequence=seq; cfg.RSMA.Sequence=seq;
active=out.ActiveStreams; orders=out.ModulationOrders;
plans=rx.Plans; tones=rx.StreamLTF;
out.EndSample=out.StartSample+layout.FrameSamples-1;
if traceJob
    qpc.mark('HeaderEnd',seq);
    qpc.mark('DataRX',seq,user,0,0,beginTick);
end
offset=out.StartSample-1+layout.PrefixSamples;
dataTones=sdr.ofdm.rsmaDataFFT(reshape(double(iq),ref.SymbolLength,[]), ...
    layout,cfg.SampleRateHz,out.CFOHz,offset);
if ~isempty(qpc), qpc.mark('FFTEnd',seq); end
effective=complex(zeros(numel(ref.ActiveBins),3)); noise=[];
for source=find(active)
    pair=tones(:,2*source-1:2*source);
    effective(:,source)=mean(pair,2)./ref.LongGrid(ref.ActiveBins);
    noise=[noise;abs(pair(:,1)-pair(:,2)).^2/2]; %#ok<AGROW>
end
out.EffectiveChannel=effective; out.NoiseVariance=mean(noise);
out.DataLTF=sdr.ofdm.rsmaLTFMetrics(effective(ref.DataPositions,:),out.NoiseVariance,active,user);
if ~isempty(qpc), qpc.mark('LTFEnd',seq); end
enabled=find(active); owners=enabled(mod(0:numel(cfg.PilotCarriers)-1,numel(enabled))+1);
pilotGain=zeros(numel(owners),1);
for pilot=1:numel(owners), pilotGain(pilot)=effective(ref.PilotPositions(pilot),owners(pilot)); end
% A ZF-null pilot contains noise, not a phase reference for this UE.
pilotPower=abs(pilotGain).^2;
usable=pilotPower>max([25*out.NoiseVariance,max(pilotPower)*1e-6,realmin]);
out.UsablePilots=usable;
if ~any(usable), out.Failure="No usable RSMA pilot channel."; return; end
pilotCarriers=cfg.PilotCarriers(usable);
fitMatrix=[ones(nnz(usable),1) pilotCarriers(:)];
% Phase variance scales as noise / pilot power. Weak private pilots must not
% rotate a much stronger common stream before cancellation.
pilotWeight=abs(pilotGain(usable));
weightedFit=fitMatrix.*pilotWeight;
data=dataTones(ref.DataPositions,:);
% Fit all symbols at once, unwrapping only across pilots in each column.
ratios=dataTones(ref.PilotPositions(usable),:)./(pilotGain(usable).*ref.Pilots(usable,:));
if nnz(usable)>=2
    angles=unwrap(angle(ratios),[],1);
    fit=weightedFit\(angles.*pilotWeight);
    phase=fit(1,:); slope=fit(2,:);
else
    phase=angle(ratios); slope=zeros(1,cfg.NumDataSymbols);
end
data=data.*exp(-1j*(phase+ref.DataCarriers(:).*slope));
out.PilotPhaseRadians=phase; out.PilotSlopeRadiansPerCarrier=slope;
if ~isempty(qpc), qpc.mark('PilotsEnd',seq); end
own=user+1; other=4-user;
g=effective(ref.DataPositions,[1 own other]);
if layout.Version>=2
    out=sdr.ofdm.rsmaDecodeNRGrid(out,data,g,plans,own,cfg,qpc);
    if user==2 && isfield(cfg,'Fast') && isfield(cfg.Fast,'ProfileUE2SIC') && cfg.Fast.ProfileUE2SIC
        % DataLTF is retained in the compact reply and the local cycle log.
        out.DataLTF.SICWindows=sdr.ofdm.rsmaSICMetrics(out,g,plans,ratios, ...
            pilotCarriers,pilotGain(usable),owners(usable));
    end
else
    out.SIC=sdr.ofdm.rsmaReceive(data,g,orders([1 own]),active([1 own]));
    if active(1)
        out.CommonBits=decodeBits(out.SIC.CommonSymbols,orders(1),cfg);
        out.CommonCRCValid=checkPayload(out.CommonBits,1,p,layout);
    end
    if active(own)
        out.PrivateBits=decodeBits(out.SIC.PrivateSymbols,orders(own),cfg);
        out.PrivateCRCValid=checkPayload(out.PrivateBits,own,p,layout);
    end
end
if ~active(1) && ~active(own)
    out.Failure="UE has no common or private stream."; return;
end
% v1 still includes its trailing CRC16. NR has already removed the CRC.
tail=16*(layout.Version==1);
if out.CommonCRCValid
    sizes=[numel(out.CommonBits)-layout.PayloadIdentityBits-tail 0 0];
    if layout.WireVersion==10
        for u=find(active(2:3))
            sizes(u+1)=plans{u+1}.TransportBits-layout.PayloadIdentityBits;
        end
    end
    share=sdr.ofdm.rsmaCommonShares(sizes,layout.WireVersion==10);
    if any(share~=fix(share)), out.Failure="Invalid Common partition."; return; end
    first=layout.PayloadIdentityBits+(user-1)*share(1);
    out.UserCommonBits=out.CommonBits(first+(1:share(user)));
end
out.Valid=(~active(1) || out.CommonCRCValid) && (~active(own) || out.PrivateCRCValid);
if out.Valid
    out.UserMessage=out.UserCommonBits;
    if active(own)
        out.UserMessage=[out.UserMessage;out.PrivateBits(layout.PayloadIdentityBits+1:end-tail)];
    end
    out.Failure="";
elseif layout.Version>=2
    out.Failure="NR transport CRC or identity mismatch.";
else
    out.Failure="RSMA payload CRC/identity mismatch after symbol SIC.";
end
end

function bits=decodeBits(symbols,order,cfg)
bits=sdr.ofdm.demodulate(symbols,order);
if cfg.PayloadScrambling, bits=sdr.ofdm.scrambleBits(bits); end
end

function valid=checkPayload(bits,source,p,layout)
valid=numel(bits)>=layout.PayloadIdentityBits+16 && sdr.ofdm.checkCRC16(bits) ...
    && sdr.ofdm.rsmaPayloadIdentity(bits,source,p);
end
