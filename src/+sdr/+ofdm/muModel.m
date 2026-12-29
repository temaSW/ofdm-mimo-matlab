function output = muModel(cfg)
%MUMODEL Shared synchronous MU DATA processing with TDD or explicit FDD CSI.
assert(string(cfg.Mode)=="simulation",'sdr:ofdm:MUModelOnly', ...
    'MU models support simulation only.');
validateModel(cfg);
p = cfg.MU;
fdd = isfield(p,"Duplex") && p.Duplex=="fdd";
ref = sdr.ofdm.training(cfg);
stream = RandStream('mt19937ar','Seed',cfg.Seed);
control = sdr.ofdm.controlConfig(cfg);
control.MaxFrames = 1;
if fdd
    count = 77+8+16+8+32+4*numel(ref.ActiveBins)*p.CSIQuantizationBits+16;
    control.NumDataSymbols = max(control.NumDataSymbols,ceil(count/numel(ref.DataBins)));
end
cr = sdr.ofdm.training(control);
nc = numel(ref.ActiveBins);
estimate = complex(zeros(nc,2,2));
stamp = [-Inf -Inf];
mcs = [p.InitialMCS p.InitialMCS];
time = cr.FrameLength/cfg.SampleRateHz; % Ideal initial polling announcement.
timeline = struct('Kind',"poll",'User',0,'StartSeconds',0,'EndSeconds',time);
fb = cell(p.NumCycles+1,1);
[fb{1},estimate,stamp,mcs,time,timeline] = feedbackRound( ...
    cfg,control,stream,1,65535,[false false],[-32 -32], ...
    estimate,stamp,mcs,time,timeline);
frames = cell(p.NumCycles,1);
history = repmat(struct('Cycle',0,'MU',false,'Scheduled',[false false], ...
    'PayloadCRCValid',[false false],'FeedbackAccepted',[false false], ...
    'FeedbackACK',[false false],'MCS',[0 0],'CSIAgeSeconds',[Inf Inf], ...
    'BitErrors',[0 0],'ComparedBits',[0 0],'DeliveredBits',[0 0], ...
    'EVMPct',[NaN NaN],'SINRdB',[-32 -32],'TxPeak',0),p.NumCycles,1);
for cycle = 1:p.NumCycles
    time = time+p.ProcessingSeconds+p.GuardSeconds;
    age = time-stamp;
    available = age<=p.MaxCSIAgeSeconds;
    [w,selected] = sdr.ofdm.muPrecode(estimate,available,p);
    row = history(cycle);
    row.Cycle = cycle; row.MU = all(selected); row.Scheduled = selected;
    row.CSIAgeSeconds = age; row.MCS = mcs;
    if any(selected)
        [frame,row] = dataSlot(cfg,ref,w,selected,mcs,cycle-1,stream,row);
        frames{cycle} = frame;
        duration = size(frame.TxIQ,1)/cfg.SampleRateHz;
    else
        % An ideal poll grants both feedback slots even when DATA is skipped.
        duration = cr.FrameLength/cfg.SampleRateHz;
    end
    timeline(end+1) = event("data-or-poll",0,time,time+duration); %#ok<AGROW>
    time = time+duration;
    [fb{cycle+1},estimate,stamp,mcs,time,timeline] = feedbackRound( ...
        cfg,control,stream,cycle+1,cycle-1,row.PayloadCRCValid,row.SINRdB, ...
        estimate,stamp,mcs,time,timeline);
    row.FeedbackAccepted = fb{cycle+1}.Accepted;
    row.FeedbackACK = fb{cycle+1}.ACK;
    history(cycle) = row;
end
errors = sum(vertcat(history.BitErrors),1);
compared = sum(vertcat(history.ComparedBits),1);
delivered = sum(vertcat(history.DeliveredBits),1);
scheduled = sum(vertcat(history.Scheduled),1);
packetErrors = scheduled-sum(vertcat(history.PayloadCRCValid),1);
per = packetErrors./scheduled; per(scheduled==0) = NaN;
ber = errors./compared; ber(compared==0) = NaN;
output = struct('history',struct2table(history),'frames',{frames}, ...
    'feedback',{fb},'timeline',struct2table(timeline));
