function native = mimoNativeConfig(cfg,options)
%MIMONATIVECONFIG Explicit mock-only native channel contract for MIMO bring-up.
% This constructor never discovers devices or enables an IIO context.
arguments
    cfg (1,1) struct
    options.Role (1,1) string {mustBeMember(options.Role,["sender","receiver","loopback"])} = "loopback"
    options.BlockSamples (1,1) double {mustBeInteger,mustBeGreaterThanOrEqual(options.BlockSamples,4096),mustBeLessThanOrEqual(options.BlockSamples,1048576)} = 8192
    options.LowLatency (1,1) logical = false
    options.MaxSeconds (1,1) double {mustBePositive,mustBeFinite,mustBeLessThanOrEqual(options.MaxSeconds,3600)} = 2
    options.RxCapacity (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(options.RxCapacity,64)} = 8
    options.TxCapacity (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(options.TxCapacity,16)} = 4
end
sdr.ofdm.validateMIMOConfig(cfg);
assert(mod(options.BlockSamples,2)==0,'sdr:ofdm:MIMONativeConfig','BlockSamples must be even.');
assert((options.LowLatency && options.BlockSamples==4096) ...
    || (~options.LowLatency && options.BlockSamples>=8192), ...
    'sdr:ofdm:MIMONativeConfig','4096-sample blocks require explicit LowLatency=true; legacy blocks start at 8192.');
tx = [1 2]; rx = [1 2];
if options.Role=="sender", rx = 1; end
if options.Role=="receiver", tx = 1; end
[data,feedback] = sdr.ofdm.mimoRealtimeProfiles(cfg);
txRadio = data; rxRadio = feedback;
if options.Role=="receiver", txRadio = feedback; rxRadio = data; end
native = struct('ChannelSchemaVersion',2,'TxChannels',tx,'RxChannels',rx, ...
    'BlockSamples',options.BlockSamples,'LowLatencyMode',double(options.LowLatency),'SampleRateHz',cfg.SampleRateHz, ...
    'MaxSeconds',options.MaxSeconds,'RxCapacity',options.RxCapacity, ...
    'TxCapacity',options.TxCapacity,'Mock',1,'Direction','both', ...
    'PeakAmplitude',repmat(txRadio.PeakAmplitude,1,numel(tx)), ...
    'TxGainDb',repmat(txRadio.TxGainDb,1,numel(tx)), ...
    'RxGainDb',repmat(rxRadio.RxGainDb,1,numel(rx)), ...
    'RxGainSource',char(rxRadio.RxGainSource),'Connection',char(txRadio.Connection),'URI','','Serial','', ...
    'TxFrequencyHz',txRadio.CenterFrequencyHz,'RxFrequencyHz',rxRadio.CenterFrequencyHz, ...
    'RFBandwidthHz',1.6*cfg.SampleRateHz);
if options.LowLatency
    native.TxKernelBuffers = 1;
    native.RxKernelBuffers = 2;
end
minimumIQBytes = 4*options.BlockSamples*(numel(tx)+numel(rx));
native.FaultDiagnostics = struct('Enabled',true,'RXRingBlocks',8, ...
    'MaxIQBytes',max(1048576,minimumIQBytes));
if isfield(cfg,'FaultDiagnostics'), native.FaultDiagnostics = cfg.FaultDiagnostics; end
native.TxRFPorts = repmat({'A'},1,numel(tx));
native.RxRFPorts = repmat({'A_BALANCED'},1,numel(rx));
end
