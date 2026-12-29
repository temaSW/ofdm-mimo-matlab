function [report,capture,liveSnapshot]=muFastWarmExchangeCapture(cfg,user)
%MUFASTWARMEXCHANGECAPTURE Pure IQ warmup with native-shaped metadata, no I/O.
settings=sdr.ofdm.muFastExchangeCaptureConfig(cfg);
assert(settings.Enabled,'sdr:ofdm:MUExchangeWarm','Explicit exchange capture required.');
validateattributes(user,{'double'},{'scalar','integer','>=',1,'<=',2});
cycles=1;
if settings.Mode=="first-error"
    cycles=2;
    % Preserve the real grant-list size while feeding only two model exchanges.
    cfg.Fast.MaxCycles=max(2,cfg.Fast.MaxCycles);
    cfg.Fast.ExchangeCapture.ArchiveCapacity=max(2,settings.ArchiveCapacity);
    cfg.Fast.Live.HistoryPackets=max(2,cfg.Fast.Live.HistoryPackets);
else
    cfg.Fast.Sequence=cfg.Fast.Sequence+2*(settings.Cycle-1);
    cfg.Fast.MaxCycles=1;
end
cfg.Fast.ExchangeCapture.Cycle=1;
h=[1 .25+.2j;.3-.15j .9*exp(.7j)]; cfo=139+333*user;
clock=tic; ue=sdr.ofdm.MUFastUE(cfg,user); ue.begin(0);
durations=zeros(1,5*cycles);
channel=repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
[w,selected]=sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
for cycle=1:cycles
    local=cfg; local.Fast.Sequence=cfg.Fast.Sequence+2*(cycle-1);
    [sound,~]=sdr.ofdm.muSounding(setSequences(local));
    scale=min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(sound).^2,2))), ...
        cfg.Radio.PeakAmplitude/max(abs(sound(:))))*(1-8*eps);
    iq=[complex(zeros(3700,1));sound*h(user,:).'*scale;complex(zeros(8192,1))]; iq=iq(1:12288);
    iq=iq.*exp(1j*2*pi*cfo/cfg.SampleRateHz*(0:numel(iq)-1).');
    for index=1:3
        now=(cycle-1)*.2+index/100;
        metadata=struct('Index',double(100+5*(cycle-1)+index),'ElapsedSeconds',now,'ReadSeconds',0);
        tick=tic; ue.push(iq((index-1)*4096+(1:4096)),now,metadata); durations(5*(cycle-1)+index)=toc(tick);
    end
    ue.takeTX();
    [wave,frame]=sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],local.Fast.Sequence,cfg.Fast.SessionToken);
    iq=[complex(zeros(3900,1));wave*h(user,:).';complex(zeros(8192,1))]; iq=iq(1:8192);
    iq=iq.*exp(1j*(.33+2*pi*cfo/cfg.SampleRateHz*(0:numel(iq)-1).'));
    for index=1:2
        now=(cycle-1)*.2+.1+index/100;
        metadata=struct('Index',double(103+5*(cycle-1)+index),'ElapsedSeconds',now,'ReadSeconds',0);
        tick=tic; ue.push(iq((index-1)*4096+(1:4096)),now,metadata); durations(5*(cycle-1)+index+3)=toc(tick);
    end
    if cycle<cycles, ue.takeTX(); end
end
capture=ue.ExchangeCapture;
if nargout>2, liveSnapshot=ue.liveSnapshot(now); end
correct=capture.Complete && capture.Sounding.NativeCoverageComplete && capture.DATA.NativeCoverageComplete ...
    && capture.DATA.Receiver.Valid && isequal(capture.DATA.Receiver.Bits,frame.Reference{user}.Bits);
assert(correct,'sdr:ofdm:MUExchangeWarm','Native-shaped pure capture warmup failed.');
if settings.Mode=="first-error"
    state=ue.snapshot(); archive=state.ExchangeCaptureArchive;
    archiveCycles=cellfun(@(entry)entry.TargetCycle,archive);
    correct=correct && isequal(archiveCycles,1:cycles) && ~state.ExchangeCaptureArchiveOverflow;
    for index=1:numel(archive)
        entry=archive{index};
        correct=correct && entry.Complete && entry.Sounding.NativeCoverageComplete ...
            && entry.DATA.NativeCoverageComplete && entry.DATA.Receiver.Valid ...
            && entry.DATA.Sequence==cfg.Fast.Sequence+2*(index-1);
    end
    assert(correct,'sdr:ofdm:MUExchangeWarm','Rolling native-shaped pure capture warmup failed.');
end
report=struct('Correct',correct,'HardwareUsed',false,'NativeInvoked',false, ...
    'SyntheticMetadata',true,'UserID',user,'PushSeconds',durations, ...
    'MaxPushSeconds',max(durations),'ElapsedSeconds',toc(clock), ...
    'SoundingSamples',numel(capture.Sounding.IQ),'DATASamples',numel(capture.DATA.IQ));
if settings.Mode=="first-error"
    report.ModelArchiveCycles=archiveCycles;
    report.ModelConfiguredMaxCycles=cfg.Fast.MaxCycles;
    report.ModelGeneratedCycles=cycles;
end
if nargout>1
    report.ModelBSRecord=struct('Cycle',cycles,'Sequence',local.Fast.Sequence,'Selected',selected, ...
        'Channel',channel,'Precoder',w,'Frame',frame,'CSIAgeSeconds',.1);
end
end
function cfg=setSequences(cfg)
cfg.MURadio.SoundingSequences=cfg.Fast.Sequence+[0 1];
end
