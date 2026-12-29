function grid = rsmaTransmit(symbols,weights)
%RSMATRANSMIT Map independent unit-power streams to the two TX resource grids.
% Symbols: tone x symbol x [common private1 private2]. No extra normalization.
validateattributes(symbols,{'double'},{'finite','nonempty','3d'});
n = size(symbols,1);
assert(size(symbols,3)==3,'sdr:ofdm:RSMAStreams','Three streams are required.');
validateattributes(weights,{'double'},{'finite','size',[n 2 3]});
grid = complex(zeros(n,size(symbols,2),2));
for k = 1:n
    x = reshape(weights(k,:,:),2,3)*reshape(symbols(k,:,:),[],3).';
    grid(k,:,:) = x.';
end
end
