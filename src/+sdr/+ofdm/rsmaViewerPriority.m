function [guard,ids]=rsmaViewerPriority()
%RSMAVIEWERPRIORITY Temporarily deprioritize only this MATLAB's window tree.
% Retain process handles for restoration, even if a PID is later recycled.
guard=[]; ids=[];
if ~ispc, return; end
changed={}; original={};
guard=onCleanup(@restore);
try
    NET.addAssembly('System.Management');
    query=System.Management.ManagementObjectSearcher( ...
        'SELECT ProcessId,ParentProcessId FROM Win32_Process WHERE Name=''MATLABWindow.exe''');
    cleanup=onCleanup(@()query.Dispose());
    rows=query.Get();
    it=rows.GetEnumerator(); children=[]; parents=[];
    while it.MoveNext()
        row=it.Current;
        children(end+1)=double(row.GetPropertyValue('ProcessId')); %#ok<AGROW>
        parents(end+1)=double(row.GetPropertyValue('ParentProcessId')); %#ok<AGROW>
    end
    selected=feature('getpid');
    while true
        next=setdiff(children(ismember(parents,selected)),selected);
        if isempty(next), break; end
        selected=[selected next]; %#ok<AGROW>
    end
    for pid=selected(2:end)
        try
            p=System.Diagnostics.Process.GetProcessById(int32(pid));
            if ~strcmpi(char(p.ProcessName),'MATLABWindow'), continue; end
            prior=p.PriorityClass;
            if ~strcmp(char(prior.ToString()),'Normal'), continue; end
            p.PriorityClass=System.Diagnostics.ProcessPriorityClass.BelowNormal;
            changed{end+1}=p; original{end+1}=prior; ids(end+1)=pid; %#ok<AGROW>
        catch ex
            warning('sdr:ofdm:ViewerPriority','Window %d: %s',pid,ex.message);
        end
    end
catch ex
    warning('sdr:ofdm:ViewerPriority','Window priority unavailable: %s',ex.message);
end
    function restore()
        for k=1:numel(changed)
            try
                proc=changed{k};
                proc.Refresh();
                if ~proc.HasExited && strcmp(char(proc.PriorityClass.ToString()),'BelowNormal')
                    proc.PriorityClass=original{k};
                end
                proc.Dispose();
            catch ex
                warning('sdr:ofdm:ViewerPriority','Window restore failed: %s',ex.message);
            end
        end
    end
end
