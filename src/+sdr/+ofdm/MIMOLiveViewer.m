classdef MIMOLiveViewer < handle
    %MIMOLIVEVIEWER Live observer; native and PHY retain their separate owners.
    properties (SetAccess=private)
        Figure
        Config
        Running = false
        Paused = false
        State = "stopped"
        LastError = ""
        LastResult = struct()
        LastRun = struct()
        ArtifactPath = ""
        History = struct([])
        FrameCount = 0
        RenderCount = 0
        SelectedIndex = 0
        SelectedSymbol = 0
        LastSnapshot = struct()
        Settings
        SettingsFile = ""
        SettingsStatus = ""
        SettingsRestored = false
    end
    properties (Access=private)
        StopRequested = false
        CloseRequested = false
        HistoryLimit
        FrameRate
        SaveResults
        RememberSettings = false
        SettingsSaveFailed = false
        LastSavedSettings = struct()
        InitialSettingsDraft = struct()
        ExplicitConfiguration = false
        LastSequence = -1
        FrozenHistory = struct([])
        StartButton
        StopButton
        PauseButton
        ModeMenu
        NodeMenu
        DurationEdit
        ApplyButton
        SettingsSummary
        Tabs
        IdentifyFcn
        ScanFcn
        DraftValid = true
        StatusLabel
        MetricsLabel
        FrameLabel
        FrameSlider
        SymbolMenu
        Points = gobjects(1,2)
        ConstellationAxes = gobjects(1,2)
        SINRLines = gobjects(1,2)
        SpectrumLines = gobjects(1,2)
        FeedbackPoints
        ConditionLine
    end
    methods
        function obj = MIMOLiveViewer(cfg,options)
            arguments
                cfg (1,1) struct
                options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
                options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 5
                options.HistoryFrames (1,1) double {mustBeInteger,mustBePositive} = 200
                options.SaveResults (1,1) logical = true
                options.AutoStart (1,1) logical = false
                options.RememberSettings (1,1) logical = false
                options.SettingsFile (1,1) string = ""
                options.IdentifyFcn (1,1) function_handle = @(id)sdr.identifyRadio(id,Seconds=5)
                options.ScanFcn (1,1) function_handle = @sdr.scanNativeUSB
            end
            obj.RememberSettings = options.RememberSettings;
            obj.ExplicitConfiguration = ~isempty(fieldnames(cfg));
            [~,profile] = sdr.ofdm.mimoGUISettings("path",cfg,File=options.SettingsFile);
            obj.SettingsFile = profile.Path;
            if isempty(fieldnames(cfg))
                cfg = sdr.ofdm.mimoRealtimeConfig();
                if obj.RememberSettings
                    [cfg,profile] = sdr.ofdm.mimoGUISettings("load",cfg,File=obj.SettingsFile);
                    obj.SettingsStatus = profile.Message;
                    obj.SettingsRestored = profile.Loaded;
                    if profile.Loaded, obj.LastSavedSettings = cfg; end
                end
            end
            sdr.ofdm.validateMIMORealtimeConfig(cfg);
            assert(options.FrameRate<=10 && options.HistoryFrames<=2000, ...
                'sdr:ofdm:MIMOLiveOptions','FrameRate must be <=10 and HistoryFrames <=2000.');
            obj.Config = cfg; obj.FrameRate = options.FrameRate;
            obj.HistoryLimit = options.HistoryFrames; obj.SaveResults = options.SaveResults;
            obj.IdentifyFcn = options.IdentifyFcn;
            obj.ScanFcn = options.ScanFcn;
            try
                obj.buildFigure(options.Visible);
                obj.InitialSettingsDraft = obj.readDraft();
                if obj.SettingsRestored, obj.LastSavedSettings = obj.InitialSettingsDraft; end
                if strlength(obj.SettingsStatus)>0
                    obj.StatusLabel.String = char(obj.SettingsStatus);
                    if obj.SettingsRestored
                        obj.StatusLabel.String = 'Загружены сохранённые настройки. Радио не запущено.';
                    end
                    obj.SettingsSummary.TooltipString = char(obj.SettingsStatus);
                end
            catch exception
                if isgraphics(obj.Figure), delete(obj.Figure); end
                rethrow(exception);
            end
            if options.AutoStart, obj.start(); end
        end
        function start(obj)
            if obj.Running || ~isgraphics(obj.Figure) || obj.Settings.Identifying || obj.Settings.Discovering, return; end
            if ~obj.applySettings(), return; end
            obj.LastError = ""; obj.ArtifactPath = ""; obj.LastResult = struct();
            obj.LastRun = struct(); obj.LastSnapshot = struct();
            obj.History = struct([]); obj.FrozenHistory = struct([]);
            obj.FrameCount = 0; obj.RenderCount = 0; obj.LastSequence = -1;
            obj.SelectedIndex = 0; obj.Paused = false; obj.SelectedSymbol = 0;
            obj.StopRequested = false; obj.CloseRequested = false;
            obj.Running = true; obj.State = "warming"; obj.updateControls();
            cleanup = onCleanup(@()finishIfValid(obj));
            try
                cfg = obj.Config;
                obj.Figure.Name = char("MIMO 2×2 · "+cfg.StreamNode);
                obj.clearPlots(); drawnow;
                runner = @(configuration)obj.runBackend(configuration);
                run = sdr.runExperiment(runner,cfg,SaveResults=obj.SaveResults);
                if isvalid(obj)
                    obj.LastRun = run; obj.LastResult = run.output;
                    obj.ArtifactPath = run.artifactPath; obj.LastError = string(run.output.Error);
                    obj.Settings.showResult(run.output,run.artifactPath);
                    obj.State = "stopped";
                    if strlength(obj.LastError)>0, obj.State = "failed"; end
                end
            catch exception
                if isvalid(obj)
                    obj.LastError = string(getReport(exception,'extended','hyperlinks','off'));
                    obj.State = "failed";
                end
            end
            clear cleanup;
        end
        function accepted = applySettings(obj)
            % Commit the entire draft only after validation, without discovery.
            accepted = false;
            if obj.Running || ~isgraphics(obj.Figure) || obj.Settings.Identifying || obj.Settings.Discovering, return; end
            try
                cfg = obj.readDraft();
                sdr.ofdm.validateMIMORealtimeConfig(cfg);
                obj.Config = cfg; obj.DraftValid = true; obj.LastError = "";
                obj.Figure.Name = char("MIMO 2×2 · "+cfg.StreamNode);
                obj.SettingsSummary.String = obj.profileSummary(cfg);
                obj.StatusLabel.String = 'Настройки применены. Старт запускает выбранные локальные устройства.';
                if obj.State=="failed", obj.State = "stopped"; end
                accepted = true;
                obj.savePreferences(cfg);
                if obj.SettingsSaveFailed
                    obj.SettingsSummary.String = char(obj.SettingsStatus);
                elseif obj.RememberSettings
                    obj.SettingsSummary.String = [obj.SettingsSummary.String ' · сохранено'];
                    obj.StatusLabel.String = 'Настройки применены и сохранены. Старт запускает выбранные локальные устройства.';
                end
            catch exception
                obj.DraftValid = false; obj.LastError = string(exception.message);
                obj.State = "failed";
                obj.SettingsSummary.String = ['Старт заблокирован: ' char(obj.LastError)];
                obj.StatusLabel.String = 'Исправьте настройки и нажмите Применить. Радио не запускалось.';
            end
            obj.updateControls();
        end
        function stop(obj)
            obj.StopRequested = true;
            if obj.Running, obj.State = "stopping"; obj.updateControls(); end
        end
        function close(obj)
            obj.saveDraftPreferences();
            obj.CloseRequested = true; obj.stop();
            if obj.Running
                if isgraphics(obj.Figure), obj.Figure.Visible = 'off'; end
            elseif isgraphics(obj.Figure)
                delete(obj.Figure);
            end
        end
        function delete(obj)
            obj.saveDraftPreferences();
            obj.StopRequested = true;
            if ~isempty(obj.Settings) && isvalid(obj.Settings), delete(obj.Settings); end
            if isgraphics(obj.Figure), delete(obj.Figure); end
        end
        function togglePause(obj)
            obj.Paused = ~obj.Paused;
            if obj.Paused
                obj.FrozenHistory = obj.History;
            else
                obj.FrozenHistory = struct([]); obj.SelectedIndex = numel(obj.History);
            end
            obj.render(); obj.updateControls();
        end
        function selectFrame(obj,index)
            if ~obj.Paused, obj.FrozenHistory = obj.History; end
            if isempty(obj.FrozenHistory), return; end
            validateattributes(index,{'double'},{'scalar','integer','>=',1,'<=',numel(obj.FrozenHistory)});
            obj.Paused = true; obj.SelectedIndex = index;
            obj.render(); obj.updateControls();
        end
        function selectSymbol(obj,index)
            frame = obj.selectedFrame(); count = obj.Config.NumDataSymbols;
            if isfield(frame,'Symbols'), count = size(frame.Symbols,3); end
            validateattributes(index,{'double'},{'scalar','integer','>=',0,'<=',count});
            obj.SelectedSymbol = index;
            if isgraphics(obj.SymbolMenu), obj.SymbolMenu.Value = index+1; end
            obj.render();
        end
        function frame = selectedFrame(obj)
            history = obj.displayHistory(); frame = struct();
            if isempty(history), return; end
            index = max(1,min(numel(history),obj.SelectedIndex)); frame = history(index);
        end
    end
    methods (Hidden)
        function output = runBackend(obj,configuration)
            output = ofdmMIMORealtimeBench(configuration, ...
                OnUpdate=@(snapshot)observeIfValid(obj,snapshot), ...
                ShouldStop=@()stopIfInvalid(obj), ...
                UpdateIntervalSeconds=max(0.2,1/obj.FrameRate));
            if isvalid(obj)
                output.GUI = struct('History',obj.History,'FrameCount',obj.FrameCount, ...
                    'RenderCount',obj.RenderCount,'Paused',obj.Paused, ...
                    'HistoryLimit',obj.HistoryLimit,'FrameRate',obj.FrameRate);
            end
        end
        function value = shouldStop(obj)
            value = obj.StopRequested;
        end
        function observe(obj,snapshot)
            if ~isgraphics(obj.Figure), obj.StopRequested = true; return; end
            obj.LastSnapshot = snapshot;
            if ~obj.StopRequested && snapshot.State~="final", obj.State = snapshot.State; end
            sender = snapshot.Sender.PHY; receiver = snapshot.Receiver.PHY;
            if isfield(receiver,'DecoderStatistics') && isfield(receiver.DecoderStatistics,'Frames')
                obj.FrameCount = receiver.DecoderStatistics.Frames;
            end
            if isfield(receiver,'LatestFrame') && ~isempty(receiver.LatestFrame)
                frame = receiver.LatestFrame;
                if frame.Sequence~=obj.LastSequence
                    obj.LastSequence = frame.Sequence;
                    if isempty(obj.History), obj.History = frame;
                    else, obj.History(end+1) = frame; end
                    if numel(obj.History)>obj.HistoryLimit, obj.History = obj.History(end-obj.HistoryLimit+1:end); end
                    if ~obj.Paused, obj.SelectedIndex = numel(obj.History); obj.render(); end
                end
            end
            if ~obj.Paused && isfield(sender,'LatestFeedback') && ~isempty(sender.LatestFeedback)
                feedback = sender.LatestFeedback;
                if isfield(feedback,'Symbols')
                    symbols = feedback.Symbols(:);
                    set(obj.FeedbackPoints,'XData',real(symbols),'YData',imag(symbols));
                end
            end
            transmitted = number(sender,'TransmittedPackets');
            crc = number(receiver,'DataCRCFrames'); accepted = number(sender,'FeedbackAccepted');
            ack = number(sender,'PositiveACKs'); nack = number(sender,'NegativeACKs');
            nativeDrops = nativeLoss(snapshot.Sender.IO)+nativeLoss(snapshot.Receiver.IO);
            ipcDrops = number(snapshot.Sender.IO,'IPCDrops')+number(snapshot.Receiver.IO,'IPCDrops');
            obj.MetricsLabel.String = sprintf( ...
                'DATA TX: %d   |   HEADER: %d   |   CRC OK: %d   |   FB принят: %d (ACK %d / NACK %d)   |   Потери native / IPC: %d / %d', ...
                transmitted,obj.FrameCount,crc,accepted,ack,nack,nativeDrops,ipcDrops);
            node = "pair";
            if isfield(obj.Config,'StreamNode'), node = string(obj.Config.StreamNode); end
            if node=="sender"
                obj.MetricsLabel.String = sprintf( ...
                    'Локальный DATA TX: %d | RF FB принят: %d (ACK %d / NACK %d) | Потери native / IPC: %d / %d', ...
                    transmitted,accepted,ack,nack,nativeDrops,ipcDrops);
            elseif node=="receiver"
                obj.MetricsLabel.String = sprintf( ...
                    'Локальный HEADER: %d | CRC OK: %d | RF FB в очереди: %d | Потери native / IPC: %d / %d', ...
                    obj.FrameCount,crc,number(receiver,'FeedbackEnqueued'),nativeDrops,ipcDrops);
            end
            if snapshot.State=="warming"
                expected = 4;
                if isfield(snapshot,'ExpectedWorkers'), expected = snapshot.ExpectedWorkers; end
                obj.StatusLabel.String = sprintf('Прогрев: готово %d из %d процессов. Радио ещё не запущено.',snapshot.ReadyWorkers,expected);
            elseif snapshot.State=="running"
                current = obj.Config.MIMO.InitialMCS;
                if isfield(sender,'CurrentMCS'), current = sender.CurrentMCS; end
                entries = sdr.ofdm.mcsTable();
                adaptation = 'фиксированный';
                if obj.Config.MIMO.AdaptMCS, adaptation = 'адаптивный'; end
                obj.StatusLabel.String = sprintf('Поток работает · %.1f с DATA + %.1f с завершения · TX MCS %d (%s), %s / MMSE', ...
                    obj.Config.StreamSeconds,obj.Config.StreamTailSeconds,current, ...
                    entries.Modulation(current+1),adaptation);
                if node=="receiver"
                    obj.StatusLabel.String = sprintf('Приём DATA и передача SISO FEEDBACK · локальный сеанс %.1f с · Stop только на этом ПК', ...
                        obj.Config.StreamSeconds+obj.Config.StreamTailSeconds);
                elseif node=="sender"
                    obj.StatusLabel.String = [obj.StatusLabel.String ' · Stop только на этом ПК'];
                end
            elseif snapshot.State=="stopping"
                obj.StatusLabel.String = 'Остановка локальных узлов…';
            end
            obj.updateControls(); drawnow limitrate;
        end
        function finish(obj)
            obj.Running = false;
            if obj.State~="failed", obj.State = "stopped"; end
            if ~isgraphics(obj.Figure), return; end
            if obj.CloseRequested, delete(obj.Figure); return; end
            if strlength(obj.LastError)>0
                obj.StatusLabel.String = 'Ошибка. Локальным узлам отправлен Stop; подробности в app.LastError.';
            elseif isfield(obj.LastResult,'metrics')
                stopped = obj.LastResult.metrics.AllStopped;
                obj.StatusLabel.String = sprintf('Сеанс завершён · остановка локальных узлов: %s · DATA CRC OK: %d', ...
                    char(string(stopped)),obj.LastResult.metrics.DataCRCFrames);
            else
                obj.StatusLabel.String = 'Остановлено';
            end
            obj.updateControls(); drawnow;
        end
    end
    methods (Access=private)
        function savePreferences(obj,cfg)
            if ~obj.RememberSettings, return; end
            [~,profile] = sdr.ofdm.mimoGUISettings("save",cfg,File=obj.SettingsFile);
            obj.SettingsStatus = profile.Message;
            obj.SettingsSaveFailed = profile.Problem;
            if profile.Saved, obj.LastSavedSettings = cfg; end
            if isgraphics(obj.SettingsSummary)
                obj.SettingsSummary.TooltipString = char(obj.SettingsStatus);
            end
        end
        function saveDraftPreferences(obj)
            if ~obj.RememberSettings || obj.Running || isempty(obj.Settings) ...
                    || ~isvalid(obj.Settings) || ~isgraphics(obj.Figure), return; end
            try
                draft = obj.readDraft();
                if isequaln(draft,obj.LastSavedSettings), return; end
                % Do not replace a corrupt/older profile merely by opening and
                % closing an unchanged fallback window. Apply is explicit.
                if isempty(fieldnames(obj.LastSavedSettings)) && ~obj.ExplicitConfiguration ...
                        && isequaln(draft,obj.InitialSettingsDraft), return; end
                sdr.ofdm.validateMIMORealtimeConfig(draft);
                obj.savePreferences(draft);
            catch
                % An invalid closing draft never replaces the last good file.
            end
        end
        function updateControls(obj)
            if ~isgraphics(obj.Figure), return; end
            available = ~obj.Running && ~obj.Settings.Identifying && ~obj.Settings.Discovering;
            obj.StartButton.Enable = enabled(available && obj.DraftValid);
            obj.ApplyButton.Enable = enabled(available);
            obj.Settings.lock(obj.Running);
            obj.StopButton.Enable = enabled(obj.Running);
            obj.ModeMenu.Enable = enabled(available);
            obj.NodeMenu.Enable = enabled(available);
            obj.DurationEdit.Enable = enabled(available);
            obj.PauseButton.String = 'Пауза просмотра';
            if obj.Paused, obj.PauseButton.String = 'Продолжить просмотр'; end
        end
        function cfg = readDraft(obj)
            cfg = obj.Settings.draft(obj.Config);
            modes = ["simulation","pluto"]; nodes = ["pair","sender","receiver"];
            cfg.Mode = modes(obj.ModeMenu.Value); cfg.StreamNode = nodes(obj.NodeMenu.Value);
            previousNode = "pair";
            if isfield(obj.Config,'StreamNode'), previousNode = string(obj.Config.StreamNode); end
            if cfg.StreamNode=="pair" && previousNode~="pair", cfg.StreamMockAir = true; end
            if cfg.StreamNode~="pair", cfg.StreamMockAir = false; end
            cfg.StreamSeconds = str2double(obj.DurationEdit.String);
        end
        function draftChanged(obj)
            if obj.Running || ~isgraphics(obj.Figure), return; end
            try
                draft = obj.readDraft(); sdr.ofdm.validateMIMORealtimeConfig(draft);
                obj.DraftValid = true;
                obj.SettingsSummary.String = 'Черновик корректен. Применить сохранит настройки; Старт также применяет их перед запуском.';
            catch exception
                obj.DraftValid = false;
                obj.SettingsSummary.String = ['Старт заблокирован: ' exception.message];
            end
            obj.updateControls();
        end
        function text = profileSummary(~,cfg)
            [data,feedback] = sdr.ofdm.mimoRealtimeProfiles(cfg);
            text = sprintf('DATA %.3f МГц: TX %g / RX %g дБ · FB %.3f МГц: TX %g / RX %g дБ · FFT %d · RMS %g / %g', ...
                data.CenterFrequencyHz/1e6,data.TxGainDb,data.RxGainDb, ...
                feedback.CenterFrequencyHz/1e6,feedback.TxGainDb,feedback.RxGainDb, ...
                cfg.Nfft,data.RMSAmplitude,feedback.RMSAmplitude);
        end
        function history = displayHistory(obj)
            history = obj.History;
            if obj.Paused, history = obj.FrozenHistory; end
        end
        function render(obj)
            if ~isgraphics(obj.Figure), return; end
            history = obj.displayHistory();
            if isempty(history), return; end
            obj.SelectedIndex = max(1,min(numel(history),obj.SelectedIndex));
            frame = history(obj.SelectedIndex);
            [mcs,modulation] = frameModulation(frame,obj.Config);
            count = size(frame.Symbols,3);
            if obj.SelectedSymbol>count, obj.SelectedSymbol = 0; end
            obj.SymbolMenu.String = cellstr(["Все символы",string(1:count)]);
            obj.SymbolMenu.Value = obj.SelectedSymbol+1;
            spectrumDb = frame.InputSpectrumDb;
            spectrumTitle = 'PSD DATA · среднее по символам';
            if obj.SelectedSymbol>0
                if isfield(frame,'SymbolInputSpectrumDb') && ...
                        size(frame.SymbolInputSpectrumDb,3)>=obj.SelectedSymbol ...
                        && ~isempty(frame.SymbolInputSpectrumDb)
                    spectrumDb = frame.SymbolInputSpectrumDb(:,:,obj.SelectedSymbol);
                    spectrumTitle = sprintf('PSD DATA · символ %d',obj.SelectedSymbol);
                else
                    spectrumTitle = 'PSD DATA · среднее (нет PSD символа)';
                end
            end
            for stream = 1:2
                symbols = frame.Symbols(:,stream,:);
                if obj.SelectedSymbol>0 && size(symbols,3)>=obj.SelectedSymbol
                    symbols = symbols(:,:,obj.SelectedSymbol);
                end
                set(obj.Points(stream),'XData',real(symbols(:)),'YData',imag(symbols(:)));
                title(obj.ConstellationAxes(stream),sprintf('Поток %d · %s · SINR %.1f дБ', ...
                    stream,modulation,frame.PostEqualizationSINRdB(stream)));
                sinr = arrayfun(@(item)item.PostEqualizationSINRdB(stream),history);
                set(obj.SINRLines(stream),'XData',[history.Sequence],'YData',sinr);
                if ~isempty(spectrumDb)
                    set(obj.SpectrumLines(stream),'XData',frame.FrequencyHz/1e3,'YData',spectrumDb(:,stream));
                else
                    set(obj.SpectrumLines(stream),'XData',NaN,'YData',NaN);
                end
            end
            if isempty(spectrumDb), spectrumTitle = 'PSD DATA · нет данных выбранного кадра'; end
            title(obj.SpectrumLines(1).Parent,spectrumTitle);
            condition = frame.ConditionNumber;
            set(obj.ConditionLine,'XData',1:numel(condition),'YData',condition);
            obj.FrameSlider.Max = max(2,numel(history)); obj.FrameSlider.Value = obj.SelectedIndex;
            obj.FrameSlider.Enable = enabled(numel(history)>1);
            obj.FrameSlider.SliderStep = [1/max(1,numel(history)-1),min(1,10/max(1,numel(history)-1))];
            obj.FrameLabel.String = sprintf('Sequence %d · MCS %d (%s) · CRC %s · CFO %.0f Гц · decode %.1f мс · в истории %d / принято %d', ...
                frame.Sequence,mcs,modulation,char(string(frame.PayloadCRCValid)), ...
                frame.CFOHz,1e3*frame.DecodeSeconds,numel(history),obj.FrameCount);
            obj.RenderCount = obj.RenderCount+1; drawnow limitrate;
        end
        function clearPlots(obj)
            for handle = [obj.Points,obj.SINRLines,obj.SpectrumLines,obj.FeedbackPoints,obj.ConditionLine]
                set(handle,'XData',NaN,'YData',NaN);
            end
            obj.FrameLabel.String = 'Ожидание принятого DATA. История содержит только кадры, полученные для просмотра.';
            obj.SymbolMenu.Value = 1;
            obj.FrameSlider.Enable = 'off';
        end
        function buildFigure(obj,visible)
            obj.Figure = figure('Name','MIMO 2×2 · DATA и SISO FEEDBACK', ...
                'NumberTitle','off','MenuBar','none','ToolBar','none', ...
                'Color',[.96 .97 .98],'Position',[70 70 1320 820], ...
                'Visible',char(visible),'Tag','MIMOLiveViewer', ...
                'CloseRequestFcn',{@sdr.ofdm.closeMIMOViewerFigure,obj});
            obj.StartButton = uicontrol(obj.Figure,'Style','pushbutton','Units','normalized', ...
                'Position',[.02 .94 .09 .04],'String','Старт','Tag','MIMOStart', ...
                'Callback',@(~,~)obj.start(),'Interruptible','on');
            obj.StopButton = uicontrol(obj.Figure,'Style','pushbutton','Units','normalized', ...
                'Position',[.12 .94 .09 .04],'String','Стоп','Tag','MIMOStop','Enable','off', ...
                'Callback',@(~,~)obj.stop());
            obj.PauseButton = uicontrol(obj.Figure,'Style','pushbutton','Units','normalized', ...
                'Position',[.22 .94 .17 .04],'String','Пауза просмотра', ...
                'Callback',@(~,~)obj.togglePause());
            obj.ModeMenu = uicontrol(obj.Figure,'Style','popupmenu','Units','normalized', ...
                'Position',[.41 .94 .19 .04],'String',{'Модель (mock)','USB — локальные SDR'}, ...
                'Value',1+double(string(obj.Config.Mode)=="pluto"),'Tag','MIMOMode');
            uicontrol(obj.Figure,'Style','text','Units','normalized','Position',[.63 .944 .12 .025], ...
                'String','Длительность, с:','BackgroundColor',obj.Figure.Color);
            obj.DurationEdit = uicontrol(obj.Figure,'Style','edit','Units','normalized', ...
                'Position',[.76 .944 .06 .032],'String',num2str(obj.Config.StreamSeconds), ...
                'Tag','MIMODurationSeconds', ...
                'TooltipString','Длительность передачи новых DATA, с; затем завершение сеанса.');
            nodes = ["pair","sender","receiver"]; node = "pair";
            if isfield(obj.Config,'StreamNode'), node = string(obj.Config.StreamNode); end
            obj.Figure.Name = char("MIMO 2×2 · "+node);
            obj.NodeMenu = uicontrol(obj.Figure,'Style','popupmenu','Units','normalized', ...
                'Position',[.84 .94 .14 .04], ...
                'String',{'Оба на этом ПК','DATA TX на этом ПК','DATA RX на этом ПК'}, ...
                'Value',find(nodes==node),'Tag','MIMONode', ...
                'TooltipString','Один SDR на ПК: сначала запустите DATA RX; Stop действует только на этом ПК.');
            obj.StatusLabel = obj.label([.02 .896 .96 .03], ...
                'Готово. Старт включает выбранный режим; открытие окна радио не запускает.');
            obj.StatusLabel.Tag = 'MIMOStatus';
            obj.MetricsLabel = obj.label([.02 .858 .96 .035],'DATA / CRC / FEEDBACK: ожидание сеанса');
            obj.Tabs = uitabgroup(obj.Figure,'Units','normalized','Position',[.015 .16 .97 .69], ...
                'Tag','MIMOTabs');
            viewTab = uitab(obj.Tabs,'Title','Просмотр','Tag','MIMOViewTab');
            radioTab = uitab(obj.Tabs,'Title','Радио','Tag','MIMORadioTab');
            ofdmTab = uitab(obj.Tabs,'Title','OFDM и обмен','Tag','MIMOOFDMTab');
            diagnosticTab = uitab(obj.Tabs,'Title','Диагностика','Tag','MIMODiagnosticsTab');
            panel = uipanel(viewTab,'Units','normalized','Position',[0 0 1 1], ...
                'BorderType','none','BackgroundColor',obj.Figure.Color);
            tiles = tiledlayout(panel,2,3,'TileSpacing','compact','Padding','compact');
            colors = [.05 .42 .7;.85 .28 .17];
            for stream = 1:2
                ax = nexttile(tiles,stream); obj.ConstellationAxes(stream) = ax;
                obj.Points(stream) = plot(ax,NaN,NaN,'.','Color',colors(stream,:), ...
                    'MarkerSize',5,'Tag',sprintf('MIMOConstellation%d',stream));
                axis(ax,'equal'); xlim(ax,[-2 2]); ylim(ax,[-2 2]); grid(ax,'on');
                xlabel(ax,'I'); ylabel(ax,'Q'); title(ax,sprintf('DATA поток %d · ожидание',stream));
            end
            ax = nexttile(tiles,3); obj.FeedbackPoints = plot(ax,NaN,NaN,'.','Color',[.15 .55 .3], ...
                'Tag','MIMOFeedbackConstellation');
            axis(ax,'equal'); xlim(ax,[-2 2]); ylim(ax,[-2 2]); grid(ax,'on');
            xlabel(ax,'I'); ylabel(ax,'Q'); title(ax,'SISO FEEDBACK · принято на передатчике');
            ax = nexttile(tiles,4); hold(ax,'on');
            for stream = 1:2
                obj.SINRLines(stream) = plot(ax,NaN,NaN,'-o','Color',colors(stream,:), ...
                    'MarkerSize',3,'Tag',sprintf('MIMOSINR%d',stream));
            end
            title(ax,'SINR после эквалайзера'); xlabel(ax,'Sequence (кадры просмотра)'); ylabel(ax,'дБ');
            grid(ax,'on'); legend(ax,{'Поток 1','Поток 2'},'Location','best');
            ax = nexttile(tiles,5); hold(ax,'on');
            for stream = 1:2
                obj.SpectrumLines(stream) = plot(ax,NaN,NaN,'Color',colors(stream,:), ...
                    'Tag',sprintf('MIMOInputSpectrum%d',stream));
            end
            title(ax,'PSD DATA · ожидание кадра'); xlabel(ax,'Частота относительно LO, кГц');
            ylabel(ax,'Цифровая PSD, дБ/Гц');
            grid(ax,'on'); legend(ax,{'RX1','RX2'},'Location','best');
            ax = nexttile(tiles,6); obj.ConditionLine = plot(ax,NaN,NaN,'Color',[.4 .3 .6]);
            grid(ax,'on'); title(ax,'Обусловленность H'); xlabel(ax,'Активная поднесущая'); ylabel(ax,'cond(H)');
            obj.FrameLabel = obj.label([.02 .112 .96 .03],'Ожидание DATA');
            obj.FrameLabel.Tag = 'MIMOFrameLabel';
            obj.FrameSlider = uicontrol(obj.Figure,'Style','slider','Units','normalized', ...
                'Position',[.02 .075 .7 .025],'Min',1,'Max',2,'Value',1,'Enable','off', ...
                'Callback',@(source,~)obj.selectFrame(round(source.Value)));
            names = ["Все символы",string(1:obj.Config.NumDataSymbols)];
            obj.SymbolMenu = uicontrol(obj.Figure,'Style','popupmenu','Units','normalized', ...
                'Position',[.76 .07 .2 .035],'String',cellstr(names),'Tag','MIMOSymbolMenu', ...
                'Callback',@(source,~)obj.selectSymbol(source.Value-1));
            obj.ApplyButton = uicontrol(obj.Figure,'Style','pushbutton','Units','normalized', ...
                'Position',[.02 .016 .14 .038],'String','Применить','Tag','MIMOApply', ...
                'Callback',@(~,~)obj.applySettings());
            obj.SettingsSummary = obj.label([.18 .012 .80 .047],obj.profileSummary(obj.Config));
            obj.SettingsSummary.Tag = 'MIMOSettingsSummary';
            obj.Settings = sdr.ofdm.MIMOSettingsPanel(obj.Config,radioTab,ofdmTab,diagnosticTab, ...
                @()obj.draftChanged(),obj.IdentifyFcn,obj.ScanFcn);
            obj.ModeMenu.Callback = @(~,~)obj.draftChanged();
            obj.NodeMenu.Callback = @(~,~)obj.draftChanged();
            obj.DurationEdit.Callback = @(~,~)obj.draftChanged();
        end
        function handle = label(obj,position,text)
            handle = uicontrol(obj.Figure,'Style','text','Units','normalized', ...
                'Position',position,'String',text,'HorizontalAlignment','left', ...
                'FontSize',10,'BackgroundColor',obj.Figure.Color);
        end
    end
end

function observeIfValid(obj,snapshot)
if isvalid(obj), obj.observe(snapshot); end
end
function value = stopIfInvalid(obj)
value = ~isvalid(obj) || obj.shouldStop();
end
function finishIfValid(obj)
if isvalid(obj), obj.finish(); end
end
function value = enabled(condition)
value = 'off'; if condition, value = 'on'; end
end
function value = number(message,field)
value = 0; if isstruct(message) && isfield(message,field), value = message.(field); end
end
function value = nativeLoss(message)
value = 0;
if isfield(message,'NativeStats'), value = number(message.NativeStats,'RxDroppedBlocks'); end
end

function [mcs,modulation] = frameModulation(frame,cfg)
% Older observer snapshots carry symbols without their modulation metadata.
entries = sdr.ofdm.mcsTable();
order = cfg.ModulationOrder;
if isfield(frame,'ModulationOrder'), order = frame.ModulationOrder; end
mcs = find(entries.Order==order,1)-1;
if isfield(frame,'MCS'), mcs = frame.MCS; end
modulation = entries.Modulation(mcs+1);
end
