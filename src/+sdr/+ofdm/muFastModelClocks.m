function clocks = muFastModelClocks(cfg)
%MUFASTMODELCLOCKS Validate two model-only RX clocks and delivery paths.
% LocalSample = OriginSamples0 + CommonSample * SampleRateRatio.
% A shared SDR owner has one RX clock; path delay/CFO may remain distinct.
id = 'sdr:ofdm:MUFastModelClocks';
clocks = struct('SampleRateOffsetPPM',[0 0],'OriginSamples0',[0 0], ...
    'StartDelaySamples',[0 0],'CFOHz',[0 0],'DeliveryDelaySeconds',[0 0]);
if isfield(cfg.Fast,'ModelClocks') && ~isempty(cfg.Fast.ModelClocks)
    requested = cfg.Fast.ModelClocks;
    fields = fieldnames(clocks);
    assert(isstruct(requested) && isscalar(requested) && all(isfield(requested,fields)), ...
        id,'ModelClocks requires PPM, origin, start delay, CFO and delivery delay for both UE.');
    for index = 1:numel(fields)
        value = requested.(fields{index});
        assert(isnumeric(value) && isequal(size(value),[1 2]) && isreal(value) ...
            && all(isfinite(value)),id,'Each model clock field must be a finite real 1-by-2 vector.');
        clocks.(fields{index}) = double(value);
    end
end
assert(all(abs(clocks.SampleRateOffsetPPM)<=1000),id,'Keep model clock offset within +/-1000 PPM.');
assert(all(abs(clocks.OriginSamples0)<=1e9) && all(clocks.OriginSamples0==fix(clocks.OriginSamples0)), ...
    id,'Clock origins must be bounded integer local sample indices.');
assert(all(clocks.StartDelaySamples>=0 & clocks.StartDelaySamples<=4096), ...
    id,'Model start delay must be within 0..4096 common samples.');
assert(all(abs(clocks.CFOHz)<=cfg.SampleRateHz/2),id,'Model CFO must remain within Nyquist.');
assert(all(clocks.DeliveryDelaySeconds>=0 & clocks.DeliveryDelaySeconds<=1), ...
    id,'Model delivery delay must be within 0..1 seconds.');
nodes = sdr.ofdm.muFastNodes(cfg);
for device = nodes.Devices([nodes.Devices.Role]=="ue")
    users = device.UEIDs;
    assert(all(clocks.SampleRateOffsetPPM(users)==clocks.SampleRateOffsetPPM(users(1))) ...
        && all(clocks.OriginSamples0(users)==clocks.OriginSamples0(users(1))), ...
        id,'RX channels sharing a transport owner must share PPM and clock origin.');
end
clocks.SampleRateRatio = 1+clocks.SampleRateOffsetPPM*1e-6;
clocks.NativeTimingQualified = false;
clocks.ModelClockOracle = true;
end
