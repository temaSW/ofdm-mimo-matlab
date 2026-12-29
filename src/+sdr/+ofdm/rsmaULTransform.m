function x=rsmaULTransform(x,mode,inverse)
%RSMAULTRANSFORM Rows are data carriers, columns are OFDM symbols.
% 1 BPSK, 2 pi/2-BPSK, 3 spread BPSK, 4 spread pi/2-BPSK.
% Pilots, DC and training stay outside the unitary transform.
n=size(x,1);
if inverse && mode>=3
    x=ifft(x,[],1)*sqrt(n);
end
if mode==2 || mode==4
    rotation=reshape(1j.^mod(0:numel(x)-1,4),size(x));
    if inverse, rotation=conj(rotation); end
    x=x.*rotation;
end
if ~inverse && mode>=3
    x=fft(x,[],1)/sqrt(n);
end
end
