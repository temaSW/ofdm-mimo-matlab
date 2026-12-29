function m=rsmaLTFMetrics(g,noise,active,user)
%RSMALTFMETRICS Receiver-side DATA-tone estimates before payload decoding.
% g contains the paired-LTF mean gains in C/P1/P2 order, including power.
m=struct('SINRdB',[NaN NaN],'PrivateSIRdB',NaN,'MUIINRdB',NaN, ...
    'MUIPower',NaN,'NoisePower',NaN,'ExcessMUIPower',NaN);
own=user+1; other=4-user;
p=abs(g).^2; p(:,~active)=0;
if ~any(p(:)>0) || ~isfinite(noise) || noise<0, return; end
m.NoisePower=noise;
if active(1)
    m.SINRdB(1)=ratioDB(p(:,1),p(:,own)+p(:,other)+noise);
end
if active(own)
    % Conditional on perfect removal of common, even if its CRC fails.
    m.SINRdB(2)=ratioDB(p(:,own),p(:,other)+noise);
end
if active(other)
    m.MUIPower=mean(p(:,other));
    % Two independent, unit-modulus LTFs give gain noise variance N/2.
    % Subtract the bias after averaging, not separately on each tone.
    m.ExcessMUIPower=max(0,m.MUIPower-noise/2);
    m.MUIINRdB=ratioDB(m.MUIPower,noise);
    if active(own), m.PrivateSIRdB=ratioDB(mean(p(:,own)),m.MUIPower); end
end
end

function db=ratioDB(signal,interference)
% A silent tone carries no useful signal even in a noiseless simulation.
r=signal./interference;
r(signal==0)=0;
db=10*log10(mean(r));
end
