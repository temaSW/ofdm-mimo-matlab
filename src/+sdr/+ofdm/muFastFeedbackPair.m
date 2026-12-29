function [block,control] = muFastFeedbackPair(cfg,channels,sequence,token,ack,stageProfile)
%MUFASTFEEDBACKPAIR Orthogonal UE TX slots carrying two session-bound reports.
if nargin<6, stageProfile = []; end
plan = sdr.ofdm.muFastFeedbackPlan(cfg);
block = complex(zeros(plan.BurstSamples,2));
for user = 1:2
    [wave,control] = sdr.ofdm.muFDDFeedbackWaveform(cfg,channels{user},user,sequence,token,logical(ack(user)),stageProfile);
    ref = sdr.ofdm.training(control);
    offset = plan.UserOffsetsSamples(user);
    assert(offset+ref.FrameLength<=8192,'sdr:ofdm:MUFastCapacity','Both feedback slots must fit one block.');
    block(offset+(1:ref.FrameLength),user) = wave(1:ref.FrameLength,user);
end
control.MaxFrames = 4;
end
