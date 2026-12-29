function output = ofdmAdaptiveBench(cfg)
%OFDMADAPTIVEBENCH Two logical radios, IQ-only control and feedback TDD slots.
assert(cfg.Mode=="simulation",'sdr:ofdm:AdaptiveMode', ...
    'The two-node adaptive experiment supports simulation only.');
p = cfg.Adaptive;
validateattributes(p.ForwardSNRdB,{'numeric'},{'vector','nonempty','finite','real'});
cycles = numel(p.ForwardSNRdB);
validateattributes(p.ReverseSNRdB,{'numeric'},{'vector','nonempty','finite','real'});
assert(isscalar(p.ReverseSNRdB) || numel(p.ReverseSNRdB)==cycles, ...
    'sdr:ofdm:AdaptiveConfig','Reverse SNR must be scalar or one value per cycle.');
validateattributes(p.FeedbackTimeoutCycles,{'numeric'},{'scalar','integer','positive'});
validateattributes(p.TurnaroundSeconds,{'numeric'},{'scalar','real','finite','nonnegative'});
if ~isempty(p.DropFeedbackCycles)
    validateattributes(p.DropFeedbackCycles,{'numeric'},{'vector','integer','positive','<=',cycles});
end
sdr.ofdm.recommendMCS(0,0,p); % Validate thresholds before exchanging packets.
assert(cycles<=65536,'sdr:ofdm:AdaptiveConfig','Sequence wrap is outside one run.');
mcs = sdr.ofdm.mcsTable();
control = sdr.ofdm.controlConfig(cfg); % Header and reverse channel always use BPSK.
control.MaxFrames = 1;
control.Simulation.NumFrames = 1;
controlTraining = sdr.ofdm.training(control);
controlBitCount = numel(controlTraining.DataBins)*control.NumDataSymbols;
state = struct('MCS',0,'MissedFeedback',0);
smoother = sdr.ofdm.SNRSmoother(p);
elapsedSeconds = 0;
template = struct('Cycle',0,'Sequence',0,'TxMCS',0,'RxMCS',NaN, ...
    'NextTxMCS',0,'ForwardSNRdB',0,'ReverseSNRdB',0, ...
    'ReceiverSNRdB',NaN,'SmoothedSNRdB',NaN,'ReportedSNRdB',NaN,'HeaderValid',false, ...
    'PayloadCRCValid',false,'FeedbackAccepted',false, ...
    'ComparedBits',0,'BitErrors',0,'DeliveredBits',0,'SlotSeconds',0);
