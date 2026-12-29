function output = muFastSimulation(cfg)
%MUFASTSIMULATION Route scalar UE streams through configured transport owners.
nodes = sdr.ofdm.muFastNodes(cfg);
plan = sdr.ofdm.muFastFeedbackPlan(cfg); scheduled = plan.Version==1;
clocks = sdr.ofdm.muFastModelClocks(cfg);
if ~scheduled
    assert(~any([clocks.SampleRateOffsetPPM clocks.OriginSamples0 clocks.StartDelaySamples ...
        clocks.CFOHz clocks.DeliveryDelaySeconds]),'sdr:ofdm:MUFastModelClocks', ...
        'Nonzero model clocks require the version1 sample-clock schedule.');
end
bs = sdr.ofdm.MUFastState(cfg,"bs"); bs.begin(0);
paired = nodes.Topology=="paired";
if paired
    peer = sdr.ofdm.MUFastState(cfg,"ue"); peer.begin(0);
else
    peers = cell(1,2);
    for user = 1:2
        peers{user} = sdr.ofdm.MUFastUE(cfg,user); peers{user}.begin(0);
    end
end
now = 0; schedules = {}; observations = {}; modelError = "";
availableSamples=[NaN NaN];
dl = reshape(cfg.MU.ChannelTaps(1,:,:),2,2);
ul = reshape(cfg.MU.UplinkChannelTaps(1,:,:),2,2);
for k = 1:4*cfg.Fast.MaxCycles+4
    if bs.Phase=="waiting"
        now=max(now,bs.NextSoundingAt);
        if now>=cfg.Fast.MaxSeconds, modelError="Model session time budget exhausted while pacing."; break; end
        bs.poll(now);
    end
    if scheduled && now>=cfg.Fast.MaxSeconds
        modelError = "Model session time budget exhausted."; break;
    end
    [wave,packet] = bs.takeTX();
    if ~isempty(wave)
        responseStageAt = now;
        commonStart=round(now*cfg.SampleRateHz);
        kind = "CSI";
        if packet.Kind=="DATA", kind = "ACK"; end
        if scheduled
            referenceEnd = commonStart+packet.FrameSamples;
            lastActive = find(any(abs(wave)>0,2),1,'last');
            count = ceil(lastActive/plan.BlockSamples)*plan.BlockSamples;
            if now+count/cfg.SampleRateHz>cfg.Fast.MaxSeconds
                now = cfg.Fast.MaxSeconds; modelError = "Model session time budget exhausted before downlink."; break;
            end
            wave = wave(1:count,:);
            now = now+count/cfg.SampleRateHz;
        else
            now = now+.001;
            referenceEnd=commonStart+packet.FrameSamples;
        end
        % Model physical RX columns per owner, then dispatch by configured channel.
        observation=cell(1,2);
        for device = nodes.Devices([nodes.Devices.Role]=="ue")
            inputs=cell(1,numel(device.RXChannels));
            for user = device.UEIDs
                column = device.RXChannels==nodes.UEs(user).RXChannel;
                [inputs{column},observation{user}]=sdr.ofdm.muFastModelReceive( ...
                    wave*dl(user,:).',cfg,user,commonStart,referenceEnd);
                availableSamples(user)=observation{user}.AvailableSample0;
            end
            iq=complex(zeros(max(cellfun(@numel,inputs)),numel(inputs)));
            for column=1:numel(inputs), iq(1:numel(inputs{column}),column)=inputs{column}; end
            if paired
                [~,order] = ismember([nodes.UEs.RXChannel],device.RXChannels);
                peer.push(iq(:,order),now);
            else
                user = device.UEIDs;
                peers{user}.push(iq,now);
            end
        end
        observations{end+1}=observation; %#ok<AGROW>
    end
    uplink = []; ready = false; readySamples = [NaN NaN];
    for device = nodes.Devices([nodes.Devices.Role]=="ue")
        if paired
            logicalWave = peer.takeTX();
            if isempty(logicalWave), continue; end
            tx = complex(zeros(size(logicalWave)));
            tx(:,[nodes.UEs.TXChannel]) = logicalWave;
        else
            user = device.UEIDs;
            tx = peers{user}.takeTX();
            if isempty(tx), continue; end
        end
        if ~ready, uplink = complex(zeros(size(tx,1),2)); ready = true; end
        for user = device.UEIDs
            column = device.TXChannels==nodes.UEs(user).TXChannel;
            uplink = uplink+tx(:,column)*ul(:,user).';
            if any(tx(:,column))
                readySamples(user) = availableSamples(user)+plan.ModelReadyDelaySamples(user);
            end
        end
    end
    if scheduled && ~isempty(wave)
        schedule = sdr.ofdm.muFastFeedbackSchedule(plan,kind,referenceEnd,readySamples);
        if schedule.BurstEndSample0/cfg.SampleRateHz>cfg.Fast.MaxSeconds
            schedules{end+1} = schedule; %#ok<AGROW>
            now = cfg.Fast.MaxSeconds; modelError = "Model session time budget exhausted before feedback."; break;
        end
        % Render only admitted frames; late/missing UE never moves the anchor.
        admitted = complex(zeros(plan.BurstSamples,2));
        if ready
            for user = find(schedule.Admitted)
                indices = plan.UserOffsetsSamples(user)+(1:plan.FrameSamples);
                % Render each admitted slot in the already mixed BS IQ.
                admitted(indices,:) = uplink(indices,:);
            end
        end
        now = schedule.BurstEndSample0/cfg.SampleRateHz;
        bs.poll(now); % Enforce CSI admission and ACK timeout before late decode.
        if ~bs.Done
            bs.push(admitted,now); schedule.ProcessedByBS = true;
        end
        schedules{end+1} = schedule; %#ok<AGROW>
        if ~bs.Done && bs.Phase==lower(kind)
            % No complete response remains; advance the bounded model to expiry.
            if kind=="CSI"
                ageExpiry = bs.SentAt+cfg.MU.MaxCSIAgeSeconds-cfg.Fast.TXLeadSeconds;
                expiry = max(now,min(ageExpiry,responseStageAt+cfg.Fast.PacketTimeoutSeconds)+1/cfg.SampleRateHz);
            else
                expiry = max(now,responseStageAt+cfg.Fast.PacketTimeoutSeconds+1/cfg.SampleRateHz);
            end
            now = min(expiry,cfg.Fast.MaxSeconds);
            if expiry>cfg.Fast.MaxSeconds, modelError = "Model session time budget exhausted while waiting for feedback."; end
            bs.poll(now);
        end
    elseif ready
        now = now+.001; bs.push(uplink,now);
    end
    if bs.Done || strlength(modelError)>0, break; end
end
if paired
    ue = peer.snapshot(); users = ue.Users;
else
    users = cellfun(@(p)p.snapshot(),peers,'UniformOutput',false);
    ue = struct('Users',{users},'Done',all(cellfun(@(s)s.Done,users)), ...
        'Error',strjoin(string(cellfun(@(s)s.Error,users,'UniformOutput',false)),""));
end
output = struct('BS',bs.snapshot(),'UE',ue,'UEs',{users},'Nodes',nodes, ...
    'FeedbackPlan',plan,'FeedbackSchedules',{schedules},'ModelClocks',clocks, ...
    'ClockObservations',{observations},'ModelElapsedSeconds',now, ...
    'Error',bs.Error+modelError,'metrics',struct());
output.metrics = struct('HardwareUsed',false,'PersistentSessions',false, ...
    'SimulatedIQStream',true,'MUDataTransmitted',false,'AllStopped',true, ...
    'SampleClockModel',scheduled,'FeedbackSlotTimingEnforced',scheduled,'HardRealtimeProven',false, ...
    'ModelClockOracle',true,'RXClockModelOnly',true,'NativeTimingQualified',false);
output.metrics.MaxCSIAgeSeconds=cfg.MU.MaxCSIAgeSeconds;
output.metrics.CSIAgeLimitEnabled=isfinite(cfg.MU.MaxCSIAgeSeconds);
output.metrics.AbandonedPacketCycles=output.BS.PacketStatistics.AbandonedPacketCycles;
output.metrics.CompletedDataCycles=output.BS.PacketStatistics.CompletedDataCycles;
output.metrics.MUCycles=output.BS.PacketStatistics.MUCycles;
end
