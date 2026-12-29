function enabled=muFastUSBTraceEnabled(cfg)
%MUFASTUSBTRACEENABLED Select USB logging separately from IQ/protocol capture.
enabled=false;
if ~isfield(cfg.Fast,'Diagnostic'), return; end
settings=cfg.Fast.Diagnostic;
if ~isfield(settings,'Enabled'), return; end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
enabled=settings.Enabled;
if isfield(settings,'USBTraceEnabled')
    validateattributes(settings.USBTraceEnabled,{'logical'},{'scalar'});
    enabled=enabled && settings.USBTraceEnabled;
end
end
