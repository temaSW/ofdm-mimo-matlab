function symbols = modulate(bits, order)
%MODULATE Map column bits to normalized BPSK/Gray-QAM symbols.
[points,~] = sdr.ofdm.constellation(order);
bits = logical(bits(:));
width = log2(order);
assert(mod(numel(bits),width)==0,'sdr:ofdm:Bits','Incomplete symbol.');
% A cached lookup preserves the exact existing TX normalization and IQ samples.
groups = reshape(bits,width,[]);
indices = (2.^(width-1:-1:0))*double(groups)+1;
symbols = points(indices);
symbols = symbols(:);
end
