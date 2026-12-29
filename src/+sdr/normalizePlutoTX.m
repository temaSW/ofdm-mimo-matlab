function [waveform,info] = normalizePlutoTX(waveform,radio,options)
%NORMALIZEPLUTOTX Set RMS level with a linear peak bound, or legacy peak mode.
arguments
    waveform (:,1) double {mustBeFinite,mustBeNonempty}
    radio (1,1) struct
    options.Periodic (1,1) logical = false
    options.ReferenceRMSAmplitude (1,1) double {mustBeReal} = NaN
end
plan = sdr.txLevelPlan(radio);
mode = plan.Mode;
peak = max(abs(waveform));
assert(peak>0,'sdr:PlutoZeroTX','TX waveform must not be zero.');
referenceRMS = options.ReferenceRMSAmplitude;
if isnan(referenceRMS), referenceRMS = sqrt(mean(abs(waveform).^2)); end
validateattributes(referenceRMS,{'double'},{'scalar','real','finite','positive'});
if isfield(radio,'RateConversion') && string(radio.RateConversion)=="pluto"
    fir = sdr.plutoFIR(radio.OversamplingFactor);
    if options.Periodic
        input = repmat(waveform,3,1);
    else
        input = [complex(zeros(128,1));waveform;complex(zeros(128,1))];
    end
    predicted = resample(input,fir.Factor,1,fir.TxTaps.'/32768);
    if options.Periodic
        count = numel(waveform)*fir.Factor;
        predicted = predicted(count+(1:count));
    end
    peak = max(peak,max(abs(predicted)));
end
peakScale = radio.PeakAmplitude/peak;
desiredScale = peakScale;
targetRMS = NaN;
if mode=="rms"
    targetRMS = plan.RMSAmplitude;
    desiredScale = targetRMS/referenceRMS;
elseif mode=="auto"
    assert(isfield(radio,'AutoRMSAmplitude'),'sdr:TXAutoUnresolved', ...
        'Resolve the OFDM auto level before passing generic IQ to the radio.');
    validateattributes(radio.AutoRMSAmplitude,{'numeric'}, ...
        {'scalar','real','finite','positive','<=',radio.PeakAmplitude});
    targetRMS = radio.AutoRMSAmplitude;
    desiredScale = targetRMS/referenceRMS;
end
scale = min(desiredScale,peakScale);
waveform = waveform*scale;
info = struct('Mode',mode,'TargetRMSAmplitude',targetRMS, ...
    'ReferenceRMSAmplitude',referenceRMS,'AppliedScale',scale, ...
    'PeakLimited',scale<desiredScale*(1-1e-12), ...
    'NominalRMSAmplitude',referenceRMS*scale, ...
    'BufferRMSAmplitude',sqrt(mean(abs(waveform).^2)), ...
    'PeakAmplitude',max(abs(waveform)),'PredictedPeakAmplitude',peak*scale);
end
