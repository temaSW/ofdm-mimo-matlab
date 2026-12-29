function mimoStreamPHYProcess(jobDirectory)
%MIMOSTREAMPHYPROCESS Frame generation/decoding outside the native I/O process.
output = struct('GeneratedPackets',0,'TransmittedPackets',0,'FeedbackAccepted',0, ...
    'PositiveACKs',0,'NegativeACKs',0,'DataCRCFrames',0,'FeedbackEnqueued',0, ...
    'ScheduleMisses',0,'TXBackpressure',0,'DuplicateFrames',0,'StaleFeedback',0, ...
    'History',struct([]),'References',struct([]),'StopReason',"", ...
    'DecoderStatistics',struct(),'ElapsedSeconds',0,'PHYWarmupSeconds',0, ...
    'WarmupLastDataDecodeSeconds',NaN,'CurrentMCS',NaN,'MCSChanges',0);
result = struct('Error',"",'output',output);
resources = containers.Map('KeyType','char','ValueType','any');
resources('TX') = []; resources('RX') = []; resources('Control') = [];
cleanup = onCleanup(@()closeResources(resources));
peer = "";
role = ""; decoder = []; latestFrame = []; latestFeedback = []; clock = [];
liveClock = tic; liveState = "ready";
try
    saved = load(fullfile(jobDirectory,'config.mat'));
    required = {'cfg','phy','Role','ProtocolSeconds','TailSeconds', ...
        'DataIntervalSeconds','PHYDelaySeconds','PeerDirectory','ParentPID'};
    assert(all(isfield(saved,required)),'sdr:ofdm:MIMOStreamPHYConfig','Incomplete PHY job.');
    cfg = saved.cfg; phy = saved.phy; peer = string(saved.PeerDirectory);
    role = string(saved.Role); sender = role=="sender";
    assert(any(role==["sender","receiver"]) && string(phy.Mode)=="simulation", ...
        'sdr:ofdm:MIMOStreamPHYConfig','PHY must be pure IQ with an explicit role.');
    sdr.ofdm.validateMIMOConfig(phy);
    [~,feedbackRadio] = sdr.ofdm.mimoRealtimeProfiles(phy);
    acm = sdr.ofdm.MIMOStreamACM(phy);
    entries = sdr.ofdm.mcsTable();
    result.output.CurrentMCS = acm.CurrentMCS;
    assert(isfinite(saved.ProtocolSeconds) && saved.ProtocolSeconds>0 ...
        && saved.ProtocolSeconds+saved.TailSeconds+2<=3600 ...
        && saved.DataIntervalSeconds>=0.02 && saved.TailSeconds>=0 ...
        && saved.TailSeconds<=3 && saved.PHYDelaySeconds>=0 ...
        && saved.PHYDelaySeconds<=1,'sdr:ofdm:MIMOStreamPHYConfig','Invalid bounded timing.');
    tx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'tx.bin'),cfg,"tx",Role="producer");
    rx = sdr.ofdm.NativeIQMailbox(fullfile(jobDirectory,'rx.bin'),cfg,"rx",Role="consumer");
    control = sdr.ofdm.ViewerControl(fullfile(jobDirectory,'control.bin'));
    resources('TX') = tx; resources('RX') = rx; resources('Control') = control;
    kind = "data"; if sender, kind = "feedback"; end
    decoder = sdr.ofdm.MIMOStreamDecoder(phy,Kind=kind);
    feedbackConfig = sdr.ofdm.controlConfig(phy);
    feedbackRef = sdr.ofdm.training(feedbackConfig);
    feedbackBits = numel(feedbackRef.DataBins)*feedbackConfig.NumDataSymbols;
    warmClock = tic;
    % Warm actual generation/framing paths on ideal independent model IQ.
    warm = phy; warm.Seed = 7349;
    warm.Simulation.SNRdB = 65;
    warm.Simulation.SampleClockOffsetPPM = 0;
    % Exercise CFO/noise/pilot timing and the configured timing backoff too.
    % Repeated calls let MATLAB finish hot-path specialization before RF.
    warm.Simulation.NumFrames = 1;
    packet = sdr.ofdm.addressControl(struct('Type',2,'Sequence',0,'MCS',1, ...
        'SNRdB',30,'ACK',true),phy);
    warmWave = feedbackWave(packet,feedbackConfig,feedbackBits);
    warmDataDecoder = sdr.ofdm.MIMOStreamDecoder(phy);
    warmFeedbackDecoder = sdr.ofdm.MIMOStreamDecoder(phy,Kind="feedback");
    warmWave = [warmWave;zeros(cfg.BlockSamples-numel(warmWave),1)];
    for pass = 1:24
        % Warm every enabled QAM order before starting the USB owners.
        warm.ModulationOrder = entries.Order(mod(pass-1,6)+1);
        warmIQ = sdr.ofdm.mimoTransmit(warm,[],0);
        warmIQ = sdr.ofdm.mimoImpair(warmIQ,warm);
        warmIQ = [warmIQ;zeros(cfg.BlockSamples-size(warmIQ,1),2)]; %#ok<AGROW> Pad each fresh model capture to one fixed block.
        meta = struct('Index',pass,'ElapsedSeconds',0,'ReadSeconds',0, ...
            'Discontinuity',false,'IPCSequence',pass,'Channels',[1 2], ...
            'SamplesPerChannel',cfg.BlockSamples,'ChannelSchemaVersion',2);
        warmFrames = warmDataDecoder.accept(warmIQ,meta);
        assert(~isempty(warmFrames) && warmFrames(1).PayloadCRCValid, ...
            'sdr:ofdm:MIMOStreamWarmup','Model MIMO warmup failed.');
        result.output.WarmupLastDataDecodeSeconds = warmFrames(end).DecodeSeconds;
        meta.Channels = 1;
        warmFrames = warmFeedbackDecoder.accept(warmWave,meta);
        assert(~isempty(warmFrames),'sdr:ofdm:MIMOStreamWarmup','Model FB warmup failed.');
        dataBlock(warm,cfg.BlockSamples,pass);
    end
    result.output.PHYWarmupSeconds = toc(warmClock);
    sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'phy-ready.mat'), ...
        struct('PID',feature('getpid'),'Role',role));
    publishLive(0,true);
    waitClock = tic;
    while ~(isfile(fullfile(jobDirectory,'go')) ...
            && isfile(fullfile(jobDirectory,'io-started.mat')) ...
            && (strlength(peer)==0 || isfile(fullfile(peer,'io-started.mat'))))
        if stopped(control,jobDirectory,saved.ParentPID)
            result.output.StopReason = "StoppedBeforeGo"; break;
        end
        assert(toc(waitClock)<240,'sdr:ofdm:MIMOStreamStartTimeout','Timed out waiting for I/O.');
        pause(0.005);
    end
    if strlength(result.output.StopReason)==0
        clock = tic; parentClock = tic; alive = true; nextData = 0; sequence = 0;
        liveState = "running";
        pendingFeedback = []; seen = false(1,65536);
        maxPackets = ceil(saved.ProtocolSeconds/saved.DataIntervalSeconds)+1;
        assert(maxPackets<=65536,'sdr:ofdm:MIMOStreamSequence','Sequence wrap is not supported within one session.');
        while toc(clock)<saved.ProtocolSeconds+saved.TailSeconds
            command = control.read();
            if toc(parentClock)>1
                alive = parentAlive(saved.ParentPID); parentClock = tic;
            end
            if command.Stop || isfile(fullfile(jobDirectory,'stop')) || ~alive
                result.output.StopReason = "StopRequested"; break;
            end
            now = toc(clock);
            if sender && now<saved.ProtocolSeconds && now>=nextData && sequence<maxPackets
                elapsedSlots = floor((now-nextData)/saved.DataIntervalSeconds);
                result.output.ScheduleMisses = result.output.ScheduleMisses+elapsedSlots;
                nextData = nextData+(elapsedSlots+1)*saved.DataIntervalSeconds;
                txPhy = phy; txPhy.ModulationOrder = entries.Order(acm.CurrentMCS+1);
                [block,reference] = dataBlock(txPhy,cfg.BlockSamples,sequence);
                result.output.GeneratedPackets = result.output.GeneratedPackets+1;
                if tx.write(block)
                    result.output.TransmittedPackets = result.output.TransmittedPackets+1;
                    acm.noteTransmitted(sequence);
                    item = struct('Sequence',sequence,'Bits',reference.Bits, ...
                        'MCS',reference.Header.MCS,'ModulationOrder',txPhy.ModulationOrder);
                    if isempty(result.output.References), result.output.References = item;
                    else, result.output.References(end+1) = item; end
                else
                    result.output.TXBackpressure = result.output.TXBackpressure+1;
                end
                sequence = sequence+1;
            end
            if ~sender && ~isempty(pendingFeedback) && tx.write(pendingFeedback)
                result.output.FeedbackEnqueued = result.output.FeedbackEnqueued+1;
                pendingFeedback = [];
            end
            [iq,meta] = rx.read();
            if ~isempty(iq)
                if saved.PHYDelaySeconds>0, pause(saved.PHYDelaySeconds); end
                frames = decoder.accept(iq,meta);
                for k = 1:numel(frames)
                    frame = frames(k); seq = frame.Packet.Sequence; index = seq+1;
                    if sender
                        [accepted,reason] = acm.acceptFeedback(frame.Bits);
                        if ~accepted
                            if reason=="duplicate"
                                result.output.DuplicateFrames = result.output.DuplicateFrames+1;
                            else
                                result.output.StaleFeedback = result.output.StaleFeedback+1;
                            end
                            continue;
                        end
                        result.output.CurrentMCS = acm.CurrentMCS;
                        result.output.MCSChanges = acm.MCSChanges;
                        result.output.FeedbackAccepted = result.output.FeedbackAccepted+1;
                        result.output.PositiveACKs = result.output.PositiveACKs+double(frame.Packet.ACK);
                        result.output.NegativeACKs = result.output.NegativeACKs+double(~frame.Packet.ACK);
                        latestFeedback = struct('Sequence',seq,'Ack',logical(frame.Packet.ACK), ...
                            'SNRdB',frame.Packet.SNRdB,'DecodeSeconds',frame.DecodeSeconds, ...
                            'Symbols',frame.Decoded.Frames(1).Symbols, ...
                            'RecommendedMCS',frame.Packet.MCS,'NextTxMCS',acm.CurrentMCS);
                        item = struct('Sequence',seq,'Ack',logical(frame.Packet.ACK), ...
                            'DecodeSeconds',frame.DecodeSeconds,'ReportedSINRdB',frame.Packet.SNRdB, ...
                            'RecommendedMCS',frame.Packet.MCS,'NextTxMCS',acm.CurrentMCS);
                    else
                        if seen(index)
                            result.output.DuplicateFrames = result.output.DuplicateFrames+1; continue;
                        end
                        seen(index) = true;
                        decoded = frame.Decoded;
                        [recommendation,smoothedSINR] = acm.recommend(decoded,toc(clock));
                        latestFrame = struct('Sequence',seq,'PayloadCRCValid',frame.PayloadCRCValid, ...
                            'Symbols',decoded.Symbols,'PostEqualizationSINRdB',decoded.PostEqualizationSINRdB, ...
                            'CFOHz',decoded.CFOHz,'ConditionNumber',decoded.ConditionNumber, ...
                            'DecisionEVMPct',decoded.DecisionEVMPct,'DecodeSeconds',frame.DecodeSeconds, ...
                            'InputSpectrumDb',decoded.InputSpectrumDb,'FrequencyHz',decoded.FrequencyHz, ...
                            'SymbolInputSpectrumDb',decoded.SymbolInputSpectrumDb);
                        latestFrame.MCS = frame.Packet.MCS;
                        latestFrame.ModulationOrder = entries.Order(frame.Packet.MCS+1);
                        latestFrame.SmoothedSINRdB = smoothedSINR;
                        latestFrame.RecommendedMCS = recommendation;
                        result.output.DataCRCFrames = result.output.DataCRCFrames+double(frame.PayloadCRCValid);
                        item = struct('Sequence',seq,'PayloadCRCValid',frame.PayloadCRCValid, ...
                            'Bits',frame.Bits,'PostEqualizationSINRdB',decoded.PostEqualizationSINRdB, ...
                            'DecodeSeconds',frame.DecodeSeconds,'CFOHz',decoded.CFOHz, ...
                            'ConditionNumber',decoded.ConditionNumber,'StartSample',frame.StartSample);
                        item.MCS = frame.Packet.MCS;
                        item.ModulationOrder = entries.Order(frame.Packet.MCS+1);
                        item.SmoothedSINRdB = smoothedSINR;
                        item.RecommendedMCS = recommendation;
                        packet = sdr.ofdm.addressControl(struct('Type',2,'Sequence',seq, ...
                            'MCS',recommendation,'SNRdB',smoothedSINR,'ACK',frame.PayloadCRCValid),phy);
                        wave = feedbackWave(packet,feedbackConfig,feedbackBits);
                        wave = sdr.normalizePlutoTX(wave,feedbackRadio);
                        block = [wave;zeros(cfg.BlockSamples-numel(wave),1)];
                        if isempty(pendingFeedback) && tx.write(block)
                            result.output.FeedbackEnqueued = result.output.FeedbackEnqueued+1;
                        else
                            % Keep a bounded one-packet tail; report superseded FB.
                            if ~isempty(pendingFeedback)
                                result.output.TXBackpressure = result.output.TXBackpressure+1;
                            end
                            pendingFeedback = block;
                        end
                    end
                    if isempty(result.output.History), result.output.History = item;
                    elseif numel(result.output.History)<maxPackets+32
                        result.output.History(end+1) = item;
                    end
                end
            else
                pause(0.001);
            end
            publishLive(toc(clock),false);
        end
        result.output.ElapsedSeconds = toc(clock);
        if strlength(result.output.StopReason)==0, result.output.StopReason = "DurationComplete"; end
    end
    result.output.DecoderStatistics = decoder.Statistics;
    result.output.MailboxStats = struct('TX',tx.stats(),'RX',rx.stats());
