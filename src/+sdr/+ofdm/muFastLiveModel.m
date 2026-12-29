function output = muFastLiveModel(cfg,options)
%MUFASTLIVEMODEL Pure-IQ rolling stream with persistent BS and per-user state.
% Wall pacing is an observer convenience, not a radio timing qualification.
arguments
    cfg (1,1) struct
    options.UpdateFcn (1,1) function_handle = @(snapshot)[]
    options.CancelFcn (1,1) function_handle = @()false
    options.Realtime (1,1) logical = true
end
limits=sdr.ofdm.muFastLimits(cfg);
assert(limits.Enabled && cfg.Mode=="simulation",'sdr:ofdm:MUFastLiveModel', ...
    'The live IQ model requires an explicit simulation/live configuration.');
nodes=sdr.ofdm.muFastNodes(cfg);
output=struct('Error',"",'Cancelled',false,'StopReason',"cancelled", ...
    'HardwareUsed',false,'NativeStartCount',zeros(1,numel(nodes.Devices)), ...
    'PersistentEngines',true,'ModelOnly',true,'ModelElapsedSeconds',0, ...
    'WallElapsedSeconds',0,'BSSnapshot',struct(),'UESnapshot',struct());
if options.CancelFcn(), output.Cancelled=true; return; end
priorRng=rng; restoreRng=onCleanup(@()rng(priorRng));
rng(cfg.Seed,'twister');
duration=cfg.Fast.Live.DurationSeconds;
updateSeconds=max(.2,cfg.Fast.Live.UpdateSeconds);
bs=sdr.ofdm.MUFastState(cfg,'bs');
paired=nodes.Topology=="paired";
if paired
    peer=sdr.ofdm.MUFastState(cfg,'ue'); peers={};
else
    peers={sdr.ofdm.MUFastUE(cfg,1),sdr.ofdm.MUFastUE(cfg,2)}; peer=[];
