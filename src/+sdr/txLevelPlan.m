function plan = txLevelPlan(radio)
%TXLEVELPLAN Validate the requested digital level without hardware access.
validateattributes(radio.PeakAmplitude,{'numeric'}, ...
    {'scalar','real','finite','positive','<=',1});
mode = "peak";
if isfield(radio,'Normalization'), mode = string(radio.Normalization); end
assert(isscalar(mode) && any(mode==["peak","rms","auto"]),'sdr:TXNormalization', ...
    'TX normalization must be auto, peak or rms.');
targetRMS = NaN;
if mode=="rms"
    assert(isfield(radio,'RMSAmplitude'),'sdr:TXRMS','RMS mode requires RMSAmplitude.');
    validateattributes(radio.RMSAmplitude,{'numeric'}, ...
        {'scalar','real','finite','positive','<=',radio.PeakAmplitude});
    targetRMS = radio.RMSAmplitude;
elseif mode=="auto" && isfield(radio,'AutoRMSAmplitude')
    validateattributes(radio.AutoRMSAmplitude,{'numeric'}, ...
        {'scalar','real','finite','positive','<=',radio.PeakAmplitude});
    targetRMS = radio.AutoRMSAmplitude;
end
plan = struct('Mode',mode,'RMSAmplitude',targetRMS,'PeakAmplitude',radio.PeakAmplitude);
end
