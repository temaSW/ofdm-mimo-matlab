function [measured,liveSnapshots] = muFastWarmPHY(cfg,options)
%MUFASTWARMPHY Bounded pure-IQ cycle through rolling native-sized blocks.
% Logical UE state remains separate inside MUFastState, irrespective of owners.
arguments
    cfg (1,1) struct
    options.Probe (1,1) logical = false
end
priorRng=rng; restoreRng=onCleanup(@()rng(priorRng));
liveSnapshots=struct();
% This separate MUFastState timing probe always uses the short MU frame.
% The RSMA readiness loop exercises the actual long LDPC frame.
if isfield(cfg,'RSMA') && cfg.NumDataSymbols==256 && sdr.ofdm.rsmaFDMAEnabled(cfg)
    cfg.NumDataSymbols=32;
    if isfield(cfg.Fast,'IndependentBS')
        cfg.Fast=rmfield(cfg.Fast,'IndependentBS');
        cfg.Fast.CycleStartIntervalSeconds=.075;
    end
end
embedded=sdr.ofdm.muFastEmbeddedCSI(cfg);
sdr.ofdm.muFastExchangeCaptureConfig(cfg); % Validate the caller before rebasing the model.
cfg.Fast.MaxCycles=1+double(embedded);
if isfield(cfg.Fast,'ExchangeCapture')
    % This isolated model warmup observes its own first cycle only.
    cfg.Fast.ExchangeCapture.Cycle=1;
end
limits=sdr.ofdm.muFastLimits(cfg);
if isfield(cfg.Fast,'DiagnosticDropACK'), cfg.Fast.DiagnosticDropACK.Enabled=false; end
if ~limits.Enabled && isfield(cfg.Fast,'CycleStartIntervalSeconds'), cfg.Fast.CycleStartIntervalSeconds=0; end
trace=sdr.ofdm.MUFastTrace('warm');
now=0; bs=sdr.ofdm.MUFastState(cfg,"bs",@currentTime,[],trace);
ue=sdr.ofdm.MUFastState(cfg,"ue",@currentTime,[],trace);
idleSeconds=[0 0];
if options.Probe
    t=(0:4095).'; idle=[.01*ones(4096,1) .01*exp(1j*2*pi*5000/cfg.SampleRateHz*t)];
    timer=tic; bs.push(idle,now); idleSeconds(1)=toc(timer);
    timer=tic; ue.push(idle,now); idleSeconds(2)=toc(timer);
    bs=sdr.ofdm.MUFastState(cfg,"bs",@currentTime,[],trace);
    ue=sdr.ofdm.MUFastState(cfg,"ue",@currentTime,[],trace);
end
bs.begin(now); ue.begin(now);
h=[1 .2j;.3 1]; blockSamples=4096;
prefix=13000; cfo=-840;
if options.Probe, prefix=15*blockSamples-200; cfo=450; end
pushSeconds=cell(1,4); blocks=zeros(1,4); downlinkKinds=strings(1,2);
for leg=1:4
    if mod(leg,2)==1, sender=bs; receiver=ue; else, sender=ue; receiver=bs; end
    if embedded && mod(leg,2)==1 && bs.Phase=="waiting"
        now=max(now,bs.NextSoundingAt); bs.poll(now);
    end
    [wave,packet]=sender.takeTX();
    assert(~isempty(wave),'sdr:ofdm:MUFastWarm','Missing model TX at leg %d.',leg);
    if mod(leg,2)==1, downlinkKinds((leg+1)/2)=packet.Kind; end
    iq=wave*h.';
    if options.Probe && leg==1
        % Match the streaming window/trim path, including a split LTF and ADC grid.
        last=find(any(abs(iq)>0,2),1,'last'); iq=iq(1:last,:);
        iq=[complex(zeros(prefix,2));iq]; %#ok<AGROW>
        iq=[iq;complex(zeros(mod(-size(iq,1),blockSamples),2))]; %#ok<AGROW>
        n=(0:size(iq,1)-1).'; iq=iq.*exp(1j*(.23+2*pi*cfo/cfg.SampleRateHz*n));
        stream=RandStream('mt19937ar','Seed',731);
        iq=iq+.003/sqrt(2)*(randn(stream,size(iq))+1j*randn(stream,size(iq)));
        iq=(round(real(iq)*2048)+1j*round(imag(iq)*2048))/2048;
        stride=blockSamples;
    elseif options.Probe
        stride=size(iq,1); % Keep the remaining stable-probe cycle lightweight.
    else
        % Existing bounded rolling fixture for all four legs.
        iq=[complex(zeros(prefix,2));iq]; %#ok<AGROW>
        iq=[iq;complex(zeros(mod(-size(iq,1),blockSamples),2))]; %#ok<AGROW>
        n=(0:size(iq,1)-1).'; iq=iq.*exp(1j*2*pi*cfo/cfg.SampleRateHz*n);
        stride=blockSamples;
    end
    blocks(leg)=size(iq,1)/stride;
    assert(blocks(leg)<=16,'sdr:ofdm:MUFastWarm','Model warm exceeds its block bound.');
    elapsed=zeros(1,blocks(leg));
    for k=1:blocks(leg)
        now=now+.0001; % Model clock only; do not age CSI by host warm duration.
        timer=tic; receiver.push(iq((k-1)*stride+(1:stride),:),now);
        elapsed(k)=toc(timer);
    end
    pushSeconds{leg}=elapsed;
