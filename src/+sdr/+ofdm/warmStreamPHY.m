function [report,diagnostics] = warmStreamPHY(cfg,blockSamples)
%WARMSTREAMPHY Exercise existing PHY/controller on local IQ before starting RF.
% No hardware, user payload, persistent files, or global RNG changes.
timer = tic;
role = "self";
if isfield(cfg,'StreamRole'), role = string(cfg.StreamRole); end
assert(isscalar(role) && any(role==["self","sender","receiver"]), ...
    'sdr:ofdm:StreamRole','Select self, sender or receiver stream role.');
assert(role=="self" || ~isfield(cfg.Radio,'Normalization') || ...
    string(cfg.Radio.Normalization)~="auto",'sdr:ofdm:DistributedAutoLevel', ...
    'Distributed warmup cannot calibrate a remote RF channel. Select explicit rms or peak.');
% Warmup validates PHY/MAC only; real level calibration uses live RX later.
if isfield(cfg.Radio,'Normalization') && string(cfg.Radio.Normalization)=="auto"
    plan = sdr.ofdm.autoTXPlan(cfg);
    cfg.Radio.Normalization = "rms";
    cfg.Radio.RMSAmplitude = plan.InitialRMSAmplitude;
end
factor = sdr.plutoHostFactor(cfg.Radio);
info = sdr.ofdm.validateNumerology(cfg);
assert(info.NumDataCarriers*cfg.NumDataSymbols>32,'sdr:ofdm:StreamPayload', ...
    'DATA must hold sequence, CRC and payload.');
coefficients = 1;
if factor>1, [~,coefficients] = sdr.resampleIQ(zeros(64*factor,1),1,factor); end
% A causal RX FIR delays the frame; receive also needs the final CP margin.
filterDelay = ceil((numel(coefficients)-1)/(2*factor));
padding = max(cfg.GuardSamples,filterDelay+cfg.CyclicPrefix);
for order = [2 4 16 64 256 1024]
    current = cfg; current.ModulationOrder = order; current.MaxFrames = 1;
    body = false(info.NumDataCarriers*cfg.NumDataSymbols*log2(order)-16,1);
    waveform = sdr.ofdm.transmit(current,[body;sdr.ofdm.crc16(body)]);
    padded = [zeros(padding,1);waveform;zeros(padding,1)];
    if factor>1, padded = sdr.resampleIQ(padded,factor,1); end
    filtered = filter(coefficients,1,padded);
    decoded = sdr.ofdm.receive(filtered(1:factor:end),current);
    assert(~isempty(decoded.Frames) && sdr.ofdm.checkCRC16(decoded.Frames(1).Bits), ...
        'sdr:ofdm:Warmup','Offline PHY warmup did not decode MCS %d (modulation order %d).', ...
        find([2 4 16 64 256 1024]==order,1)-1,order);
    sdr.ofdm.modulate(decoded.Frames(1).Bits,order);
end
control = sdr.ofdm.controlConfig(cfg);
if role~="self"
    [report,diagnostics] = warmDistributed(cfg,blockSamples,info,control);
    report.Role = role;
    report.Seconds = toc(timer);
    return;
end
link = sdr.ofdm.AdaptiveStream(cfg,blockSamples);
% Model valid peer feedback selecting every existing MCS; no private state edits.
for nextMCS = [1 2 3 4 5 0]
    sequence = link.Sequence;
    link.accept(link.nextBlock(0),false);
    link.nextBlock(0); % Remove the model receiver's independently formed reply.
    packet = struct('Type',2,'Sequence',sequence,'MCS',nextMCS,'SNRdB',40,'ACK',true);
    link.accept(pack(controlWaveform(packet,cfg,control,info),cfg,blockSamples),false);
end
% Exercise failed CRC/NACK before RF as well as successful data paths.
sequence = link.Sequence;
link.nextBlock(0);
current = cfg; current.ModulationOrder = 2;
body = false(info.NumDataCarriers*cfg.NumDataSymbols-16,1);
body = sdr.ofdm.stampDataIdentity(body,sequence,cfg);
bits = [body;sdr.ofdm.crc16(body)]; bits(end) = ~bits(end);
data = sdr.ofdm.transmit(current,bits);
header = controlWaveform(struct('Type',1,'Sequence',sequence,'MCS',0,'SNRdB',0,'ACK',false),cfg,control,info);
link.accept(pack([zeros(cfg.GuardSamples,1);header;zeros(cfg.GuardSamples,1);data],cfg,blockSamples),false);
link.accept(link.nextBlock(0),false);
link.nextBlock(0); link.advance(11);
link.nextBlock(12); link.advance(23);
assert(link.FeedbackAccepted==7 && link.CRCFailures==1 && link.Timeouts==2, ...
    'sdr:ofdm:Warmup','Offline controller warmup failed.');
diagnostics = link.Diagnostics;
report = struct('Enabled',true,'HardwareUsed',false,'Seconds',toc(timer), ...
    'ModulationOrders',[2 4 16 64 256 1024],'ClosedLoopCycles',9, ...
    'Role',role,'Distributed',false);
