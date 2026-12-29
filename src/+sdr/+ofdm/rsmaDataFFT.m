function tones=rsmaDataFFT(blocks,layout,sampleRateHz,cfoHz,offset)
%RSMADATAFFT Rotate each useful sample once using a common IQ time origin.
ref=layout.Reference;
rows=layout.FFTRows;
indices=offset+rows-1+(0:size(blocks,2)-1)*ref.SymbolLength;
corrected=blocks(rows,:).*exp((-1j*2*pi*cfoHz/sampleRateHz)*indices);
n=numel(rows);
bins=fftshift(fft(corrected,[],1),1)/sqrt(n);
tones=bins(ref.ActiveBins,:);
end
