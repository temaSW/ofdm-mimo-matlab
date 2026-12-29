classdef MUFastTelemetry < handle
    %MUFASTTELEMETRY Latest numeric owner status; MAT work stays in a relay.
    properties (SetAccess=private)
        Directory=""
        Error=""
        Closed=false
    end
    properties (Access=private)
        Mapping=[]
        Host=[]
        LastStatistics=struct()
    end
    methods
        function obj=MUFastTelemetry(cfg,workerDirectory)
            obj.Directory=string(tempname); mkdir(obj.Directory);
            parentPID=feature('getpid');
            save(fullfile(obj.Directory,'config.mat'),'cfg','workerDirectory','parentPID');
            words=zeros(64,1); words(1:2)=[hex2dec('4D55544C');1];
            fid=fopen(fullfile(obj.Directory,'status.bin'),'w');
            assert(fid>=0,'sdr:ofdm:MUTelemetryFile','Cannot create telemetry status.');
            guard=onCleanup(@()fclose(fid)); fwrite(fid,words,'double'); clear guard;
            obj.Mapping=memmapfile(char(fullfile(obj.Directory,'status.bin')),'Format','double','Repeat',64,'Writable',true);
            try
                obj.Host=sdr.ofdm.SessionProcess('mufasttelemetry');
                obj.Host.submit(obj.Directory,@()obj.requestStop());
                clock=tic;
                while obj.Mapping.Data(5)==0
                    assert(obj.Mapping.Data(6)==0,'sdr:ofdm:MUTelemetryStartup','Telemetry relay warmup failed.');
                    assert(~obj.Host.finished(),'sdr:ofdm:MUTelemetryStartup','Telemetry relay ended during startup.');
                    assert(toc(clock)<120,'sdr:ofdm:MUTelemetryStartup','Telemetry relay startup timed out.');
                    pause(.02);
                end
                assert(obj.Mapping.Data(6)==0,'sdr:ofdm:MUTelemetryStartup','Telemetry relay preparation failed.');
            catch exception
                obj.close(); rethrow(exception);
            end
        end
        function update(obj,status,now,rxBlocks,txBlocks)
            if nargin<4, rxBlocks=0; end
            if nargin<5, txBlocks=0; end
            if obj.Closed, return; end
            obj.check();
            names=sdr.ofdm.muFastTelemetryFields(); values=zeros(numel(names),1);
            for k=1:numel(names)
                if isfield(status,names{k}), values(k)=double(status.(names{k})); end
            end
            generation=obj.Mapping.Data(3);
            obj.Mapping.Data(3)=generation+1;
            obj.Mapping.Data(9:11)=[now;rxBlocks;txBlocks];
            obj.Mapping.Data(16:15+numel(names))=values;
            obj.Mapping.Data(3)=generation+2;
        end
        function output=progress(obj)
            output=[];
            if obj.Closed || isempty(obj.Mapping), return; end
            obj.check();
            w=obj.Mapping.Data;
            if w(15)==0 || mod(w(42),2)~=0 || w(42)~=obj.Mapping.Data(42), return; end
            phases=["sounding","data","complete"];
            output=struct('Done',logical(w(39)),'Cycle',w(40),'Phase',phases(max(1,min(3,w(41)))));
        end
        function output=statistics(obj)
            if obj.Closed, output=obj.LastStatistics; return; end
            w=obj.Mapping.Data;
            output=struct('Async',true,'Ready',logical(w(5)),'Failed',logical(w(6)), ...
                'Published',w(7),'Skipped',w(8),'ProcessID',w(12),'Stopped',logical(w(13)), ...
                'MaxPublicationSeconds',w(14),'Error',obj.Error, ...
                'WarmupSeconds',w(44),'Primed',logical(w(45)), ...
                'MaxSnapshotSeconds',w(46));
        end
        function check(obj)
            % Runtime health is memory-only; never load relay MAT files here.
            if obj.Closed, return; end
            w=obj.Mapping.Data;
            age=double(System.Diagnostics.Stopwatch.GetTimestamp()) ...
                /double(System.Diagnostics.Stopwatch.Frequency)-w(43);
            assert(w(6)==0 && w(13)==0 && w(45)==1 && age<5, ...
                'sdr:ofdm:MUTelemetryRuntime', ...
                'GUI collector failed, stopped, or missed its heartbeat; stop the session.');
        end
        function close(obj)
            if obj.Closed, return; end
            obj.requestStop();
            if ~isempty(obj.Host)
                obj.Host.close();
                if ~isempty(obj.Host.Process) && ~obj.Host.Process.HasExited
                    obj.Error="Telemetry host exceeded shutdown wait; files preserved.";
                    obj.LastStatistics=obj.statistics(); obj.Mapping=[]; obj.Closed=true; return;
                end
            end
            if ~isempty(obj.Mapping), obj.LastStatistics=obj.statistics(); end
            result=sdr.ofdm.viewerMailbox('read',fullfile(obj.Directory,'result.mat'));
            if ~isempty(result), obj.LastStatistics=result; obj.Error=result.Error; end
            obj.Mapping=[]; obj.Closed=true;
            if isfolder(obj.Directory)
                files=dir(obj.Directory);
                for k=1:numel(files)
                    if ~files(k).isdir, delete(fullfile(obj.Directory,files(k).name)); end
                end
                rmdir(obj.Directory);
            end
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function requestStop(obj)
            if ~isempty(obj.Mapping), obj.Mapping.Data(4)=1; end
        end
    end
end
