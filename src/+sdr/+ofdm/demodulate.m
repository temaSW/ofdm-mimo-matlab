function bits = demodulate(symbols, order)
%DEMODULATE Native QAM slicing with the existing bit mapping, or BPSK sign.
[~,~,mapping] = sdr.ofdm.constellation(order);
if order==2
    bits = real(symbols(:))<0;
else
    bits = qamdemod(symbols(:),order,mapping,UnitAveragePower=true, ...
        OutputType='bit',OutputDataType='logical');
end
bits = bits(:);
end
