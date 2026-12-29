function [radio,plan] = autoTXRadio(cfg)
%AUTOTXRADIO Resolve an automatic digital ceiling without starting a radio.
radio = cfg.Radio;
plan = struct();
if isfield(radio,'Normalization') && string(radio.Normalization)=="auto"
    plan = sdr.ofdm.autoTXPlan(cfg);
    level = plan.MaxRMSAmplitude;
    if isfield(radio,'AutoRMSAmplitude'), level = min(level,radio.AutoRMSAmplitude); end
    radio.AutoRMSAmplitude = level;
end
end
