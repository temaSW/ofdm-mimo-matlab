function [wave,meta] = muFastDataTransmit(cfg,weights,selected,mcs,sequence,token)
%MUFASTDATATRANSMIT Session-bound common header followed by precoded MU DATA.
% The unprecoded TX1 header announces one MCS per user at fixed frame duration.
ref = sdr.ofdm.training(cfg);
validateattributes(weights,{'double','single'},{'finite','size',[numel(ref.ActiveBins) 2 2]});
assert(isrow(selected) && numel(selected)==2 && all(ismember(selected,[0 1])) ...
    && any(selected),'sdr:ofdm:MUFastDataConfig','Select one or both users.');
validateattributes(mcs,{'double'},{'size',[1 2],'real','finite','integer','>=',0,'<=',5});
entries=sdr.ofdm.mcsTable();
validateattributes(sequence,{'numeric'},{'scalar','integer','>=',0,'<=',65535});
validateattributes(token,{'uint32'},{'size',[1 4]});
assert(~cfg.IQCalibration && ~cfg.CompensateIQ && cfg.TimingBackoff==0, ...
    'sdr:ofdm:MUFastDataConfig','Use direct IQ without image correction or header backoff.');
validateattributes(cfg.Radio.RMSAmplitude,{'numeric'},{'scalar','real','finite','positive','<=',.08});
validateattributes(cfg.Radio.PeakAmplitude,{'numeric'},{'scalar','real','finite','positive','<=',.4});
control = sdr.ofdm.controlConfig(cfg);
embedded = isfield(cfg,'Fast') && isfield(cfg.Fast,'EmbeddedCSI') && cfg.Fast.EmbeddedCSI;
version = 1+double(embedded);
headerBody = sdr.ofdm.encodeControl(struct('Type',1,'Sequence',sequence, ...
    'MCS',1,'SNRdB',0,'ACK',false,'SourceAddress',cfg.DeviceAddress, ...
    'DestinationAddress',cfg.PeerAddress));
headerBody = [headerBody;pack(version,8);pack(token,32);logical(selected(:)); ...
    pack(mcs,3);pack(cfg.NumDataSymbols,16)];
headerBits = [headerBody;sdr.ofdm.crc16(headerBody)];
control.NumDataSymbols = max(control.NumDataSymbols,ceil(numel(headerBits)/numel(ref.DataBins)));
header = sdr.ofdm.transmit(control,[headerBits; ...
    false(numel(ref.DataBins)*control.NumDataSymbols-numel(headerBits),1)]);
ns = cfg.NumDataSymbols;
grid = complex(zeros(cfg.Nfft,ns+4,2));
references = cell(1,2);
stream = RandStream('mt19937ar','Seed',mod(double(cfg.Seed)+double(sequence),2^32));
for user = find(selected)
    local = cfg; local.PeerAddress = cfg.MU.UserAddresses(user);
    order=entries.Order(mcs(user)+1);
    count = log2(order)*numel(ref.DataBins)*ns;
    assert(count-16>=152,'sdr:ofdm:MUFastDataConfig','DATA must hold identity, session and CRC.');
    body = logical(randi(stream,[0 1],count-16,1));
    body = sdr.ofdm.stampDataIdentity(body,sequence,local);
    body(25:152) = pack(token,32);
    bits = [body;sdr.ofdm.crc16(body)];
    symbols = reshape(sdr.ofdm.modulatePayload(bits,order,cfg),[],ns);
    references{user} = struct('Bits',bits,'Symbols',symbols,'Order',order);
    grid(ref.ActiveBins,2*user-1:2*user,user) = repmat(ref.LongGrid(ref.ActiveBins),1,2);
    grid(ref.DataBins,5:end,user) = symbols;
    pilots = user:2:numel(cfg.PilotCarriers);
    grid(cfg.PilotCarriers(pilots)+cfg.Nfft/2+1,5:end,user) = ref.Pilots(pilots,:);
end
txgrid = complex(zeros(size(grid)));
for k = 1:numel(ref.ActiveBins)
    symbols = reshape(grid(ref.ActiveBins(k),:,:),ns+4,2).';
    mapped = reshape(weights(k,:,:),2,2)*symbols;
    txgrid(ref.ActiveBins(k),:,:) = reshape(mapped.',1,ns+4,2);
end
trainingSymbols = 4*double(embedded);
if embedded
    % Orthogonal physical-antenna LTFs are independent of the DATA precoder.
    physical = complex(zeros(cfg.Nfft,4,2));
    for antenna = 1:2
        physical(ref.ActiveBins,2*antenna-1:2*antenna,antenna) = ...
            repmat(ref.LongGrid(ref.ActiveBins),1,2);
    end
    txgrid = cat(2,physical,txgrid);
end
time = ifft(ifftshift(txgrid,1),[],1)*sqrt(cfg.Nfft);
time = [time(end-cfg.CyclicPrefix+1:end,:,:);time];
data = reshape(time,[],2);
wave = [[header zeros(numel(header),1)];data;zeros(cfg.GuardSamples,2)];
scale = min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(wave).^2,2))), ...
    cfg.Radio.PeakAmplitude/max(abs(wave(:))))*(1-8*eps);
wave = wave*scale;
assert(size(wave,1)<=8192,'sdr:ofdm:MUFastDataConfig','Fast DATA must fit one native block.');
meta = struct('Reference',{references},'Precoder',weights,'Selected',logical(selected), ...
    'MCS',mcs,'Sequence',sequence,'SessionToken',token,'TxScale',scale, ...
    'HeaderBits',headerBits,'HeaderConfig',control,'HeaderSamples',numel(header), ...
    'DataSamples',size(data,1),'FrameSamples',size(wave,1), ...
    'Version',version,'PhysicalTrainingSamples',trainingSymbols*(cfg.Nfft+cfg.CyclicPrefix), ...
    'TxPeak',max(abs(wave(:))),'CombinedRMS',sqrt(mean(sum(abs(wave).^2,2))));
end

function bits = pack(values,width)
bits = false(width,numel(values));
for k = 1:width
    bits(k,:) = bitget(uint32(values(:)),width-k+1)~=0;
end
bits = bits(:);
end
