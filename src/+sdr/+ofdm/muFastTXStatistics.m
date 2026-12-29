function totals=muFastTXStatistics(totals,completedBlocks,record)
%MUFASTTXSTATISTICS Count DATA enqueue/completion independently of history trim.
% Pending contains only fully enqueued DATA awaiting its last native block.
% Pilot blocks share native submission numbering but never count as DATA.
if nargin<1 || isempty(totals)
    totals=struct('EnqueuedDataCycles',0,'EnqueuedMUCycles',0,'EnqueuedPackets',[0 0], ...
        'TransmittedDataCycles',0,'TransmittedMUCycles',0,'ScheduledPackets',[0 0], ...
        'LastCompletedNativeBlocks',0,'Pending',struct([]), ...
        'CSIAgeAtEnqueueSummary',struct('Count',0,'MinSeconds',NaN, ...
        'MaxSeconds',NaN,'MeanSeconds',NaN));
end
if nargin>=3 && ~isempty(record)
    assert(isscalar(record) && record.NativeSubmission>totals.LastCompletedNativeBlocks ...
        && (isempty(totals.Pending) || record.NativeSubmission>totals.Pending(end).NativeSubmission), ...
        'sdr:ofdm:MUFastAccounting','DATA submissions must be unique and increasing.');
    if isempty(totals.Pending), totals.Pending=record;
    else, totals.Pending(end+1)=record; end
    totals.EnqueuedDataCycles=totals.EnqueuedDataCycles+1;
    totals.EnqueuedMUCycles=totals.EnqueuedMUCycles+all(record.Selected);
    totals.EnqueuedPackets=totals.EnqueuedPackets+double(record.Selected);
    ages=totals.CSIAgeAtEnqueueSummary; age=record.CSIAgeAtEnqueueSeconds;
    if isfinite(age) % Open-loop DATA has no CSI age.
        ages.Count=ages.Count+1;
        if ages.Count==1
            ages.MinSeconds=age; ages.MaxSeconds=age; ages.MeanSeconds=age;
        else
            ages.MinSeconds=min(ages.MinSeconds,age); ages.MaxSeconds=max(ages.MaxSeconds,age);
            ages.MeanSeconds=ages.MeanSeconds+(age-ages.MeanSeconds)/ages.Count;
        end
    end
    totals.CSIAgeAtEnqueueSummary=ages;
end
if nargin<2 || isempty(completedBlocks), return; end
assert(isscalar(completedBlocks) && isfinite(completedBlocks) ...
    && completedBlocks>=totals.LastCompletedNativeBlocks && completedBlocks==fix(completedBlocks), ...
    'sdr:ofdm:MUFastAccounting','Native completion must be monotonic.');
totals.LastCompletedNativeBlocks=completedBlocks;
if isempty(totals.Pending), return; end
done=[totals.Pending.NativeSubmission]<=completedBlocks;
for item=totals.Pending(done)
    totals.TransmittedDataCycles=totals.TransmittedDataCycles+1;
    totals.TransmittedMUCycles=totals.TransmittedMUCycles+all(item.Selected);
    totals.ScheduledPackets=totals.ScheduledPackets+double(item.Selected);
end
totals.Pending(done)=[];
end
