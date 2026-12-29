function m=rsmaSICMetrics(d,g,plans,ratios,carriers,pilotGain,owners)
%RSMASICMETRICS UE2 observations after decoding, with no transmitter reference.
% Two disjoint windows, first and last 32 OFDM symbols. EVM is a ratio.
n=32; ix=[1:n numel(d.PilotPhaseRadians)-n+(1:n)];
m=struct('WindowSymbols',n,'UsedPilots',numel(owners),'CommonCancelled',d.SIC.CommonCancelled, ...
    'PrivateAttempted',~isempty(d.SIC.PrivateEqualized),'PrivateDDEVM',[NaN NaN], ...
    'CommonPower',[NaN NaN],'CommonCoherentPower',[NaN NaN], ...
    'PostSICPower',[NaN NaN],'PrivatePower',mean(abs(g(:,2)).^2), ...
    'CommonPilotEVM',[NaN NaN],'PrivatePilotEVM',[NaN NaN]);
% Residual on the pilots used by the existing weighted fit. This is an
% in-sample error; two pilots can fit two phase parameters exactly.
fit=d.PilotPhaseRadians(ix)+carriers(:).*d.PilotSlopeRadiansPerCarrier(ix);
z=ratios(:,ix).*exp(-1j*fit);
weight=abs(pilotGain(:)).^2;
m.PilotEVM=pilotError(z,weight,true(size(weight)),n);
m.PilotPhaseRMSRad=sqrt(pairMean(weight.'*(angle(z).^2)/sum(weight),n));
if any(owners==1), m.CommonPilotEVM=pilotError(z,weight,owners==1,n); end
if any(owners==3), m.PrivatePilotEVM=pilotError(z,weight,owners==3,n); end
if m.PrivateAttempted
    % Same nearest-point decisions as rsmaNRDecode, including failed CRC.
    eq=d.SIC.PrivateEqualized(:,ix);
    mode=plans{3}.Modulation;
    hard=nrSymbolDemodulate(eq(:),mode,1)<0;
    ref=reshape(nrSymbolModulate(int8(hard),mode),size(eq));
    m.PrivateDDEVM=sqrt(pairMean(abs(eq-ref).^2,n)./pairMean(abs(ref).^2,n));
end
if ~m.CommonCancelled, return; end
res=d.SIC.Residual(:,ix);
common=g(:,1).*d.SIC.CommonSymbols(:,ix);
p=abs(common).^2;
m.CommonPower=pairMean(p,n);
m.PostSICPower=pairMean(abs(res).^2,n);
% Estimate the coherent residual of a common complex gain per symbol.
% Exclude equal-tone terms: independent P1/P2 and noise would otherwise
% give a positive floor even for perfect cancellation. Retain the sign.
cross=conj(common).*res;
num=abs(sum(cross,1)).^2-sum(abs(cross).^2,1);
den=sum(p,1).^2-sum(p.^2,1);
scale=pairMean(den,n);
scale(scale<=0)=NaN;
m.CommonCoherentPower=m.CommonPower.*pairMean(num,n)./scale;
end

function e=pilotError(z,weight,mask,n)
w=weight(mask);
e=sqrt(pairMean(w.'*(abs(z(mask,:)-1).^2)/sum(w),n));
end

function v=pairMean(x,n)
v=mean(reshape(x,size(x,1)*n,2),1);
end