output.metrics = struct('HardwareUsed',false,'Cycles',p.NumCycles, ...
    'BER',ber,'BitErrors',errors,'ComparedBits',compared, ...
    'ScheduledPackets',scheduled,'PacketErrors',packetErrors,'PER',per, ...
    'PayloadsDelivered',sum(vertcat(history.PayloadCRCValid),1), ...
    'PositiveACKs',sum(vertcat(history.FeedbackACK),1), ...
    'DeliveredBits',delivered,'GoodputBitsPerSecond',delivered/time, ...
    'SumGoodputBitsPerSecond',sum(delivered)/time,'ElapsedModelSeconds',time, ...
    'MUCycles',nnz([history.MU]),'FeedbackPayloadBits',77, ...
    'CSIPayloadBits',0,'IdealDataSynchronization',true, ...
    'IdealScheduleAndDataHeader',true,'CFOAndSCOModelled',false);
if fdd
    output.metrics.CSIPayloadBits = count-77;
    output.metrics.FeedbackPayloadBits = count;
    output.metrics.Duplex = "fdd";
    output.metrics.SimultaneousDuplexModelled = false;
end
end

function [info,estimate,stamp,mcs,time,timeline] = feedbackRound( ...
    cfg,control,stream,round,sequence,ack,sinr,estimate,stamp,mcs,time,timeline)
p = cfg.MU;
fdd = isfield(p,"Duplex") && p.Duplex=="fdd";
ref = sdr.ofdm.training(control);
info = struct('Accepted',[false false],'ACK',[false false], ...
    'Channel',{cell(1,2)},'TxBits',{cell(1,2)},'RxIQ',{cell(1,2)});
if fdd
    [sounding,channels] = downlinkSounding(cfg,stream);
    start = time;
    time = time+size(sounding.TxIQ,1)/cfg.SampleRateHz;
    timeline(end+1) = event("dl-sounding",0,start,time);
    soundingTime = start; % Conservative age includes all sounding and feedback.
    info.Sounding = sounding;
end
time = time+p.GuardSeconds;
for user = 1:2
    packet = struct('Type',2,'Sequence',sequence,'MCS',mcs(user), ...
        'SNRdB',max(-32,min(70.3,sinr(user))),'ACK',ack(user), ...
        'SourceAddress',p.UserAddresses(user),'DestinationAddress',cfg.DeviceAddress);
    if p.AdaptMCS && sequence~=65535
        packet.MCS = sdr.ofdm.recommendMCS(packet.SNRdB,mcs(user),cfg.Adaptive);
    end
    bits = sdr.ofdm.encodeControl(packet);
    if fdd
        bits = sdr.ofdm.muEncodeCSI(packet,channels{user},p.CSIQuantizationBits);
    end
    wave = sdr.ofdm.transmit(control, ...
        [bits;false(numel(ref.DataBins)*control.NumDataSymbols-numel(bits),1)]);
    iq = complex(zeros(numel(wave),2));
    for rx = 1:2
        if fdd
            taps = p.UplinkChannelTaps(:,user,rx)*p.BSRxResponse(rx)*p.UETxResponse(user);
        else
            taps = p.ChannelTaps(:,user,rx)*p.BSRxResponse(rx)*p.UETxResponse(user);
        end
        iq(:,rx) = filter(taps,1,wave);
    end
    iq = iq+noise(stream,size(iq),p.NoiseVariance);
    dropRow = min(round,size(p.DropFeedback,1));
    if p.DropFeedback(dropRow,user), iq(:) = 0; end
    accepted = false;
    for rx = 1:2
        decoded = sdr.ofdm.receive(iq(:,rx),control);
        if isempty(decoded.Frames), continue; end
        if fdd
            [received,h,valid] = sdr.ofdm.muDecodeCSI(decoded.Frames(1).Bits,numel(ref.ActiveBins));
        else
            [received,valid] = sdr.ofdm.decodeControl(decoded.Frames(1).Bits);
        end
        accepted = valid && received.Type==2 && received.Sequence==sequence ...
            && received.SourceAddress==p.UserAddresses(user) ...
            && received.DestinationAddress==cfg.DeviceAddress;
        if accepted, break; end
    end
    start = time;
    time = time+numel(wave)/cfg.SampleRateHz;
    delay = p.FeedbackDelaySeconds(min(round,size(p.FeedbackDelaySeconds,1)),user);
    % A report delivered after its slot deadline cannot update CSI or ACK/MCS.
    accepted = accepted && delay<=p.InterUserGuardSeconds;
    timeline(end+1) = event("feedback",user,start,time); %#ok<AGROW>
    if accepted
        if fdd
            estimate(:,user,:) = reshape(h,[],1,2);
            stamp(user) = soundingTime;
        else
            % Both RX use the SAME FFT windows and phase reference, before equalization.
            first = numel(ref.Short)+control.LongPrefix+(1:control.Nfft);
            a = fftshift(fft(iq(first,:),[],1),1)/sqrt(control.Nfft);
            b = fftshift(fft(iq(first+control.Nfft,:),[],1),1)/sqrt(control.Nfft);
            h = ((a(ref.ActiveBins,:)+b(ref.ActiveBins,:))/2) ...
                ./ref.LongGrid(ref.ActiveBins);
            estimate(:,user,:) = h.*p.Calibration;
            stamp(user) = start+(numel(ref.Short)+control.LongPrefix+control.Nfft) ...
                /cfg.SampleRateHz;
        end
        mcs(user) = received.MCS;
        info.ACK(user) = received.ACK;
        info.Channel{user} = h;
    end
    info.Accepted(user) = accepted;
    info.TxBits{user} = bits;
    info.RxIQ{user} = iq;
    time = time+p.InterUserGuardSeconds;
