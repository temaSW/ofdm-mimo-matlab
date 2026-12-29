function muFastCheckTXKernel(buffers)
%MUFASTCHECKTXKERNEL Check loaded MEX support before preparing any radio owner.
% The caller supplies the runtime PATH; no session or device is opened here.
if buffers==1, return; end
capabilities=sdr.nativeTransport('capabilities');
assert(isfield(capabilities,'LowLatencyMaxTxKernelBuffers') ...
    && capabilities.LowLatencyMaxTxKernelBuffers>=buffers, ...
    'sdr:ofdm:MUFastNativeVersion','TX%d requires an updated nativeTransport MEX in this worker.',buffers);
assert(isfield(capabilities,'SupportsTXStartupPriming') && capabilities.SupportsTXStartupPriming, ...
    'sdr:ofdm:MUFastNativeVersion','TX startup priming requires an updated nativeTransport MEX in this worker.');
end