end
function [report,diagnostics] = warmDistributed(cfg,blockSamples,info,control)
% Exercise separate endpoint state and real reverse IQ, never a shared ACK.
pipelineCfg = cfg;
pipelined = isfield(cfg,'StreamPipelinedFeedback') && cfg.StreamPipelinedFeedback;
cfg.StreamPipelinedFeedback = false;
senderCfg = cfg; senderCfg.Mode = "simulation"; senderCfg.StreamRole = "sender";
sender = sdr.ofdm.AdaptiveStream(senderCfg,blockSamples);
receiverCfg = senderCfg; receiverCfg.StreamRole = "receiver";
diagnostics = struct([]);
orders = [2 4 16 64 256 1024];
for nextMCS = [1 2 3 4 5 0]
    % A model-only receiver threshold fixture chooses each supported MCS.
    % It changes neither the caller's thresholds nor the sender's private state.
    receiverCfg.Adaptive.ThresholdsSNRdB = [-1e6+(0:nextMCS),1e6+(0:4-nextMCS)];
    receiver = sdr.ofdm.AdaptiveStream(receiverCfg,blockSamples);
    receiver.accept(sender.nextBlock(0),false);
    assert(receiver.DeliveredFrames==1 && receiver.CRCFailures==0, ...
        'sdr:ofdm:Warmup','Distributed warmup did not decode DATA.');
    feedback = receiver.nextBlock(0);
    assert(~isempty(feedback),'sdr:ofdm:Warmup','Distributed warmup did not create feedback IQ.');
    sender.accept(feedback,false);
    assert(sender.CurrentMCS==nextMCS,'sdr:ofdm:Warmup', ...
        'Distributed warmup did not apply decoded feedback MCS.');
    if isempty(diagnostics), diagnostics = receiver.Diagnostics;
    else, diagnostics(end+1) = receiver.Diagnostics; %#ok<AGROW> Six supported MCS only.
    end
end
assert(isequal([diagnostics.MCS],0:5),'sdr:ofdm:Warmup', ...
    'Distributed warmup did not exercise every supported MCS.');
% Warm the receiver NACK and sender timeout paths with independent IQ as well.
sequence = sender.Sequence; sender.nextBlock(0);
receiverCfg.Adaptive.ThresholdsSNRdB = 1e6+(0:5);
receiver = sdr.ofdm.AdaptiveStream(receiverCfg,blockSamples);
current = cfg; current.ModulationOrder = 2;
body = sdr.ofdm.stampDataIdentity(false(info.NumDataCarriers*cfg.NumDataSymbols-16,1),sequence,cfg);
bits = [body;sdr.ofdm.crc16(body)]; bits(end) = ~bits(end);
data = sdr.ofdm.transmit(current,bits);
header = controlWaveform(struct('Type',1,'Sequence',sequence,'MCS',0,'SNRdB',0,'ACK',false),cfg,control,info);
receiver.accept(pack([zeros(cfg.GuardSamples,1);header;zeros(cfg.GuardSamples,1);data],cfg,blockSamples),false);
sender.accept(receiver.nextBlock(0),false);
diagnostics(end+1) = receiver.Diagnostics;
sender.nextBlock(0); sender.advance(11);
sender.nextBlock(12); sender.advance(23);
assert(sender.FeedbackAccepted==7 && sender.DeliveredFrames==6 && ...
    receiver.CRCFailures==1 && sender.Timeouts==2, ...
    'sdr:ofdm:Warmup','Distributed controller warmup failed.');
report = struct('Enabled',true,'HardwareUsed',false,'Distributed',true, ...
    'ModulationOrders',orders,'ClosedLoopCycles',9,'MCSExercised',0:5, ...
    'RolesWarmed',["sender","receiver"],'FeedbackAccepted',sender.FeedbackAccepted, ...
    'SenderFrames',sender.DeliveredFrames,'ReceiverFrames',sum([diagnostics.PayloadCRCValid]), ...
    'CRCFailures',receiver.CRCFailures,'Timeouts',sender.Timeouts,'CalibrationUsed',false);
report.PipelinedWarmup = pipelined;
if pipelined
    report.Pipeline = warmPipeline(pipelineCfg,blockSamples);
end
end
function report = warmPipeline(cfg,blockSamples)
% Prime asynchronous DATA/feedback and expiry without changing real counters.
cfg.Mode = "simulation"; cfg.StreamRole = "sender";
sender = sdr.ofdm.AdaptiveStream(cfg,blockSamples);
cfg.StreamRole = "receiver";
receiver = sdr.ofdm.AdaptiveStream(cfg,blockSamples);
interval = cfg.StreamDataIntervalSeconds;
timeout = cfg.StreamFeedbackTimeoutSeconds;
for k = 0:3
    now = k*interval+0.001;
    sender.advance(now);
    block = sender.nextBlock(now);
    assert(~isempty(block),'sdr:ofdm:Warmup','Pipelined DATA paused while waiting for feedback.');
    receiver.accept(block,false,now+0.005);
    feedback = receiver.nextBlock(now+0.007);
    if mod(k,2)==0, sender.accept(feedback,false,now+0.01); end
end
sender.advance(4*interval+timeout);
assert(sender.FeedbackAccepted==2 && receiver.DeliveredFrames==4 && sender.Timeouts==2, ...
    'sdr:ofdm:Warmup','Offline pipelined feedback warmup failed.');
report = struct('HardwareUsed',false,'DataFrames',receiver.DeliveredFrames, ...
    'FeedbackAccepted',sender.FeedbackAccepted,'Timeouts',sender.Timeouts);
end
function waveform = controlWaveform(packet,cfg,control,info)
packet = sdr.ofdm.addressControl(packet,cfg);
bits = sdr.ofdm.encodeControl(packet);
waveform = sdr.ofdm.transmit(control, ...
    [bits;false(info.NumDataCarriers*control.NumDataSymbols-numel(bits),1)]);
end
function block = pack(waveform,cfg,blockSamples)
factor = sdr.plutoHostFactor(cfg.Radio);
if factor>1, waveform = sdr.resampleIQ(waveform,factor,1); end
waveform = sdr.ofdm.normalizeTX(waveform,cfg);
block = complex(zeros(blockSamples,1));
block(1:numel(waveform)) = waveform;
end
