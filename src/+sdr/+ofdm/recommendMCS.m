function mcs = recommendMCS(snrDb, currentMCS, parameters)
%RECOMMENDMCS Threshold selection with conservative upward hysteresis.
validateattributes(currentMCS,{'numeric'},{'scalar','integer','>=',0,'<=',5});
thresholds = parameters.ThresholdsSNRdB;
validateattributes(thresholds,{'numeric'},{'vector','nonempty','finite','real','increasing'});
assert(any(numel(thresholds)==[3 4 5 6]),'sdr:ofdm:Thresholds', ...
    'Expected 3 to 5 transition thresholds or 6 per-MCS minimum SNR values.');
% Six values include the BPSK minimum; BPSK remains the fallback below it.
% Legacy vectors contain only transitions to higher MCS entries.
if numel(thresholds)==6, thresholds = thresholds(2:end); end
validateattributes(parameters.HysteresisDb,{'numeric'},{'scalar','real','finite','nonnegative'});
if ~isfinite(snrDb)
    mcs = 0;
    return;
end
mcs = min(currentMCS,numel(thresholds));
while mcs>0 && snrDb<thresholds(mcs)
    mcs = mcs-1;
end
while mcs<numel(thresholds) && snrDb>=thresholds(mcs+1)+parameters.HysteresisDb
    mcs = mcs+1;
end
end
