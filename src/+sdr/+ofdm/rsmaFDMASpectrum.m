function p=rsmaFDMASpectrum(iq,fs)
%RSMAFDMASPECTRUM Two-sided Welch PSD in IQ power units per Hz.
n=512;
w=hann(n,'periodic');
x=reshape(iq((1:n)'+(0:n/2:size(iq,1)-n),:),n,[],size(iq,2));
power=mean(abs(fft(x.*w,[],1)).^2,2)/(fs*sum(w.^2));
p=10*log10(max(realmin,fftshift(reshape(power,n,[]),1)));
end
