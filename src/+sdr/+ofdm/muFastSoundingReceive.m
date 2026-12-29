function [out,state] = muFastSoundingReceive(iq,cfg,stageProfile,user,state,preamble,capture)
%MUFASTSOUNDINGRECEIVE Acquire one addressed grant, estimate two known TX LTF slots.
% Each UE uses only its scalar IQ. The second orthogonal LTF slot need not
% carry a separately decodable control payload to estimate a weak H element.
if nargin<3, stageProfile = []; end
if nargin<4, user = 0; end
% State is private to one append-only IQ window and a fixed configuration.
% On trim the owner must rebase a retained grant or discard removed IQ state.
% Replacing the window or cycle requires discarding the state.
if nargin<5, state = []; end
% A shared gate is valid only for this exact IQ window/configuration.
if nargin<6, preamble=[]; end
if nargin<7, capture=false; end
validateattributes(capture,{'logical'},{'scalar'});
total = span(stageProfile,'Sound.Total',user); %#ok<NASGU>
guard = span(stageProfile,'Sound.Metadata',user); %#ok<NASGU>
validateattributes(iq,{'double','single'},{'column','finite'});
ref = sdr.ofdm.training(cfg);
out = struct('Valid',false,'H',complex(zeros(numel(ref.ActiveBins),2)), ...
    'StartSample',NaN,'CFOHz',NaN,'TrainingSNRdB',[NaN NaN],'GrantSequence',NaN);
clear guard;
guard = span(stageProfile,'Sound.LTFGate',user); %#ok<NASGU>
cached = ~isempty(state) && numel(iq)>=state.InputSamples;
if cached
    present = true; crop = 1;
else
    state = [];
    if isempty(preamble)
        [present,crop] = sdr.ofdm.muFastPreamblePresent(iq,cfg);
    else
        present=preamble(1); crop=preamble(2);
    end
end
clear guard;
if ~present, return; end
guard = span(stageProfile,'Sound.ControlConfig',user); %#ok<NASGU>
control = sdr.ofdm.controlConfig(cfg); control.MaxFrames = 1;
ref = sdr.ofdm.training(control);
sequences = [65532 65533];
if isfield(cfg,'MURadio') && isfield(cfg.MURadio,'SoundingSequences')
    sequences = cfg.MURadio.SoundingSequences;
end
clear guard;
allowed=sequences(1);
if isfield(cfg.MURadio,'SoundingAcceptSequences')
    allowed=cfg.MURadio.SoundingAcceptSequences;
    validateattributes(allowed,{'double'},{'row','nonempty','finite','integer','>=',0,'<=',65535});
end
if cached && (~isequaln(control,state.ControlConfig) || ~ismember(state.Grant.Sequence,allowed))
    % A changed decoder/address/sequence cannot reuse an earlier grant.
    [out,state] = sdr.ofdm.muFastSoundingReceive(iq,cfg,stageProfile,user,[],preamble,capture);
    return;
end
if cached
    frame = state.Frame;
else
    % A CRC-checked obsolete grant must not mask a newer grant in this window.
    % Keep the normal one-frame decoder; retry only after a proven old grant.
    for candidate=1:4
        guard = span(stageProfile,'Sound.OFDMReceive',user); %#ok<NASGU>
        decoded = sdr.ofdm.receive(iq(crop:end),control,stageProfile);
        clear guard;
        if isempty(decoded.Frames), return; end
        frame = decoded.Frames(1); frame.StartSample = frame.StartSample+crop-1;
        guard = span(stageProfile,'Sound.DecodeGrantCRC',user); %#ok<NASGU>
        [packet,valid] = sdr.ofdm.decodeControl(frame.Bits);
        clear guard;
        if ~valid || packet.Type~=1 || ~sdr.ofdm.matchesControlAddress(packet,control), return; end
        [~,tagValid]=sdr.ofdm.muSoundingGrant(cfg,frame.Bits,"validate");
        if ~tagValid, return; end
        if ismember(packet.Sequence,allowed)
            state = struct('Frame',frame,'Grant',packet,'ControlConfig',control,'InputSamples',numel(iq));
            break;
        end
        if packet.Sequence>=min(allowed), return; end
        crop=frame.StartSample+ref.FrameLength;
        if crop>numel(iq), return; end
    end
    if isempty(state), return; end
