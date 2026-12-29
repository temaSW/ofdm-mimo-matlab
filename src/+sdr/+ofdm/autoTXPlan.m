function plan = autoTXPlan(cfg)
%AUTOTXPLAN Bound a common nominal TX level using deterministic PHY probes.
% This is a digital crest-factor estimate, not an RF calibration. Every real
% packet must still pass normalizePlutoTX's USB and interpolated peak bound.
arguments
    cfg (1,1) struct
end
persistent keys plans
key = cacheKey(cfg);
if isempty(keys), keys = {}; plans = {}; end
for index = 1:numel(keys)
    if isequaln(key,keys{index})
        plan = plans{index};
        return;
    end
end
info = sdr.ofdm.validateNumerology(cfg);
referenceRMS = sqrt(info.NumActiveCarriers/cfg.Nfft);
factor = sdr.plutoHostFactor(cfg.Radio);
assert(any(factor==[1 2 4]),'sdr:ofdm:AutoTXFactor', ...
    'The host oversampling factor must be 1, 2 or 4.');
radio = cfg.Radio;
radio.Normalization = "peak";
control = sdr.ofdm.controlConfig(cfg);
sequences = [0 1 317];
orders = key.ModulationOrders;
limits = zeros(1,numel(sequences)*(numel(orders)+1));
record = 0;
for sequence = sequences
    for orderIndex = 1:numel(orders)
        mcs = key.MCSIndices(orderIndex);
        dataCfg = cfg; dataCfg.ModulationOrder = orders(orderIndex);
        count = info.NumDataCarriers*cfg.NumDataSymbols*log2(dataCfg.ModulationOrder);
        random = RandStream('mt19937ar','Seed',mod(cfg.Seed+sequence,2^32));
        body = logical(randi(random,[0 1],count-16,1));
        body = sdr.ofdm.stampDataIdentity(body,sequence,cfg);
        data = sdr.ofdm.transmit(dataCfg,[body;sdr.ofdm.crc16(body)]);
        packet = struct('Type',1,'Sequence',sequence,'MCS',mcs,'SNRdB',0,'ACK',false);
        header = controlWaveform(packet,control);
        waveform = [zeros(cfg.GuardSamples,1);header;zeros(cfg.GuardSamples,1);data];
        record = record+1;
        limits(record) = rmsLimit(waveform);
    end
    % The other direction has its own PHY length and peak. The full payload
    % padding participates in scrambling and must be represented as well.
    packet = struct('Type',2,'Sequence',sequence,'MCS',max(key.MCSIndices),'SNRdB',40,'ACK',true);
    feedback = controlWaveform(packet,control);
    record = record+1;
    limits(record) = rmsLimit([zeros(cfg.GuardSamples,1);feedback]);
end
headroomDb = 0.5;
minimumLimit = min(limits);
maximumRMS = minimumLimit*10^(-headroomDb/20);
initialRMS = 0.25*maximumRMS;
plan = struct('MaxRMSAmplitude',maximumRMS, ...
    'InitialRMSAmplitude',initialRMS, ...
    'MinRMSAmplitude',min(initialRMS,0.01*radio.PeakAmplitude), ...
    'HeadroomDb',headroomDb,'ReferenceRMSAmplitude',referenceRMS, ...
    'UnmarginedRMSAmplitude',minimumLimit, ...
    'MaxCrestFactor',radio.PeakAmplitude/minimumLimit, ...
    'MeanCrestFactor',mean(radio.PeakAmplitude./limits), ...
    'RepresentativeCount',record,'ModulationOrders',orders,'Sequences',sequences);
if numel(keys)==8, keys = keys(2:end); plans = plans(2:end); end
keys{end+1} = key; plans{end+1} = plan;

    function limit = rmsLimit(waveform)
        if factor>1, waveform = sdr.resampleIQ(waveform,factor,1); end
        [~,level] = sdr.normalizePlutoTX(waveform,radio, ...
            ReferenceRMSAmplitude=referenceRMS);
        limit = level.NominalRMSAmplitude;
    end
end

function waveform = controlWaveform(packet,cfg)
packet = sdr.ofdm.addressControl(packet,cfg);
packetBits = sdr.ofdm.encodeControl(packet);
count = (numel(cfg.ActiveCarriers)-numel(cfg.PilotCarriers))*cfg.NumDataSymbols;
bits = [packetBits;false(count-numel(packetBits),1)];
waveform = sdr.ofdm.transmit(cfg,bits);
end

function key = cacheKey(cfg)
% Only properties that affect generated IQ or its digital peak belong here.
fields = {'Nfft','ActiveCarriers','PilotCarriers','CyclicPrefix', ...
    'NumDataSymbols','ShortPeriod','ShortRepeats','LongPrefix','GuardSamples', ...
    'TimingBackoff','IQCalibration','IQTrainingCopies','PayloadScrambling', ...
    'DataAddressing','DeviceAddress','PeerAddress','Seed','SampleRateHz'};
key = struct();
for k = 1:numel(fields)
    if isfield(cfg,fields{k}), key.(fields{k}) = cfg.(fields{k}); end
end
key.PeakAmplitude = cfg.Radio.PeakAmplitude;
mcs = sdr.ofdm.mcsTable();
key.ModulationOrders = mcs.Order(mcs.Enabled).';
key.MCSIndices = mcs.MCS(mcs.Enabled).';
assert(~isempty(key.ModulationOrders),'sdr:ofdm:AutoTXMCS','At least one MCS must be enabled.');
key.OversamplingFactor = 1;
if isfield(cfg.Radio,'OversamplingFactor')
    key.OversamplingFactor = cfg.Radio.OversamplingFactor;
end
key.RateConversion = "host";
if isfield(cfg.Radio,'RateConversion'), key.RateConversion = string(cfg.Radio.RateConversion); end
assert(isscalar(key.RateConversion) && any(key.RateConversion==["host","pluto"]), ...
    'sdr:ofdm:AutoTXConversion','Select host or pluto rate conversion.');
end
