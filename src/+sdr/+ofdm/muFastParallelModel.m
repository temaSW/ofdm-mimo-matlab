function output=muFastParallelModel(cfg,options)
%MUFASTPARALLELMODEL Shared model I/O and two real persistent scalar workers.
% IQ/sample time is deterministic; asynchronous host completion is not RF timing.
arguments
    cfg (1,1) struct
    options.UpdateFcn (1,1) function_handle=@(snapshot)[]
    options.CancelFcn (1,1) function_handle=@()false
    options.Realtime (1,1) logical=true
end
settings=sdr.ofdm.muFastParallelUEConfig(cfg);
assert(string(cfg.Mode)=="simulation" && settings.Enabled && ~cfg.Fast.UseNativeMock, ...
    'sdr:ofdm:MUParallelModel','Use explicit simulation, ParallelUE and no native mock.');
limits=sdr.ofdm.muFastLimits(cfg);
duration=cfg.Fast.MaxSeconds; updateSeconds=.2;
if limits.Enabled, updateSeconds=cfg.Fast.Live.UpdateSeconds; end
output=struct('Error',"",'Cancelled',false,'StopReason',"cancelled", ...
    'HardwareUsed',false,'NativeStartCount',[0 0],'PersistentEngines',true, ...
    'ModelOnly',true,'ModelElapsedSeconds',0,'WallElapsedSeconds',0, ...
    'PreparationSeconds',0,'BS',struct(),'UE',struct(),'BSSnapshot',struct(), ...
    'UESnapshot',struct(),'metrics',struct());
if options.CancelFcn(), output.Cancelled=true; output.metrics=metrics(); return; end
preparation=tic;
try
    peer=sdr.ofdm.MUFastParallelUE(cfg,ClockMode="input",CancelFcn=options.CancelFcn);
catch exception
    if options.CancelFcn()
        output.Cancelled=true; output.StopReason="cancelled";
    else
        output.Error=string(getReport(exception,'extended','hyperlinks','off')); output.StopReason="preparation-error";
    end
    output.PreparationSeconds=toc(preparation); output.metrics=metrics(); return;
end
cleanup=onCleanup(@()peer.close());
output.PreparationSeconds=toc(preparation);
bs=sdr.ofdm.MUFastState(cfg,'bs'); now=0; cancelled=false; clock=tic;
lastPublish=-Inf; lastWallPublish=-Inf; activity=tic;
% This bounds a missing/incomplete worker response without burning CPU in an
% iteration counter. It does not interpret MATLAB stalls as ADC timestamps.
responseWaitSeconds=max(15,4*max(settings.MockDelaySeconds)+1);
wallBudget=duration+max(30,responseWaitSeconds);
lastPhase=""; lastCycle=0;
feedback=struct('UserID',{},'Kind',{},'Sequence',{},'ModelSeconds',{});
dl=reshape(cfg.MU.ChannelTaps(1,:,:),2,2);
ul=reshape(cfg.MU.UplinkChannelTaps(1,:,:),2,2);
copies=sdr.ofdm.muFastFeedbackCopies(cfg);
bs.begin(now); peer.begin(now);
try
    publish(true);
    while alive() && ~bs.Done
        if bs.Phase~=lastPhase || bs.Cycle~=lastCycle
            lastPhase=bs.Phase; lastCycle=bs.Cycle; activity=tic;
        end
        if bs.Phase=="waiting"
            if ~advance(max(now,bs.NextSoundingAt)), break; end
            bs.poll(now);
        end
        worked=false;
        [wave,packet]=bs.takeTX();
        if ~isempty(wave)
            worked=true; activity=tic;
            downlinkSequence=cfg.Fast.Sequence+2*(bs.Cycle-1);
            commonStart=round(now*cfg.SampleRateHz);
            referenceEnd=commonStart+packet.FrameSamples;
            wave=trimWave(wave); inputs=cell(1,2);
            for user=1:2
                inputs{user}=sdr.ofdm.muFastModelReceive(wave*dl(user,:).', ...
                    cfg,user,commonStart,referenceEnd);
                inputs{user}=noise(inputs{user},2*double(downlinkSequence)+user);
            end
            iq=complex(zeros(max(cellfun(@numel,inputs)),2));
            for user=1:2, iq(1:numel(inputs{user}),user)=inputs{user}; end
            if ~deliver(iq,"ue"), break; end
        end
        % Drain ready feedback immediately. A slow UE never gates a ready UE.
        for reply=1:2
            peer.poll(now); [wave,packet]=peer.takeTX();
            if isempty(wave), break; end
            worked=true;
            feedback(end+1)=struct('UserID',packet.UserID,'Kind',packet.Kind, ...
                'Sequence',packet.Sequence,'ModelSeconds',now); %#ok<AGROW>
            if numel(feedback)>4*cfg.Fast.MaxCycles+4
                error('sdr:ofdm:MUParallelModel','Unexpected number of scalar feedback reports.');
            end
            for copy=1:copies
                received=noise(trimWave(wave)*ul.', ...
                    65536+4*double(packet.Sequence)+2*packet.UserID+copy);
                if ~deliver(received,"bs"), break; end
            end
            if ~alive(), break; end
        end
        publish(false);
        if ~alive() || bs.Done, break; end
        if ~worked
            if toc(activity)>=responseWaitSeconds
                % All currently supplied IQ has had a bounded host opportunity
                % to finish. Advance protocol time to expose packet loss.
                if ~advance(now+cfg.Fast.PacketTimeoutSeconds+1/cfg.SampleRateHz), break; end
                bs.poll(now); peer.poll(now); activity=tic;
            else
                pause(.001);
            end
        end
    end
