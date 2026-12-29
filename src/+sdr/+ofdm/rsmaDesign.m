function design=rsmaDesign(channel,p)
%RSMADESIGN Apply the same diagnostic split in model and feedback modes.
design=sdr.ofdm.rsmaPrecode(channel,p);
if isfield(p,'Goodput'), return; end
design.PowerSource="csi-grid";
if ~isempty(p.PowerFractions)
    validateattributes(p.PowerFractions,{'numeric'},{'real','finite','nonnegative','size',[1 3]});
    assert(abs(sum(p.PowerFractions)-1)<1e-12,'sdr:ofdm:RSMAPower', ...
        'Explicit power fractions must sum to one.');
    assert(~design.CommonOnlyFallback || ~any(p.PowerFractions(2:3)>0), ...
        'sdr:ofdm:RSMAPower','Rank-deficient channels support common-only transmission.');
    design.PowerFractions=p.PowerFractions;
    design.PowerSource="explicit";
    design.StreamPower=p.PowerFractions*p.TotalGridPower;
    design.Weights=design.Directions.*reshape(sqrt(design.StreamPower),1,1,3);
    design.Rates=sdr.ofdm.rsmaRates(channel,design.Weights,p.NoiseVariance);
end
end