history = repmat(template,cycles,1);
stream = RandStream('mt19937ar','Seed',cfg.Seed);
for cycle = 1:cycles
    sequence = cycle-1;
    txMCS = state.MCS;
    forwardSNR = p.ForwardSNRdB(cycle);
    reverseSNR = p.ReverseSNRdB(min(cycle,numel(p.ReverseSNRdB)));
    header = struct('Type',1,'Sequence',sequence,'MCS',txMCS,'SNRdB',0,'ACK',false);
    header = sdr.ofdm.addressControl(header,cfg);
    headerBits = padControl(sdr.ofdm.encodeControl(header),controlBitCount);
    [headerRx,~] = exchange(headerBits,control,forwardSNR,cfg.Seed+10*cycle);
    [rxHeader,headerValid] = sdr.ofdm.decodeControl(headerRx);
    headerValid = headerValid && rxHeader.Type==1 && rxHeader.Sequence==sequence ...
        && sdr.ofdm.matchesControlAddress(rxHeader,cfg);

    txData = cfg;
    txData.ModulationOrder = mcs.Order(txMCS+1);
    txData.MaxFrames = 1;
    txData.Simulation.NumFrames = 1;
    bitCount = numel(controlTraining.DataBins)*cfg.NumDataSymbols*log2(txData.ModulationOrder);
    body = logical(randi(stream,[0 1],bitCount-16,1));
    body = sdr.ofdm.stampDataIdentity(body,sequence,cfg);
    dataBits = [body;sdr.ofdm.crc16(body)];
    % Receiver obtains the data modulation only from the on-air header.
    dataWave = sdr.ofdm.transmit(txData,dataBits);
    channel = txData;
    channel.Seed = cfg.Seed+10*cycle+1;
    channel.Simulation.SNRdB = forwardSNR;
    dataIQ = sdr.ofdm.impair(dataWave,channel);
    row = template;
    row.Cycle = cycle;
    row.Sequence = sequence;
    row.TxMCS = txMCS;
    row.ForwardSNRdB = forwardSNR;
    row.ReverseSNRdB = reverseSNR;
    row.HeaderValid = headerValid;
    feedbackRx = false(0,1);
    if headerValid
        row.RxMCS = rxHeader.MCS;
        rxData = cfg;
        rxData.ModulationOrder = mcs.Order(rxHeader.MCS+1);
        rxData.MaxFrames = 1;
        decoded = sdr.ofdm.receive(dataIQ,rxData);
        if ~isempty(decoded.Frames)
            frame = decoded.Frames(1);
            row.ReceiverSNRdB = frame.TrainingSNRdB;
            row.PayloadCRCValid = sdr.ofdm.checkCRC16(frame.Bits) ...
                && sdr.ofdm.matchesDataIdentity(frame.Bits,rxHeader,cfg);
            row.ComparedBits = numel(dataBits);
            row.BitErrors = nnz(frame.Bits~=dataBits);
            if row.PayloadCRCValid
                addressBits = 8*double(isfield(cfg,'DataAddressing') && cfg.DataAddressing);
                row.DeliveredBits = numel(body)-16-addressBits;
            end
        end
        row.SmoothedSNRdB = smoother.update(row.ReceiverSNRdB,elapsedSeconds);
        recommendation = rxHeader.MCS;
        if isfinite(row.ReceiverSNRdB)
            recommendation = sdr.ofdm.recommendMCS(row.SmoothedSNRdB,rxHeader.MCS,p);
        end
        snr = row.SmoothedSNRdB;
        if ~isfinite(snr)
            snr = -32;
        end
        feedback = struct('Type',2,'Sequence',rxHeader.Sequence, ...
            'MCS',recommendation,'SNRdB',snr,'ACK',row.PayloadCRCValid);
        feedback = sdr.ofdm.addressControl(feedback,cfg);
        feedbackBits = padControl(sdr.ofdm.encodeControl(feedback),controlBitCount);
        [feedbackRx,~] = exchange(feedbackBits,control,reverseSNR,cfg.Seed+10*cycle+2);
        if ismember(cycle,p.DropFeedbackCycles)
            feedbackRx = false(0,1); % Erasure of the complete reverse slot.
        end
    end
    state = sdr.ofdm.updateFeedback(state,feedbackRx,sequence,p,cfg);
    row.NextTxMCS = state.MCS;
    row.FeedbackAccepted = state.FeedbackAccepted;
    row.ReportedSNRdB = state.LastReportedSNRdB;
    row.SlotSeconds = (2*controlTraining.FrameLength+numel(dataWave))/cfg.SampleRateHz ...
        +2*p.TurnaroundSeconds;
    history(cycle) = row;
    elapsedSeconds = elapsedSeconds+row.SlotSeconds;
end
output.history = struct2table(history);
output.mcsTable = mcs;
output.metrics = struct('Cycles',cycles,'HardwareUsed',false, ...
    'FeedbackAccepted',nnz([history.FeedbackAccepted]), ...
    'PayloadsDelivered',nnz([history.PayloadCRCValid]), ...
    'ComparedBits',sum([history.ComparedBits]),'BitErrors',sum([history.BitErrors]), ...
    'BER',sum([history.BitErrors])/sum([history.ComparedBits]), ...
    'DeliveredBits',sum([history.DeliveredBits]), ...
    'GoodputBitsPerSecond',sum([history.DeliveredBits])/sum([history.SlotSeconds]));
output.finalTransmitterState = state;
end

function bits = padControl(packet, count)
bits = [packet;false(count-numel(packet),1)];
end

function [bits, decoded] = exchange(bits, cfg, snrDb, seed)
cfg.Seed = seed;
cfg.Simulation.SNRdB = snrDb;
wave = sdr.ofdm.transmit(cfg,bits);
iq = sdr.ofdm.impair(wave,cfg);
decoded = sdr.ofdm.receive(iq,cfg);
bits = false(0,1);
if ~isempty(decoded.Frames)
    bits = decoded.Frames(1).Bits;
end
end
