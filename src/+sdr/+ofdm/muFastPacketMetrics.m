function metrics=muFastPacketMetrics(bs,cfg)
%MUFASTPACKETMETRICS Separate session counters from bounded diagnostic history.
live=isfield(cfg.Fast,'Live') && cfg.Fast.Live.Enabled;
metrics=struct('CompletedDataCycles',0,'MUCycles',0,'AbandonedPacketCycles',0, ...
    'TransmittedDataCycles',0,'TransmittedMUCycles',0,'ScheduledPackets',[0 0], ...
    'RFACKs',[0 0],'CSIAgesSeconds',[],'RecentHistoryOnly',live, ...
    'ProtocolStatisticsScope',"recent-history",'TransmissionStatisticsScope',"recent-history", ...
    'CSIAgesScope',"recent-history",'CSIAgesRecentHistoryOnly',live, ...
    'NativeCompletionFinalized',false);
if ~live
    metrics.ProtocolStatisticsScope="session";
    metrics.TransmissionStatisticsScope="session"; metrics.CSIAgesScope="session-history";
end
if isfield(bs,'Engine')
    state=bs.Engine;
    if isfield(state,'History')
        for index=1:numel(state.History)
            row=state.History{index};
            if ~isfield(row,'Selected'), continue; end
            metrics.CSIAgesSeconds(end+1)=row.CSIAgeSeconds;
            if isfield(row,'ACK')
                metrics.RFACKs=metrics.RFACKs+double(row.ACK & row.Selected);
                metrics.CompletedDataCycles=metrics.CompletedDataCycles+1;
                metrics.MUCycles=metrics.MUCycles+all(row.Selected);
            end
        end
    end
    if isfield(state,'Failures'), metrics.AbandonedPacketCycles=numel(state.Failures); end
    if isfield(state,'PacketStatistics')
        names=fieldnames(state.PacketStatistics);
        for index=1:numel(names), metrics.(names{index})=state.PacketStatistics.(names{index}); end
        metrics.ProtocolStatisticsScope="session";
        if isfield(state,'Counters')
            metrics.RFACKs=state.Counters.ACK;
            metrics.LifetimeCounters=state.Counters;
        end
    end
end
if isfield(bs,'TXStatistics')
    totals=bs.TXStatistics;
    names={'EnqueuedDataCycles','EnqueuedMUCycles','EnqueuedPackets', ...
        'TransmittedDataCycles','TransmittedMUCycles','ScheduledPackets','CSIAgeAtEnqueueSummary'};
    for index=1:numel(names), metrics.(names{index})=totals.(names{index}); end
    metrics.PendingDataCycles=numel(totals.Pending);
    metrics.TransmissionStatisticsScope="session";
    metrics.CSIAgeAtEnqueueScope="session";
elseif isfield(bs,'DataTXRecords') && isfield(bs,'Stats') && isfield(bs.Stats,'CompletedDataBlocks')
    % Archived results have no event counters: do not label their tail lifetime.
    for record=reshape(bs.DataTXRecords,1,[])
        if record.NativeSubmission>bs.Stats.CompletedDataBlocks, continue; end
        metrics.TransmittedDataCycles=metrics.TransmittedDataCycles+1;
        metrics.TransmittedMUCycles=metrics.TransmittedMUCycles+all(record.Selected);
        metrics.ScheduledPackets=metrics.ScheduledPackets+double(record.Selected);
    end
end
if isfield(bs,'Stats') && isfield(bs.Stats,'CompletedDataBlocks') && isfield(bs.Stats,'Running')
    metrics.NativeCompletionFinalized=~logical(bs.Stats.Running);
end
metrics.RecentHistoryOnly=metrics.ProtocolStatisticsScope~="session" ...
    || metrics.TransmissionStatisticsScope~="session";
end
