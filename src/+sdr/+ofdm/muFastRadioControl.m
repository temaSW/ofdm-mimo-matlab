function [message,wave]=muFastRadioControl(action,cfg,input)
%MUFASTRADIOCONTROL CRC-protected announce/poll using the existing DL header PHY.
% No host time, local serial, absolute paths or remote MATLAB state is encoded.
control=sdr.ofdm.controlConfig(cfg); ref=sdr.ofdm.training(control);
control.NumDataSymbols=max(control.NumDataSymbols,ceil(253/numel(ref.DataBins)));
control.MaxFrames=1; wave=[];
signatureCfg=struct('Fs',cfg.SampleRateHz,'FFT',cfg.Nfft,'CP',cfg.CyclicPrefix, ...
    'Guard',cfg.GuardSamples,'Symbols',cfg.NumDataSymbols,'Active',cfg.ActiveCarriers, ...
    'Pilots',cfg.PilotCarriers,'BS',cfg.DeviceAddress,'Peer',cfg.PeerAddress, ...
    'UE',cfg.MU.UserAddresses,'DL',cfg.MU.DownlinkFrequencyHz,'UL',cfg.MU.UplinkFrequencyHz);
deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
signatureCfg.Users=deployment.ActiveUsers;
bytes=unicode2native(jsonencode(signatureCfg),'UTF-8');
signature=sdr.ofdm.crc16(pack(uint32(bytes),8));
if string(action)=="encode"
    message=input;
    validateattributes(message.Token,{'uint32'},{'size',[1 4]});
    validateattributes(message.UserID,{'double'},{'scalar','integer','>=',0,'<=',2});
    body=sdr.ofdm.encodeControl(struct('Type',1,'Sequence',message.Sequence,'MCS',1, ...
        'SNRdB',0,'ACK',false,'SourceAddress',cfg.DeviceAddress,'DestinationAddress',cfg.PeerAddress));
    body=[body;pack(81,8);pack(message.Token,32);pack(message.UserID,2);signature];
    bits=[body;sdr.ofdm.crc16(body);false(6,1)];
    count=numel(ref.DataBins)*control.NumDataSymbols;
    raw=sdr.ofdm.transmit(control,[bits;false(count-numel(bits),1)]);
    scale=min(cfg.Radio.RMSAmplitude/sqrt(mean(abs(raw).^2)),cfg.Radio.PeakAmplitude/max(abs(raw)));
    wave=[raw*scale,zeros(numel(raw),1)];
else
    assert(string(action)=="decode",'sdr:ofdm:MURadioControl','Unknown action.');
    message=struct();
    found=sdr.ofdm.receive(input,control);
    if isempty(found.Frames), return; end
    frame=found.Frames(1); bits=frame.Bits;
    if numel(bits)<247, return; end
    [packet,valid]=sdr.ofdm.decodeControl(bits(1:77));
    if ~valid || ~sdr.ofdm.checkCRC16(bits(1:247)) || unpack(bits(78:85))~=81 ...
            || packet.Type~=1 || packet.SourceAddress~=cfg.DeviceAddress ...
            || packet.DestinationAddress~=cfg.PeerAddress || ~isequal(bits(216:231),signature)
        return;
    end
    user=unpack(bits(214:215));
    if user>2 || (user>0 && packet.Sequence<32768) || (user==0 && packet.Sequence>=32768), return; end
    token=uint32(unpack(reshape(bits(86:213),32,4)));
    ref=sdr.ofdm.training(control);
    message=struct('UserID',user,'Sequence',packet.Sequence,'Token',token, ...
        'StartSample',frame.StartSample,'EndSample',frame.StartSample+ref.FrameLength-1);
end
end
function bits=pack(values,width)
bits=false(width,numel(values));
for bit=1:width, bits(bit,:)=bitget(uint32(values(:)),width-bit+1)~=0; end
bits=bits(:);
end
function values=unpack(bits)
values=zeros(1,size(bits,2));
for bit=1:size(bits,1), values=2*values+double(bits(bit,:)); end
end