end
end

function [frame,row] = dataSlot(cfg,ref,w,selected,mcs,sequence,stream,row)
p = cfg.MU;
table = sdr.ofdm.mcsTable();
ns = cfg.NumDataSymbols;
grid = complex(zeros(cfg.Nfft,ns+4,2));
references = cell(1,2);
for user = find(selected)
    local = cfg; local.PeerAddress = p.UserAddresses(user);
    order = table.Order(mcs(user)+1);
    count = numel(ref.DataBins)*ns*log2(order);
    body = logical(randi(stream,[0 1],count-16,1));
    body = sdr.ofdm.stampDataIdentity(body,sequence,local);
    bits = [body;sdr.ofdm.crc16(body)];
    symbols = reshape(sdr.ofdm.modulatePayload(bits,order,cfg),[],ns);
    references{user} = struct('Bits',bits,'Symbols',symbols,'Order',order);
    grid(ref.ActiveBins,2*user-1:2*user,user) = repmat(ref.LongGrid(ref.ActiveBins),1,2);
    grid(ref.DataBins,5:end,user) = symbols;
    pilots = user:2:numel(cfg.PilotCarriers);
    grid(cfg.PilotCarriers(pilots)+cfg.Nfft/2+1,5:end,user) = ref.Pilots(pilots,:);
