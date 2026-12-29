classdef SessionProcess < handle
    %SESSIONPROCESS Reuse a MATLAB host; each request owns a fresh radio session.
    properties (SetAccess=private)
        Directory = ""
        Process = []
        ActiveDirectory = ""
        Reused = false
        EntrySeconds = NaN
        USBTraceLaunchEnabled = false
    end
    properties (Access=private)
        Kind
        Index
        SubmittedClock
        Stdout
        Stderr
        StopRequest = []
        Closing = false
    end
    methods
        function obj = SessionProcess(kind,index)
            if nargin<2, index = 0; end
            assert(isscalar(string(kind)) && any(string(kind)==["native","fdd","iq","radio","mimoio","mimophy","burst","mufast","mufastlive","mufastphy","mufasttelemetry","mufastnode","rsmafdma","rsmafdmabs","rsmadecode","rsmaspeed","rsmabs"]), ...
                'sdr:ofdm:SessionKind','Unknown MATLAB host kind.');
            obj.Kind = string(kind); obj.Index = index;
        end
        function submit(obj,jobDirectory,stopRequest)
            if nargin<3, stopRequest = []; end
            assert(strlength(obj.ActiveDirectory)==0 || obj.finished(), ...
                'sdr:ofdm:SessionBusy','A session is already active.');
            obj.Reused = ~isempty(obj.Process) && ~obj.Process.HasExited;
            requestedTrace = false; nativeJob = false;
            if obj.Kind=="mimoio" && isfile(fullfile(jobDirectory,'config.mat'))
                nativeJob = true;
                debugJob = load(fullfile(jobDirectory,'config.mat'),'Mode','cfg');
                requestedTrace = isfield(debugJob,'Mode') && string(debugJob.Mode)=="pluto" ...
                    && isfield(debugJob,'cfg') && isfield(debugJob.cfg,'FaultDiagnostics') ...
                    && debugJob.cfg.FaultDiagnostics.Enabled;
            elseif any(obj.Kind==["mufast","mufastlive"]) && isfile(fullfile(jobDirectory,'config.mat'))
                nativeJob = true;
                debugJob = load(fullfile(jobDirectory,'config.mat'),'Mode','cfg');
                requestedTrace = isfield(debugJob,'Mode') && string(debugJob.Mode)=="pluto" ...
                    && isfield(debugJob,'cfg') && isfield(debugJob.cfg,'Fast') ...
                    && sdr.ofdm.muFastUSBTraceEnabled(debugJob.cfg);
            end
            if obj.Reused && nativeJob && requestedTrace~=obj.USBTraceLaunchEnabled
                obj.close(); obj.Reused = false;
            end
            obj.EntrySeconds = NaN; obj.SubmittedClock = tic;
            if ~obj.Reused
                obj.close();
                obj.Directory = string(tempname); mkdir(obj.Directory);
                kind = obj.Kind; index = obj.Index; parentPID = feature('getpid');
                save(fullfile(obj.Directory,'host.mat'),'kind','index','parentPID','-v7');
                root = fileparts(fileparts(fileparts(fileparts(mfilename('fullpath')))));
                process = System.Diagnostics.Process;
                info = System.Diagnostics.ProcessStartInfo;
                info.FileName = fullfile(matlabroot,'bin','matlab.exe');
                code = "setup; sdr.ofdm.sessionProcessHost('"+replace(obj.Directory,"'","''")+"')";
                info.Arguments = char("-wait -batch "+string(char(34))+code+string(char(34)));
                info.WorkingDirectory = root;
                info.UseShellExecute = false; info.CreateNoWindow = true;
                info.WindowStyle = System.Diagnostics.ProcessWindowStyle.Hidden;
                info.RedirectStandardOutput = true; info.RedirectStandardError = true;
                % MinGW libusb observes its C runtime environment at process start.
                % A later MATLAB setenv is insufficient for this installed DLL.
                if any(obj.Kind==["mimoio","mufast","mufastlive"])
                    info.EnvironmentVariables.Remove('LIBUSB_DEBUG');
                    level = '0'; if requestedTrace, level = '4'; end
                    info.EnvironmentVariables.Add('LIBUSB_DEBUG',level);
                end
                obj.USBTraceLaunchEnabled = requestedTrace;
                process.StartInfo = info; process.Start(); obj.Process = process;
                obj.Stdout = process.StandardOutput.ReadToEndAsync();
                obj.Stderr = process.StandardError.ReadToEndAsync();
            end
            obj.ActiveDirectory = string(jobDirectory);
            obj.StopRequest = stopRequest;
            sdr.ofdm.viewerMailbox("write",fullfile(obj.Directory,'request.mat'), ...
                struct('Directory',obj.ActiveDirectory));
        end
        function yes = finished(obj)
            if ~isfinite(obj.EntrySeconds) && strlength(obj.ActiveDirectory)>0 && ...
                    isfile(fullfile(obj.ActiveDirectory,obj.marker('host-entered')))
                obj.EntrySeconds = toc(obj.SubmittedClock);
            end
            yes = strlength(obj.ActiveDirectory)==0 || isempty(obj.Process) || obj.Process.HasExited || ...
                isfile(fullfile(obj.ActiveDirectory,obj.marker('host-done')));
        end
        function release(obj)
            assert(obj.finished(),'sdr:ofdm:SessionBusy','Session has not finished.');
            obj.ActiveDirectory = ""; obj.StopRequest = [];
        end
        function stats = statistics(obj)
            stats = struct('ProcessID',double(obj.Process.Id),'Reused',obj.Reused, ...
                'RequestToEntrySeconds',obj.EntrySeconds);
        end
        function logs = processLogs(obj)
            % Collect redirected streams after close; never wait on a live host.
            logs = struct('Kind',obj.Kind,'Index',obj.Index,'Stdout',"",'Stderr',"", ...
                'Complete',false,'Truncated',false,'CaptureError',"",'MaxCharactersPerStream',65536);
            try
                if ~isempty(obj.Process) && ~obj.Process.HasExited, return; end
                [logs.Stdout,outDone,outCut,outError] = readStream(obj.Stdout,65536);
                [logs.Stderr,errDone,errCut,errError] = readStream(obj.Stderr,65536);
                logs.Complete = outDone && errDone;
                logs.Truncated = outCut || errCut;
                logs.CaptureError = outError+errError;
            catch exception
                logs.CaptureError = string(exception.message);
            end
        end
        function check(obj)
            done = sdr.ofdm.viewerMailbox("read",fullfile(obj.ActiveDirectory,obj.marker('host-done')));
            detail = "";
            if ~isempty(done), detail = done.Error; end
            if obj.Process.HasExited
                detail = detail+" "+string(obj.Stdout.Result)+" "+string(obj.Stderr.Result);
            end
            assert(~isempty(done) && strlength(strtrim(detail))==0, ...
                'sdr:ofdm:SessionProcess','MATLAB session failed: %s',detail);
        end
        function close(obj)
            if obj.Closing, return; end
            obj.Closing = true;
            guard = onCleanup(@()obj.finishClose());
            if ~isempty(obj.Process)
                if ~obj.Process.HasExited
                    touch(fullfile(obj.Directory,'shutdown'));
                    if strlength(obj.ActiveDirectory)>0 && isfolder(obj.ActiveDirectory)
                        if any(obj.Kind==["fdd","mimoio","mimophy"]), touch(fullfile(obj.ActiveDirectory,'stop')); end
                        if ~isempty(obj.StopRequest), obj.StopRequest(); end
                    end
                    clock = tic;
                    while ~obj.Process.HasExited && toc(clock)<30
                        drawnow; pause(0.02);
                    end
                    if ~obj.Process.HasExited
                        warning('sdr:ofdm:SessionShutdown','MATLAB host has not exited; preserving %s.',obj.Directory);
                        return;
                    end
                end
                obj.Process.Dispose(); obj.Process = [];
            end
            if strlength(obj.Directory)>0 && isfolder(obj.Directory)
                files = dir(obj.Directory);
                for k = 1:numel(files)
                    if ~files(k).isdir, delete(fullfile(obj.Directory,files(k).name)); end
                end
                rmdir(obj.Directory); % Own nonrecursive host directory only.
            end
            obj.Directory = ""; obj.ActiveDirectory = ""; obj.StopRequest = [];
        end
        function name = marker(obj,prefix)
            name = sprintf('%s-%s-%d.mat',prefix,obj.Kind,obj.Index);
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function finishClose(obj)
            if isvalid(obj), obj.Closing = false; end
        end
    end
end
function touch(path)
fid = fopen(path,'w');
assert(fid>=0,'sdr:ofdm:SessionFile','Cannot write %s.',path);
fclose(fid);
end

function [text,complete,truncated,problem] = readStream(task,limit)
text = ""; complete = false; truncated = false; problem = "";
if isempty(task), return; end
try
    if ~task.IsCompleted, task.Wait(250); end
    if ~task.IsCompleted, return; end
    value = char(task.Result); complete = true;
    if numel(value)>limit
        marker = sprintf('\n[... process log truncated ...]\n');
        head = floor((limit-numel(marker))/2); tail = limit-numel(marker)-head;
        value = [value(1:head),marker,value(end-tail+1:end)];
        truncated = true;
    end
    text = string(value);
catch exception
    problem = string(exception.message);
end
end
