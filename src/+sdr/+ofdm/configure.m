function [candidate,report] = configure(cfg,changes,options)
%CONFIGURE Apply a draft of live settings without accessing hardware.
arguments
    cfg (1,1) struct
    changes (1,1) struct = struct()
    options.Backend (1,1) string = "native"
    options.Automatic (1,1) logical = false
end
candidate = cfg;
names = fieldnames(changes);
ofdm = ["Nfft","CyclicPrefix","NumDataSymbols","LongPrefix", ...
    "GuardSamples","TimingBackoff","ShortRepeats","SampleRateHz", ...
    "IQCalibration","CompensateIQ","PayloadScrambling","DataAddressing","DeviceAddress","PeerAddress"];
radio = ["RadioID","Connection","CenterFrequencyHz","OversamplingFactor","RateConversion", ...
    "RFBandwidthHz","TxGainDb","RxGainDb","RxGainSource","PeakAmplitude"];
radio = [radio,"Normalization","RMSAmplitude"];
allowed = [ofdm,radio,"ActiveCarrierCount","PilotCount","OccupiedBandwidthHz","BlockSamples"];
assert(all(ismember(string(names),allowed)), 'sdr:ofdm:SettingName', ...
    'Unknown OFDM/live setting.');
for k = 1:numel(names)
    name = string(names{k});
    if ismember(name,ofdm), candidate.(name) = changes.(name); end
    if ismember(name,radio), candidate.Radio.(name) = changes.(name); end
end
activeCount = numel(cfg.ActiveCarriers);
if isfield(changes,'ActiveCarrierCount'), activeCount = changes.ActiveCarrierCount; end
pilotCount = numel(cfg.PilotCarriers);
if isfield(changes,'PilotCount'), pilotCount = changes.PilotCount; end
% Leave malformed counts for the report instead of silently rounding them.
validCount = @(x) isnumeric(x) && isscalar(x) && isfinite(x) && ...
    x>=2 && x<=1022 && mod(x,2)==0;
if validCount(activeCount) && validCount(pilotCount)
    if activeCount~=numel(cfg.ActiveCarriers)
        half = activeCount/2;
        candidate.ActiveCarriers = [-half:-1,1:half].';
    end
    if activeCount~=numel(cfg.ActiveCarriers) || pilotCount~=numel(cfg.PilotCarriers)
        half = activeCount/2; pairs = pilotCount/2;
        positive = max(1,min(half,round(((1:pairs)-0.5)*half/pairs)));
        candidate.PilotCarriers = [-fliplr(positive),positive].';
    end
end
if isfield(changes,'Nfft'), candidate.ShortPeriod = candidate.Nfft/4; end
if isfield(changes,'OccupiedBandwidthHz')
    candidate.SampleRateHz = changes.OccupiedBandwidthHz*candidate.Nfft/(activeCount+1);
end
candidate.Radio.SampleRateHz = candidate.SampleRateHz;
block = 32768;
if isfield(cfg,'StreamBlockSamples'), block = cfg.StreamBlockSamples/sdr.plutoHostFactor(cfg.Radio); end
if isfield(changes,'BlockSamples'), block = changes.BlockSamples; end
candidate.StreamBlockSamples = block*sdr.plutoHostFactor(candidate.Radio);
if options.Automatic && any(options.Backend==["native","native-cyclic"])
    candidate.Radio.RFBandwidthHz = max(200e3,ceil(1.6*candidate.SampleRateHz));
    if options.Backend=="native-cyclic"
        candidate.Radio.RFBandwidthHz = min(20e6,candidate.Radio.RFBandwidthHz);
    end
end
report = sdr.ofdm.checkConfig(candidate,Backend=options.Backend);
if options.Automatic && isfield(report.Derived,'MinimumHardwareBlockSamples')
    factor = sdr.plutoHostFactor(candidate.Radio);
    candidate.StreamBlockSamples = factor*max(8192, ...
        2*ceil(report.Derived.MinimumHardwareBlockSamples/(2*factor)));
    report = sdr.ofdm.checkConfig(candidate,Backend=options.Backend);
end
if ~validCount(activeCount)
    report.Errors(end+1) = "Число активных несущих должно быть чётным целым от 2 до 1022.";
end
if ~validCount(pilotCount)
    report.Errors(end+1) = "Число пилотов должно быть чётным целым от 2 до 1022.";
end
report.Valid = isempty(report.Errors);
if options.Automatic && options.Backend=="native-cyclic" && 1.6*candidate.SampleRateHz>20e6
    report.Warnings(end+1) = "RF-полоса ограничена квалифицированным максимумом 20 MHz; проверьте запас над занятой полосой OFDM.";
end
end
