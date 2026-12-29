function output = rsmaModel(cfg)
%RSMAMODEL Reproducible resource-grid QPSK experiment, separate from RF PHY.
assert(isscalar(string(cfg.Mode)) && string(cfg.Mode)=="simulation", ...
    'sdr:ofdm:RSMAModelOnly','RSMA model supports simulation only.');
p = cfg.RSMA;
validateattributes(p.NumSymbols,{'numeric'},{'scalar','integer','positive','finite'});
stream = RandStream('mt19937ar','Seed',cfg.Seed);
design = sdr.ofdm.rsmaPrecode(p.Channel,p);
n = size(p.Channel,1);
bits = randi(stream,[0 1],n,p.NumSymbols,3,2);
symbols = ((2*bits(:,:,:,1)-1)+1j*(2*bits(:,:,:,2)-1))/sqrt(2);
tx = sdr.ofdm.rsmaTransmit(symbols,design.Weights);
rx = complex(zeros(n,p.NumSymbols,2));
effective = complex(zeros(n,2,3));
noise = reshape(p.NoiseVariance,1,[])+zeros(1,2);
for k = 1:n
    h = reshape(p.Channel(k,:,:),2,2);
    rx(k,:,:) = (h*reshape(tx(k,:,:),[],2).').';
    effective(k,:,:) = h*reshape(design.Weights(k,:,:),2,3);
end
rx = rx+(randn(stream,size(rx))+1j*randn(stream,size(rx))).*reshape(sqrt(noise/2),1,1,2);
decoded = cell(1,2); commonSER = [NaN NaN]; privateSER = [NaN NaN];
for u = 1:2
    g = reshape(effective(:,u,[1 u+1 4-u]),n,3);
    decoded{u} = sdr.ofdm.rsmaReceive(rx(:,:,u),g);
    if design.StreamPower(1)>0
        commonSER(u) = mean(abs(decoded{u}.CommonSymbols-symbols(:,:,1))>1e-10,'all');
    end
    if design.StreamPower(u+1)>0
        privateSER(u) = mean(abs(decoded{u}.PrivateSymbols-symbols(:,:,u+1))>1e-10,'all');
    end
end
output = struct('design',design,'txGrid',tx,'rxGrid',rx,'decoded',{decoded}, ...
    'metrics',struct('CSISumSE',design.Rates.SumSE,'CSICommonSE',design.Rates.CommonSE, ...
    'CSIPrivateSE',design.Rates.PrivateSE,'CommonSER',commonSER,'PrivateSER',privateSER));
end
