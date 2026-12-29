function rates = rsmaRates(channel,weights,noiseVariance)
%RSMARATES CSI spectral efficiency with common-first ideal SIC.
% Channel: tone x UE x TX. Weights: tone x TX x [common private1 private2].
validateattributes(channel,{'double'},{'nonempty','finite','size',[NaN 2 2]});
validateattributes(weights,{'double'},{'finite','size',[size(channel,1) 2 3]});
validateattributes(noiseVariance,{'numeric'},{'real','finite','positive','vector'});
assert(isscalar(noiseVariance) || numel(noiseVariance)==2, ...
    'sdr:ofdm:RSMANoise','Noise must be scalar or contain one variance per UE.');
noiseVariance = reshape(noiseVariance,1,[])+zeros(1,2);
n = size(channel,1);
commonSINR = zeros(n,2); privateSINR = zeros(n,2);
for k = 1:n
    gain = abs(reshape(channel(k,:,:),2,2)*reshape(weights(k,:,:),2,3)).^2;
    for u = 1:2
        commonSINR(k,u) = gain(u,1)/(sum(gain(u,2:3))+noiseVariance(u));
        privateSINR(k,u) = gain(u,u+1)/(gain(u,4-u)+noiseVariance(u));
    end
end
commonUserSE = mean(log2(1+commonSINR),1);
privateSE = mean(log2(1+privateSINR),1);
rates = struct('CommonSINR',commonSINR,'PrivateSINR',privateSINR, ...
    'CommonUserSE',commonUserSE,'CommonSE',min(commonUserSE), ...
    'PrivateSE',privateSE,'UserSE',privateSE+min(commonUserSE)/2, ...
    'SumSE',min(commonUserSE)+sum(privateSE));
end