catch exception
    result.Error = string(getReport(exception,'extended','hyperlinks','off'));
    result.output.StopReason = "Error";
    if ~isempty(clock), result.output.ElapsedSeconds = toc(clock); end
    touchStop(jobDirectory); if strlength(peer)>0, touchStop(peer); end
end
liveState = "stopped";
if strlength(result.Error)>0, liveState = "error"; end
publishLive(result.output.ElapsedSeconds,true);
closeResources(resources); clear cleanup;
sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'phy-result.mat'),result);

    function publishLive(elapsedSeconds,force)
        if ~force && toc(liveClock)<0.2, return; end
        liveClock = tic;
        names = {'GeneratedPackets','TransmittedPackets','FeedbackAccepted', ...
            'PositiveACKs','NegativeACKs','DataCRCFrames','FeedbackEnqueued','CurrentMCS','MCSChanges'};
        snapshot = struct('SchemaVersion',1,'UTC',liveUTC(),'Role',role, ...
            'State',liveState,'Error',result.Error,'ElapsedSeconds',elapsedSeconds, ...
            'DecoderStatistics',struct(),'LatestFrame',latestFrame,'LatestFeedback',latestFeedback);
        for field = 1:numel(names)
            snapshot.(names{field}) = result.output.(names{field});
        end
        if ~isempty(decoder), snapshot.DecoderStatistics = decoder.Statistics; end
        % Telemetry is best effort and must not interrupt the radio service.
        try
            sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'phy-live.mat'),snapshot);
        catch
            % Retry a transient viewer failure on the next bounded update.
        end
    end
