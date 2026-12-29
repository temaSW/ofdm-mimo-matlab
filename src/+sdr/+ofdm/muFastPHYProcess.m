function muFastPHYProcess(directory)
%MUFASTPHYPROCESS Persistent pure-IQ scalar UE; never opens a radio context.
saved=load(fullfile(directory,'config.mat'),'cfg','user','queue','sessionID','parentPID','clockMode');
cfg=saved.cfg; user=saved.user;
settings=sdr.ofdm.muFastParallelUEConfig(cfg);
assert(settings.Enabled && any(user==[1 2]),'sdr:ofdm:MUParallelWorker','Invalid scalar PHY job.');
assert(any(string(saved.clockMode)==["wall","input","recorded"]),'sdr:ofdm:MUParallelWorker','Invalid clock mode.');
resources=containers.Map('KeyType','char','ValueType','any');
resources('RX')=[]; resources('TX')=[]; resources('Control')=[];
cleanup=onCleanup(@()closeResources(resources));
priorThreads=maxNumCompThreads(settings.ComputeThreads);
restore=onCleanup(@()maxNumCompThreads(priorThreads));
out=struct('Error',"",'UserID',user,'ProcessID',feature('getpid'), ...
    'HardwareUsed',false,'NativeStartCount',0,'ProcessedBlocks',0,'RXGaps',0, ...
    'TXReports',0,'TXBackpressure',0,'PHYSeconds',0,'MaxPHYSeconds',0, ...
    'ComputeThreads',settings.ComputeThreads,'State',struct(),'Live',struct(), ...
    'StopReason',"",'Queue',struct(),'WarmupSeconds',0);
control=[]; ue=[]; rx=[]; tx=[]; lastRX=0; lastTX=0; pending=[]; packet=[];
ownerNow=0; startTick=NaN; beginSeconds=0; started=false; lastReset=0;
liveClock=tic; parentClock=tic; publishClock=tic;
try
    control=sdr.ofdm.MUFastPHYControl(fullfile(directory,'control.bin'),saved.sessionID,Role="worker");
    resources('Control')=control;
    rx=sdr.ofdm.NativeIQMailbox(fullfile(directory,'rx.bin'),saved.queue.RX,'rx',Role="consumer",FastMapping=settings.OptimizedIO);
    tx=sdr.ofdm.NativeIQMailbox(fullfile(directory,'tx.bin'),saved.queue.TX,'tx',Role="producer",FastMapping=settings.OptimizedIO);
    resources('RX')=rx; resources('TX')=tx; %#ok<NASGU> Map endpoints are retained by onCleanup.
    warm=tic;
    % Resolve DATA/CSI/CRC/QAM paths in this actual process before I/O starts.
    warmCfg=cfg;
    schemes=cfg.MU.InitialMCS;
    if cfg.MU.AdaptMCS, schemes=0:5; end
    for mcs=schemes
        warmCfg.MU.InitialMCS=mcs;
        measured=sdr.ofdm.muFastWarmPHY(warmCfg);
        assert(measured.Correct,'sdr:ofdm:MUParallelWarm','PHY worker warmup failed.');
        assert(~control.read().Stop,'sdr:ofdm:MUParallelStopped','Stopped during PHY preparation.');
    end
    ue=sdr.ofdm.MUFastUE(cfg,user,@currentTime);
    ue.push(complex(zeros(4096,1)),0);
    ue=sdr.ofdm.MUFastUE(cfg,user,@currentTime);
    out.WarmupSeconds=toc(warm);
    publish(true); control.report(true,false,false,0,0);
    while toc(liveClock)<settings.StartupTimeoutSeconds+cfg.Fast.MaxSeconds+30
        if settings.OptimizedIO
            words=control.readWords();
            stop=words(9)~=0; go=words(4)~=0; beginTime=words(5); beginTick=words(6);
            nowSeconds=words(7); resetGeneration=words(8);
        else
            command=control.read();
            stop=command.Stop; go=command.Started; beginTime=command.BeginSeconds;
            beginTick=command.BeginTick; nowSeconds=command.NowSeconds; resetGeneration=command.ResetGeneration;
        end
        if stop, out.StopReason="StopRequested"; break; end
        if toc(parentClock)>=1
            assert(parentAlive(saved.parentPID),'sdr:ofdm:MUParallelParent','I/O owner exited.');
            parentClock=tic;
        end
        if ~started
            if ~go, pause(.002); continue; end
            beginSeconds=beginTime; startTick=beginTick; ownerNow=beginSeconds;
            ue.begin(beginSeconds); started=true;
        end
        % Recorded IQ must not inherit future timestamps from later queued
        % blocks. Wall/input modes retain their existing idle timeout clock.
        if string(saved.clockMode)~="recorded", ownerNow=max(ownerNow,nowSeconds); end
        if resetGeneration~=lastReset
            ue.resyncRX(); lastReset=resetGeneration;
        end
        worked=false;
        if isempty(pending), [pending,packet]=ue.takeTX(); end
        checkPHYError();
        if ~isempty(pending)
            kind=1+double(packet.Kind=="ACK");
            meta=struct('Index',lastTX+1,'ElapsedSeconds',currentTime(), ...
                'PacketSequence',packet.Sequence,'PacketKind',kind,'ProtocolEpoch',ue.ProtocolEpoch);
            if tx.write(pending,meta)
                lastTX=lastTX+1; out.TXReports=lastTX; pending=[]; worked=true;
            else
                out.TXBackpressure=out.TXBackpressure+1;
            end
        end
        % Backpressure retains the complete report; it never consumes new IQ.
        if isempty(pending) && ~ue.Done
            [iq,meta]=rx.read();
            if ~isempty(iq)
                worked=true;
                if meta.Discontinuity, ue.resyncRX(); out.RXGaps=out.RXGaps+1; end
                lastRX=meta.Index; ownerNow=max(ownerNow,meta.ElapsedSeconds);
                if settings.MockDelaySeconds(user)>0, pause(settings.MockDelaySeconds(user)); end
                assert(settings.MockFailureAfterBlocks(user)==0 ...
                    || out.ProcessedBlocks+1~=settings.MockFailureAfterBlocks(user), ...
                    'sdr:ofdm:MUParallelInjected','Injected scalar PHY failure.');
                timer=tic; ue.push(iq,currentTime()); elapsed=toc(timer);
                out.PHYSeconds=out.PHYSeconds+elapsed;
                out.MaxPHYSeconds=max(out.MaxPHYSeconds,elapsed);
                out.ProcessedBlocks=out.ProcessedBlocks+1;
            end
        end
        if ~ue.Done, ue.poll(currentTime()); end
        checkPHYError();
        if toc(publishClock)>=settings.SnapshotSeconds
            publish(false); control.report(true,false,false,lastRX,lastTX); publishClock=tic;
        end
        if ~worked, pause(.0005); end
    end
    if strlength(out.StopReason)==0, out.StopReason="WorkerLifetimeLimit"; end
