function [count,emptyRead]=muFastServiceRX(maxBlocks,readFcn,consumeFcn,canContinue,hasPendingTX)
%MUFASTSERVICERX Bounded FIFO service with Stop/lifetime/TX checks per block.
assert(isa(maxBlocks,'double') && isscalar(maxBlocks) && isreal(maxBlocks) ...
    && isfinite(maxBlocks) && maxBlocks==fix(maxBlocks) && maxBlocks>=1 && maxBlocks<=8, ...
    'sdr:ofdm:MUFastRXDrain','RX service limit must be an integer from1 through8.');
assert(isa(readFcn,'function_handle') && isa(consumeFcn,'function_handle') ...
    && isa(canContinue,'function_handle') && isa(hasPendingTX,'function_handle'), ...
    'sdr:ofdm:MUFastRXDrain','Explicit RX service callbacks are required.');
count=0; emptyRead=false;
for block=1:maxBlocks
    if ~canContinue() || hasPendingTX(), return; end
    [iq,meta]=readFcn();
    if isempty(iq), emptyRead=true; return; end
    consumeFcn(iq,meta); count=count+1;
end
end
