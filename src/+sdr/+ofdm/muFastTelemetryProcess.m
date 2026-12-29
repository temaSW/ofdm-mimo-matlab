function muFastTelemetryProcess(directory)
%MUFASTTELEMETRYPROCESS Merge worker snapshots outside the SDR I/O owner.
saved=load(fullfile(directory,'config.mat'),'cfg','workerDirectory','parentPID');
cfg=saved.cfg;
mapping=memmapfile(char(fullfile(directory,'status.bin')),'Format','double','Repeat',64,'Writable',true);
cleanup=onCleanup(@()finishMapping(mapping));
result=struct('Async',true,'Ready',false,'Failed',false,'Published',0,'Skipped',0, ...
 'ProcessID',feature('getpid'),'Stopped',false,'MaxPublicationSeconds',0, ...
 'WarmupSeconds',0,'Primed',false,'MaxSnapshotSeconds',0,'LastSnapshot',struct(),'Error',"");
latest={[],[]}; names=sdr.ofdm.muFastTelemetryFields(); clock=tic; parentClock=tic;
try
    mapping.Data(12)=feature('getpid'); mapping.Data(43)=nowSeconds();
    warmClock=tic;
    while any(cellfun(@isempty,latest)) && toc(warmClock)<10 && mapping.Data(4)==0
        for user=1:2
            value=sdr.ofdm.viewerMailbox('read',fullfile(saved.workerDirectory,"ue"+user,'state.mat'));
            if ~isempty(value), latest{user}=value; end
        end
        if any(cellfun(@isempty,latest)), pause(.01); end
    end
    assert(~any(cellfun(@isempty,latest)),'sdr:ofdm:MUTelemetryStartup','Worker snapshots are required before collector warmup.');
    warmCfg=cfg; warmCfg.Fast.Live.Directory=string(directory);
    snapshot=render(mapping.Data);
    [~,publication]=sdr.ofdm.muFastLivePublish(warmCfg,snapshot);
    assert(publication.Published,'sdr:ofdm:MUTelemetryStartup','Collector warmup publication failed.');
    primed=sdr.ofdm.viewerMailbox('read',fullfile(directory,'live-ue.mat'));
    assert(isstruct(primed) && numel(primed.Users)==2,'sdr:ofdm:MUTelemetryStartup','Collector warmup readback failed.');
    result.WarmupSeconds=toc(warmClock); result.Primed=true;
    mapping.Data(44:45)=[result.WarmupSeconds;1];
    mapping.Data(43)=nowSeconds(); mapping.Data(5)=1; result.Ready=true;
    while mapping.Data(4)==0 && toc(clock)<cfg.Fast.MaxSeconds+180
        if toc(parentClock)>=1
            process=System.Diagnostics.Process.GetProcessById(saved.parentPID);
            alive=~process.HasExited; process.Dispose();
            if ~alive, break; end
            parentClock=tic;
        end
        mapping.Data(43)=nowSeconds(); snapshotClock=tic;
        for user=1:2
            value=sdr.ofdm.viewerMailbox('read',fullfile(saved.workerDirectory,"ue"+user,'state.mat'));
            if ~isempty(value), latest{user}=value; end
        end
        words=mapping.Data; generation=words(3);
        if generation==0 || mod(generation,2)~=0 || generation~=mapping.Data(3) || any(cellfun(@isempty,latest))
            pause(.01); continue;
        end
        snapshot=render(words);
        result.MaxSnapshotSeconds=max(result.MaxSnapshotSeconds,toc(snapshotClock));
        mapping.Data(46)=result.MaxSnapshotSeconds;
        timer=tic;
        % ObservationSeconds is already on the owner's elapsed clock.
        publishCfg=cfg;
        if isfield(publishCfg.Fast.Live,'AnchorTick'), publishCfg.Fast.Live=rmfield(publishCfg.Fast.Live,'AnchorTick'); end
        [~,publication]=sdr.ofdm.muFastLivePublish(publishCfg,snapshot);
        result.LastSnapshot=snapshot;
        result.Published=result.Published+double(publication.Published);
        result.Skipped=result.Skipped+double(~publication.Published);
        result.MaxPublicationSeconds=max(result.MaxPublicationSeconds,toc(timer));
        mapping.Data(7:8)=[result.Published;result.Skipped]; mapping.Data(14)=result.MaxPublicationSeconds;
        mapping.Data(43)=nowSeconds();
        pause(max(.02,cfg.Fast.Live.UpdateSeconds));
    end
catch exception
    result.Error=string(getReport(exception,'extended','hyperlinks','off')); result.Failed=true;
    mapping.Data(6)=1;
end
result.Stopped=true;
sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),result);
clear cleanup;
    function snapshot=render(words)
        snapshot=latest{1}.Live;
        snapshot.Users=[latest{1}.Live.Users latest{2}.Live.Users];
        states=cellfun(@(v)v.State,latest,'UniformOutput',false);
        snapshot.Cycle=min(cellfun(@(v)v.Cycles,states));
        snapshot.Done=all(cellfun(@(v)v.Done,states));
        snapshot.Error="";
        snapshot.Phase="sounding";
        if all(cellfun(@(v)v.Phase=="complete",states)), snapshot.Phase="complete";
        elseif any(cellfun(@(v)v.Phase=="data",states)), snapshot.Phase="data"; end
        phaseCode=find(["sounding","data","complete"]==snapshot.Phase,1);
        progressGeneration=mapping.Data(42); mapping.Data(42)=progressGeneration+1;
        mapping.Data(39:41)=[double(snapshot.Done);snapshot.Cycle;phaseCode];
        mapping.Data(15)=1; mapping.Data(42)=progressGeneration+2;
        snapshot.ElapsedSeconds=words(9); snapshot.ObservationSeconds=words(9);
        sequences=[snapshot.Users.Sequence]; sequences=sequences(isfinite(sequences));
        if ~isempty(sequences), snapshot.Sequence=max(sequences); end
        for name=["Data","ACK","NACK","Lost","Received"]
            snapshot.Counters.(name)=latest{1}.Live.Counters.(name)+latest{2}.Live.Counters.(name);
        end
        snapshot.Counters.RX=words(10); snapshot.Counters.TX=words(11);
        snapshot.Stats=struct();
        for k=1:numel(names), snapshot.Stats.(names{k})=words(15+k); end
        snapshot.Source="native"; snapshot.HardwareUsed=logical(snapshot.Stats.HardwareUsed);
        snapshot.AsyncTelemetry=true; snapshot.TelemetryProcessID=feature('getpid');
    end
end
function value=nowSeconds()
value=double(System.Diagnostics.Stopwatch.GetTimestamp())/double(System.Diagnostics.Stopwatch.Frequency);
end
function finishMapping(mapping)
mapping.Data(13)=1;
end
