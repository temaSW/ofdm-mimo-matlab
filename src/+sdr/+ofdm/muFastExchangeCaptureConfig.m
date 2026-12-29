function settings=muFastExchangeCaptureConfig(cfg)
%MUFASTEXCHANGECAPTURECONFIG Bounded, opt-in observation of one scalar exchange.
settings=struct('Enabled',false,'Cycle',1,'Mode',"cycle",'ArchiveCapacity',200);
if ~isfield(cfg.Fast,'ExchangeCapture'), return; end
input=cfg.Fast.ExchangeCapture;
assert(isstruct(input) && isscalar(input) && all(ismember(fieldnames(input),fieldnames(settings))), ...
    'sdr:ofdm:MUExchangeCapture','Unknown exchange capture setting.');
for name=string(fieldnames(input)).', settings.(name)=input.(name); end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
validateattributes(settings.Cycle,{'double'},{'scalar','integer','finite','positive','<=',cfg.Fast.MaxCycles});
assert((isstring(settings.Mode) && isscalar(settings.Mode)) || (ischar(settings.Mode) && isrow(settings.Mode)), ...
    'sdr:ofdm:MUExchangeCapture','Scalar capture Mode required.');
settings.Mode=string(settings.Mode);
assert(any(settings.Mode==["cycle","first-error"]),'sdr:ofdm:MUExchangeCapture','Unknown capture Mode.');
validateattributes(settings.ArchiveCapacity,{'double'},{'scalar','integer','finite','>=',1,'<=',200});
if ~settings.Enabled, return; end
if settings.Mode=="first-error"
    assert(isfield(cfg.Fast,'Live') && cfg.Fast.Live.Enabled ...
        && cfg.Fast.MaxCycles<=settings.ArchiveCapacity && cfg.Fast.Live.HistoryPackets>=cfg.Fast.MaxCycles, ...
        'sdr:ofdm:MUExchangeCapture','Archive and protocol history must cover every requested cycle.');
end
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent" && ~sdr.ofdm.muFastEmbeddedCSI(cfg) ...
    && ~sdr.ofdm.muFastParallelUEConfig(cfg).Enabled, ...
    'sdr:ofdm:MUExchangeCapture','Use independent scalar UE with separate sounding.');
assert(~isfield(cfg.Fast,'Diagnostic') || ~cfg.Fast.Diagnostic.Enabled, ...
    'sdr:ofdm:MUExchangeCapture','Full Diagnostic must remain disabled.');
end
