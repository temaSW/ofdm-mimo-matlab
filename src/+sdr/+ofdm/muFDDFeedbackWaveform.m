function [period,control,bits,scale] = muFDDFeedbackWaveform(cfg,channel,user,sequence,token,ack,stageProfile,recommendation,sinrDb)
%MUFDDFEEDBACKWAVEFORM Session-bound BPSK CSI on exactly one UE TX port.
if nargin<6, ack = false; end
if nargin<7, stageProfile = []; end
if nargin<8, recommendation=cfg.MU.InitialMCS; end
if nargin<9, sinrDb=0; end
total = span(stageProfile,'Feedback.Total',user); %#ok<NASGU>
guard = span(stageProfile,'Feedback.EncodeCSI',user); %#ok<NASGU>
validateattributes(ack,{'logical'},{'scalar'});
validateattributes(user,{'double'},{'scalar','integer','>=',1,'<=',2});
packet = struct('Type',2,'Sequence',sequence,'MCS',recommendation, ...
    'SNRdB',sinrDb,'ACK',ack,'SourceAddress',cfg.MU.UserAddresses(user), ...
    'DestinationAddress',cfg.DeviceAddress);
bits = sdr.ofdm.muEncodeCSI(packet,channel,cfg.MU.CSIQuantizationBits,token);
clear guard;
guard = span(stageProfile,'Feedback.ControlConfig',user); %#ok<NASGU>
control = sdr.ofdm.controlConfig(cfg);
ref = sdr.ofdm.training(control);
control.NumDataSymbols = max(control.NumDataSymbols,ceil(numel(bits)/numel(ref.DataBins)));
control.MaxFrames = 20;
clear guard;
guard = span(stageProfile,'Feedback.OFDMTransmit',user); %#ok<NASGU>
wave = sdr.ofdm.transmit(control, ...
    [bits;false(numel(ref.DataBins)*control.NumDataSymbols-numel(bits),1)]);
clear guard;
guard = span(stageProfile,'Feedback.NormalizePad',user); %#ok<NASGU>
assert(numel(wave)<=8192,'sdr:ofdm:MURadioWave','CSI feedback must fit one burst block.');
scale = min(cfg.Radio.RMSAmplitude/sqrt(mean(abs(wave).^2)), ...
    cfg.Radio.PeakAmplitude/max(abs(wave)));
period = complex(zeros(8192,2));
period(1:numel(wave),user) = wave*scale;
end

function guard = span(prof,name,user)
guard = [];
if ~isempty(prof), guard = prof.span(name,user); end
end
