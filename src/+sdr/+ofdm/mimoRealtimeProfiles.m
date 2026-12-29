function [data,feedback] = mimoRealtimeProfiles(cfg)
%MIMOREALTIMEPROFILES Resolve independent DATA and FEEDBACK radio profiles.
% Legacy configurations inherit their radio settings for the return link.
% Device selection remains Radio.RadioID / PeerRadioID, not FeedbackRadio.RadioID.
data = cfg.Radio;
if isfield(cfg,'FeedbackRadio')
    feedback = cfg.FeedbackRadio;
else
    feedback = data;
    feedback.CenterFrequencyHz = 2.442e9;
end
end
