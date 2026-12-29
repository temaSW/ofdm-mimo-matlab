function enabled=muFastAsyncTelemetryEnabled(cfg)
%MUFASTASYNCTELEMETRYENABLED Default collector for optimized parallel live UE.
parallel=sdr.ofdm.muFastParallelUEConfig(cfg);
enabled=parallel.Enabled && parallel.OptimizedIO && isfield(cfg.Fast,'Live') ...
    && cfg.Fast.Live.Enabled;
if isfield(cfg.Fast,'AsyncTelemetry')
    validateattributes(cfg.Fast.AsyncTelemetry,{'logical'},{'scalar'});
    enabled=enabled && cfg.Fast.AsyncTelemetry;
end
% Diagnostic hooks retain their explicit synchronous measurement path.
if isfield(cfg.Fast,'Diagnostic') && isfield(cfg.Fast.Diagnostic,'Enabled') ...
        && cfg.Fast.Diagnostic.Enabled, enabled=false; end
io=sdr.ofdm.muFastIOProfileConfig(cfg);
if io.Enabled, enabled=false; end
end
