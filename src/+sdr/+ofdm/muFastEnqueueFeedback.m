function [pending,halted] = muFastEnqueueFeedback(pending,blockSamples,beforeBlock,enqueueBlock,onAccepted)
%MUFASTENQUEUEFEEDBACK Submit at most two ready CSI/ACK blocks before RX/PHY.
% beforeBlock checks lifetime/cancel/fault/budget for EACH submission.
% A full queue yields to RX immediately; unaccepted IQ remains pending.
halted = false;
for block = 1:2
    if isempty(pending), return; end
    if ~beforeBlock(), halted = true; return; end
    if ~enqueueBlock(pending(1:blockSamples,:)), return; end
    pending(1:blockSamples,:) = [];
    onAccepted();
end
end
