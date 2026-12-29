function output = ofdmMIMOBench(cfg)
%OFDMMIMOBENCH Packet-level model of DATA2x2 and independent SISO feedback IQ.
% This experiment does not model simultaneous FDD transport scheduling or RF leakage.
sdr.ofdm.validateMIMOConfig(cfg);
p = cfg.Adaptive;
id = 'sdr:ofdm:MIMOConfig';
for value = {p.ForwardSNRdB,p.ReverseSNRdB}
    assert(isnumeric(value{1}) && isvector(value{1}) && ~isempty(value{1}) ...
        && isreal(value{1}) && all(~isnan(value{1}) & value{1}>-Inf), ...
        id,'Link SNR must be finite or positive infinity.');
end
cycles = numel(p.ForwardSNRdB);
assert(cycles<=65536 && (isscalar(p.ReverseSNRdB) || numel(p.ReverseSNRdB)==cycles), ...
    id,'Invalid cycle count or reverse SNR schedule.');
assert(all(ismember(p.DropFeedbackCycles,1:cycles)),id,'Invalid erasure cycles.');
validateattributes(p.TurnaroundSeconds,{'numeric'},{'scalar','real','finite','nonnegative'});
sdr.ofdm.recommendMCS(0,0,p);
control = sdr.ofdm.controlConfig(cfg);
control.MaxFrames = 1;
control.Simulation = cfg.FeedbackSimulation;
control.Simulation.NumFrames = 1;
ref = sdr.ofdm.training(control);
controlCount = numel(ref.DataBins)*control.NumDataSymbols;
entries = sdr.ofdm.mcsTable();
state = struct('MCS',cfg.MIMO.InitialMCS,'MissedFeedback',0);
smoother = sdr.ofdm.SNRSmoother(p);
elapsedSeconds = 0;
template = struct('Cycle',0,'Sequence',0,'TxMCS',0,'NextTxMCS',0, ...
    'HeaderValid',false,'PayloadCRCValid',false,'FeedbackAccepted',false, ...
    'FeedbackACK',false,'FeedbackSentACK',false, ...
    'BitErrors',0,'ComparedBits',0,'DeliveredBits',0, ...
    'ReceiverSINRdB',-120,'SmoothedSINRdB',-120,'ReportedSNRdB',NaN, ...
    'PostEqualizationSINRdB',[-120 -120],'EVMPct',[0 0], ...
    'DataWaveformChannels',2,'FeedbackWaveformChannels',1, ...
    'ForwardNoiseVariance',0,'FeedbackTransmitted',false,'SlotSeconds',0);
history = repmat(template,cycles,1);
frames = cell(cycles,1);
for cycle = 1:cycles
    tx = cfg; tx.Seed = cfg.Seed+10*cycle;
    tx.ModulationOrder = entries.Order(state.MCS+1);
    tx.Simulation.SNRdB = p.ForwardSNRdB(cycle);
    [wave,reference] = sdr.ofdm.mimoTransmit(tx,[],cycle-1);
    [iq,channel] = sdr.ofdm.mimoImpair(wave,tx);
    % Preserve receiver ignorance of the transmitter's payload seed and MCS.
    frame = sdr.ofdm.mimoReceive(iq,cfg);
    frames{cycle} = frame;
    row = template; row.Cycle = cycle; row.Sequence = cycle-1;
    row.TxMCS = state.MCS;
    row.HeaderValid = frame.HeaderValid;
    row.PayloadCRCValid = frame.PayloadCRCValid;
    row.ForwardNoiseVariance = channel.NoiseVariance;
    row.PostEqualizationSINRdB = frame.PostEqualizationSINRdB;
    row.ReceiverSINRdB = min(frame.PostEqualizationSINRdB);
    if numel(frame.Bits)==numel(reference.Bits)
        row.ComparedBits = numel(reference.Bits);
        row.BitErrors = nnz(frame.Bits~=reference.Bits);
        for stream = 1:2
            difference = frame.Symbols(:,stream,:)-reference.Symbols(:,stream,:);
            target = reference.Symbols(:,stream,:);
            row.EVMPct(stream) = 100*sqrt(sum(abs(difference(:)).^2)/sum(abs(target(:)).^2));
        end
    end
    if frame.PayloadCRCValid, row.DeliveredBits = numel(reference.Bits)-40; end
    feedbackBits = false(0,1);
    if frame.HeaderValid
        row.SmoothedSINRdB = smoother.update(row.ReceiverSINRdB,elapsedSeconds);
        recommendation = state.MCS;
        if cfg.MIMO.AdaptMCS
            recommendation = sdr.ofdm.recommendMCS(row.SmoothedSINRdB,frame.Header.MCS,p);
        end
        packet = struct('Type',2,'Sequence',frame.Header.Sequence, ...
            'MCS',recommendation,'SNRdB',row.SmoothedSINRdB,'ACK',frame.PayloadCRCValid);
        packet = sdr.ofdm.addressControl(packet,cfg);
        bits = sdr.ofdm.encodeControl(packet);
        feedbackWave = sdr.ofdm.transmit(control,[bits;false(controlCount-numel(bits),1)]);
        reverse = control; reverse.Seed = tx.Seed+2;
        reverse.Simulation.SNRdB = p.ReverseSNRdB(min(cycle,numel(p.ReverseSNRdB)));
        feedbackIQ = sdr.ofdm.impair(feedbackWave,reverse);
        if ismember(cycle,p.DropFeedbackCycles), feedbackIQ(:) = 0; end
        feedback = sdr.ofdm.receive(feedbackIQ,control);
        row.FeedbackTransmitted = true;
        row.FeedbackSentACK = frame.PayloadCRCValid;
        if ~isempty(feedback.Frames), feedbackBits = feedback.Frames(1).Bits; end
    end
    updated = sdr.ofdm.updateFeedback(state,feedbackBits,cycle-1,p,cfg);
    % FDD policy: stale/missing feedback holds the last selected MCS.
    if ~updated.FeedbackAccepted || ~cfg.MIMO.AdaptMCS, updated.MCS = state.MCS; end
    state = updated;
    [packet,valid] = sdr.ofdm.decodeControl(feedbackBits);
    row.FeedbackAccepted = state.FeedbackAccepted;
    row.FeedbackACK = state.FeedbackAccepted && valid && packet.ACK;
    row.ReportedSNRdB = state.LastReportedSNRdB;
    row.NextTxMCS = state.MCS;
    row.SlotSeconds = size(wave,1)/cfg.SampleRateHz ...
        +double(row.FeedbackTransmitted)*ref.FrameLength/cfg.SampleRateHz ...
        +2*p.TurnaroundSeconds;
    elapsedSeconds = elapsedSeconds+row.SlotSeconds;
    history(cycle) = row;
end
compared = sum([history.ComparedBits]); errors = sum([history.BitErrors]);
ber = NaN; if compared>0, ber = errors/compared; end
output.history = struct2table(history);
output.frames = frames;
output.finalTransmitterState = state;
output.metrics = struct('HardwareUsed',false,'Cycles',cycles, ...
    'PayloadsDelivered',nnz([history.PayloadCRCValid]), ...
    'FeedbackAccepted',nnz([history.FeedbackAccepted]), ...
    'PositiveACKs',nnz([history.FeedbackACK]),'ComparedBits',compared, ...
    'BitErrors',errors,'BER',ber,'DeliveredBits',sum([history.DeliveredBits]), ...
    'GoodputBitsPerSecond',sum([history.DeliveredBits])/elapsedSeconds, ...
    'ElapsedModelSeconds',elapsedSeconds,'SimultaneousFDDTransport',false);
end
