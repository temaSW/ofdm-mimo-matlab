function [received,observation] = muFastModelReceive(iq,cfg,user,commonStartSample0,referenceEndSample0)
%MUFASTMODELRECEIVE Sample a scalar downlink on one explicit model RX clock.
% TransmitReferenceEndSample0 is a common model oracle, never an ADC timestamp.
% Linear interpolation is a bounded IQ impairment model, not an RF guarantee.
validateattributes(iq,{'double','single'},{'column','finite','nonempty'});
validateattributes(user,{'double'},{'scalar','integer','>=',1,'<=',2});
validateattributes(commonStartSample0,{'double'},{'scalar','integer','finite','nonnegative'});
validateattributes(referenceEndSample0,{'double'},{'scalar','integer','finite', ...
    '>=',commonStartSample0,'<=',commonStartSample0+numel(iq)});
assert(numel(iq)<=16384,'sdr:ofdm:MUFastModelClocks','Model downlink input must be bounded to16384 samples.');
clocks = sdr.ofdm.muFastModelClocks(cfg);
ratio = clocks.SampleRateRatio(user); origin = clocks.OriginSamples0(user);
delay = clocks.StartDelaySamples(user); cfo = clocks.CFOHz(user);
nodes = sdr.ofdm.muFastNodes(cfg);
owner = nodes.UEs(user).OwnerID;
siblings = [nodes.UEs([nodes.UEs.OwnerID]==owner).UEID];
ownerDelay = max(clocks.StartDelaySamples(siblings));
arrivedReference = referenceEndSample0+delay;
% A shared RX matrix becomes available only after its longest path window.
captureEnd = commonStartSample0+numel(iq)+ownerDelay;
firstLocal = ceil(origin+ratio*commonStartSample0);
endLocal = ceil(origin+ratio*captureEnd);
localIndices = (firstLocal:endLocal-1).';
commonIndices = (localIndices-origin)/ratio;
sourceIndices = commonIndices-commonStartSample0-delay;
if ratio==1 && delay==0 && ownerDelay==0
    received = iq;
else
    if isscalar(iq)
        % interp1 needs two grid points; the only supported value is at sample0.
        received = zeros(size(sourceIndices),'like',iq);
        received(sourceIndices==0) = iq;
    else
        received = interp1((0:numel(iq)-1).',iq,sourceIndices,'linear',0);
    end
end
if cfo~=0
    received = received.*exp(1j*2*pi*cfo/cfg.SampleRateHz*commonIndices);
end
deliverySamples = ceil(clocks.DeliveryDelaySeconds(user)*cfg.SampleRateHz);
observation = struct('UserID',user,'CommonStartSample0',commonStartSample0, ...
    'TransmitReferenceEndSample0',referenceEndSample0, ...
    'ArrivedReferenceEndSample0',arrivedReference, ...
    'LocalFirstSample0',firstLocal,'LocalEndSample0',endLocal, ...
    'LocalReferenceEndSample0',origin+ratio*arrivedReference, ...
    'LocalClockOriginSamples0',origin,'SampleRateRatio',ratio, ...
    'StartDelaySamples',delay,'OwnerCaptureEndSample0',captureEnd, ...
    'AvailableSample0',ceil(captureEnd)+deliverySamples, ...
    'NativeTimingQualified',false,'ModelClockOracle',true);
end
