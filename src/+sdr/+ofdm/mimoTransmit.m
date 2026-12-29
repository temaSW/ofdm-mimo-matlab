function [waveform,reference] = mimoTransmit(cfg,bits,sequence)
%MIMOTRANSMIT Form one v3 header, orthogonal LTFs and two independent streams.
sdr.ofdm.validateMIMOConfig(cfg);
if nargin<3, sequence = 0; end
ref = sdr.ofdm.training(cfg);
count = 2*numel(ref.DataBins)*cfg.NumDataSymbols*log2(cfg.ModulationOrder);
if nargin<2 || isempty(bits)
    stream = RandStream('mt19937ar','Seed',cfg.Seed);
    body = logical(randi(stream,[0 1],count-16,1));
    body = sdr.ofdm.stampDataIdentity(body,sequence,cfg);
    bits = [body;sdr.ofdm.crc16(body)];
end
assert(isvector(bits) && numel(bits)==count && all(bits(:)==0 | bits(:)==1), ...
    'sdr:ofdm:MIMOBits','Bits must exactly fill both streams, including identity and CRC.');
entries = sdr.ofdm.mcsTable();
header = struct('Type',1,'Sequence',sequence, ...
    'MCS',find(entries.Order==cfg.ModulationOrder,1)-1,'SNRdB',0,'ACK',false, ...
    'NumStreams',2,'NumDataSymbols',cfg.NumDataSymbols);
header = sdr.ofdm.addressControl(header,cfg);
hc = sdr.ofdm.controlConfig(cfg);
hc.NumDataSymbols = max(4,ceil(95/numel(ref.DataBins)));
hb = sdr.ofdm.encodeMIMOHeader(header);
headerWave = sdr.ofdm.transmit(hc,[hb;false(numel(ref.DataBins)*hc.NumDataSymbols-95,1)]);
symbols = reshape(sdr.ofdm.modulatePayload(logical(bits(:)),cfg.ModulationOrder,cfg), ...
    numel(ref.DataBins),2,cfg.NumDataSymbols);
grid = complex(zeros(cfg.Nfft,cfg.NumDataSymbols,2));
for tx = 1:2
    grid(ref.DataBins,:,tx) = reshape(symbols(:,tx,:),numel(ref.DataBins),cfg.NumDataSymbols);
    pilotIndices = tx:2:numel(cfg.PilotCarriers);
    % Half the pilot tones per stream; preserve total pilot energy after TX scaling.
    grid(cfg.PilotCarriers(pilotIndices)+cfg.Nfft/2+1,:,tx) = sqrt(2)*ref.Pilots(pilotIndices,:);
end
time = ifft(ifftshift(grid,1),[],1)*sqrt(cfg.Nfft);
time = [time(end-cfg.CyclicPrefix+1:end,:,:);time];
training = [ref.Long(end-cfg.LongPrefix+1:end);ref.Long;ref.Long];
trainingLength = numel(training);
payload = reshape(time,[],2);
waveform = [headerWave,zeros(size(headerWave)); ...
    training,zeros(trainingLength,1);zeros(trainingLength,1),training; ...
    payload;zeros(cfg.GuardSamples,2)]*cfg.MIMO.TxScale;
reference = struct('Bits',logical(bits(:)),'Symbols',symbols,'Header',header, ...
    'HeaderLength',numel(headerWave),'TrainingLength',trainingLength, ...
    'FrameLength',size(waveform,1),'TxScale',cfg.MIMO.TxScale);
end