catch exception
    out.Error=string(getReport(exception,'extended','hyperlinks','off')); out.StopReason="Error";
end
if ~isempty(ue)
    out.State=ue.snapshot(); out.Live=ue.liveSnapshot(currentTime());
    % A common stop must not hide a terminal scalar error in the final state.
    if strlength(out.Error)==0 && strlength(out.State.Error)>0
        out.Error="Scalar PHY UE"+user+": "+out.State.Error; out.StopReason="Error";
    end
end
if ~isempty(rx), out.Queue.RX=rx.stats(); end
if ~isempty(tx), out.Queue.TX=tx.stats(); end
sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),out);
if ~isempty(control), control.report(true,true,strlength(out.Error)>0,lastRX,lastTX); end
clear cleanup restore;
    function checkPHYError()
        % Scalar protocol timeouts set Error/Done without throwing. Route them
        % through the same worker failure and owner stop path as exceptions.
        if strlength(ue.Error)>0
            error('sdr:ofdm:MUParallelPHY','Scalar PHY UE%d: %s',user,ue.Error);
        end
    end
    function value=currentTime()
        value=ownerNow;
        if started && string(saved.clockMode)=="wall"
            value=max(value,beginSeconds+(qpc()-startTick)/double(System.Diagnostics.Stopwatch.Frequency));
        end
    end
    function publish(force)
        state=ue.liveState();
        if ~force && toc(publishClock)<settings.SnapshotSeconds, return; end
        snapshot=struct('State',state,'Live',ue.liveSnapshot(currentTime()), ...
            'ProcessID',feature('getpid'),'PHYSeconds',out.PHYSeconds,'MaxPHYSeconds',out.MaxPHYSeconds);
        sdr.ofdm.viewerMailbox('trywrite',fullfile(directory,'state.mat'),snapshot);
    end
end
function value=qpc()
value=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
function yes=parentAlive(pid)
try
    process=System.Diagnostics.Process.GetProcessById(pid); yes=~process.HasExited; process.Dispose();
catch
    yes=false;
end
end
function closeResources(resources)
for name=["RX","TX","Control"]
    value=resources(char(name)); if ~isempty(value), value.close(); end
end
end
