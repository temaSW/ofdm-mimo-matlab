function [hat,index,taps]=rsmaCIRFeedback(h,bins,k)
%RSMACIRFEEDBACK 64-point OFDM feedback with a shared cyclic delay.
% Fit only the measured tones. Index zero denotes full CSI for k=52.
assert(isequal(bins,[-26:-1 1:26]') && isequal(size(h),[52 2]) && ...
    all(isfinite(h),'all') && ismember(k,[4 8 16 52]));
if k==52
    hat=quantizePair(h); index=0; taps=[]; return
end
% Test all 64 starting delays using the same two-column least-squares fit.
% The receiver needs just the six-bit start and the quantized pair of CIRs.
phase=exp(-2j*pi*bins*(0:63)/64);
basis=phase(:,1:k);
target=reshape(h,52,1,2).*conj(phase);
coeff=reshape(basis\reshape(target,52,[]),k,64,2);
q=quantizePair(coeff);
fit=reshape(basis*reshape(q,k,[]),52,64,2);
[~,best]=min(sum(abs(fit-target).^2,[1 3]));
index=best-1; taps=reshape(q(:,best,:),k,2);
hat=(basis*taps).*phase(:,best);
end

function y=quantizePair(x)
% Same per-report single-precision scale and symmetric codes as muEncodeCSI.
scale=double(single(max(max(abs(real(x)),abs(imag(x))),[],[1 3])));
if ismatrix(x), scale=max(scale); end
scale(scale==0)=1;
y=complex(round(real(x)./scale*127),round(imag(x)./scale*127)).*scale/127;
end
