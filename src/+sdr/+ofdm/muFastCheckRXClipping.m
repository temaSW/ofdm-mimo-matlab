function muFastCheckRXClipping(cfg)
%MUFASTCHECKRXCLIPPING Reject an older worker MEX before any radio session.
policy=sdr.ofdm.muFastRXClipping(cfg);
if policy.Mode=="legacy", return; end
capabilities=sdr.nativeTransport('capabilities');
if policy.Mode=="observe"
    assert(isfield(capabilities,'SupportsObserveRXClipping') && capabilities.SupportsObserveRXClipping==1, ...
        'sdr:ofdm:MUFastNativeVersion','RX clipping observation requires an updated nativeTransport MEX in this worker.');
    return;
end
assert(isfield(capabilities,'SupportsSustainedRXClipping') && capabilities.SupportsSustainedRXClipping==1, ...
    'sdr:ofdm:MUFastNativeVersion','RX clipping policy requires an updated nativeTransport MEX in this worker.');
end