end
now=0; cancelled=false; lastPublish=-Inf; clock=tic;
bs.begin(now);
if paired, peer.begin(now); else, for user=1:2, peers{user}.begin(now); end; end
dl=reshape(cfg.MU.ChannelTaps(1,:,:),2,2);
ul=reshape(cfg.MU.UplinkChannelTaps(1,:,:),2,2);
plan=sdr.ofdm.muFastFeedbackPlan(cfg);
availableSamples=[NaN NaN]; referenceEnd=0;
publish(true,now);
maxIterations=6*cfg.Fast.MaxCycles+16;
iterations=0;
while alive() && ~bs.Done && iterations<maxIterations
    iterations=iterations+1;
    if bs.Phase=="waiting"
        if ~advance(bs.NextSoundingAt), break; end
        bs.poll(now);
    end
    [wave,packet]=bs.takeTX(); sent=~isempty(wave);
    if sent
        commonStart=round(now*cfg.SampleRateHz);
        referenceEnd=commonStart+packet.FrameSamples;
        wave=trimWave(wave);
        inputs=cell(1,2);
        for user=1:2
            [inputs{user},observation]=sdr.ofdm.muFastModelReceive( ...
                wave*dl(user,:).',cfg,user,commonStart,referenceEnd);
            inputs{user}=noise(inputs{user});
            availableSamples(user)=observation.AvailableSample0;
        end
        iq=complex(zeros(max(cellfun(@numel,inputs)),2));
        for user=1:2, iq(1:numel(inputs{user}),user)=inputs{user}; end
        if ~deliver(iq,'ue'), break; end
    end
    responded=false;
    % A pair adapter can hold two different-sequence responses. Never mix them.
    for burst=1:2
        logicalWave=[]; response=struct([]);
        if paired
            [logicalWave,response]=peer.takeTX();
        else
            local=cell(1,2); packets=cell(1,2);
            for user=1:2, [local{user},packets{user}]=peers{user}.takeTX(); end
            active=find(~cellfun(@isempty,local));
            if ~isempty(active)
                logicalWave=complex(zeros(max(cellfun(@(x)size(x,1),local)),2));
                for user=active, logicalWave(1:numel(local{user}),user)=local{user}; end
                response=packets{active(1)};
                % Decoder identities still reject an old response from one UE.
            end
        end
        if isempty(logicalWave), break; end
        responded=true;
        if plan.Version==1
            ready=availableSamples+plan.ModelReadyDelaySamples;
            ready(~any(abs(logicalWave)>0,1))=NaN;
            schedule=sdr.ofdm.muFastFeedbackSchedule(plan,char(response.Kind),referenceEnd,ready);
            logicalWave=logicalWave.*double(schedule.Admitted);
            if ~advance(max(now,schedule.BurstStartSample0/cfg.SampleRateHz)), break; end
            bs.poll(now);
        end
        if ~deliver(noise(logicalWave*ul.'),'bs'), break; end
    end
    publish(false,now);
    if ~alive(), break; end
    if ~sent && ~responded && ~bs.Done
        % No IQ remains for the current packet. Model the bounded wait to expiry.
        if ~advance(now+cfg.Fast.PacketTimeoutSeconds+1/cfg.SampleRateHz), break; end
        bs.poll(now);
        if paired, peer.poll(now); else, for user=1:2, peers{user}.poll(now); end; end
    end
end
publish(true,now);
output.Cancelled=cancelled;
output.ModelElapsedSeconds=now; output.WallElapsedSeconds=toc(clock);
output.BSSnapshot=modelSnapshot(bs.liveSnapshot(now));
output.UESnapshot=ueSnapshot(now);
output.Error=bs.Error;
if paired, output.Error=output.Error+peer.Error;
else, for user=1:2, output.Error=output.Error+peers{user}.Error; end; end
if cancelled, output.StopReason="cancelled";
elseif bs.Done, output.StopReason="complete";
elseif iterations>=maxIterations
    output.StopReason="iteration-limit"; output.Error=output.Error+"Model iteration bound reached.";
else, output.StopReason="duration";
end

    function yes=alive()
        cancelled=cancelled || logical(options.CancelFcn());
        yes=~cancelled && now<duration;
        if options.Realtime, yes=yes && toc(clock)<duration; end
    end
    function yes=advance(target)
        target=min(target,duration);
        if options.Realtime
            while toc(clock)<target && alive()
                publish(false,min(target,toc(clock)));
                pause(min(.01,max(0,target-toc(clock))));
            end
        end
        now=target; yes=alive(); publish(false,now);
    end
    function yes=deliver(iq,role)
        % Native-sized chunks preserve partial preamble/header state.
        count=ceil(size(iq,1)/4096);
        iq(end+1:4096*count,:)=0;
        yes=true;
        for block=1:count
            if ~advance(now+4096/cfg.SampleRateHz), yes=false; return; end
            values=iq((block-1)*4096+(1:4096),:);
            if role=="bs"
                bs.push(values,now);
            elseif paired
                peer.push(values,now);
            else
                for inputUser=1:2, peers{inputUser}.push(values(:,inputUser),now); end
            end
        end
    end
    function values=noise(values)
        if isempty(values), return; end
        if isfield(cfg,'Simulation') && isfield(cfg.Simulation,'SNRdB') && isfinite(cfg.Simulation.SNRdB)
            power=mean(abs(values).^2,1);
            sigma=sqrt(power/(2*10^(cfg.Simulation.SNRdB/10)));
            values=values+(randn(size(values))+1j*randn(size(values))).*sigma;
        end
    end
    function values=trimWave(values)
        last=find(any(abs(values)>0,2),1,'last');
        if ~isempty(last), values=values(1:ceil(last/4096)*4096,:); end
    end
    function publish(force,elapsed)
        if ~force && elapsed-lastPublish<updateSeconds, return; end
        lastPublish=elapsed;
        options.UpdateFcn(modelSnapshot(bs.liveSnapshot(elapsed)));
        options.UpdateFcn(ueSnapshot(elapsed));
    end
    function snapshot=ueSnapshot(elapsed)
        if paired, snapshot=modelSnapshot(peer.liveSnapshot(elapsed)); return; end
        a=peers{1}.liveSnapshot(elapsed); b=peers{2}.liveSnapshot(elapsed);
        snapshot=a; snapshot.Role='ue'; snapshot.Users=[a.Users b.Users];
        snapshot.Cycle=min(a.Cycle,b.Cycle); snapshot.Sequence=min(a.Sequence,b.Sequence);
        if a.Phase=="complete" && b.Phase=="complete"
            snapshot.Phase="complete";
        elseif a.Phase=="data" || b.Phase=="data"
            snapshot.Phase="data";
        else
            snapshot.Phase="sounding";
        end
        for field=["Data","ACK","NACK","Lost"]
            left=a.Counters.(field); right=b.Counters.(field);
            left=left(1);
            if isscalar(right), right=right(1); else, right=right(2); end
            snapshot.Counters.(field)=[left right];
        end
        snapshot.Counters.TX=a.Counters.TX+b.Counters.TX;
        snapshot.Counters.RX=a.Counters.RX+b.Counters.RX;
        snapshot=modelSnapshot(snapshot);
    end
    function snapshot=modelSnapshot(snapshot)
        snapshot.ModelOnly=true;
        snapshot.Stats=struct('HardwareUsed',false,'RxQueueDepth',0,'TxQueueDepth',0, ...
            'RxDroppedBlocks',0,'RxOverflowIntervals',0,'TxUnderflowIntervals',0);
    end
end