end
guard = span(stageProfile,'Sound.EstimateH',user); %#ok<NASGU>
validateattributes(cfg.MURadio.ChannelTimingBackoff,{'numeric'}, ...
    {'scalar','real','finite','integer','>=',0,'<=',cfg.CyclicPrefix});
starts = frame.StartSample+numel(ref.Short)+control.LongPrefix ...
    +[0 ref.FrameLength]-cfg.MURadio.ChannelTimingBackoff;
if min(starts)<1 || max(starts)+2*cfg.Nfft-1>numel(iq), return; end
cross = 0;
if capture, pairCross=complex(zeros(1,2)); end
for antenna = 1:2
    indices = starts(antenna)+(0:2*cfg.Nfft-1).';
    values = iq(indices).*exp(-1j*2*pi*frame.CFOHz/cfg.SampleRateHz*(indices-1));
    pair = sum(conj(values(1:cfg.Nfft)).*values(cfg.Nfft+1:end));
    cross = cross+pair;
    if capture, pairCross(antenna)=pair; end
end
cfo = frame.CFOHz+angle(cross)*cfg.SampleRateHz/(2*pi*cfg.Nfft);
for antenna = 1:2
    indices = starts(antenna)+(0:2*cfg.Nfft-1).';
    values = iq(indices).*exp(-1j*2*pi*cfo/cfg.SampleRateHz*(indices-1));
    bins = fftshift(fft(reshape(values,cfg.Nfft,2),[],1),1)/sqrt(cfg.Nfft);
    active = bins(ref.ActiveBins,:);
    average = mean(active,2); variance = mean(abs(active(:,1)-active(:,2)).^2)/2;
    if isfield(cfg,'RSMA'), out.NoiseVariance(antenna)=variance; end
    out.H(:,antenna) = average./ref.LongGrid(ref.ActiveBins);
    out.TrainingSNRdB(antenna) = 10*log10(max(mean(abs(average).^2)-variance/2,realmin)/max(variance,realmin));
end
out.Valid = true; out.StartSample = frame.StartSample; out.CFOHz = cfo;
out.GrantSequence=state.Grant.Sequence;
if capture
    first=max(1,frame.StartSample);
    last=max(starts)+2*cfg.Nfft-1;
    assert(last-first+1<=4096,'sdr:ofdm:MUSoundingCaptureBound', ...
        'Sounding observation must fit 4096 samples.');
    fineBefore=angle(pairCross)*cfg.SampleRateHz/(2*pi*cfg.Nfft);
    % The same pair correlation rotates analytically under the common refinement.
    fineAfter=angle(pairCross.*exp(-1j*2*pi*(cfo-frame.CFOHz)*cfg.Nfft/cfg.SampleRateHz)) ...
        *cfg.SampleRateHz/(2*pi*cfg.Nfft);
    out.Observation=struct('CFOBeforeHz',frame.CFOHz,'CFOAfterHz',cfo, ...
        'CFODeltaHz',cfo-frame.CFOHz,'PairFineCFOBeforeHz',fineBefore, ...
        'PairFineCFOAfterHz',fineAfter,'UnquantizedH',out.H, ...
        'TrainingSNRdB',out.TrainingSNRdB,'StartSample',frame.StartSample, ...
        'TrainingStarts',starts,'TrainingSampleCount',2*cfg.Nfft, ...
        'SampleRateHz',cfg.SampleRateHz,'FFTSize',cfg.Nfft, ...
        'SlotSamples',ref.FrameLength,'TimingBackoffSamples',cfg.MURadio.ChannelTimingBackoff, ...
        'AbsoluteInBufferFirst',first,'AbsoluteInBufferLast',last,'IQ',iq(first:last));
end
state = [];
end

function guard = span(prof,name,user)
guard = [];
if ~isempty(prof), guard = prof.span(name,user); end
end
