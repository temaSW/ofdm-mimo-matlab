function [policy,native]=muFastRXClipping(cfg,native)
%MUFASTRXCLIPPING Validate the explicit RX policy and bind a native profile.
if nargin<2, native=struct(); end
policy=struct('Mode',"legacy",'RailFractionLimit',.001, ...
    'WindowSeconds',.5,'BlocksToStop',3,'SevereRailFractionLimit',.01);
if isfield(cfg.Fast,'RXClipping')
    custom=cfg.Fast.RXClipping;
    assert(isstruct(custom) && isscalar(custom),'sdr:ofdm:MUFastClipping','RXClipping must be a scalar struct.');
    names=fieldnames(custom);
    assert(all(ismember(names,fieldnames(policy))),'sdr:ofdm:MUFastClipping','Unknown RXClipping field.');
    for k=1:numel(names), policy.(names{k})=custom.(names{k}); end
end
assert((isstring(policy.Mode) && isscalar(policy.Mode)) || (ischar(policy.Mode) && isrow(policy.Mode)), ...
    'sdr:ofdm:MUFastClipping','Clipping mode must be scalar text.');
policy.Mode=string(policy.Mode);
assert(any(policy.Mode==["legacy","sustained-rail","observe"]),'sdr:ofdm:MUFastClipping','Unknown RX clipping mode.');
validateattributes(policy.RailFractionLimit,{'double'},{'scalar','real','finite','>=',0,'<=',.01});
validateattributes(policy.WindowSeconds,{'double'},{'scalar','real','finite','>=',.05,'<=',2});
validateattributes(policy.BlocksToStop,{'double'},{'scalar','real','finite','integer','>=',2,'<=',32});
validateattributes(policy.SevereRailFractionLimit,{'double'},{'scalar','real','finite','>',policy.RailFractionLimit,'<=',.05});
assert(policy.Mode=="legacy" || policy.BlocksToStop<=ceil(policy.WindowSeconds*cfg.SampleRateHz/cfg.Fast.BlockSamples), ...
    'sdr:ofdm:MUFastClipping','Clipping window cannot contain the required hot blocks.');
native.RxClippingMode=double(policy.Mode=="sustained-rail")+2*double(policy.Mode=="observe");
native.RxRailFractionLimit=policy.RailFractionLimit;
native.RxRailWindowSeconds=policy.WindowSeconds;
native.RxRailBlocksToStop=policy.BlocksToStop;
native.RxSevereRailFractionLimit=policy.SevereRailFractionLimit;
end