end

function value = liveUTC()
value = string(datetime('now','TimeZone','UTC','Format',"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"));
end

function [block,reference] = dataBlock(phy,samples,sequence)
phy.Seed = phy.Seed+10*sequence;
[wave,reference] = sdr.ofdm.mimoTransmit(phy,[],sequence);
combinedRMS = sqrt(mean(sum(abs(wave).^2,2)));
radio = phy.Radio; radio.RMSAmplitude = phy.Radio.RMSAmplitude/sqrt(2);
scale = Inf;
for channel = 1:2
    [~,level] = sdr.normalizePlutoTX(wave(:,channel),radio, ...
        ReferenceRMSAmplitude=combinedRMS/sqrt(2));
    scale = min(scale,level.AppliedScale);
end
assert(size(wave,1)<=samples,'sdr:ofdm:MIMOStreamFrame','DATA exceeds the native block.');
block = [wave*scale;zeros(samples-size(wave,1),2)];
end

function wave = feedbackWave(packet,cfg,capacity)
bits = sdr.ofdm.encodeControl(packet);
wave = sdr.ofdm.transmit(cfg,[bits;false(capacity-numel(bits),1)]);
end

function yes = stopped(control,directory,parentPID)
command = control.read();
yes = command.Stop || isfile(fullfile(directory,'stop')) || ~parentAlive(parentPID);
end

function yes = parentAlive(pid)
yes = true;
if pid<=0, return; end
try
    process = System.Diagnostics.Process.GetProcessById(pid);
    yes = ~process.HasExited; process.Dispose();
catch
    yes = false;
end
end

function touchStop(directory)
fid = fopen(fullfile(directory,'stop'),'w'); if fid>=0, fclose(fid); end
end

function closeResources(resources)
keys = resources.keys;
for k = 1:numel(keys)
    resource = resources(keys{k});
    if ~isempty(resource), resource.close(); resources(keys{k}) = []; end
end
end