end
if nargout>1, liveSnapshots=struct('BS',bs.liveSnapshot(now),'UE',ue.liveSnapshot(now)); end
correct=bs.Done && ue.Done && strlength(bs.Error)==0 && strlength(ue.Error)==0 ...
    && numel(bs.History)==cfg.Fast.MaxCycles;
selectedUsers=false(0,2);
if correct
    if limits.Enabled, state=ue.snapshot(); end
    for cycle=1:cfg.Fast.MaxCycles
        row=bs.History{cycle};
        expected=[true true];
        if embedded
            expired=cycle==1;
            if cycle>1
                previous=bs.History{cycle-1};
                expired=row.TransmitAt-previous.TransmitAt+cfg.Fast.TXLeadSeconds>cfg.MU.MaxCSIAgeSeconds;
            end
            if expired, expected=[true false]; end
        end
        selectedUsers(cycle,:)=row.Selected;
        correct=correct && isequal(row.Selected,expected) && all(row.ACK(expected));
        for user=1:2
            if limits.Enabled, received=state.Users{user}.Data{cycle}.Receiver;
            else, received=ue.Data{cycle}.Receivers{user}; end
            if embedded
                correct=correct && received.CSIValid && all(isfinite(received.Channel),'all');
            end
            if expected(user)
                correct=correct && received.Valid && isequal(received.Bits,row.Frame.Reference{user}.Bits);
            end
        end
    end
end
% Prefix-only blocks warm the rolling state but precede the critical packet.
firstActiveBlock=floor(prefix/blockSamples)+1;
pilotSeconds=sum(pushSeconds{1}(firstActiveBlock:end));
if options.Probe, feedbackSeconds=sum(pushSeconds{2});
else, feedbackSeconds=sum(pushSeconds{2}(firstActiveBlock:end)); end
criticalSeconds=pilotSeconds+feedbackSeconds;
if embedded
    if options.Probe
        secondCycleSeconds=sum(pushSeconds{3})+sum(pushSeconds{4});
    else
        secondCycleSeconds=sum(pushSeconds{3}(firstActiveBlock:end)) ...
            +sum(pushSeconds{4}(firstActiveBlock:end));
    end
    criticalSeconds=max(criticalSeconds,secondCycleSeconds);
end
events=trace.snapshot(); events=events.Events;
pilotUsers=unique([events(strcmp({events.Name},'PilotValid')).Value]);
csiUsers=unique([events(strcmp({events.Name},'CSIValid')).Value]);
ackUsers=unique([events(strcmp({events.Name},'ACKValid')).Value]);
protocol="sounding";
if embedded
    protocol="embedded";
    correct=correct && isempty(pilotUsers) && isempty(csiUsers) ...
        && all(downlinkKinds=="DATA") && isequal(ackUsers,[1 2]);
else
    correct=correct && isequal(pilotUsers,[1 2]) && isequal(csiUsers,[1 2]);
end
measured=struct('Correct',logical(correct),'CriticalSeconds',criticalSeconds, ...
    'MaxPushSeconds',max([idleSeconds pushSeconds{:}]),'PushSeconds',{pushSeconds}, ...
    'Blocks',blocks,'BlockSamples',blockSamples,'CFOHz',cfo,'PrefixSamples',prefix, ...
    'Probe',options.Probe,'LiveEnabled',limits.Enabled,'PilotUsers',pilotUsers,'CSIUsers',csiUsers, ...
    'PilotSeconds',pilotSeconds,'PilotTotalSeconds',sum(pushSeconds{1}), ...
    'PilotMaxPushSeconds',max(pushSeconds{1}),'IdleSeconds',idleSeconds, ...
    'HardwareUsed',false,'Protocol',protocol,'DownlinkKinds',downlinkKinds,'ACKUsers',ackUsers, ...
    'SelectedUsers',selectedUsers);
    function value=currentTime(), value=now; end
end
