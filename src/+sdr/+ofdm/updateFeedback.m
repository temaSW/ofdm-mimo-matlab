function state = updateFeedback(state, bits, sequence, parameters, cfg)
%UPDATEFEEDBACK Transmitter state changes only from valid current feedback.
if nargin<5, cfg = struct(); end
[packet,valid] = sdr.ofdm.decodeControl(bits);
state.FeedbackAccepted = valid && packet.Type==2 && packet.Sequence==sequence ...
    && sdr.ofdm.matchesControlAddress(packet,cfg);
state.LastReportedSNRdB = NaN;
if state.FeedbackAccepted
    state.MCS = packet.MCS; % ACK reports delivery; the peer selects MCS from SNR.
    state.MissedFeedback = 0;
    state.LastReportedSNRdB = packet.SNRdB;
else
    state.MissedFeedback = state.MissedFeedback+1;
    if state.MissedFeedback>=parameters.FeedbackTimeoutCycles
        state.MCS = 0;
    end
end
end
