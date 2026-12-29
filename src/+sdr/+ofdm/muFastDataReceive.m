function out = muFastDataReceive(iq,cfg,user,sequence,token,preamble)
%MUFASTDATARECEIVE Acquire one scalar UE DATA frame without other-user IQ.
% EVMPct is decision-directed; reference symbols never enter this receiver.
% Optional [present crop] belongs to this exact IQ window/configuration only.
% With EmbeddedCSI, sequence=[] discovers only configured session cycles.
if nargin<6, preamble=[]; end
validateattributes(iq,{'double','single'},{'column','finite'});
validateattributes(user,{'numeric'},{'scalar','integer','>=',1,'<=',2});
embedded = isfield(cfg,'Fast') && isfield(cfg.Fast,'EmbeddedCSI') && cfg.Fast.EmbeddedCSI;
acceptScheduledSequence = embedded && isempty(sequence);
if ~acceptScheduledSequence
    validateattributes(sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
end
validateattributes(token,{'uint32'},{'size',[1 4]});
ref = sdr.ofdm.training(cfg);
control = sdr.ofdm.controlConfig(cfg);
trainingSymbols = 4*double(embedded);
headerCount = 253;
control.NumDataSymbols = max(control.NumDataSymbols,ceil(headerCount/numel(ref.DataBins)));
control.MaxFrames = 1;
headerRef = sdr.ofdm.training(control);
out = struct('Valid',false,'HeaderValid',false,'PayloadCRCValid',false, ...
    'Selected',false,'Sequence',sequence,'MCS',1,'StartSample',NaN, ...
    'EndSample',NaN,'ConsumedSamples',0,'Bits',false(0,1), ...
    'Symbols',complex(zeros(0,1)),'EffectiveChannel',[],'InputPSD',[], ...
    'Channel',[],'CSIValid',false, ...
    'SINRdB',-Inf,'EVMPct',NaN,'DecisionDirectedEVM',true,'CFOHz',NaN, ...
    'HeaderCFOHz',NaN,'CFODeltaHz',0, ...
    'PilotPhaseRadians',[],'PilotPhaseSlopeRadiansPerCarrier',[], ...
    'TimingErrorSamples',[],'Failure',"No complete header.");
if numel(iq)<headerRef.FrameLength-cfg.GuardSamples, return; end
if isempty(preamble)
    [present,crop] = sdr.ofdm.muFastPreamblePresent(iq,cfg);
else
    present=preamble(1); crop=preamble(2);
end
if ~present, return; end
found = sdr.ofdm.receive(iq(crop:end),control);
if isempty(found.Frames), return; end
frame = found.Frames(1); frame.StartSample = frame.StartSample+crop-1;
out.ConsumedSamples = max(0,frame.StartSample+headerRef.FrameLength-1);
if numel(frame.Bits)<headerCount, return; end
headerBits = frame.Bits(1:headerCount);
[packet,valid] = sdr.ofdm.decodeControl(headerBits(1:77));
sequenceMatches = packet.Sequence==sequence;
if acceptScheduledSequence
    offset = double(packet.Sequence)-cfg.Fast.Sequence;
    sequenceMatches = offset>=0 && offset<=2*(cfg.Fast.MaxCycles-1) && mod(offset,2)==0;
end
if ~valid || ~sdr.ofdm.checkCRC16(headerBits) || packet.Type~=1 ...
        || ~sequenceMatches || packet.SourceAddress~=cfg.DeviceAddress ...
        || packet.DestinationAddress~=cfg.PeerAddress ...
        || unpack(headerBits(78:85))~=1+double(embedded) ...
        || ~isequal(uint32(unpack(reshape(headerBits(86:213),32,4))),token)
    out.Failure = "Header identity/session/CRC mismatch."; return;
end
selected = logical(headerBits(214:215)).';
mcs = unpack(reshape(headerBits(216:221),3,2));
ns = unpack(headerBits(222:237));
if ns~=cfg.NumDataSymbols || any(mcs>5) || ~any(selected)
    out.Failure = "Unsupported DATA schedule."; return;
end
sequence = packet.Sequence;
out.HeaderValid = true; out.StartSample = frame.StartSample; out.Sequence = sequence;
out.MCS=mcs(user); entries=sdr.ofdm.mcsTable(); order=entries.Order(out.MCS+1);
out.CFOHz = frame.CFOHz; out.Selected = selected(user);
out.HeaderCFOHz = frame.CFOHz;
out.EndSample = frame.StartSample+headerRef.FrameLength+(ns+4+trainingSymbols)*ref.SymbolLength+cfg.GuardSamples-1;
if numel(iq)<out.EndSample
    out.ConsumedSamples = max(0,frame.StartSample-1);
    out.Failure = "Incomplete DATA."; return;
end
out.ConsumedSamples = out.EndSample;
if ~embedded && ~selected(user), out.Failure = "UE was not selected."; return; end
backoff = 0;
if isfield(cfg,'MURadio') && isfield(cfg.MURadio,'ChannelTimingBackoff')
    backoff = cfg.MURadio.ChannelTimingBackoff;
end
validateattributes(backoff,{'numeric'},{'scalar','integer','>=',0,'<=',cfg.CyclicPrefix});
start = frame.StartSample+headerRef.FrameLength;
if start-backoff<1, return; end
indices = start-backoff+(0:(ns+4+trainingSymbols)*ref.SymbolLength-1).';
corrected = double(iq(indices)).*exp(-1j*2*pi*frame.CFOHz/cfg.SampleRateHz*(indices-1));
blocks = reshape(corrected,ref.SymbolLength,ns+4+trainingSymbols);
if embedded
    % The two physical-antenna LTF pairs share the same receiver CFO.
    % Each pair includes a CP, so repeated FFT windows are SymbolLength apart.
    physical=blocks(cfg.CyclicPrefix+1:end,1:4);
    cross=sum(conj(physical(:,1)).*physical(:,2))+sum(conj(physical(:,3)).*physical(:,4));
    out.CFODeltaHz=angle(cross)*cfg.SampleRateHz/(2*pi*ref.SymbolLength);
    out.CFOHz=frame.CFOHz+out.CFODeltaHz;
    corrected=double(iq(indices)).*exp(-1j*2*pi*out.CFOHz/cfg.SampleRateHz*(indices-1));
    blocks=reshape(corrected,ref.SymbolLength,ns+4+trainingSymbols);
end
if isfield(cfg,'Fast') && isfield(cfg.Fast,'Live') && cfg.Fast.Live.Enabled
    raw=reshape(double(iq(indices)),ref.SymbolLength,ns+4+trainingSymbols);
    rawSpectrum=fftshift(fft(raw(cfg.CyclicPrefix+1:end,5+trainingSymbols:end),[],1),1);
    out.InputPSD=abs(rawSpectrum).^2/(cfg.SampleRateHz*cfg.Nfft);
end
bins = fftshift(fft(blocks(cfg.CyclicPrefix+1:end,:),[],1),1)/sqrt(cfg.Nfft);
active = bins(ref.ActiveBins,:);
if embedded
    channel = complex(zeros(numel(ref.ActiveBins),2));
    for antenna = 1:2
        channel(:,antenna) = mean(active(:,2*antenna-1:2*antenna),2)./ref.LongGrid(ref.ActiveBins);
    end
    % Preserve the unknown common TX scale; these are relative channels.
    out.Channel = channel;
    out.CSIValid = all(isfinite(channel),'all') && any(abs(channel(:))>eps);
    active = active(:,5:end);
    if ~selected(user), out.Failure = "UE was not selected."; return; end
end
effective = complex(zeros(numel(ref.ActiveBins),2));
for source = 1:2
    effective(:,source) = mean(active(:,2*source-1:2*source),2)./ref.LongGrid(ref.ActiveBins);
end
desired = effective(ref.DataPositions,user);
symbols = active(ref.DataPositions,5:end)./(desired+(abs(desired)<eps)*eps);
pilots = user:2:numel(cfg.PilotCarriers);
phase = zeros(1,ns);
slope = zeros(1,ns);
pilotCarriers=cfg.PilotCarriers(pilots);
pilotFit=[ones(numel(pilots),1),pilotCarriers(:)];
dataCarriers=cfg.ActiveCarriers(ref.DataPositions);
for symbol = 1:ns
    positions = ref.PilotPositions(pilots);
    pilotEqualized = active(positions,symbol+4)./ ...
        (effective(positions,user)+(abs(effective(positions,user))<eps)*eps);
    ratio=pilotEqualized./ref.Pilots(pilots,symbol);
    fit=pilotFit\unwrap(angle(ratio));
    phase(symbol)=fit(1); slope(symbol)=fit(2);
    symbols(:,symbol)=symbols(:,symbol).*exp(-1j*(phase(symbol)+slope(symbol)*dataCarriers(:)));
end
bits = sdr.ofdm.demodulate(symbols,order);
if cfg.PayloadScrambling, bits = sdr.ofdm.scrambleBits(bits(:)); end
local = cfg; local.PeerAddress = cfg.MU.UserAddresses(user);
identity = struct('Sequence',sequence,'SourceAddress',cfg.DeviceAddress, ...
    'DestinationAddress',cfg.MU.UserAddresses(user));
valid = numel(bits)>=168 && sdr.ofdm.checkCRC16(bits) ...
    && sdr.ofdm.matchesDataIdentity(bits,identity,local) ...
    && isequal(bits(25:152),pack(token,32));
nearest = reshape(sdr.ofdm.modulatePayload(bits,order,cfg),size(symbols));
noisePower = mean(abs(active(:,2*user)-active(:,2*user-1)).^2,'all')/2;
sinr = abs(desired).^2./max(abs(effective(ref.DataPositions,3-user)).^2+noisePower,eps);
out.Valid = valid; out.PayloadCRCValid = valid; out.Bits = bits;
out.Symbols = symbols; out.EffectiveChannel = effective;
out.SINRdB = 10*log10(1/mean(1./max(sinr,eps)));
out.EVMPct = 100*sqrt(sum(abs(symbols-nearest).^2,'all')/sum(abs(nearest).^2,'all'));
out.PilotPhaseRadians = phase;
out.PilotPhaseSlopeRadiansPerCarrier = slope;
out.TimingErrorSamples = -slope*cfg.Nfft/(2*pi);
if valid, out.Failure = ""; else, out.Failure = "DATA CRC/session/identity mismatch."; end
end

function bits = pack(values,width)
bits = false(width,numel(values));
for k = 1:width
    bits(k,:) = bitget(uint32(values(:)),width-k+1)~=0;
end
bits = bits(:);
end

function value = unpack(bits)
value = (2.^((size(bits,1)-1):-1:0))*double(bits);
end
