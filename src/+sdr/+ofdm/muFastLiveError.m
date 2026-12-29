function message=muFastLiveError(output)
%MUFASTLIVEERROR Surface native owner faults before secondary peer cancellation.
message=string(output.Error);
primary=strings(0,1);
for role=["BS","UE"]
    if ~isfield(output,role), continue; end
    node=output.(role);
    if ~isfield(node,'Stats') || ~isfield(node.Stats,'Error'), continue; end
    cause=string(node.Stats.Error);
    if strlength(cause)>0, primary(end+1,1)=role+": "+cause; end %#ok<AGROW>
end
if isfield(output,'UEs')
    for user=1:numel(output.UEs)
        node=output.UEs{user};
        if ~isfield(node,'Stats') || ~isfield(node.Stats,'Error'), continue; end
        cause=string(node.Stats.Error);
        if strlength(cause)>0, primary(end+1,1)="UE"+user+": "+cause; end %#ok<AGROW>
    end
end
if ~isempty(primary)
    message=join(primary,newline);
    if strlength(string(output.Error))>0
        message=message+newline+newline+string(output.Error);
    end
end
end
