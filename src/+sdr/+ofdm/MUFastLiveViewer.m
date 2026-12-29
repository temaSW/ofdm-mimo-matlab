classdef MUFastLiveViewer < handle
    %MUFASTLIVEVIEWER Async latest-only observer; GUI owns no radio context.
    properties (SetAccess=private)
        Figure
        Config
        Running = false
        Paused = false
        State = "stopped"
        LastError = ""
        Cancelled = false
        LastResult = struct()
        ArtifactPath = ""
        History = struct([])
        SelectedIndex = 0
        RenderCount = 0
        LastSnapshot = struct()
        JobDirectory = ""
        Settings = []
    end
    properties (Access=private)
        Worker = []
        PollTimer = []
        Polling = false
        CloseRequested = false
        HistoryLimit = 200
        FrameRate = 5
        SaveResults = true
        LastBS = struct()
        LastUE = struct()
        LatestUsers = {struct(),struct()}
        UserCounters = {struct(),struct()}
        UserStats = {struct(),struct()}
        FrozenHistory = struct([])
        SymbolFrames = {struct(),struct()}
        SpectrumFrames = {struct(),struct()}
        FeedbackFrames = {struct(),struct()}
        ConditionFrame = struct()
        ObservationSeconds = 0
        ObservationClock = []
        FileTicks = zeros(1,4,'int64')
        ModeMenu
        DurationEdit
        IntervalEdit
        TraceCheck
        StartButton
        StopButton
        PauseButton
        PacketMenu
        StatusLabel
        QueueLabel
        ProfileLabel
        SettingsButton
        ScanFcn
        IdentifyFcn
        UserTable
        DataPoints = gobjects(1,2)
        FeedbackPoints
        SpectrumLines = gobjects(1,2)
        SINRLines = gobjects(1,2)
        ConditionLine
        CarrierConditionLine
    end
    methods
        function obj=MUFastLiveViewer(cfg,options)
            arguments
                cfg (1,1) struct
                options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
                options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 5
                options.HistoryFrames (1,1) double {mustBeInteger,mustBePositive} = 200
                options.SaveResults (1,1) logical = true
                options.ScanFcn (1,1) function_handle = @()sdr.scanNativeUSB(AllowEmpty=true)
                options.IdentifyFcn (1,1) function_handle = @(id)sdr.identifyRadio(id,Seconds=5)
            end
            if isempty(fieldnames(cfg)), cfg=sdr.ofdm.muFastLiveConfig(); end
            obj.validateConfiguration(cfg);
            assert(options.FrameRate<=10 && options.HistoryFrames<=2000, ...
                'sdr:ofdm:MUFastLiveOptions','FrameRate <=10 and HistoryFrames <=2000 required.');
            obj.Config=cfg; obj.FrameRate=options.FrameRate;
            obj.ScanFcn=options.ScanFcn; obj.IdentifyFcn=options.IdentifyFcn;
            obj.HistoryLimit=options.HistoryFrames; obj.SaveResults=options.SaveResults;
            obj.buildFigure(options.Visible); obj.updateControls();
        end
        function accepted=applySettings(obj)
            accepted=false;
            if obj.Running || ~isgraphics(obj.Figure), return; end
            if ~isempty(obj.Settings) && isvalid(obj.Settings) && obj.Settings.hasUnappliedChanges()
                if strlength(obj.Settings.LastError)>0
                    obj.LastError="Настройки не применены. Последняя ошибка: "+obj.Settings.LastError;
                else
                    obj.LastError="Есть неприменённые настройки. Откройте «Настройки / SDR» и нажмите «Применить».";
                end
                obj.State="failed"; obj.updateStatus(); return;
            end
            try
                cfg=obj.Config;
                modes=["simulation","pluto"]; cfg.Mode=modes(obj.ModeMenu.Value);
                secondsValue=str2double(obj.DurationEdit.String);
                interval=str2double(obj.IntervalEdit.String);
                validateattributes(secondsValue,{'double'},{'scalar','finite','positive','<=',600});
                validateattributes(interval,{'double'},{'scalar','finite','positive'});
                cfg=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=secondsValue,CycleIntervalSeconds=interval);
                captureOnly=cfg.Fast.Diagnostic.Enabled && ~sdr.ofdm.muFastUSBTraceEnabled(cfg);
                cfg.Fast.Diagnostic.USBTraceEnabled=logical(obj.TraceCheck.Value);
                cfg.Fast.Diagnostic.Enabled=captureOnly || logical(obj.TraceCheck.Value);
                obj.validateConfiguration(cfg);
                obj.Config=cfg; obj.LastError=""; accepted=true;
                obj.updateStatus();
            catch exception
                obj.LastError=string(exception.message); obj.State="failed";
                obj.StatusLabel.String=char(obj.LastError);
            end
        end
        function panel=openSettings(obj)
            nodes=sdr.ofdm.muFastNodes(obj.Config);
            assert(nodes.Topology=="independent",'sdr:ofdm:MUSettings','Use ofdmMUThreeRadioLive for the three-owner settings editor.');
            if isempty(obj.Settings) || ~isvalid(obj.Settings)
                obj.Settings=sdr.ofdm.MUFastSettingsPanel(obj.Config,@(cfg)obj.configure(cfg), ...
                    Visible=string(obj.Figure.Visible),ScanFcn=obj.ScanFcn, ...
                    IdentifyFcn=obj.IdentifyFcn,BusyChanged=@()obj.updateControls(), ...
                    ApplyErrorFcn=@(message)obj.settingsApplyFailed(message));
            else
                obj.Settings.Figure.Visible='on';
            end
            obj.Settings.setLocked(obj.Running); panel=obj.Settings;
        end
        function configure(obj,cfg)
            assert(~obj.Running,'sdr:ofdm:MUSettings','Stop the local session before applying settings.');
            sdr.ofdm.muFastValidateGUIConfig(cfg);
            oldRoot=string(field(obj.Config.Fast,'RuntimeRoot',""));
            newRoot=string(field(cfg.Fast,'RuntimeRoot',""));
            if oldRoot~=newRoot, obj.cleanupWorker(); end
            obj.Config=cfg; obj.ModeMenu.Value=1+double(string(cfg.Mode)=="pluto");
            obj.DurationEdit.String=num2str(cfg.Fast.MaxSeconds);
            obj.IntervalEdit.String=num2str(cfg.Fast.CycleStartIntervalSeconds);
            obj.TraceCheck.Value=double(sdr.ofdm.muFastUSBTraceEnabled(cfg));
            nodes=sdr.ofdm.muFastNodes(cfg); deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
            labels=strings(1,numel(nodes.Devices));
            for index=1:numel(nodes.Devices)
                device=nodes.Devices(index); location="удалённо";
                if ismember(device.OwnerID,deployment.LocalOwners), location="локально"; end
                labels(index)=device.OwnerID+" "+device.RadioID+" ("+location+")";
            end
            obj.ProfileLabel.UserData=char(join(labels," | "));
            if deployment.Transport=="radio"
                obj.Figure.Name=char("MU-MIMO: локально "+join(deployment.LocalOwners,', '));
            else
                obj.Figure.Name='MU-MIMO: BS + 2 physical UE';
            end
            obj.LastError=""; obj.updateStatus(); obj.updateControls();
        end
        function start(obj)
            if obj.Running || ~obj.applySettings(), return; end
            obj.LastError=""; obj.LastResult=struct(); obj.ArtifactPath=""; obj.Cancelled=false;
            obj.History=struct([]); obj.FrozenHistory=struct([]); obj.SelectedIndex=0;
            obj.LastBS=struct(); obj.LastUE=struct(); obj.LatestUsers={struct(),struct()};
            obj.UserCounters={struct(),struct()}; obj.UserStats={struct(),struct()};
            obj.LastSnapshot=struct(); obj.FileTicks=zeros(1,4,'int64'); obj.Paused=false;
            obj.SymbolFrames={struct(),struct()}; obj.SpectrumFrames={struct(),struct()};
            obj.FeedbackFrames={struct(),struct()}; obj.ConditionFrame=struct();
            obj.ObservationSeconds=0; obj.ObservationClock=[]; obj.render();
            obj.CloseRequested=false; obj.State="warming";
            try
                obj.JobDirectory=string(tempname); mkdir(obj.JobDirectory);
                cfg=obj.Config; job=struct('cfg',cfg,'Mode',cfg.Mode,'SaveResults',obj.SaveResults);
                save(fullfile(obj.JobDirectory,'config.mat'),'-struct','job','-v7');
                if isempty(obj.Worker), obj.Worker=sdr.ofdm.SessionProcess('mufastlive'); end
                obj.Worker.submit(obj.JobDirectory,@()obj.requestStop());
                obj.Running=true;
                obj.beginPolling();
                obj.StatusLabel.String='Подготовка потока. Остановка доступна во время прогрева.';
            catch exception
                obj.LastError=string(getReport(exception,'extended','hyperlinks','off'));
                obj.requestStop();
                if ~isempty(obj.Worker) && ~obj.Worker.finished()
                    obj.State="stopping"; obj.Running=true; obj.beginPolling();
                else
                    obj.State="failed"; obj.Running=false; obj.cleanupWorker();
                end
            end
            obj.updateControls();
        end
        function stop(obj)
            if ~obj.Running, return; end
            obj.State="stopping"; obj.requestStop(); obj.updateControls();
            if isgraphics(obj.StatusLabel), obj.StatusLabel.String='Остановка: ожидаем освобождения всех SDR.'; end
        end
        function close(obj)
            obj.CloseRequested=true;
            if obj.Running
                obj.stop();
                if isgraphics(obj.Figure), obj.Figure.Visible='off'; end
            else
                delete(obj);
            end
        end
        function delete(obj)
            obj.stopTimer();
            obj.requestStop();
            % Explicit deletion also waits cooperatively; never kill active RF.
            clock=tic;
            while ~isempty(obj.Worker) && ~obj.Worker.finished() && toc(clock)<140
                obj.requestStop(); pause(.05); drawnow limitrate nocallbacks;
            end
            if ~isempty(obj.Worker) && ~obj.Worker.finished()
                warning('sdr:ofdm:MUFastLiveShutdown', ...
                    'Worker has not confirmed completion; stop marker and job are preserved: %s',obj.JobDirectory);
            else
                obj.cleanupWorker();
            end
            if isgraphics(obj.Figure)
                obj.Figure.CloseRequestFcn=''; delete(obj.Figure);
            end
            if ~isempty(obj.Settings) && isvalid(obj.Settings), delete(obj.Settings); end
        end
        function poll(obj)
            if ~obj.Running || obj.Polling, return; end
            obj.Polling=true; guard=onCleanup(@()obj.finishPoll());
            try
                files=["live-bs.mat","live-ue.mat","live-ue1.mat","live-ue2.mat"];
                snapshots={};
                for k=1:numel(files)
                    path=fullfile(obj.JobDirectory,files(k));
                    tick=sdr.ofdm.viewerMailbox('stamp',path);
                    if tick==0 || (tick>0 && tick==obj.FileTicks(k)), continue; end
                    snapshot=sdr.ofdm.viewerMailbox('read',path);
                    if ~isempty(snapshot)
                        obj.FileTicks(k)=tick; snapshots{end+1}=snapshot; %#ok<AGROW>
                    end
                end
                obj.ingest(snapshots);
                if isempty(snapshots) && ~obj.Paused, obj.render(true); end
                if obj.Worker.finished()
                    obj.finish();
                end
            catch exception
                obj.LastError=string(getReport(exception,'extended','hyperlinks','off'));
                obj.State="stopping"; obj.requestStop();
                if isgraphics(obj.StatusLabel), obj.StatusLabel.String=char(obj.LastError); end
            end
        end
        function ingest(obj,snapshot)
            % Merge one poll before refreshing graphics, including scalar UEs.
            if ~iscell(snapshot), snapshot={snapshot}; end
            changed=false;
            for k=1:numel(snapshot)
                item=snapshot{k};
                if isempty(item) || ~isfield(item,'Role'), continue; end
                obj.accumulateSnapshot(item); changed=true;
            end
            if ~changed, return; end
            if ~obj.Paused, obj.SelectedIndex=obj.receivedFrameIndex(); end
            obj.updateStatus();
            if ~obj.Paused, obj.render(); end
            obj.updateControls();
        end
        function togglePause(obj)
            if obj.Paused
                obj.Paused=false; obj.FrozenHistory=struct([]);
                obj.SelectedIndex=obj.receivedFrameIndex();
            else
                obj.Paused=true; obj.FrozenHistory=obj.History;
            end
            obj.render(); obj.updateControls();
        end
        function selectFrame(obj,index)
            if ~obj.Paused, obj.FrozenHistory=obj.History; end
            validateattributes(index,{'double'},{'scalar','integer','>=',1,'<=',numel(obj.FrozenHistory)});
            obj.SelectedIndex=index; obj.Paused=true; obj.render(); obj.updateControls();
        end
        function frame=selectedFrame(obj)
            history=obj.displayHistory(); frame=struct();
            if isempty(history), return; end
            frame=history(max(1,min(obj.SelectedIndex,numel(history))));
        end
    end
    methods (Access=private)
        function accumulateSnapshot(obj,snapshot)
            role=lower(string(snapshot.Role));
            if role=="bs", obj.LastBS=snapshot; else, obj.LastUE=snapshot; end
            obj.LastSnapshot=struct('BS',obj.LastBS,'UE',obj.LastUE);
            if obj.Running && obj.State~="stopping", obj.State="running"; end
            users=field(snapshot,'Users',struct([]));
            if iscell(users), users=[users{:}]; end
            for user=users
                id=field(user,'UserID',0);
                if ismember(id,[1 2]) && (isempty(fieldnames(obj.LatestUsers{id})) ...
                        || ~isfinite(field(obj.LatestUsers{id},'Sequence',NaN)) ...
                        || field(user,'Sequence',-Inf)>=field(obj.LatestUsers{id},'Sequence',NaN))
                    obj.LatestUsers{id}=user;
                    obj.UserCounters{id}=field(snapshot,'Counters',struct());
                    obj.UserStats{id}=field(snapshot,'Stats',struct());
                end
            end
            seq=field(snapshot,'Sequence',NaN);
            observed=field(snapshot,'ObservationSeconds',field(snapshot,'ElapsedSeconds',0));
            if isfinite(observed) && observed>=obj.ObservationSeconds
                obj.ObservationSeconds=observed; obj.ObservationClock=tic;
            end
            condition=field(snapshot,'ConditionNumbers',[]);
            feedback=field(snapshot,'FeedbackSymbols',{});
            conditionSequence=field(snapshot,'ConditionSequence',seq);
            if isfinite(conditionSequence) && ~isempty(condition)
                index=obj.ensureFrame(conditionSequence,observed);
                if ~isempty(index)
                    if isempty(obj.History(index).ConditionNumbers)
                        obj.History(index).ConditionTimeSeconds=observed;
                    end
                    obj.History(index).ConditionNumbers=condition;
                end
                obj.ConditionFrame=remember(obj.ConditionFrame,conditionSequence,observed,condition);
            end
            if hasSymbols(feedback)
                if ~iscell(feedback), feedback={feedback}; end
                sequences=field(snapshot,'FeedbackSequences',repmat(seq,1,numel(feedback)));
                for user=1:min(2,numel(feedback))
                    if isempty(feedback{user}) || numel(sequences)<user || ~isfinite(sequences(user)), continue; end
                    index=obj.ensureFrame(sequences(user),observed);
                    if ~isempty(index), obj.History(index).FeedbackSymbols{user}=feedback{user}; end
                    obj.FeedbackFrames{user}=remember(obj.FeedbackFrames{user},sequences(user),observed,feedback{user});
                end
            end
            ageSequence=field(snapshot,'CSIageSequence',seq); age=field(snapshot,'CSIage',NaN);
            if isfinite(ageSequence) && ~isnan(age)
                index=obj.ensureFrame(ageSequence,observed);
                if ~isempty(index), obj.History(index).CSIage=age; end
            end
            for user=users
                if ~ismember(field(user,'UserID',0),[1 2]) || ...
                        ~isfinite(field(user,'Sequence',NaN)) || ...
                        (~field(user,'HeaderValid',false) && isempty(field(user,'Symbols',[])) ...
                        && isempty(field(user,'InputPSD',[])))
                    continue;
                end
                index=obj.ensureFrame(user.Sequence,observed);
                if ~isempty(index), obj.History(index).Users{user.UserID}=user; end
                if ~isempty(field(user,'Symbols',[]))
                    obj.SymbolFrames{user.UserID}=remember(obj.SymbolFrames{user.UserID},user.Sequence,observed,user);
                end
                if ~isempty(field(user,'InputPSD',[]))
                    obj.SpectrumFrames{user.UserID}=remember(obj.SpectrumFrames{user.UserID},user.Sequence,observed,user);
                end
            end
        end
        function settingsApplyFailed(obj,message)
            obj.LastError="Настройки не применены: "+string(message);
            obj.State="failed"; obj.updateStatus();
        end
        function validateConfiguration(~,cfg)
            assert(isfield(cfg,'Fast') && isfield(cfg.Fast,'Live') && cfg.Fast.Live.Enabled, ...
                'sdr:ofdm:MUFastLiveConfig','Use muFastLiveConfig for this viewer.');
            validateattributes(cfg.Fast.MaxSeconds,{'double'},{'scalar','finite','positive','<=',600});
            validateattributes(cfg.Fast.CycleStartIntervalSeconds,{'double'},{'scalar','finite','positive'});
            validateattributes(cfg.Fast.MaxCycles,{'double'},{'scalar','integer','positive','<=',10000});
            assert(any(string(cfg.Mode)==["simulation","pluto"]),'sdr:ofdm:MUFastLiveConfig','Unsupported mode.');
            sdr.ofdm.muFastLimits(cfg);
            sdr.ofdm.muFastDeploymentConfig(cfg);
        end
        function finishPoll(obj)
            if isvalid(obj), obj.Polling=false; end
        end
        function timerFailed(obj,event)
            obj.LastError=string(event.Data.Message); obj.stop();
        end
        function index=ensureFrame(obj,sequence,time)
            if isempty(obj.History), index=[]; else, index=find([obj.History.Sequence]==sequence,1); end
            if isempty(index)
                if numel(obj.History)>=obj.HistoryLimit && sequence<min([obj.History.Sequence]), return; end
                row=struct('Sequence',sequence,'TimeSeconds',time,'Users',{{struct(),struct()}}, ...
                    'ConditionNumbers',[],'ConditionTimeSeconds',NaN,'FeedbackSymbols',{{}},'CSIage',NaN);
                if isempty(obj.History), obj.History=row; else, obj.History(end+1)=row; end
                [~,order]=sort([obj.History.Sequence]); obj.History=obj.History(order);
                if numel(obj.History)>obj.HistoryLimit, obj.History(1)=[]; end
                index=find([obj.History.Sequence]==sequence,1);
            end
        end
        function history=displayHistory(obj)
            history=obj.History;
            if obj.Paused, history=obj.FrozenHistory; end
        end
        function index=receivedFrameIndex(obj)
            % TX metadata can lead UE observations by one or more snapshots.
            % Select a receiver record, including failed/empty DATA results.
            % Never choose by CRC or borrow another sequence's user symbols.
            index=numel(obj.History);
            for candidate=numel(obj.History):-1:1
                users=obj.History(candidate).Users;
                if any(cellfun(@(u)~isempty(fieldnames(u)),users))
                    index=candidate; return;
                end
            end
        end
        function requestStop(obj)
            if strlength(obj.JobDirectory)>0 && isfolder(obj.JobDirectory)
                fid=fopen(fullfile(obj.JobDirectory,'stop'),'w');
                if fid>=0, fclose(fid); end
            end
        end
        function stopTimer(obj)
            if ~isempty(obj.PollTimer) && isvalid(obj.PollTimer)
                stop(obj.PollTimer); delete(obj.PollTimer);
            end
            obj.PollTimer=[];
        end
        function beginPolling(obj)
            if ~isempty(obj.PollTimer) && isvalid(obj.PollTimer), return; end
            obj.PollTimer=timer('ExecutionMode','fixedRate','Period',1/obj.FrameRate, ...
                'BusyMode','drop','TimerFcn',@(~,~)obj.poll(), ...
                'ErrorFcn',@(~,event)obj.timerFailed(event));
            start(obj.PollTimer);
        end
        function finish(obj)
            obj.stopTimer();
            message=sdr.ofdm.viewerMailbox('read',fullfile(obj.JobDirectory,'result.mat'));
            try
                obj.Worker.check();
            catch exception
                obj.LastError=string(exception.message);
            end
            if ~isempty(message)
                obj.LastResult=field(message,'Output',struct());
                obj.Cancelled=logical(field(message,'Cancelled',false));
                obj.ArtifactPath=string(field(message,'ArtifactPath',""));
                snapshots={};
                for role=["BS","UE"]
                    last=field(obj.LastResult,char(role),struct());
                    if isfield(last,'Role'), snapshots{end+1}=last; end %#ok<AGROW>
                end
                independent=field(obj.LastResult,'UEs',{});
                for user=1:numel(independent)
                    last=independent{user};
                    if isfield(last,'Role'), snapshots{end+1}=last; end %#ok<AGROW>
                end
                obj.ingest(snapshots);
                if strlength(string(field(message,'Error',"")))>0
                    obj.LastError=string(message.Error);
                end
            elseif strlength(obj.LastError)==0
                obj.LastError="Worker завершился без результата.";
            end
            obj.Running=false; obj.State="stopped";
            if strlength(obj.LastError)>0, obj.State="failed"; end
            keepHost=strlength(obj.LastError)==0 && ~sdr.ofdm.muFastUSBTraceEnabled(obj.Config);
            obj.cleanupWorker(keepHost); obj.updateStatus(); obj.updateControls();
            if obj.CloseRequested, delete(obj); end
        end
        function cleanupWorker(obj,keepHost)
            if nargin<2, keepHost=false; end
            removable=true;
            if ~isempty(obj.Worker)
                if ~obj.Worker.finished(), return; end
                if strlength(obj.Worker.ActiveDirectory)>0 && ~isempty(obj.Worker.Process)
                    obj.LastResult.CoordinatorStartup=obj.Worker.statistics();
                end
                if keepHost
                    obj.Worker.release();
                else
                    obj.Worker.close();
                end
                logs=obj.Worker.processLogs();
                obj.LastResult.CoordinatorLogs=logs;
                if strlength(obj.ArtifactPath)>0 && isfile(obj.ArtifactPath)
                    artifactPath=obj.ArtifactPath;
                    try
                        save(artifactPath+".process_logs.mat",'logs','artifactPath','-v7');
                    catch exception
                        obj.LastResult.ProcessLogsSaveError=string(exception.message);
                    end
                end
                exited=isempty(obj.Worker.Process) || obj.Worker.Process.HasExited;
                removable=keepHost || exited;
                if exited, obj.Worker=[]; end
            end
            if removable && strlength(obj.JobDirectory)>0 && isfolder(obj.JobDirectory)
                files=dir(obj.JobDirectory);
                for k=1:numel(files)
                    if ~files(k).isdir, delete(fullfile(obj.JobDirectory,files(k).name)); end
                end
                if numel(dir(obj.JobDirectory))==2, rmdir(obj.JobDirectory); end
                obj.JobDirectory="";
            end
        end
        function updateControls(obj)
            if ~isgraphics(obj.Figure), return; end
            busy=false;
            if ~isempty(obj.Settings) && isvalid(obj.Settings)
                busy=obj.Settings.Busy; obj.Settings.setLocked(obj.Running);
            end
            offOn={'on','off'}; obj.StartButton.Enable=offOn{1+(obj.Running || busy)};
            obj.ModeMenu.Enable=offOn{1+obj.Running}; obj.DurationEdit.Enable=offOn{1+obj.Running};
            obj.IntervalEdit.Enable=offOn{1+obj.Running}; obj.TraceCheck.Enable=offOn{1+obj.Running};
            obj.StopButton.Enable=offOn{2-obj.Running};
            nodes=sdr.ofdm.muFastNodes(obj.Config);
            obj.SettingsButton.Enable=offOn{1+(obj.Running || busy || nodes.Topology~="independent")};
            deployment=sdr.ofdm.muFastDeploymentConfig(obj.Config);
            if deployment.Transport=="radio"
                obj.TraceCheck.Enable='off'; obj.TraceCheck.Value=0;
            end
            if obj.Paused, obj.PauseButton.String='Продолжить просмотр'; else, obj.PauseButton.String='Пауза просмотра'; end
            history=obj.displayHistory();
            if isempty(history)
                obj.PacketMenu.String={'Нет принятых пакетов'}; obj.PacketMenu.Value=1; obj.PacketMenu.Enable='off';
            else
                obj.PacketMenu.String=cellstr(compose('seq %d · %.2f с',[history.Sequence].',[history.TimeSeconds].'));
                obj.PacketMenu.Value=max(1,min(numel(history),obj.SelectedIndex)); obj.PacketMenu.Enable='on';
            end
        end
        function updateStatus(obj)
            if ~isgraphics(obj.Figure), return; end
            precoder=upper(char(string(field(obj.Config.MU,'Precoder',"zf"))));
            if strcmp(precoder,'RZF')
                precoder=sprintf('RZF α=%g %s',field(obj.Config.MU,'Alpha',0), ...
                    char(string(field(obj.Config.MU,'AlphaMode',"absolute"))));
            end
            features=sprintf('%s · ACM %s · embedded CSI %s · FB copies %g · цикл %g мс · SU по cond(H) %s', ...
                precoder, ...
                onOff(field(obj.Config.MU,'AdaptMCS',false)), ...
                onOff(field(obj.Config.Fast,'EmbeddedCSI',false)), ...
                field(obj.Config.Fast,'FeedbackCopies',1),1000*obj.Config.Fast.CycleStartIntervalSeconds, ...
                onOff(field(obj.Config.MU,'RankFallbackEnabled',true)));
            obj.ProfileLabel.String=sprintf('%s   |   %s',obj.ProfileLabel.UserData,features);
            deployment=sdr.ofdm.muFastDeploymentConfig(obj.Config);
            if deployment.Transport=="radio"
                obj.ProfileLabel.String=sprintf('%s · RF-only · локально: %s',obj.ProfileLabel.String, ...
                    char(join(deployment.LocalOwners,', ')));
            end
            mode='Модель'; if obj.Config.Mode=="pluto", mode='USB / RF'; end
            if strlength(obj.LastError)>0
                obj.StatusLabel.String=char(obj.LastError);
            else
                label=char(obj.State);
                if obj.State=="stopped", label='остановлено'; elseif obj.State=="warming", label='подготовка';
                elseif obj.State=="running", label='обмен'; elseif obj.State=="stopping", label='остановка'; end
                obj.StatusLabel.String=sprintf('%s · %s · BS %s · UE %s',mode,label, ...
                    char(string(field(obj.LastBS,'Phase',"—"))),char(string(field(obj.LastUE,'Phase',"—"))));
            end
            a=field(obj.LastBS,'Stats',struct()); b=obj.UserStats{1}; c=obj.UserStats{2};
            obj.QueueLabel.String=sprintf('RX очередь BS %s / UE1 %s / UE2 %s   |   RX drops %s / %s / %s   |   пропущено UE %s   |   CSI age %s мс · seq %s', ...
                number(field(a,'RxQueueDepth',NaN)),number(field(b,'RxQueueDepth',NaN)),number(field(c,'RxQueueDepth',NaN)), ...
                number(field(a,'RxDroppedBlocks',NaN)),number(field(b,'RxDroppedBlocks',NaN)),number(field(c,'RxDroppedBlocks',NaN)), ...
                number(field(obj.LastUE,'RXSkippedBlocks',0)),number(1000*field(obj.LastBS,'CSIage',NaN)), ...
                number(field(obj.LastBS,'CSIageSequence',field(obj.LastBS,'Sequence',NaN))));
            near=max([0;reshape(field(a,'MaxClippedFractionPerChannel',[]),[],1);reshape(field(b,'MaxClippedFractionPerChannel',[]),[],1);reshape(field(c,'MaxClippedFractionPerChannel',[]),[],1)]);
            rail=max([0;reshape(field(a,'MaxRailFractionPerChannel',[]),[],1);reshape(field(b,'MaxRailFractionPerChannel',[]),[],1);reshape(field(c,'MaxRailFractionPerChannel',[]),[],1)]);
            if near>0 || rail>0
                obj.QueueLabel.String=sprintf('%s   |   ADC max near %.3g%% / rail %.3g%%', ...
                    obj.QueueLabel.String,100*near,100*rail);
            end
            obj.QueueLabel.TooltipString=sprintf('%s\n%s', ...
                'ADC max: максимальная доля отсчётов блока за сеанс по всем RX. Near: |I| или |Q| >=98% шкалы; rail: фактический предел АЦП.', ...
                'Пропуски циклов UE: счётчик FSM, включая sounding/CSI; это не потери переданных DATA. DATA OK — CRC-valid DATA на UE; ACK/NACK BS — принятые RF ответы. Latest-only просмотр может пропускать кадры.');
            data=cell(2,11); bsCounters=field(obj.LastBS,'Counters',struct());
            for user=1:2
                u=obj.LatestUsers{user}; ueCounters=obj.UserCounters{user};
                phase=char(string(field(u,'Phase',"—"))); sinr=field(u,'SINRdB',NaN); mcs=field(u,'MCS',NaN);
                if notScheduled(u), phase='не назначен'; sinr=NaN; mcs=NaN; end
                data(user,:)={sprintf('UE%d',user),phase,field(u,'Sequence',NaN), ...
                    item(field(ueCounters,'Data',[0 0]),user),item(field(bsCounters,'ACK',[0 0]),user), ...
                    item(field(bsCounters,'NACK',[0 0]),user),item(field(ueCounters,'Lost',[0 0]),user), ...
                    sinr,field(u,'EVMPct',NaN),mcs, ...
                    item(field(obj.LastBS,'NextMCS',[NaN NaN]),user)};
            end
            obj.UserTable.Data=data;
        end
        function render(obj,refreshAge)
            if nargin<2, refreshAge=false; end
            if ~isgraphics(obj.Figure), return; end
            now=obj.ObservationSeconds;
            if refreshAge && ~isempty(obj.ObservationClock), now=now+toc(obj.ObservationClock); end
            frame=obj.selectedFrame(); history=obj.displayHistory();
            target=field(frame,'Sequence',NaN); time=field(frame,'TimeSeconds',0);
            for user=1:2
                current=struct();
                if isfield(frame,'Users'), current=frame.Users{user}; end
                source=struct('Sequence',target,'TimeSeconds',time,'Value',current);
                spectrum=source;
                if ~obj.Paused
                    if ~isempty(fieldnames(obj.SymbolFrames{user})), source=obj.SymbolFrames{user}; end
                    if ~isempty(fieldnames(obj.SpectrumFrames{user})), spectrum=obj.SpectrumFrames{user}; end
                end
                u=source.Value; symbols=field(u,'Symbols',[]);
                psd=field(spectrum.Value,'InputPSD',[]); frequency=field(spectrum.Value,'FrequencyHz',[]);
                crc='ожидается результат UE';
                if ~isempty(fieldnames(u))
                    crc='DATA не декодирован';
                    if ~isempty(symbols), crc='CRC error'; end
                    if field(u,'Valid',false), crc='CRC OK'; end
                end
                symbolMeta=plotMetadata(source,target,now,obj.Paused);
                spectrumMeta=plotMetadata(spectrum,target,now,obj.Paused);
                dataTitle=sprintf('DATA UE%d · seq %g · MCS %s · %s%s', ...
                    user,source.Sequence,number(field(u,'MCS',NaN)),crc,plotSuffix(symbolMeta));
                if symbolMeta.Held
                    dataTitle=sprintf('DATA UE%d · seq %g%s',user,source.Sequence,plotSuffix(symbolMeta));
                    if notScheduled(current)
                        dataTitle=sprintf('UE%d не назначен · удержание seq %g',user,source.Sequence);
                    elseif field(current,'Sequence',NaN)==target && ~field(current,'Valid',false) ...
                            && isempty(field(current,'Symbols',[]))
                        dataTitle=sprintf('UE%d · удержание seq %g · seq %g не декодирован', ...
                            user,source.Sequence,target);
                    end
                elseif notScheduled(u)
                    dataTitle=sprintf('DATA UE%d · seq %g · не назначен',user,source.Sequence);
                end
                title(ancestor(obj.DataPoints(user),'axes'),dataTitle);
                title(ancestor(obj.SpectrumLines(user),'axes'),sprintf('Спектр UE%d · seq %g · до CFO%s', ...
                    user,spectrum.Sequence,plotSuffix(spectrumMeta)));
                obj.DataPoints(user).UserData=symbolMeta; obj.SpectrumLines(user).UserData=spectrumMeta;
                obj.DataPoints(user).XData=real(symbols(:)); obj.DataPoints(user).YData=imag(symbols(:));
                finiteSymbols=symbols(isfinite(symbols));
                extent=max([2;1.1*abs(real(finiteSymbols(:)));1.1*abs(imag(finiteSymbols(:)))]);
                ax=ancestor(obj.DataPoints(user),'axes'); xlim(ax,[-extent extent]); ylim(ax,[-extent extent]);
                if ~isempty(psd)
                    if ~isvector(psd), psd=mean(psd,2); end
                    if isempty(frequency), frequency=(-numel(psd)/2:numel(psd)/2-1).'*obj.Config.SampleRateHz/numel(psd); end
                    obj.SpectrumLines(user).XData=frequency(:)/1000;
                    obj.SpectrumLines(user).YData=10*log10(max(real(psd(:)),realmin));
                else
                    obj.SpectrumLines(user).XData=[]; obj.SpectrumLines(user).YData=[];
                end
                x=[]; y=[]; sequences=[]; valid=[];
                for k=1:numel(history)
                    u=history(k).Users{user}; value=field(u,'SINRdB',NaN);
                    if isfinite(value)
                        x(end+1)=history(k).TimeSeconds; y(end+1)=value; %#ok<AGROW>
                        sequences(end+1)=history(k).Sequence; valid(end+1)=field(u,'Valid',false); %#ok<AGROW>
                    end
                end
                obj.SINRLines(user).XData=x; obj.SINRLines(user).YData=y;
                label=sprintf('UE%d',user); status=current;
                if ~obj.Paused, status=obj.LatestUsers{user}; end
                if notScheduled(status), label=sprintf('UE%d · не назначен',user);
                elseif isempty(y), label=sprintf('UE%d · нет оценки',user); end
                obj.SINRLines(user).DisplayName=label;
                obj.SINRLines(user).UserData=struct('Sequence',sequences,'CRC',valid);
                obj.SINRLines(user).DataTipTemplate.DataTipRows=[ ...
                    dataTipTextRow('Время, с',x),dataTipTextRow('SINR, dB',y), ...
                    dataTipTextRow('seq',sequences),dataTipTextRow('CRC OK',valid)];
            end
            feedback={[],[]}; feedbackSequences=[NaN NaN]; feedbackTimes=[time time];
            if isfield(frame,'FeedbackSymbols')
                if iscell(frame.FeedbackSymbols), feedback=frame.FeedbackSymbols;
                else, feedback={frame.FeedbackSymbols(:),[]}; end
                for user=1:min(2,numel(feedback))
                    if ~isempty(feedback{user}), feedbackSequences(user)=target; end
                end
            end
            if ~obj.Paused
                for user=1:2
                    source=obj.FeedbackFrames{user};
                    if ~isempty(fieldnames(source))
                        feedback{user}=source.Value; feedbackSequences(user)=source.Sequence;
                        feedbackTimes(user)=source.TimeSeconds;
                    end
                end
            end
            feedback=vertcatVectors(feedback);
            obj.FeedbackPoints.XData=real(feedback); obj.FeedbackPoints.YData=imag(feedback);
            obj.FeedbackPoints.UserData=struct('Sequences',feedbackSequences,'LatestSequence',target, ...
                'TimeSeconds',feedbackTimes,'AgeSeconds',max(0,now-feedbackTimes), ...
                'Held',~obj.Paused & isfinite(feedbackSequences) & feedbackSequences<target);
            title(ancestor(obj.FeedbackPoints,'axes'),sprintf('FB · UE1 seq %s / UE2 seq %s', ...
                number(feedbackSequences(1)),number(feedbackSequences(2))));
            if any(obj.FeedbackPoints.UserData.Held)
                ax=ancestor(obj.FeedbackPoints,'axes'); ax.Title.String=[ax.Title.String ' · удержание'];
            end
            source=struct('Sequence',target,'TimeSeconds',time,'Value',field(frame,'ConditionNumbers',[]));
            if ~obj.Paused && ~isempty(fieldnames(obj.ConditionFrame)), source=obj.ConditionFrame; end
            condition=source.Value;
            carriers=obj.Config.ActiveCarriers;
            if numel(carriers)~=numel(condition), carriers=1:numel(condition); end
            obj.CarrierConditionLine.XData=carriers; obj.CarrierConditionLine.YData=condition;
            conditionMeta=plotMetadata(source,target,now,obj.Paused);
            obj.CarrierConditionLine.UserData=conditionMeta;
            conditionTitle=sprintf('cond(H) · seq %s%s',number(source.Sequence),plotSuffix(conditionMeta));
            if any(isinf(condition)), conditionTitle=[conditionTitle ' · ∞']; end
            title(ancestor(obj.CarrierConditionLine,'axes'),conditionTitle);
            values=[]; times=[]; sequences=[];
            for k=1:numel(history)
                h=history(k).ConditionNumbers;
                if ~isempty(h)
                    values(end+1)=max(h); times(end+1)=history(k).ConditionTimeSeconds; %#ok<AGROW>
                    sequences(end+1)=history(k).Sequence; %#ok<AGROW>
                end
            end
            obj.ConditionLine.XData=times; obj.ConditionLine.YData=values;
            obj.ConditionLine.UserData=struct('Sequence',sequences);
            obj.ConditionLine.DataTipTemplate.DataTipRows=[ ...
                dataTipTextRow('Время оценки, с',times),dataTipTextRow('max cond(H)',values), ...
                dataTipTextRow('seq',sequences)];
            obj.RenderCount=obj.RenderCount+1; drawnow limitrate nocallbacks;
        end
        function buildFigure(obj,visible)
            obj.Figure=figure('Name','MU-MIMO FDD · потоковый обмен','NumberTitle','off', ...
                'Color',[.96 .97 .98],'Position',[70 65 1500 900],'Visible',char(visible), ...
                'MenuBar','none','ToolBar','none','CloseRequestFcn',@(~,~)obj.close(),'Tag','MUFastLive');
            obj.StartButton=control('pushbutton','Старт',[.015 .947 .065 .034],@(~,~)obj.start(),'MUFastStart');
            obj.StopButton=control('pushbutton','Стоп',[.085 .947 .065 .034],@(~,~)obj.stop(),'MUFastStop');
            obj.PauseButton=control('pushbutton','Пауза просмотра',[.16 .947 .13 .034],@(~,~)obj.togglePause(),'MUFastPause');
            obj.ModeMenu=control('popupmenu',{'Модель','USB / RF'},[.31 .947 .095 .034],[], 'MUFastMode');
            obj.ModeMenu.Value=1+double(obj.Config.Mode=="pluto");
            control('text','Длительность, с',[.415 .95 .09 .024],[],'');
            obj.DurationEdit=control('edit',num2str(obj.Config.Fast.MaxSeconds),[.51 .947 .055 .034],[],'MUFastDuration');
            obj.DurationEdit.TooltipString='Автостоп через 0,1–600 с. Кнопка Стоп завершает сеанс досрочно.';
            control('text','Цикл, с',[.575 .95 .055 .024],[],'');
            obj.IntervalEdit=control('edit',num2str(obj.Config.Fast.CycleStartIntervalSeconds),[.63 .947 .055 .034],[],'MUFastCycleInterval');
            obj.TraceCheck=control('checkbox','USB trace',[.70 .947 .09 .034],[],'MUFastUSBTrace');
            obj.TraceCheck.Value=double(sdr.ofdm.muFastUSBTraceEnabled(obj.Config));
            obj.PacketMenu=control('popupmenu',{'Нет принятых пакетов'},[.80 .947 .185 .034], ...
                @(src,~)obj.selectFrame(src.Value),'MUFastPacket');
            obj.StatusLabel=control('text','Остановлено. Открытие окна не запускает радио.',[.015 .905 .97 .03],[],'MUFastStatus');
            obj.StatusLabel.FontWeight='bold'; obj.StatusLabel.FontSize=12;
            obj.QueueLabel=control('text','RX очередь / потери / CSI age',[.015 .875 .77 .025],[],'MUFastQueues');
            obj.SettingsButton=control('pushbutton','Настройки / SDR',[.80 .873 .185 .035], ...
                @(~,~)obj.openSettings(),'MUFastSettingsButton');
            obj.ProfileLabel=control('text',sprintf('Fs %.1f MS/s · DL %.3f / UL %.3f МГц · спектры в цифровых dB/Hz относительно LO', ...
                obj.Config.SampleRateHz/1e6,obj.Config.MU.DownlinkFrequencyHz/1e6,obj.Config.MU.UplinkFrequencyHz/1e6), ...
                [.015 .848 .97 .025],[],'MUFastProfile');
            nodes=sdr.ofdm.muFastNodes(obj.Config);
            bindings=strings(1,numel(nodes.Devices));
            for k=1:numel(nodes.Devices)
                device=nodes.Devices(k); name="BS";
                if device.Role=="ue", name="UE"+join(string(device.UEIDs),"+"); end
                bindings(k)=name+" "+device.RadioID;
            end
            if nodes.Topology=="independent"
                obj.Figure.Name='MU-MIMO FDD · BS + два физических UE';
                obj.ProfileLabel.String=char(join(bindings,"  |  "));
            end
            obj.ProfileLabel.UserData=obj.ProfileLabel.String;
            obj.ProfileLabel.TooltipString=sprintf('%s\nFs %.1f MS/s · DL %.3f / UL %.3f MHz · %s', ...
                char(join(bindings," | ")),obj.Config.SampleRateHz/1e6, ...
                obj.Config.MU.DownlinkFrequencyHz/1e6,obj.Config.MU.UplinkFrequencyHz/1e6, ...
                'Спектры в цифровых dB/Hz относительно LO; результаты сохраняются после Stop.');
            obj.UserTable=uitable(obj.Figure,'Units','normalized','Position',[.015 .744 .97 .097], ...
                'ColumnName',{'Абонент','Состояние','seq DATA','DATA OK','ACK BS','NACK BS','Пропуски циклов','SINR, dB','EVM, %','MCS DATA','MCS BS след.'}, ...
                'ColumnWidth',{85 130 100 100 100 100 135 100 100 90 100},'RowName',{},'Tag','MUFastUsers');
            panel=uipanel(obj.Figure,'Units','normalized','Position',[.008 .025 .984 .705],'BorderType','none');
            layout=tiledlayout(panel,2,4,'Padding','compact','TileSpacing','compact');
            for user=1:2
                ax=nexttile(layout,user); obj.DataPoints(user)=plot(ax,NaN,NaN,'.','MarkerSize',5);
                obj.DataPoints(user).Tag=sprintf('MUFastDATA%d',user);
                title(ax,sprintf('Созвездие DATA UE%d',user)); xlabel(ax,'I'); ylabel(ax,'Q');
                grid(ax,'on'); axis(ax,'equal'); xlim(ax,[-2 2]); ylim(ax,[-2 2]);
            end
            ax=nexttile(layout,3); obj.FeedbackPoints=plot(ax,NaN,NaN,'.','MarkerSize',5);
            obj.FeedbackPoints.Tag='MUFastFeedback';
            title(ax,'Обратная связь · принятые CSI/ACK'); xlabel(ax,'I'); ylabel(ax,'Q'); grid(ax,'on'); axis(ax,'equal');
            xlim(ax,[-2 2]); ylim(ax,[-2 2]);
            ax=nexttile(layout,4); obj.CarrierConditionLine=plot(ax,NaN,NaN,'LineWidth',1.2);
            obj.CarrierConditionLine.Tag='MUFastCarrierCondition';
            title(ax,'cond(H) по поднесущим'); xlabel(ax,'Поднесущая'); ylabel(ax,'cond(H)'); grid(ax,'on');
            for user=1:2
                ax=nexttile(layout,4+user); obj.SpectrumLines(user)=plot(ax,NaN,NaN,'LineWidth',1);
                obj.SpectrumLines(user).Tag=sprintf('MUFastPSD%d',user);
                title(ax,sprintf('Спектр DATA UE%d · до CFO',user)); xlabel(ax,'Относительно LO, кГц');
                ylabel(ax,'Цифровые dB/Hz'); grid(ax,'on'); xlim(ax,[-500 500]);
            end
            ax=nexttile(layout,7); hold(ax,'on');
            for user=1:2
                obj.SINRLines(user)=plot(ax,NaN,NaN,'-o','MarkerSize',3,'DisplayName',sprintf('UE%d',user));
                obj.SINRLines(user).Tag=sprintf('MUFastSINR%d',user);
            end
            title(ax,'SINR пользователей'); xlabel(ax,'Время пакета, с'); ylabel(ax,'SINR, dB'); grid(ax,'on'); legend(ax,'Location','best');
            ax=nexttile(layout,8); obj.ConditionLine=plot(ax,NaN,NaN,'-o','MarkerSize',3);
            obj.ConditionLine.Tag='MUFastConditionHistory';
            title(ax,'Максимальный cond(H)'); xlabel(ax,'Время пакета, с'); ylabel(ax,'max cond(H)'); grid(ax,'on');
            obj.updateStatus();
            function out=control(style,label,position,callback,tag)
                out=uicontrol(obj.Figure,'Style',style,'String',label,'Units','normalized', ...
                    'Position',position,'FontSize',10,'Tag',tag);
                if ~isempty(callback), out.Callback=callback; end
                if strcmp(style,'text'), out.HorizontalAlignment='left'; out.BackgroundColor=obj.Figure.Color; end
            end
        end
    end
