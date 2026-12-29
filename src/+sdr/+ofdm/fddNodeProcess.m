function fddNodeProcess(jobDirectory,index,worker)
%FDDNODEPROCESS One GUI and its independent native worker per physical radio.
if nargin<3, worker = []; end
input = load(fullfile(jobDirectory,'pair.mat'),'pair');
names = {'Sender','Receiver'};
cfg = input.pair.(names{index});
cfg.StreamReadyFile = fullfile(jobDirectory,sprintf('ready%d',index));
cfg.StreamStartFile = fullfile(jobDirectory,'go');
stopPath = fullfile(jobDirectory,'stop');
cfg.StreamPairStopFile = stopPath;
app = [];
record = struct('Output',struct(),'Error',"");
watchClock = tic; lastWatchSeconds = NaN; lastHadRadioMetrics = false;
watchStats = struct('StartedUTC',datetime('now','TimeZone','UTC'), ...
    'Calls',0,'MaxPollSeconds',0,'MaxAppStopSeconds',0,'MaxCallbackGapSeconds',0, ...
    'MaxRunningCallbackGapSeconds',0,'FirstRadioMetricsSeconds',NaN,'TraceTruncatedCount',0, ...
    'TraceColumns',{{'ElapsedSeconds','CallbackGapSeconds','PollSeconds','AppStopSeconds','StopSeen','AppRunning'}});
watchTrace = zeros(256,6); watchTraceCount = 0;
try
    source = "pluto";
    if string(cfg.Mode)=="simulation", source = "simulation"; end
    visible = "on";
    if isfield(input.pair,'NodeVisible'), visible = input.pair.NodeVisible; end
    app = ofdmLive(cfg,Source=source,Visible=visible,MaxSeconds=input.pair.Seconds,NativeWorker=worker);
    cleanup = onCleanup(@()delete(app));
    watcher = timer('ExecutionMode','fixedSpacing','Period',0.1, ...
        'TimerFcn',@watchStop);
    timerCleanup = onCleanup(@()disposeTimer(watcher));
    start(watcher);
    record.Output = app.start();
    record.Error = app.LastErrorReport;
    record.Config = app.Config;
    record.FrameCount = app.FrameCount;
    record.RenderCount = app.RenderCount;
catch exception
    record.Error = string(getReport(exception,'extended','hyperlinks','off'));
end
% Also cover GUI setup failures before the radio worker has been created.
requestPairStop();
watchStats.Trace = watchTrace(1:watchTraceCount,:);
record.PairStopWatchStatistics = watchStats;
save(fullfile(jobDirectory,sprintf('node%d.mat',index)),'record','-v7');
    function requestPairStop()
        if isfile(stopPath), return; end
        fid = fopen(stopPath,'w');
        if fid<0
            warning('sdr:FDDStop','Cannot publish pair stop: %s',stopPath);
            return;
        end
        fclose(fid);
    end
    function watchStop(~,~)
        now = toc(watchClock); gap = NaN;
        if isfinite(lastWatchSeconds), gap = now-lastWatchSeconds; end
        lastWatchSeconds = now;
        running = ~isempty(app) && isvalid(app) && app.Running;
        hasRadioMetrics = ~isempty(app) && isvalid(app) && isfield(app.Delivery,'Role');
        if hasRadioMetrics && ~isfinite(watchStats.FirstRadioMetricsSeconds)
            watchStats.FirstRadioMetricsSeconds = now;
        end
        pollClock = tic; seen = isfile(stopPath); pollSeconds = toc(pollClock);
        appStopSeconds = 0;
        if seen && ~isempty(app) && isvalid(app)
            stopClock = tic; app.stop(); appStopSeconds = toc(stopClock);
        end
        watchStats.Calls = watchStats.Calls+1;
        watchStats.MaxPollSeconds = max(watchStats.MaxPollSeconds,pollSeconds);
        watchStats.MaxAppStopSeconds = max(watchStats.MaxAppStopSeconds,appStopSeconds);
        if isfinite(gap)
            watchStats.MaxCallbackGapSeconds = max(watchStats.MaxCallbackGapSeconds,gap);
            if running && hasRadioMetrics && lastHadRadioMetrics
                watchStats.MaxRunningCallbackGapSeconds = max(watchStats.MaxRunningCallbackGapSeconds,gap);
            end
        end
        lastHadRadioMetrics = hasRadioMetrics;
        if pollSeconds>0.1 || appStopSeconds>0.1 || gap>0.2
            if watchTraceCount<size(watchTrace,1)
                watchTraceCount = watchTraceCount+1;
                watchTrace(watchTraceCount,:) = [now,gap,pollSeconds,appStopSeconds,double(seen),double(running)];
            else
                watchStats.TraceTruncatedCount = watchStats.TraceTruncatedCount+1;
            end
        end
    end
end
function disposeTimer(watcher)
stop(watcher); delete(watcher);
end