end
txgrid = complex(zeros(size(grid)));
for k = 1:numel(ref.ActiveBins)
    symbols = reshape(grid(ref.ActiveBins(k),:,:),ns+4,2).';
    mapped = reshape(w(k,:,:),2,2)*symbols;
    txgrid(ref.ActiveBins(k),:,:) = reshape(mapped.',1,ns+4,2);
end
time = ifft(ifftshift(txgrid,1),[],1)*sqrt(cfg.Nfft);
time = [time(end-cfg.CyclicPrefix+1:end,:,:);time];
tx = reshape(time,[],2);
scale = min(1,p.PeakAmplitude/max(abs(tx(:))));
tx = [tx*scale;zeros(cfg.GuardSamples,2)];
row.TxPeak = max(abs(tx(:)));
receivers = cell(1,2);
for user = 1:2
    iq = complex(zeros(size(tx,1),1));
    for antenna = 1:2
        taps = p.ChannelTaps(:,user,antenna)*p.BSTxResponse(antenna)*p.UERxResponse(user);
        iq = iq+filter(taps,1,tx(:,antenna));
    end
    iq = iq+noise(stream,size(iq),p.NoiseVariance);
    if ~selected(user)
        receivers{user} = struct('IQ',iq); continue;
    end
    % Synchronous slot boundaries are a stated model assumption, not acquisition.
    blocks = reshape(iq(1:(ns+4)*ref.SymbolLength),ref.SymbolLength,ns+4);
    bins = fftshift(fft(blocks(cfg.CyclicPrefix+1:end,:),[],1),1)/sqrt(cfg.Nfft);
    active = bins(ref.ActiveBins,:);
    effective = complex(zeros(numel(ref.ActiveBins),2));
    for source = 1:2
        effective(:,source) = mean(active(:,2*source-1:2*source),2) ...
            ./ref.LongGrid(ref.ActiveBins);
    end
    desired = effective(ref.DataPositions,user);
    symbols = active(ref.DataPositions,5:end)./ ...
        (desired+(abs(desired)<eps)*eps);
    bits = sdr.ofdm.demodulate(symbols,table.Order(mcs(user)+1));
    if cfg.PayloadScrambling, bits = sdr.ofdm.scrambleBits(bits(:)); end
    local = cfg; local.PeerAddress = p.UserAddresses(user);
    header = struct('Sequence',sequence,'SourceAddress',cfg.DeviceAddress, ...
        'DestinationAddress',p.UserAddresses(user));
    valid = sdr.ofdm.checkCRC16(bits) && sdr.ofdm.matchesDataIdentity(bits,header,local);
    row.PayloadCRCValid(user) = valid;
    row.ComparedBits(user) = numel(bits);
    row.BitErrors(user) = nnz(bits~=references{user}.Bits);
    if valid, row.DeliveredBits(user) = numel(bits)-40; end
    delta = symbols-references{user}.Symbols;
    row.EVMPct(user) = 100*sqrt(sum(abs(delta(:)).^2) ...
        /sum(abs(references{user}.Symbols(:)).^2));
    % Repeated effective training estimates receiver noise without a payload oracle.
    noisePower = mean(abs(active(:,2*user)-active(:,2*user-1)).^2,'all')/2;
    sinr = abs(desired).^2./max(abs(effective(ref.DataPositions,3-user)).^2+noisePower,eps);
    row.SINRdB(user) = 10*log10(1/mean(1./max(sinr,eps)));
    receivers{user} = struct('IQ',iq,'Bits',bits,'Symbols',symbols, ...
        'EffectiveChannel',effective,'PayloadCRCValid',valid);
end
frame = struct('TxIQ',tx,'Precoder',w,'TxScale',scale,'Receivers',{receivers}, ...
    'Reference',{references});
end

function value = noise(stream,shape,variance)
value = sqrt(variance/2)*(randn(stream,shape)+1j*randn(stream,shape));
end

function value = event(kind,user,start,finish)
value = struct('Kind',kind,'User',user,'StartSeconds',start,'EndSeconds',finish);
end

function validateModel(cfg)
p = cfg.MU;
sdr.ofdm.validateNumerology(cfg);
if isfield(p,"Duplex") && p.Duplex=="fdd"
    validateattributes(p.CSIQuantizationBits,{'numeric'},{'scalar','integer','>=',4,'<=',16});
    validateattributes(p.UplinkChannelTaps,{'numeric'},{'finite','nonempty'});
    assert(size(p.UplinkChannelTaps,2)==2 && size(p.UplinkChannelTaps,3)==2 ...
        && size(p.UplinkChannelTaps,1)<=cfg.CyclicPrefix+1,'sdr:ofdm:MUConfig','Invalid UL taps.');
    assert(p.DownlinkFrequencyHz~=p.UplinkFrequencyHz,'sdr:ofdm:MUConfig','FDD frequencies must differ.');
    validateattributes(p.DownlinkFrequencyHz,{'numeric'},{'scalar','real','finite','positive'});
    validateattributes(p.UplinkFrequencyHz,{'numeric'},{'scalar','real','finite','positive'});
end
validateattributes(p.NumCycles,{'numeric'},{'scalar','integer','>=',1,'<=',65535});
validateattributes(p.ChannelTaps,{'numeric'},{'finite','nonempty'});
assert(size(p.ChannelTaps,2)==2 && size(p.ChannelTaps,3)==2 ...
    && size(p.ChannelTaps,1)<=cfg.CyclicPrefix+1,'sdr:ofdm:MUConfig', ...
    'Use reciprocal taps(lag,user,BS antenna) within the cyclic prefix.');
for name = ["BSTxResponse","BSRxResponse","UETxResponse","UERxResponse","Calibration"]
    value = p.(name);
    assert(isrow(value) && numel(value)==2 && all(isfinite(value) & abs(value)>0), ...
        'sdr:ofdm:MUConfig','Responses and calibration must be nonzero complex pairs.');
end
for name = ["NoiseVariance","Alpha","MaxCSIAgeSeconds","ProcessingSeconds", ...
        "GuardSeconds","InterUserGuardSeconds"]
    validateattributes(p.(name),{'numeric'},{'scalar','real','finite','nonnegative'});
end
validateattributes(p.TotalGridPower,{'numeric'},{'scalar','real','finite','positive'});
validateattributes(p.PeakAmplitude,{'numeric'},{'scalar','real','finite','positive','<=',1});
validateattributes(p.InitialMCS,{'numeric'},{'scalar','integer','>=',0,'<=',5});
validateattributes(p.MinRelativeSingularValue,{'numeric'},{'scalar','real','>',0,'<=',1});
assert(isscalar(string(p.Precoder)) && any(string(p.Precoder)==["zf","rzf"]), ...
    'sdr:ofdm:MUConfig','Select zf or rzf.');
assert(isrow(p.UserAddresses) && numel(p.UserAddresses)==2 ...
    && numel(unique([cfg.DeviceAddress p.UserAddresses]))==3 ...
    && all(p.UserAddresses==fix(p.UserAddresses) & p.UserAddresses>=0 & p.UserAddresses<=15), ...
    'sdr:ofdm:MUConfig','BS and UE addresses must be distinct 4-bit values.');
assert(ismatrix(p.DropFeedback) && size(p.DropFeedback,2)==2 && ~isempty(p.DropFeedback) ...
    && all(ismember(p.DropFeedback(:),[0 1])), 'sdr:ofdm:MUConfig','Invalid feedback erasure mask.');
validateattributes(p.FeedbackDelaySeconds,{'numeric'},{'2d','real','finite','nonnegative','nonempty'});
assert(size(p.FeedbackDelaySeconds,2)==2,'sdr:ofdm:MUConfig','Use one delay column per UE.');
assert(~cfg.IQCalibration && ~cfg.CompensateIQ && cfg.TimingBackoff==0, ...
    'sdr:ofdm:MUConfig','This synchronous direct-channel model requires IQ correction off and zero timing backoff.');
end

function [info,channels] = downlinkSounding(cfg,stream)
% Orthogonal, unprecoded repeated LTFs; each UE sees only its scalar IQ.
p = cfg.MU;
ref = sdr.ofdm.training(cfg);
grid = complex(zeros(cfg.Nfft,4,2));
for antenna = 1:2
    grid(ref.ActiveBins,2*antenna-1:2*antenna,antenna) = repmat(ref.LongGrid(ref.ActiveBins),1,2);
end
blocks = ifft(ifftshift(grid,1),[],1)*sqrt(cfg.Nfft);
blocks = [blocks(end-cfg.CyclicPrefix+1:end,:,:);blocks];
tx = reshape(blocks,[],2);
scale = min(1,p.PeakAmplitude/max(abs(tx(:))));
tx = [tx*scale;zeros(cfg.GuardSamples,2)];
channels = cell(1,2); receivers = cell(1,2);
for user = 1:2
    iq = complex(zeros(size(tx,1),1));
    for antenna = 1:2
        taps = p.ChannelTaps(:,user,antenna)*p.BSTxResponse(antenna)*p.UERxResponse(user);
        iq = iq+filter(taps,1,tx(:,antenna));
    end
    iq = iq+noise(stream,size(iq),p.NoiseVariance);
    blocks = reshape(iq(1:4*ref.SymbolLength),ref.SymbolLength,4);
    bins = fftshift(fft(blocks(cfg.CyclicPrefix+1:end,:),[],1),1)/sqrt(cfg.Nfft);
    h = complex(zeros(numel(ref.ActiveBins),2));
    for antenna = 1:2
        h(:,antenna) = mean(bins(ref.ActiveBins,2*antenna-1:2*antenna),2) ...
            ./ref.LongGrid(ref.ActiveBins)/scale;
    end
    channels{user} = h;
    receivers{user} = struct('IQ',iq,'ChannelEstimate',h);
end
info = struct('TxIQ',tx,'TxScale',scale,'Receivers',{receivers});
end
