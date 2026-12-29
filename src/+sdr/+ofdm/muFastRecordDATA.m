function records = muFastRecordDATA(records,sequence,selected,submission,ageSeconds)
%MUFASTRECORDDATA Record a fully submitted DATA packet, using its LAST block.
% Direct first assignment handles the historical fieldless struct([]) seed.
record=struct('Sequence',sequence,'Selected',selected,'NativeSubmission',submission, ...
    'CSIAgeAtEnqueueSeconds',ageSeconds);
if isempty(records), records=record;
else, records(end+1)=record; end
end
