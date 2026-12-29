function [waveform,info] = normalizeTX(waveform,cfg,options)
%NORMALIZETX Use unit-energy OFDM carriers as the reference, excluding idle.
arguments
    waveform (:,1) double {mustBeFinite,mustBeNonempty}
    cfg (1,1) struct
    options.Periodic (1,1) logical = false
end
referenceRMS = sqrt(numel(cfg.ActiveCarriers)/cfg.Nfft);
radio = sdr.ofdm.autoTXRadio(cfg);
[waveform,info] = sdr.normalizePlutoTX(waveform,radio, ...
    Periodic=options.Periodic,ReferenceRMSAmplitude=referenceRMS);
end
