function nativeViewerProcess(jobDirectory)
%NATIVEVIEWERPROCESS Radio/PHY owner without graphics or Parallel Toolbox.
saved = load(fullfile(jobDirectory,'config.mat'),'cfg','rateHz');
pairStopCleanup = onCleanup(@()requestPairStop(saved.cfg));
control = sdr.ofdm.ViewerControl(fullfile(jobDirectory,'control.bin'));
controlCleanup = onCleanup(@()control.close());
snapshotPath = fullfile(jobDirectory,'snapshot.mat');
snapshotWriter = [];
mappedSnapshot = isfield(saved.cfg,'StreamPipelinedFeedback') && saved.cfg.StreamPipelinedFeedback;
if mappedSnapshot
    snapshotWriter = sdr.ofdm.ViewerSnapshot(fullfile(jobDirectory,'snapshot.bin'),saved.cfg,Writable=true);
end
snapshotCleanup = onCleanup(@()closeMappedSnapshot(snapshotWriter));
lastRequest = 0; requested = 0; stopping = false; lastSequence = -1;
lastControl = -Inf; clock = tic;
publishStats = struct('ActualMessages',0,'ControlReads',0, ...
    'MaxPublishNativeElapsedGapSeconds',0,'MaxPublishSeconds',0,'MaxControlReadSeconds',0, ...
    'GapTraceColumns',{{'NativeElapsedSeconds','RequestedID','ReadCount','DecodedFrames','GapSeconds'}}, ...
    'GapTraceTruncatedCount',0);
publishGapTrace = zeros(256,5); publishGapCount = 0; lastPublishedNativeSeconds = NaN;
try
    result.output = sdr.ofdm.runNativeStream(saved.cfg, ...
        OnUpdate=@publish,ShouldStop=@shouldStop,UpdateRateHz=saved.rateHz,BeforeStart=@prepareMailbox);
    result.output.SnapshotTransport = "mat";
    if mappedSnapshot, result.output.SnapshotTransport = "mapped"; end
    publishStats.GapTrace = sortrows(publishGapTrace(1:publishGapCount,:),1);
    result.output.ViewerPublishStatistics = publishStats;
    result.Error = "";
catch exception
    result.output = struct();
    result.Error = string(getReport(exception,'extended','hyperlinks','off'));
end
% Tell the peer before serializing a potentially large final result.
requestPairStop(saved.cfg);
sdr.ofdm.viewerMailbox("write",fullfile(jobDirectory,'result.mat'),result);
    function prepareMailbox(diagnostics)
        % Prime the active snapshot codec before starting radio I/O.
        if mappedSnapshot
            snapshotWriter.prime(diagnostics);
            if isfield(saved.cfg,'StreamViewerHandshake') && saved.cfg.StreamViewerHandshake
                path = fullfile(jobDirectory,'preview.mat');
                sdr.ofdm.viewerMailbox("write",path,struct('Diagnostics',diagnostics));
                readyClock = tic;
                while ~isfile(fullfile(jobDirectory,'viewer-ready')) && ~shouldStop()
                    assert(toc(readyClock)<180,'sdr:ofdm:ViewerReadyTimeout','Viewer priming timed out.');
                    pause(0.01);
                end
            end
            return;
        end
        path = fullfile(jobDirectory,'preview.mat');
        sdr.ofdm.viewerMailbox("write",path,struct('Diagnostics',diagnostics));
        sdr.ofdm.viewerMailbox("read",path);
        if isfile(path), delete(path); end
    end
    function stopped = shouldStop()
        if toc(clock)-lastControl>=0.02
            readClock = tic;
            command = control.read();
            publishStats.ControlReads = publishStats.ControlReads+1;
            publishStats.MaxControlReadSeconds = max(publishStats.MaxControlReadSeconds,toc(readClock));
            stopping = command.Stop; requested = command.ID;
            lastControl = toc(clock);
        end
        stopped = stopping;
    end
    function publish(snapshot)
        if shouldStop() || (~mappedSnapshot && requested<=lastRequest), return; end
        publicationID = requested;
        if mappedSnapshot, publicationID = lastRequest+1; end
        publishClock = tic;
        items = snapshot.Diagnostics;
        if ~isempty(items)
            items = items([items.Sequence]>lastSequence);
            if ~isempty(items), lastSequence = items(end).Sequence; end
        end
        snapshot.Diagnostics = items;
        message = struct('ID',publicationID,'Snapshot',snapshot);
        if mappedSnapshot
            snapshotWriter.write(message);
        else
            sdr.ofdm.viewerMailbox("write",snapshotPath,message);
        end
        nativeSeconds = snapshot.ElapsedSeconds;
        if isfinite(lastPublishedNativeSeconds)
            gap = nativeSeconds-lastPublishedNativeSeconds;
            publishStats.MaxPublishNativeElapsedGapSeconds = max( ...
                publishStats.MaxPublishNativeElapsedGapSeconds,gap);
            if gap>0.2
                if publishGapCount<size(publishGapTrace,1)
                    publishGapCount = publishGapCount+1;
                    publishGapTrace(publishGapCount,:) = [nativeSeconds,publicationID,snapshot.ReadCount, ...
                        snapshot.Metrics.DecodedFrames,gap];
                else
                    publishStats.GapTraceTruncatedCount = publishStats.GapTraceTruncatedCount+1;
                    [smallest,index] = min(publishGapTrace(:,5));
                    if gap>smallest
                        publishGapTrace(index,:) = [nativeSeconds,publicationID,snapshot.ReadCount, ...
                            snapshot.Metrics.DecodedFrames,gap];
                    end
                end
            end
        end
        lastPublishedNativeSeconds = nativeSeconds;
        publishStats.ActualMessages = publishStats.ActualMessages+1;
        publishStats.MaxPublishSeconds = max(publishStats.MaxPublishSeconds,toc(publishClock));
        lastRequest = publicationID;
    end
end
function closeMappedSnapshot(writer)
if ~isempty(writer), writer.close(); end
end
function requestPairStop(cfg)
if ~isfield(cfg,'StreamRole') || ~any(string(cfg.StreamRole)==["sender","receiver"]) || ...
        ~isfield(cfg,'StreamPairStopFile') || strlength(string(cfg.StreamPairStopFile))==0
    return;
end
path = cfg.StreamPairStopFile;
if isfile(path), return; end
fid = fopen(path,'w');
if fid<0
    warning('sdr:FDDStop','Cannot publish pair stop: %s',path);
    return;
end
fclose(fid);
end