catch exception
    output.Error=string(getReport(exception,'extended','hyperlinks','off'));
end
output.Cancelled=cancelled || logical(options.CancelFcn());
output.ModelElapsedSeconds=now; output.WallElapsedSeconds=toc(clock);
peer.close();
output.BS=struct('Engine',bs.snapshot(),'LiveSnapshot',modelSnapshot(bs.liveSnapshot(now)));
output.UE=struct('Engine',peer.snapshot(),'LiveSnapshot',modelSnapshot(peer.liveSnapshot(now)), ...
    'ParallelUE',peer.statistics());
output.BSSnapshot=output.BS.LiveSnapshot; output.UESnapshot=output.UE.LiveSnapshot;
output.Feedback=feedback;
output.Error=output.Error+bs.Error+peer.Error;
if output.Cancelled, output.StopReason="cancelled";
elseif strlength(output.Error)>0, output.StopReason="error";
elseif bs.Done, output.StopReason="complete";
elseif toc(clock)>=wallBudget
    output.StopReason="host-watchdog"; output.Error="Parallel model host watchdog expired.";
else, output.StopReason="duration";
end
output.metrics=metrics();
publish(true);
clear cleanup;
    function yes=alive()
        cancelled=cancelled || logical(options.CancelFcn());
        yes=~cancelled && now<duration && toc(clock)<wallBudget;
    end
    function yes=advance(target)
        target=min(target,duration);
        if options.Realtime
            while toc(clock)<target && alive()
                publish(false); pause(min(.01,max(0,target-toc(clock))));
            end
        end
        now=target; yes=alive();
    end
    function yes=deliver(values,destination)
        count=ceil(size(values,1)/4096); values(end+1:4096*count,:)=0;
        yes=true;
        for block=1:count
            if ~advance(now+4096/cfg.SampleRateHz), yes=false; return; end
            iq=values((block-1)*4096+(1:4096),:);
            if destination=="ue", peer.push(iq,now); else, bs.push(iq,now); end
        end
    end
    function values=noise(values,salt)
        if isempty(values) || ~isfield(cfg,'Simulation') ...
                || ~isfield(cfg.Simulation,'SNRdB') || ~isfinite(cfg.Simulation.SNRdB), return; end
        stream=RandStream('mt19937ar','Seed',mod(double(cfg.Seed)+salt,2^32));
        power=mean(abs(values).^2,1); sigma=sqrt(power/(2*10^(cfg.Simulation.SNRdB/10)));
        values=values+(randn(stream,size(values))+1j*randn(stream,size(values))).*sigma;
    end
    function values=trimWave(values)
        last=find(any(abs(values)>0,2),1,'last');
        if ~isempty(last), values=values(1:ceil(last/4096)*4096,:); end
    end
    function publish(force)
        if ~force && now-lastPublish<updateSeconds && toc(clock)-lastWallPublish<updateSeconds, return; end
        lastPublish=now; lastWallPublish=toc(clock);
        options.UpdateFcn(modelSnapshot(bs.liveSnapshot(now)));
        options.UpdateFcn(modelSnapshot(peer.liveSnapshot(now)));
    end
    function snapshot=modelSnapshot(snapshot)
        snapshot.ModelOnly=true;
        snapshot.Stats=struct('HardwareUsed',false,'RxQueueDepth',0,'TxQueueDepth',0, ...
            'RxDroppedBlocks',0,'RxOverflowIntervals',0,'TxUnderflowIntervals',0);
    end
    function result=metrics()
        result=struct('HardwareUsed',false,'NativeStartCount',[0 0], ...
            'PersistentEngines',true,'ModelOnly',true,'Cancelled',output.Cancelled, ...
            'HardwareIQTimestampsAvailable',false,'HardRealtimeProven',false, ...
            'FeedbackSlotTimingEnforced',false,'HostLatencyModelled',false, ...
            'ChannelTapsModelled',"first-tap",'ScheduledPackets',[0 0], ...
            'PayloadsDelivered',[0 0],'PositiveACKs',[0 0],'CompletedDataCycles',0, ...
            'ModelElapsedSeconds',output.ModelElapsedSeconds, ...
            'WallElapsedSeconds',output.WallElapsedSeconds,'WorkersStopped',true);
        if ~isfield(output.BS,'Engine'), return; end
        state=output.BS.Engine;
        if isfield(state,'Counters')
            result.ScheduledPackets=state.Counters.Data;
            result.PositiveACKs=state.Counters.ACK;
        else
            for k=1:numel(state.History)
                item=state.History{k};
                result.ScheduledPackets=result.ScheduledPackets+double(item.Selected);
                result.PositiveACKs=result.PositiveACKs+double(item.ACK & item.Selected);
            end
        end
        result.CompletedDataCycles=state.PacketStatistics.CompletedDataCycles;
        result.MUCycles=state.PacketStatistics.MUCycles;
        result.AbandonedPacketCycles=state.PacketStatistics.AbandonedPacketCycles;
        for metricUser=1:2
            worker=output.UE.Engine.Users{metricUser};
            if isfield(worker,'Counters')
                result.PayloadsDelivered=result.PayloadsDelivered+worker.Counters.Data;
            elseif isfield(worker,'Data')
                result.PayloadsDelivered(metricUser)=sum(cellfun(@(v)v.Receiver.Valid,worker.Data));
            end
        end
        result.WorkersStopped=output.UE.ParallelUE.WorkersStopped;
    end
end
