function [symbols,sinrDb,usable,singularValues,unbiasedWeights] = mimoEqualize(y,H,noiseVariance,cfg)
%MIMOEQUALIZE Unbiased linear MMSE/ZF and analytical post-equalization SINR.
% The optional fifth output can be reused while the channel/noise are fixed.
validateattributes(y,{'double'},{'size',[2 1],'finite'});
validateattributes(H,{'double'},{'size',[2 2],'finite'});
validateattributes(noiseVariance,{'double'},{'scalar','real','finite','nonnegative'});
effective = cfg.MIMO.TxScale*H;
singularValues = svd(H);
noiseGateSigma = 0;
if isfield(cfg.MIMO,'NoiseGateSigma'), noiseGateSigma = cfg.MIMO.NoiseGateSigma; end
usable = singularValues(2)>max(cfg.MIMO.RankTolerance*singularValues(1), ...
    noiseGateSigma*sqrt(noiseVariance)/cfg.MIMO.TxScale);
symbols = complex(zeros(2,1)); sinrDb = [-120;-120];
unbiasedWeights = complex(zeros(2,2));
if ~usable, return; end
lambda = noiseVariance;
if string(cfg.MIMO.Equalizer)=="zf", lambda = 0; end
W = (effective'*effective+lambda*eye(2))\effective';
G = W*effective;
desired = abs(diag(G)).^2;
interference = max(0,sum(abs(G).^2,2)-desired);
noise = noiseVariance*sum(abs(W).^2,2);
sinrDb = max(-120,min(120,10*log10(max(desired,realmin) ...
    ./max(interference+noise,realmin))));
symbols = (W*y)./diag(G);
if nargout>=5, unbiasedWeights = W./diag(G); end
end
