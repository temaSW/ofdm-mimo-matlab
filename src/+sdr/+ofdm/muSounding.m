function [waveform,info] = muSounding(cfg)
%MUSOUNDING Two sequential legacy control packets on distinct TX channels.
% This pure-IQ helper never opens a radio or changes hardware configuration.
control = sdr.ofdm.controlConfig(cfg);
control.IQCalibration = false;
control.CompensateIQ = false;
control.TimingBackoff = 0;
ref = sdr.ofdm.training(control);
waveform = complex(zeros(2*ref.FrameLength,2));
sequences = [65532 65533];
if isfield(cfg,'MURadio') && isfield(cfg.MURadio,'SoundingSequences')
    sequences = cfg.MURadio.SoundingSequences;
    validateattributes(sequences,{'double'},{'size',[1 2],'integer','>=',0,'<=',65535});
    assert(sequences(1)~=sequences(2),'sdr:ofdm:MUSoundingSequence','Distinct sequences required.');
end
for antenna = 1:2
    packet = struct('Type',1,'Sequence',sequences(antenna), ...
        'MCS',1,'SNRdB',0,'ACK',false);
    packet = sdr.ofdm.addressControl(packet,control);
    bits = sdr.ofdm.encodeControl(packet);
    bits = sdr.ofdm.muSoundingGrant(cfg,bits,"encode");
    frame = sdr.ofdm.transmit(control, ...
        [bits;false(numel(ref.DataBins)*control.NumDataSymbols-numel(bits),1)]);
    offset = (antenna-1)*ref.FrameLength;
    waveform(offset+(1:ref.FrameLength),antenna) = frame;
end
info = struct('ControlConfig',control,'Sequences',sequences, ...
    'SlotStartSamples',[1 ref.FrameLength+1], ...
    'FrameLength',ref.FrameLength,'PeriodSamples',size(waveform,1), ...
    'ActiveCarriers',cfg.ActiveCarriers,'IQLayout',"samples-by-channel", ...
    'HardwareUsed',false);
end
