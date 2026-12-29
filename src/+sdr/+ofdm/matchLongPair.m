function [best,relative]=matchLongPair(segment,long,cfoHz,sampleRateHz)
%MATCHLONGPAIR Score both LTF repeats on a short coarse-CFO hypothesis.
n=numel(long);
segment=segment.*exp((-1j*2*pi*cfoHz/sampleRateHz)*(0:numel(segment)-1).');
matched=conv(segment,conj(flipud(long)),'valid');
energy=conv(abs(segment).^2,ones(n,1),'valid');
score=abs(matched).^2./max(sum(abs(long).^2)*energy,eps);
[best,relative]=max(min(score(1:end-n),score(n+1:end)));
end
