function policy=rsmaPrivateProtection(g)
%RSMAPRIVATEPROTECTION Validate the optional per-UE DATA 256 policy.
policy=[];
if ~isfield(g,'PrivateProtection'), return; end
policy=g.PrivateProtection;
assert(isfield(g,'DataSymbols') && isequal(g.DataSymbols,256) && ...
    isfield(g,'BLERSymbols') && isequal(g.BLERSymbols,256) && ...
    isfield(g,'ZFLeakageFraction') && isstruct(policy) && isscalar(policy) && ...
    all(isfield(policy,{'ReliefDB','ExtraDB','LossWeight','QPSKLossDB'})), ...
    'sdr:ofdm:PrivateProtection','Expected guarded DATA 256 with calibrated BLER.');
for name={'ReliefDB','ExtraDB','LossWeight'}
    validateattributes(policy.(name{1}),{'double'},{'scalar','finite','real','nonnegative'});
end
validateattributes(policy.QPSKLossDB,{'double'},{'scalar','finite','real','positive'});
if ~isfield(policy,'BalanceCommon'), policy.BalanceCommon=false; end
validateattributes(policy.BalanceCommon,{'logical'},{'scalar'});
end