end
function value=field(record,name,fallback)
value=fallback;
if isstruct(record) && isscalar(record) && isfield(record,name), value=record.(name); end
end
function value=item(values,index)
value=0; if numel(values)>=index, value=values(index); end
end
function out=number(value)
if isnan(value), out='—'; elseif isinf(value), out='∞'; else, out=sprintf('%.6g',value); end
end
function out=onOff(value)
if value, out='вкл'; else, out='выкл'; end
end
function yes=hasSymbols(value)
if iscell(value), yes=any(~cellfun(@isempty,value)); else, yes=~isempty(value); end
end
function value=vertcatVectors(values)
value=[];
for k=1:numel(values), value=[value;values{k}(:)]; end %#ok<AGROW>
end
function out=remember(previous,sequence,time,value)
% Retain one actual measurement, with its first observed time and identity.
out=previous;
if ~isempty(fieldnames(previous))
    if sequence<previous.Sequence, return; end
    if sequence==previous.Sequence, time=previous.TimeSeconds; end
end
out=struct('Sequence',sequence,'TimeSeconds',time,'Value',value);
end
function yes=notScheduled(user)
yes=field(user,'HeaderValid',false) && isfield(user,'Selected') && ~user.Selected;
end
function meta=plotMetadata(source,target,now,paused)
meta=struct('Sequence',source.Sequence,'TimeSeconds',source.TimeSeconds, ...
    'LatestSequence',target,'AgeSeconds',max(0,now-source.TimeSeconds), ...
    'Held',~paused && isfinite(source.Sequence) && isfinite(target) && source.Sequence<target, ...
    'Frozen',paused);
end
function suffix=plotSuffix(meta)
suffix='';
if meta.Frozen, return; end
if meta.Held
    suffix=sprintf(' · удержание→%g · %.2f с',meta.LatestSequence,meta.AgeSeconds);
else
    suffix=sprintf(' · %.2f с',meta.AgeSeconds);
end
end
