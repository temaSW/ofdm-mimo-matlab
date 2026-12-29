classdef MUFastParallelUE < handle
    %MUFASTPARALLELUE Two persistent scalar PHY workers behind one SDR owner.
    properties (SetAccess=private)
        Config
        Role="ue"
        Phase="sounding"
        Cycle=1
        Done=false
        Error=""
        ProtocolEpoch=0
        RXBlocks=0
        TXBlocks=0
        Buffer=complex(zeros(0,2))
        Directory=""
        WorkerPIDs=[NaN NaN]
    end
    properties (Access=private)
        Settings
        Workers={}
        RX={}
        TX={}
        Control={}
        Jobs=strings(1,2)
        Latest={}
        Final={}
        GapPending=[false false]
        Rejected=[0 0]
        Returned=[0 0]
        NextTXUser=1
        NowFcn=[]
        CurrentTime=0
        Started=false
        Closed=false
        OwnWorkers=true
        LastCheck=-Inf
        LastSnapshot=-Inf
        LocalClock
        ClockMode="wall"
        Submitted=[false false]
        Stopped=[false false]
        FinalRX={}
        FinalTX={}
        ControlUpdates=0
    end
    methods
        function obj=MUFastParallelUE(cfg,options)
            arguments
                cfg (1,1) struct
                options.NowFcn=[]
                options.CancelFcn=[]
                options.ClockMode (1,1) string {mustBeMember(options.ClockMode,["wall","input","recorded"])}="wall"
                options.Workers (1,:) cell={}
            end
            obj.LocalClock=tic;
            obj.Settings=sdr.ofdm.muFastParallelUEConfig(cfg);
            assert(obj.Settings.Enabled,'sdr:ofdm:MUParallelConfig','Enable Fast.ParallelUE explicitly.');
            assert(isempty(options.NowFcn) || isa(options.NowFcn,'function_handle'),'sdr:ofdm:MUParallelConfig','Invalid clock callback.');
            assert(isempty(options.CancelFcn) || isa(options.CancelFcn,'function_handle'),'sdr:ofdm:MUParallelConfig','Invalid cancellation callback.');
            assert(isempty(options.CancelFcn) || ~options.CancelFcn(), ...
                'sdr:ofdm:MUParallelStopped','Stopped before scalar PHY preparation.');
            obj.Config=cfg; obj.NowFcn=options.NowFcn; obj.ClockMode=options.ClockMode;
            obj.OwnWorkers=isempty(options.Workers);
            if ~obj.OwnWorkers
                assert(numel(options.Workers)==2 && all(cellfun(@(v)isa(v,'sdr.ofdm.SessionProcess'),options.Workers)), ...
                    'sdr:ofdm:MUParallelConfig','Provide two idle scalar PHY workers.');
                assert(options.Workers{1}~=options.Workers{2},'sdr:ofdm:MUParallelConfig','PHY workers must be distinct.');
                for user=1:2
                    worker=options.Workers{user};
                    assert(worker.marker('host-done')=="host-done-mufastphy-"+user+".mat" ...
                        && strlength(worker.ActiveDirectory)==0, ...
                        'sdr:ofdm:MUParallelConfig','Provide idle, released workers with matching kind/index.');
                end
                obj.Workers=options.Workers;
            end
            obj.Directory=string(tempname);
            assert(strcmpi(fileparts(obj.Directory),strip(tempdir,'right',filesep)), ...
                'sdr:ofdm:MUParallelConfig','PHY jobs must be in system temp.');
            mkdir(obj.Directory);
            try
                for user=1:2
                    obj.Jobs(user)=fullfile(obj.Directory,"ue"+user); mkdir(obj.Jobs(user));
                    sessionID=hex2dec(extractBefore(erase(string(char(java.util.UUID.randomUUID())),"-"),14));
                    queue.RX=struct('BlockSamples',4096,'SampleRateHz',cfg.SampleRateHz, ...
                        'RxChannels',double(user),'RxCapacity',obj.Settings.RXCapacity,'IPCSessionID',sessionID);
                    queue.TX=struct('BlockSamples',8192,'SampleRateHz',cfg.SampleRateHz, ...
                        'TxChannels',double(user),'TxCapacity',obj.Settings.TXCapacity,'IPCSessionID',sessionID);
                    obj.RX{user}=sdr.ofdm.NativeIQMailbox(fullfile(obj.Jobs(user),'rx.bin'),queue.RX,'rx',Create=true,FastMapping=obj.Settings.OptimizedIO);
                    obj.TX{user}=sdr.ofdm.NativeIQMailbox(fullfile(obj.Jobs(user),'tx.bin'),queue.TX,'tx',Create=true,Role="consumer",FastMapping=obj.Settings.OptimizedIO);
                    obj.Control{user}=sdr.ofdm.MUFastPHYControl(fullfile(obj.Jobs(user),'control.bin'),sessionID,Role="owner",Create=true);
                    initial=sdr.ofdm.MUFastUE(cfg,user);
                    obj.Latest{user}=struct('State',initial.liveState(),'Live',initial.liveSnapshot(0));
                    obj.Final{user}=[];
                    parentPID=feature('getpid'); clockMode=obj.ClockMode;
                    save(fullfile(obj.Jobs(user),'config.mat'),'cfg','user','queue','sessionID','parentPID','clockMode');
                    if obj.OwnWorkers, obj.Workers{user}=sdr.ofdm.SessionProcess('mufastphy',user); end
                    worker=obj.Workers{user};
                    assert(worker.marker('host-done')=="host-done-mufastphy-"+user+".mat", ...
                        'sdr:ofdm:MUParallelConfig','Worker index/kind does not match the logical UE.');
                    obj.Submitted(user)=true;
                    worker.submit(obj.Jobs(user),@()requestPHYStop(obj.Control{user}));
                end
                clock=tic;
                while true
                    assert(isempty(options.CancelFcn) || ~options.CancelFcn(), ...
                        'sdr:ofdm:MUParallelStopped','Stopped before scalar PHY readiness.');
                    ready=false(1,2);
                    for user=1:2
                        command=obj.Control{user}.read(); ready(user)=command.Ready && ~command.Failed;
                        if command.Failed || obj.Workers{user}.finished()
                            obj.readFinal(user);
                            error('sdr:ofdm:MUParallelStartup','UE%d preparation failed: %s',user,obj.Error);
                        end
                    end
                    if all(ready), break; end
                    assert(toc(clock)<obj.Settings.StartupTimeoutSeconds,'sdr:ofdm:MUParallelStartup','Scalar PHY readiness timed out.');
                    pause(.01); drawnow limitrate;
                end
                for user=1:2, obj.WorkerPIDs(user)=obj.Workers{user}.statistics().ProcessID; end
                assert(numel(unique([feature('getpid') obj.WorkerPIDs]))==3, ...
                    'sdr:ofdm:MUParallelStartup','I/O and both logical UE must use distinct processes.');
                obj.refreshSnapshots(true);
            catch exception
                obj.close(); rethrow(exception);
            end
        end
        function begin(obj,now)
            obj.checkOpen();
            if obj.Started, return; end % A first pilot can race the common window.
            obj.CurrentTime=now;
            for user=1:2, obj.Control{user}.begin(now); end
            obj.Started=true;
        end
        function push(obj,iq,now)
            obj.checkOpen();
            if ~obj.Started, obj.begin(now); end
            validateattributes(iq,{'double'},{'size',[4096 2],'finite'});
            obj.CurrentTime=max(obj.CurrentTime,now); obj.RXBlocks=obj.RXBlocks+1;
            for user=1:2
                if obj.Settings.OptimizedIO
                    accepted=obj.RX{user}.writeBlock(iq(:,user),obj.RXBlocks,obj.CurrentTime,obj.GapPending(user));
                else
                    meta=struct('Index',obj.RXBlocks,'ElapsedSeconds',obj.CurrentTime,'Discontinuity',obj.GapPending(user));
                    accepted=obj.RX{user}.write(iq(:,user),meta);
                end
                if accepted
                    obj.GapPending(user)=false;
                else
                    obj.Rejected(user)=obj.Rejected(user)+1; obj.GapPending(user)=true;
                end
            end
            obj.poll(now);
        end
        function changed=poll(obj,now,force)
            if nargin<3, force=false; end
            changed=false;
            if obj.Closed
                assert(~force,'sdr:ofdm:MUParallelClosed','Scalar PHY workers are already closed.');
                return;
            end
            obj.CurrentTime=max(obj.CurrentTime,now);
            if obj.Settings.OptimizedIO && ~force && toc(obj.LocalClock)-obj.LastCheck<.01, return; end
            if obj.Started
                for user=1:2
                    if obj.Settings.OptimizedIO, obj.Control{user}.updateTime(obj.CurrentTime);
                    else, obj.Control{user}.update(obj.CurrentTime); end
                end
                obj.ControlUpdates=obj.ControlUpdates+1;
            end
            if ~force && toc(obj.LocalClock)-obj.LastCheck<.01, return; end
            obj.LastCheck=toc(obj.LocalClock);
            for user=1:2
                if obj.Settings.OptimizedIO
                    words=obj.Control{user}.readWords(); terminal=words(12)~=0 || words(13)~=0;
                else
                    command=obj.Control{user}.read(); terminal=command.Failed || command.Finished;
                end
                if terminal || obj.Workers{user}.Process.HasExited
                    obj.readFinal(user);
                    if strlength(obj.Error)==0, obj.Error="Scalar PHY worker ended before common stop: UE"+user; end
                    error('sdr:ofdm:MUParallelWorker','%s',obj.Error);
                end
            end
        end
        function [wave,packet]=takeTX(obj)
            wave=[]; packet=struct([]);
            if obj.Closed, return; end
            if ~isempty(obj.NowFcn), obj.poll(obj.NowFcn()); end
            for step=1:2
                user=1+mod(obj.NextTXUser+step-2,2);
                [local,meta]=obj.TX{user}.read();
                if isempty(local), continue; end
                assert(any(meta.PacketKind==[1 2]),'sdr:ofdm:MUParallelReport','Invalid report kind.');
                kind="CSI"; if meta.PacketKind==2, kind="ACK"; end
                base=mod(meta.PacketSequence,32768); offset=base-obj.Config.Fast.Sequence;
                assert(offset>=0 && mod(offset,2)==0 && offset<=2*(obj.Config.Fast.MaxCycles-1) ...
                    && (meta.PacketSequence>=32768)==(kind=="ACK"), ...
                    'sdr:ofdm:MUParallelReport','Report belongs to an invalid sequence/stage.');
                if obj.Settings.CompactFeedback
                    [wave,packet]=sdr.ofdm.muFastPackFeedback(local,user,meta.PacketSequence,kind,obj.Config);
                    packet.ProtocolEpoch=meta.ProtocolEpoch;
                else
                    wave=complex(zeros(8192,2)); wave(:,user)=local;
                    packet=struct('UserID',user,'Sequence',meta.PacketSequence,'Kind',kind, ...
                        'ProtocolEpoch',meta.ProtocolEpoch,'HardwareTimed',false);
                end
                if isfield(obj.Config.Fast,'IOProfile') && isfield(obj.Config.Fast.IOProfile,'Enabled') ...
                        && obj.Config.Fast.IOProfile.Enabled
                    packet.PHYReadyElapsedSeconds=meta.ElapsedSeconds;
                end
                obj.TXBlocks=obj.TXBlocks+1; obj.Returned(user)=obj.Returned(user)+1;
                assert(obj.TXBlocks<=obj.Config.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX block budget exceeded.');
                obj.NextTXUser=3-user; return;
            end
        end
        function yes=hasPendingTX(obj)
            yes=false;
            if obj.Closed, return; end
            for user=1:2, yes=yes || obj.TX{user}.stats().Depth>0; end
        end
        function yes=canDiscardRX(obj)
            % Dropping one user's queued IQ must not discard the other's reply.
            yes=~obj.Closed && sdr.ofdm.muFastRecoveryEnabled(obj.Config) && ~obj.hasPendingTX();
        end
        function resyncRX(obj)
            obj.GapPending=[true true];
        end
        function changed=discardRX(obj,now)
            changed=obj.canDiscardRX();
            if changed, obj.resyncRX(); obj.CurrentTime=max(obj.CurrentTime,now); end
        end
        function applyTelemetryProgress(obj,progress)
            % Only the telemetry consumer refreshes full worker MAT snapshots.
            if obj.Closed || isempty(progress), return; end
            obj.Done=logical(progress.Done); obj.Phase=string(progress.Phase);
            obj.Cycle=progress.Cycle;
        end
        function output=liveSnapshot(obj,now)
            obj.refreshSnapshots(false);
            output=obj.Latest{1}.Live;
            output.Users=[obj.Latest{1}.Live.Users obj.Latest{2}.Live.Users];
            output.ElapsedSeconds=now; output.Phase=obj.Phase; output.Cycle=obj.Cycle;
            output.Done=obj.Done; output.Error=obj.Error;
            sequences=[output.Users.Sequence]; sequences=sequences(isfinite(sequences));
            if ~isempty(sequences), output.Sequence=max(sequences); end
            for name=["Data","ACK","NACK","Lost","Received"]
                output.Counters.(name)=obj.Latest{1}.Live.Counters.(name)+obj.Latest{2}.Live.Counters.(name);
            end
            output.Counters.TX=obj.TXBlocks; output.Counters.RX=obj.RXBlocks;
            output.ParallelUE=obj.statistics();
        end
        function output=snapshot(obj)
            obj.refreshSnapshots(true);
            users=cell(1,2); data={};
            for user=1:2
                if isempty(obj.Final{user}), users{user}=obj.Latest{user}.State;
                else, users{user}=obj.Final{user}.State; end
                if ~isfield(users{user},'Data'), continue; end
                for k=1:numel(users{user}.Data)
                    item=users{user}.Data{k};
                    index=find(cellfun(@(v)v.Sequence==item.Sequence,data),1);
                    if isempty(index)
                        index=numel(data)+1;
                        data{index}=struct('Cycle',item.Cycle,'Sequence',item.Sequence,'Receivers',{{[],[]}}); %#ok<AGROW> Bounded diagnostic history, outside the I/O path.
                    end
                    data{index}.Receivers{user}=item.Receiver; %#ok<AGROW>
                end
            end
            output=struct('Role',"ue",'Phase',obj.Phase,'Cycles',obj.Cycle,'Done',obj.Done, ...
                'Error',obj.Error,'Users',{users},'Data',{data},'History',{{}}, ...
                'ProtocolEpoch',obj.ProtocolEpoch,'TXBlocks',obj.TXBlocks,'RXBlocks',obj.RXBlocks, ...
                'ParallelUE',obj.statistics());
        end
        function output=statistics(obj)
            workers=obj.Final;
            for user=1:numel(workers)
                if ~isempty(workers{user})
                    workers{user}=rmfield(workers{user},intersect(fieldnames(workers{user}),{'State','Live'}));
                end
            end
            output=struct('Enabled',true,'HardwareTimingQualified',false,'WorkerPIDs',obj.WorkerPIDs, ...
                'OptimizedIO',obj.Settings.OptimizedIO,'CompactFeedback',obj.Settings.CompactFeedback, ...
                'ControlUpdates',obj.ControlUpdates, ...
                'RXRejectedBlocks',obj.Rejected,'ReturnedReports',obj.Returned,'WorkersStopped',all(obj.Stopped), ...
                'RXQueues',{obj.FinalRX},'TXQueues',{obj.FinalTX},'Workers',{workers});
            for user=1:numel(obj.RX)
                if ~obj.RX{user}.Closed, output.RXQueues{user}=obj.RX{user}.stats(); end
                if ~obj.TX{user}.Closed, output.TXQueues{user}=obj.TX{user}.stats(); end
            end
        end
        function close(obj)
            if obj.Closed, return; end
            if isempty(obj.LocalClock), obj.Closed=true; return; end
            for user=1:numel(obj.Control)
                if obj.Submitted(user) && ~obj.Control{user}.Closed, obj.Control{user}.requestStop(); end
            end
            clock=tic;
            while any(cellfun(@(w)~w.finished(),obj.Workers(obj.Submitted(1:numel(obj.Workers))))) ...
                    && toc(clock)<obj.Settings.StopTimeoutSeconds
                pause(.01); drawnow limitrate;
            end
            allFinished=true;
            for user=1:numel(obj.Workers)
                worker=obj.Workers{user};
                if ~obj.Submitted(user), continue; end
                if worker.finished()
                    obj.Stopped(user)=true;
                    obj.readFinal(user);
                    try
                        worker.check();
                    catch exception
                        obj.Error=obj.Error+string(exception.message);
                    end
                    worker.release();
                else
                    allFinished=false; obj.Error=obj.Error+" Scalar PHY stop deadline exceeded: UE"+user;
                end
                if obj.OwnWorkers, worker.close(); end
            end
            obj.refreshSnapshots(true);
            for user=1:numel(obj.RX)
                obj.FinalRX{user}=obj.RX{user}.stats(); obj.RX{user}.close();
            end
            for user=1:numel(obj.TX)
                obj.FinalTX{user}=obj.TX{user}.stats(); obj.TX{user}.close();
            end
            for user=1:numel(obj.Control), obj.Control{user}.close(); end
            obj.Closed=true;
            if allFinished && isfolder(obj.Directory)
                % Only owned, explicitly named files in the newly created temp job.
                for user=1:2
                    if ~isfolder(obj.Jobs(user)), continue; end
                    files=dir(obj.Jobs(user));
                    for k=1:numel(files), if ~files(k).isdir, delete(fullfile(obj.Jobs(user),files(k).name)); end; end
                    rmdir(obj.Jobs(user));
                end
                rmdir(obj.Directory);
            end
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function checkOpen(obj)
            assert(~obj.Closed,'sdr:ofdm:MUParallelClosed','Parallel UE adapter is closed.');
        end
        function readFinal(obj,user)
            value=sdr.ofdm.viewerMailbox('read',fullfile(obj.Jobs(user),'result.mat'));
            if ~isempty(value)
                obj.Final{user}=value;
                if strlength(value.Error)>0 && ~contains(obj.Error,value.Error), obj.Error=obj.Error+value.Error; end
                if ~isempty(fieldnames(value.State))
                    obj.Latest{user}=struct('State',value.State,'Live',value.Live);
                end
            end
        end
        function refreshSnapshots(obj,force)
            if ~force && toc(obj.LocalClock)-obj.LastSnapshot<obj.Settings.SnapshotSeconds, return; end
            obj.LastSnapshot=toc(obj.LocalClock);
            for user=1:numel(obj.Latest)
                if ~isempty(obj.Final{user}), continue; end
                value=sdr.ofdm.viewerMailbox('read',fullfile(obj.Jobs(user),'state.mat'));
                if ~isempty(value), obj.Latest{user}=value; end
            end
            if numel(obj.Latest)<2, return; end
            states=cellfun(@(v)v.State,obj.Latest,'UniformOutput',false);
            obj.Done=all(cellfun(@(v)v.Done,states));
            obj.Cycle=min(cellfun(@(v)v.Cycles,states));
            if all(cellfun(@(v)v.Phase=="complete",states))
                obj.Phase="complete";
            elseif any(cellfun(@(v)v.Phase=="data",states))
                obj.Phase="data";
            else
                obj.Phase="sounding";
            end
        end
    end
end
function requestPHYStop(control)
if ~control.Closed, control.requestStop(); end
end
