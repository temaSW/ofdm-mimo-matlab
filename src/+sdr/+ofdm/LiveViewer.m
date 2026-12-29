classdef LiveViewer < handle
    %LIVEVIEWER Bounded live UI; radio cleanup belongs to the selected transport.
    properties (SetAccess=private)
        Figure
        Backend = "legacy"
        LastNativeOutput = struct()
        ViewerSkippedFrames = 0
        RenderCount = 0
        Config
        Running = false
        Paused = false
        History = struct([])
        SelectedIndex = 0
        FrameCount = 0
        UpdateCount = 0
        LastHardware = struct()
        LastError = ""
        LastErrorReport = ""
        AdaptiveEnabled = false
        LastLink = struct()
        Profile
        LastPerformance = struct()
        Delivery = struct()
        Settings
        MaxSeconds
    end
    properties (Access=private)
        Worker = []
        OwnWorker = true
        SNRSmoother
        Source
        ReplayFrames
        Reference
        FrozenHistory = struct([])
        FrameRate
        HistoryLimit
        BlockSamples
        Clock
        LastRenderSeconds = -Inf
        OverflowReads = 0
        StartButton
        StopButton
        PauseButton
        Slider
        SymbolMenu
        StatusLabel
        MetricsLabel
        ConstellationAxes
        Points
        HistoryLine
        SelectedPoint
        InputSpectrumLine
        OutputSpectrumLine
        SessionTable
        SessionStateLabel
        IdealPoints
        Link
        LastNativeSequence = -1
        LastNativeRenderedCount = -1
        LastNativeRenderSeconds = NaN
        NativeRenderGapCount = 0
        MaxNativeRenderGapSeconds = 0
        LastNativeStatisticsSeconds = -Inf
        NativeGUIService = struct()
        NativeGUITrace = struct([])
        LastSnapshotArrivalSeconds = NaN
        LastSnapshotSourceSeconds = NaN
        Tabs
        ViewTab
        SettingsTab
        HeaderLabel
        DurationField
    end
    methods
        function obj = LiveViewer(cfg,options)
            arguments
                cfg (1,1) struct
                options.Source (1,1) string = "pluto"
                options.ReplayResult = []
                options.MaxSeconds (1,1) double = 300
                options.FrameRate (1,1) double = 10
                options.HistoryFrames (1,1) double = 200
                options.BlockSamples (1,1) double = 32768
                options.Visible (1,1) string = "on"
                options.NativeWorker = []
                options.AutoStart (1,1) logical = false
                options.Backend (1,1) string = "native"
                options.Adaptive (1,1) logical = true
            end
            assert(any(options.Source==["pluto","replay","simulation"]) && ...
                options.MaxSeconds>0 && options.MaxSeconds<=3600 && ...
                options.FrameRate>0 && options.FrameRate<=30 && ...
                options.HistoryFrames>=2 && options.HistoryFrames<=2000 && ...
                mod(options.HistoryFrames,1)==0 && options.BlockSamples>=8192 && ...
                options.BlockSamples<=262144 && mod(options.BlockSamples,2)==0, ...
                'sdr:ofdm:LiveOptions','Invalid live-view limits.');
            obj.Worker = options.NativeWorker;
            obj.OwnWorker = isempty(options.NativeWorker);
            obj.Config = cfg;
            obj.Source = options.Source;
            obj.AdaptiveEnabled = options.Adaptive && obj.Source~="replay";
            assert(any(options.Backend==["native","legacy"]),'sdr:ofdm:LiveBackend','Select native or legacy.');
            if obj.AdaptiveEnabled, obj.Backend = options.Backend; end
            if obj.AdaptiveEnabled && ~isfield(cfg,'Adaptive')
                defaults = sdr.ofdm.adaptiveConfig();
                cfg.Adaptive = defaults.Adaptive;
                obj.Config = cfg;
            end
            parameters = struct('SNRSmoothingSeconds',0.5);
            if isfield(cfg,'Adaptive'), parameters = cfg.Adaptive; end
            obj.SNRSmoother = sdr.ofdm.SNRSmoother(parameters);
            obj.MaxSeconds = options.MaxSeconds;
            obj.FrameRate = options.FrameRate;
            obj.HistoryLimit = options.HistoryFrames;
            obj.BlockSamples = options.BlockSamples;
            obj.Reference = [];
            if obj.Backend=="legacy", [~,obj.Reference] = sdr.ofdm.transmit(cfg); end
            if obj.Source=="replay"
                result = options.ReplayResult;
                if isempty(result)
                    simulation = cfg;
                    simulation.Mode = "simulation";
                    result = struct('output',ofdmBench(simulation),'config',simulation);
                end
                obj.Config = result.config;
                obj.Reference = result.output.reference;
                obj.ReplayFrames = result.output.decoded.Frames;
                if ~isempty(obj.ReplayFrames) && ~isfield(obj.ReplayFrames,'InputPSD') ...
                        && isfield(result.output,'iq')
                    refreshed = sdr.ofdm.receive(result.output.iq,obj.Config);
                    obj.ReplayFrames = refreshed.Frames;
                end
                assert(~isempty(obj.ReplayFrames),'sdr:ofdm:EmptyReplay', ...
                    'Replay must contain at least one decoded frame.');
            end
            obj.buildUI(options.Visible);
            if options.AutoStart
                obj.start();
            end
        end

        function result = start(obj)
            result = struct();
            if obj.Running
                return;
            end
            assert(isgraphics(obj.Figure),'sdr:ofdm:ViewerClosed','The viewer window is closed.');
            if managedPair(obj.Config) && ~isfolder(fileparts(obj.Config.StreamReadyFile))
                obj.LastError = "Сеанс пары завершён. Нажмите «Старт пары» в общем контроллере FDD.";
                obj.StatusLabel.Text = obj.LastError;
                return;
            end
            if obj.Source~="replay" && ~obj.applySettings(), return; end
            obj.Tabs.SelectedTab = obj.ViewTab;
            obj.Running = true;
            obj.Settings.lock(true);
            obj.settingsChanged(obj.Settings.Report);
            obj.Paused = false;
            obj.History = struct([]);
            obj.FrozenHistory = struct([]);
            parameters = struct('SNRSmoothingSeconds',0.5);
            if isfield(obj.Config,'Adaptive'), parameters = obj.Config.Adaptive; end
            obj.SNRSmoother = sdr.ofdm.SNRSmoother(parameters);
            obj.FrameCount = 0;
            obj.UpdateCount = 0;
            obj.OverflowReads = 0;
            obj.SelectedIndex = 0;
            obj.LastError = "";
            obj.LastErrorReport = "";
            obj.LastHardware = struct();
            obj.LastLink = struct();
            obj.LastNativeOutput = struct();
            obj.Delivery = struct();
            if obj.Backend=="native"
                obj.SessionTable.Data = nativeSessionRows(obj.Config);
                obj.SessionStateLabel.Text = 'Ожидание данных сеанса';
            end
            obj.LastNativeSequence = -1;
            obj.LastNativeRenderedCount = -1;
            obj.LastNativeRenderSeconds = NaN;
            obj.NativeRenderGapCount = 0; obj.MaxNativeRenderGapSeconds = 0;
            obj.LastNativeStatisticsSeconds = -Inf;
            obj.NativeGUIService = emptyGUIService(); obj.NativeGUITrace = struct([]);
            obj.LastSnapshotArrivalSeconds = NaN; obj.LastSnapshotSourceSeconds = NaN;
            obj.ViewerSkippedFrames = 0; obj.RenderCount = 0;
            obj.Profile = sdr.PerformanceProfile();
            if obj.AdaptiveEnabled && obj.Backend=="legacy"
                obj.Link = sdr.ofdm.AdaptiveLink(obj.Config,obj.Profile);
            end
            obj.Clock = tic;
            obj.LastRenderSeconds = -Inf;
            obj.StartButton.Enable = 'off';
            obj.StopButton.Enable = 'on';
            obj.PauseButton.Text = 'Пауза просмотра';
            obj.StatusLabel.Text = 'Подключение… Stop остановит сеанс после возврата драйвера.';
            if obj.Source=="replay"
                obj.StatusLabel.Text = 'REPLAY • радио не используется';
            end
            drawnow;
            finished = onCleanup(@() obj.finish());
            try
                if obj.Backend=="native"
                    cfg = obj.Config;
                    cfg.Mode = "simulation";
                    if obj.Source=="pluto"
                        cfg.Mode = "pluto";
                        if ~startsWith(string(cfg.Radio.RadioID),"sn:")
                            radios = findPlutoRadio;
                            assert(isscalar(radios),'sdr:ofdm:LiveSerial', ...
                                'Select an explicit serial when several Pluto radios are connected.');
                            cfg.Radio.RadioID = "sn:"+string(radios(1).SerialNum);
                            obj.Config.Radio.RadioID = cfg.Radio.RadioID;
                        end
                    end
                    cfg.StreamBackend = "native"; cfg.StreamTraffic = "adaptive";
                    cfg.StreamDirection = "both"; cfg.StreamRxProcessing = "inline";
                    cfg.StreamSeconds = obj.MaxSeconds;
                    cfg.StreamBlockSamples = obj.BlockSamples*sdr.plutoHostFactor(cfg.Radio);
                    result = obj.runNativeWorker(cfg);
                    if ~isvalid(obj), return; end
                    if obj.Running && isgraphics(obj.Figure) && isfield(result,'diagnostics')
                        obj.acceptNative(struct('Diagnostics',result.diagnostics,'Metrics',result.metrics, ...
                            'Link',result.link,'Hardware',result.hardware, ...
                            'ElapsedSeconds',result.metrics.NativeLiveSeconds, ...
                            'ReadCount',numel(result.hardware.ReadLog)),false);
                    end
                    obj.LastNativeOutput = result; obj.LastHardware = result.hardware;
                    obj.LastPerformance = result.performance; obj.Delivery = result.metrics;
                    if ~result.Succeeded, obj.LastError = string(result.StopReason); end
                elseif obj.Source=="pluto"
                    [waveform,~] = sdr.ofdm.transmit(obj.Config);
                    next = [];
                    if obj.AdaptiveEnabled
                        waveform = obj.Link.getWaveform();
                        next = @()obj.Link.getWaveform();
                    end
                    radio = sdr.ofdm.autoTXRadio(obj.Config);
                    radio.CaptureSamples = obj.BlockSamples;
                    radio.MaxReadAttempts = 4;
                    radio.FlushFrames = 2;
                    radio.CaptureBackground = false;
                    [~,obj.LastHardware] = sdr.plutoCapture(waveform,radio, ...
                        OnBlock=@(iq,meta)obj.acceptBlock(iq,meta), ...
                        NextWaveform=next, Profile=obj.Profile, ...
                        ReferenceRMSAmplitude=sqrt(numel(obj.Config.ActiveCarriers)/obj.Config.Nfft), ...
                        ShouldStop=@()~isvalid(obj) || ~obj.Running || ~isgraphics(obj.Figure), ...
                        MaxSeconds=obj.MaxSeconds);
                elseif obj.Source=="simulation"
                    obj.runSimulation();
                else
                    while obj.Running && isgraphics(obj.Figure) && toc(obj.Clock)<obj.MaxSeconds
                        index = mod(obj.FrameCount,numel(obj.ReplayFrames))+1;
                        obj.appendFrames(obj.ReplayFrames(index));
                        obj.UpdateCount = obj.UpdateCount+1;
                        obj.render(true);
                        drawnow;
                        pause(1/obj.FrameRate);
                    end
                end
            catch exception
                if isvalid(obj)
                    obj.LastError = string(exception.message);
                    obj.LastErrorReport = string(getReport(exception,'extended','hyperlinks','off'));
                end
            end
            clear finished;
            if isvalid(obj)
                result = obj.LastNativeOutput;
                if obj.Backend=="native" && ~isempty(fieldnames(result))
                    result.GUI = struct('FrameCount',obj.FrameCount,'RenderCount',obj.RenderCount, ...
                        'RenderGapCount',obj.NativeRenderGapCount, ...
                        'MaxRenderGapSeconds',obj.MaxNativeRenderGapSeconds, ...
                        'ServiceStatistics',obj.NativeGUIService,'StallTrace',obj.NativeGUITrace, ...
                        'HistoryFrames',numel(obj.History),'SkippedSnapshotFrames',obj.ViewerSkippedFrames, ...
                        'Performance',obj.Profile.snapshot(),'Execution',"process");
                    obj.LastNativeOutput = result;
                end
            end
        end

        function stop(obj)
            obj.Running = false;
            if isgraphics(obj.Figure)
                obj.StatusLabel.Text = 'Остановка…';
            end
        end

        function report = configure(obj,changes)
            % Configure the same draft editor used by the UI, without SDR.
            assert(~obj.Running,'sdr:ofdm:SettingsLocked','Stop the session before changing settings.');
            assert(obj.Source~="replay",'sdr:ofdm:ReplaySettings','Replay keeps its recorded configuration.');
            obj.Settings.setDraft(changes);
            obj.applySettings(); report = obj.Settings.Report;
        end

        function togglePause(obj)
            % Deliberate display pauses are not RF/display stalls.
            obj.LastNativeRenderSeconds = NaN;
            if ~obj.Paused
                obj.FrozenHistory = obj.History;
                obj.Paused = true;
                obj.PauseButton.Text = 'Продолжить просмотр';
            else
                obj.Paused = false;
                obj.FrozenHistory = struct([]);
                obj.SelectedIndex = numel(obj.History);
                obj.PauseButton.Text = 'Пауза просмотра';
            end
            obj.render(true);
        end

        function selectFrame(obj,index)
            if ~obj.Paused
                obj.togglePause();
            end
            frames = obj.viewFrames();
            obj.SelectedIndex = max(1,min(numel(frames),round(index)));
            obj.render(true);
        end

        function stepFrame(obj,delta)
            obj.selectFrame(obj.SelectedIndex+delta);
        end

        function selectSymbol(obj,index)
            obj.SymbolMenu.Value = index;
            obj.render(true);
        end

        function frame = selectedFrame(obj)
            frames = obj.viewFrames();
            if isempty(frames)
                frame = [];
            else
                frame = frames(max(1,min(numel(frames),obj.SelectedIndex)));
            end
        end

        function close(obj)
            obj.stop();
            if obj.OwnWorker && ~isempty(obj.Worker) && strlength(obj.Worker.ActiveDirectory)==0
                obj.Worker.close();
            end
            if isgraphics(obj.Figure)
                delete(obj.Figure);
            end
        end

        function delete(obj)
            obj.close();
        end
    end

    methods (Access=private)
        function buildUI(obj,visible)
            obj.Figure = uifigure('Name','OFDM Live — по кадрам', ...
                'Position',[70 45 1280 940],'Visible',visible, ...
                'CloseRequestFcn',@(~,~)obj.close());
            if streamRole(obj.Config)~="self"
                obj.Figure.Name = char("OFDM FDD / "+upper(streamRole(obj.Config))+" / "+string(obj.Config.Radio.RadioID));
            end
            outer = uigridlayout(obj.Figure,[1 1]); outer.Padding = [0 0 0 0];
            obj.Tabs = uitabgroup(outer);
            obj.ViewTab = uitab(obj.Tabs,'Title','Просмотр');
            obj.SettingsTab = uitab(obj.Tabs,'Title','Настройки OFDM и радио');
            helpTab = uitab(obj.Tabs,'Title','Справка / FAQ','Tag','HelpTab');
            sdr.ofdm.buildHelpTab(helpTab);
            grid = uigridlayout(obj.ViewTab,[6 2]);
            grid.RowHeight = {64,'1x','1x',74,46,40};
            grid.ColumnWidth = {'1x','1x'};
            heading = uigridlayout(grid,[1 2]);
            heading.Layout.Row = 1; heading.Layout.Column = [1 2];
            heading.ColumnWidth = {'1x',315}; heading.Padding = [0 0 0 0];
            rxDescription = "Manual "+obj.Config.Radio.RxGainDb+" dB";
            if isfield(obj.Config.Radio,'RxGainSource') && obj.Config.Radio.RxGainSource~="Manual"
                rxDescription = string(obj.Config.Radio.RxGainSource);
            end
            factor = 1;
            if isfield(obj.Config.Radio,'OversamplingFactor')
                factor = sdr.plutoHostFactor(obj.Config.Radio);
            end
            header = uilabel(heading,'Text',sprintf( ...
                'OFDM LIVE / %s  |  Один принятый кадр\n%.3f GHz  •  OFDM %.1f / USB %.1f MS/s  •  TX %.1f dB  •  RX %s', ...
                upper(obj.Source)+" / "+upper(obj.Backend),obj.Config.Radio.CenterFrequencyHz/1e9,obj.Config.SampleRateHz/1e6, ...
                obj.Config.SampleRateHz*factor/1e6, ...
                obj.Config.Radio.TxGainDb,rxDescription), ...
                'FontSize',16,'FontWeight','bold');
            header.Layout.Row = 1;
            header.Layout.Column = 1;
            obj.HeaderLabel = header;
            if streamRole(obj.Config)~="self", header.Text = fddHeading(obj.Config); end
            tuning = uigridlayout(heading,[2 2]);
            tuning.Layout.Column = 2; tuning.ColumnWidth = {'1x',120};
            tuning.Padding = [0 0 0 0];
            tuning.RowHeight = {26,26}; tuning.RowSpacing = 4;
            frequencyHelp = sdr.ofdm.parameterHelp("CenterFrequencyHz");
            uilabel(tuning,'Text','Центральная частота, MHz','WordWrap','on', ...
                'Tooltip',frequencyHelp.Summary);
            uieditfield(tuning,'numeric','Value',obj.Config.Radio.CenterFrequencyHz/1e6, ...
                'ValueDisplayFormat','%.6f','Tag','CenterFrequencyMHz', ...
                'Tooltip',frequencyHelp.Summary, ...
                'ValueChangedFcn',@(~,~)obj.centerFrequencyChanged());
            uilabel(tuning,'Text','Время захвата, с','WordWrap','on', ...
                'Tooltip','Автостоп через 10–3600 секунд после начала live-приёма.');
            obj.DurationField = uieditfield(tuning,'numeric', ...
                'Limits',[10 3600],'Value',max(10,obj.MaxSeconds), ...
                'Tag','CaptureSeconds','Tooltip', ...
                'От 10 до 3600 секунд. Изменяется до Старт и после Stop.', ...
                'ValueChangedFcn',@(~,~)obj.durationChanged());
            ax = uiaxes(grid);
            ax.Layout.Row = 2;
            ax.Layout.Column = 1;
            obj.ConstellationAxes = ax;
            obj.Points = plot(ax,NaN,NaN,'.','Color',[0.05 0.35 0.8], ...
                'MarkerSize',7,'Tag','FrameConstellation');
            hold(ax,'on');
            order = 4;
            if isfield(obj.Config,'ModulationOrder')
                order = obj.Config.ModulationOrder;
            end
            ideal = sdr.ofdm.constellation(order);
            obj.IdealPoints = plot(ax,real(ideal),imag(ideal),'+', ...
                'Color',[0.15 0.15 0.15],'MarkerSize',12,'Tag','IdealConstellation');
            axis(ax,'equal');
            xlim(ax,[-1.3 1.3]); ylim(ax,[-1.3 1.3]); gridOn(ax);
            xlabel(ax,'I'); ylabel(ax,'Q'); title(ax,'Ожидание кадра');
            if streamRole(obj.Config)=="sender"
                title(ax,'DATA декодируется удалённым приёмником');
                obj.IdealPoints.XData = NaN; obj.IdealPoints.YData = NaN;
            end
            historyAxes = uiaxes(grid);
            historyAxes.Layout.Row = 2;
            historyAxes.Layout.Column = 2;
            obj.HistoryLine = plot(historyAxes,NaN,NaN,'Color',[0.1 0.5 0.3],'Tag','FrameSNRHistory');
            hold(historyAxes,'on');
            obj.SelectedPoint = plot(historyAxes,NaN,NaN,'o', ...
                'Color',[0.85 0.15 0.1],'MarkerFaceColor',[0.85 0.15 0.1],'Tag','SelectedFrameSNR');
            gridOn(historyAxes);
            xlabel(historyAxes,'Номер декодированного кадра'); ylabel(historyAxes,'Сглаженный SNR по LTF (дБ)');
            title(historyAxes,'ОСШ кадров — выбранный отмечен красным');
            inputAxes = uiaxes(grid);
            inputAxes.Layout.Row = 3;
            inputAxes.Layout.Column = 1;
            obj.InputSpectrumLine = plot(inputAxes,NaN,NaN, ...
                'Color',[0.05 0.35 0.8],'Tag','InputSpectrum');
            gridOn(inputAxes);
            xlabel(inputAxes,sprintf('Смещение от %.6f MHz (kHz)',obj.Config.Radio.CenterFrequencyHz/1e6)); ylabel(inputAxes,'PSD IQ (dBFS/Hz)');
            title(inputAxes,'Вход OFDM после FIR / ↓: до CFO и EQ');
            xlim(inputAxes,[-0.5 0.5]*obj.Config.SampleRateHz/1e3);
            if obj.Backend=="native"
                panel = uipanel(grid,'Title','Статистика сеанса','FontWeight','bold');
                panel.Layout.Row = 3; panel.Layout.Column = 2;
                statistics = uigridlayout(panel,[2 1]);
                statistics.RowHeight = {'1x',40}; statistics.Padding = [8 8 8 8];
                obj.SessionTable = uitable(statistics,'Tag','SessionStatistics', ...
                    'Data',nativeSessionRows(obj.Config),'RowName',{}, ...
                    'ColumnName',{'Показатель','Значение','Показатель','Значение'}, ...
                    'ColumnWidth',{140,'1x',140,'1x'},'ColumnEditable',false(1,4), ...
                    'FontSize',13);
                obj.SessionStateLabel = uilabel(statistics,'Text','Ожидание данных сеанса', ...
                    'WordWrap','on','Tag','SessionState','FontSize',13);
            else
                outputAxes = uiaxes(grid);
                outputAxes.Layout.Row = 3;
                outputAxes.Layout.Column = 2;
                obj.OutputSpectrumLine = plot(outputAxes,NaN,NaN, ...
                    'Color',[0.7 0.3 0.05],'Tag','OutputSpectrum');
                gridOn(outputAxes);
                xlabel(outputAxes,sprintf('Смещение от %.6f MHz (kHz)',obj.Config.Radio.CenterFrequencyHz/1e6)); ylabel(outputAxes,'PSD после EQ (отн. dB/Hz)');
                title(outputAxes,'После EQ / пилотов: активные несущие');
                xlim(outputAxes,[-0.5 0.5]*obj.Config.SampleRateHz/1e3);
            end
            obj.MetricsLabel = uilabel(grid,'Text','Нажмите Старт. TX сейчас выключен.', ...
                'FontSize',15,'WordWrap','on');
            obj.MetricsLabel.Layout.Row = 4;
            obj.MetricsLabel.Layout.Column = [1 2];
            controls = uigridlayout(grid,[1 7]);
            controls.Layout.Row = 5;
            controls.Layout.Column = [1 2];
            controls.ColumnWidth = {80,80,165,55,55,'1x',160};
            controls.Padding = [0 0 0 0];
            obj.StartButton = uibutton(controls,'Text','Старт', ...
                'Tag','StartLive', ...
                'ButtonPushedFcn',@(~,~)obj.start(),'BackgroundColor',[0.65 0.9 0.72]);
            if managedPair(obj.Config)
                obj.StartButton.Tooltip = 'Запуск обоих SDR — кнопкой «Старт пары» в общем контроллере FDD.';
            end
            obj.StopButton = uibutton(controls,'Text','Stop','Enable','off', ...
                'ButtonPushedFcn',@(~,~)obj.stop(),'BackgroundColor',[1 0.76 0.73]);
            obj.PauseButton = uibutton(controls,'Text','Пауза просмотра', ...
                'ButtonPushedFcn',@(~,~)obj.togglePause());
            uibutton(controls,'Text','←','ButtonPushedFcn',@(~,~)obj.stepFrame(-1));
            uibutton(controls,'Text','→','ButtonPushedFcn',@(~,~)obj.stepFrame(1));
            obj.Slider = uislider(controls,'Limits',[1 2],'Value',1,'Enable','off', ...
                'MajorTicks',[],'MinorTicks',[], ...
                'ValueChangedFcn',@(~,event)obj.selectFrame(event.Value));
            obj.SymbolMenu = uidropdown(controls, ...
                'Items',cellstr(["Весь кадр";compose("Символ %d",(1:obj.Config.NumDataSymbols).')]), ...
                'ItemsData',0:obj.Config.NumDataSymbols,'Value',0, ...
                'ValueChangedFcn',@(~,~)obj.render(true));
            obj.StatusLabel = uilabel(grid,'Text',sprintf( ...
                '%s • автостоп %.0f s • память %d кадров • файлы не создаются', ...
                upper(obj.Source),obj.MaxSeconds,obj.HistoryLimit),'WordWrap','on');
            obj.StatusLabel.Layout.Row = 6;
            obj.StatusLabel.Layout.Column = [1 2];
            if streamRole(obj.Config)~="self"
                obj.StatusLabel.Text = sprintf('FDD %s • %s • автостоп %.0f s • радио не запущено', ...
                    upper(streamRole(obj.Config)),string(obj.Config.Radio.RadioID),obj.MaxSeconds);
            end
            editable = obj.Config;
            if ~isfield(editable.Radio,'OversamplingFactor'), editable.Radio.OversamplingFactor = 1; end
            if ~isfield(editable.Radio,'RxGainSource'), editable.Radio.RxGainSource = "Manual"; end
            if ~isfield(editable,'StreamBlockSamples')
                editable.StreamBlockSamples = obj.BlockSamples*factor;
            end
            obj.Settings = sdr.ofdm.SettingsPanel(obj.SettingsTab,editable,obj.Backend, ...
                @()obj.applySettings(),@()obj.start(),@(report)obj.settingsChanged(report));
            if obj.Source=="replay", obj.Settings.lock(true); end
            obj.settingsChanged(obj.Settings.Report);
            drawnow;
        end

        function settingsChanged(obj,report)
            if isempty(obj.StartButton) || ~isgraphics(obj.StartButton), return; end
            obj.DurationField.Enable = 'on';
            if obj.Running || obj.Source=="replay", obj.DurationField.Enable = 'off'; end
            center = findobj(obj.Figure,'Tag','CenterFrequencyMHz');
            if isscalar(center)
                center.Enable = 'off';
                if ~obj.Running && obj.Source~="replay" && streamRole(obj.Config)=="self", center.Enable = 'on'; end
                if streamRole(obj.Config)~="self"
                    center.Tooltip = 'Частота RX пары FDD. Меняется только общей конфигурацией обоих узлов.';
                end
                if ~isempty(obj.Settings), center.Value = obj.Settings.Inputs.CenterFrequencyHz.Value; end
            end
            if ~obj.Running && obj.Source~="replay"
                obj.StartButton.Enable = 'off';
                if report.Valid && ~managedPair(obj.Config), obj.StartButton.Enable = 'on'; end
            end
        end

        function durationChanged(obj)
            if obj.Running || obj.Source=="replay", return; end
            obj.MaxSeconds = obj.DurationField.Value;
            obj.StatusLabel.Text = sprintf( ...
                '%s • автостоп %.3g s • память %d кадров • файлы не создаются', ...
                upper(obj.Source),obj.MaxSeconds,obj.HistoryLimit);
        end

        function centerFrequencyChanged(obj)
            if obj.Running || obj.Source=="replay" || streamRole(obj.Config)~="self", return; end
            center = findobj(obj.Figure,'Tag','CenterFrequencyMHz');
            obj.Settings.setDraft(struct('CenterFrequencyHz',center.Value*1e6));
            obj.applySettings();
        end

        function applied = applySettings(obj)
            applied = false;
            if obj.Running, return; end
            [cfg,report] = obj.Settings.draft();
            if ~report.Valid
                obj.LastError = strjoin(report.Errors,newline);
                obj.StatusLabel.Text = "Настройки не применены: "+obj.LastError;
                obj.Tabs.SelectedTab = obj.SettingsTab;
                return;
            end
            changed = ~isequaln(cfg,obj.Config);
            obj.Config = cfg; obj.Settings.accept(cfg);
            obj.BlockSamples = cfg.StreamBlockSamples/sdr.plutoHostFactor(cfg.Radio);
            if obj.Backend=="legacy", [~,obj.Reference] = sdr.ofdm.transmit(cfg); end
            obj.LastError = "";
            if changed
                obj.History = struct([]); obj.FrozenHistory = struct([]);
                obj.Paused = false; obj.PauseButton.Text = 'Пауза просмотра';
                obj.SelectedIndex = 0; obj.FrameCount = 0;
                obj.InputSpectrumLine.XData = NaN; obj.InputSpectrumLine.YData = NaN;
                if obj.Backend=="legacy"
                    obj.OutputSpectrumLine.XData = NaN; obj.OutputSpectrumLine.YData = NaN;
                else
                    obj.SessionTable.Data = nativeSessionRows(obj.Config);
                    obj.SessionStateLabel.Text = 'Ожидание данных сеанса';
                end
                obj.Points.XData = NaN; obj.Points.YData = NaN;
                obj.HistoryLine.XData = NaN; obj.HistoryLine.YData = NaN;
                obj.SelectedPoint.XData = NaN; obj.SelectedPoint.YData = NaN;
                obj.Slider.Enable = 'off'; obj.SymbolMenu.Value = 0;
                obj.SymbolMenu.Items = cellstr(["Весь кадр";compose("Символ %d",(1:cfg.NumDataSymbols).')]);
                obj.SymbolMenu.ItemsData = 0:cfg.NumDataSymbols;
                obj.InputSpectrumLine.Parent.XLim = [-0.5 0.5]*cfg.SampleRateHz/1e3;
                if obj.Backend=="legacy"
                    obj.OutputSpectrumLine.Parent.XLim = [-0.5 0.5]*cfg.SampleRateHz/1e3;
                end
                title(obj.ConstellationAxes,'Ожидание кадра');
                obj.MetricsLabel.Text = 'Настройки применены. Нажмите Старт.';
            end
            rxDescription = string(cfg.Radio.RxGainSource);
            if rxDescription=="Manual", rxDescription = "Manual "+cfg.Radio.RxGainDb+" dB"; end
            obj.HeaderLabel.Text = sprintf( ...
                'OFDM LIVE / %s | FFT %d / активных %d / пилотов %d / CP %d\n%.3f GHz • OFDM %.3f / USB %.3f MS/s • TX %.2f dB • RX %s', ...
                upper(obj.Source)+" / "+upper(obj.Backend),cfg.Nfft,numel(cfg.ActiveCarriers), ...
                numel(cfg.PilotCarriers),cfg.CyclicPrefix,cfg.Radio.CenterFrequencyHz/1e9, ...
                cfg.SampleRateHz/1e6,cfg.SampleRateHz*sdr.plutoHostFactor(cfg.Radio)/1e6,cfg.Radio.TxGainDb,rxDescription);
            if streamRole(cfg)~="self", obj.HeaderLabel.Text = fddHeading(cfg); end
            center = findobj(obj.Figure,'Tag','CenterFrequencyMHz');
            center.Value = cfg.Radio.CenterFrequencyHz/1e6;
            label = sprintf('Смещение от %.6f MHz (kHz)',cfg.Radio.CenterFrequencyHz/1e6);
            xlabel(obj.InputSpectrumLine.Parent,label);
            if obj.Backend=="legacy", xlabel(obj.OutputSpectrumLine.Parent,label); end
            obj.StatusLabel.Text = 'Настройки применены • радио не запущено';
            applied = true;
        end

        function acceptBlock(obj,iq,meta)
            if ~obj.Running || ~isgraphics(obj.Figure)
                return;
            end
            if obj.AdaptiveEnabled
                [frames,reference] = obj.Link.accept(iq);
                if ~isempty(frames)
                    obj.Reference = reference;
                    obj.appendFrames(frames);
                end
                obj.LastLink = obj.Link.LastCycle;
            else
                decoded = sdr.ofdm.receive(iq,obj.Config);
                obj.appendFrames(decoded.Frames);
            end
            obj.UpdateCount = obj.UpdateCount+1;
            obj.OverflowReads = obj.OverflowReads+sum([meta.ReadLog.Overflow]);
            state = "LIVE";
            if obj.Paused
                state = "RX/TX работают • просмотр на паузе";
            end
            obj.StatusLabel.Text = sprintf( ...
                '%s • блок %d • RX RMS %.4f, peak %.4f • overflow/burst: %d чтений • %.1f s', ...
                state,meta.Block,meta.RMS,meta.Peak,obj.OverflowReads,meta.ElapsedSeconds);
            if obj.AdaptiveEnabled
                description = upper(obj.Source);
                if obj.Paused
                    description = description+" • просмотр на паузе";
                end
                obj.StatusLabel.Text = sprintf( ...
                    '%s • MCS %d • слот %s • циклов %d • ответ BPSK: %d • %.1f s', ...
                    description,obj.Link.CurrentMCS,obj.Link.Stage, ...
                    obj.Link.CompletedCycles,obj.LastLink.FeedbackAccepted,meta.ElapsedSeconds);
            end
            guiTimer = tic;
            obj.render(false);
            drawnow limitrate;
            obj.Profile.stop('GUIUpdate',guiTimer);
        end

        function output = runNativeWorker(obj,cfg)
            % A normal MATLAB process owns I/O and PHY; UI only reads snapshots.
            startupClock = tic;
            jobDirectory = tempname; mkdir(jobDirectory);
            paths = struct('Config',fullfile(jobDirectory,'config.mat'), ...
                'Control',fullfile(jobDirectory,'control.bin'), ...
                'Snapshot',fullfile(jobDirectory,'snapshot.mat'), ...
                'Result',fullfile(jobDirectory,'result.mat'), ...
                'Preview',fullfile(jobDirectory,'preview.mat'), ...
                'ViewerReady',fullfile(jobDirectory,'viewer-ready'), ...
                'HostEntered',fullfile(jobDirectory,'host-entered-native-0.mat'), ...
                'HostDone',fullfile(jobDirectory,'host-done-native-0.mat'));
            mappedSnapshot = isfield(cfg,'StreamPipelinedFeedback') && cfg.StreamPipelinedFeedback;
            snapshotReader = [];
            if mappedSnapshot
                paths.Snapshot = fullfile(jobDirectory,'snapshot.bin');
                snapshotReader = sdr.ofdm.ViewerSnapshot(paths.Snapshot,cfg,Create=true);
            end
            rateHz = obj.FrameRate;
            request = 1; received = 0; requestedStop = false;
            if isempty(obj.Worker), obj.Worker = sdr.ofdm.SessionProcess("native"); end
            worker = obj.Worker;
            control = sdr.ofdm.ViewerControl(paths.Control,Create=true);
            control.write(request,false);
            cleanup = onCleanup(@()finishNativeViewerProcess(worker,paths,jobDirectory,control,snapshotReader));
            cfg.StreamViewerHandshake = mappedSnapshot;
            readerPrimed = ~mappedSnapshot;
            readerPrimeSeconds = 0; firstSnapshotSeconds = NaN;
            save(paths.Config,'cfg','rateHz','-v7');
            obj.StatusLabel.Text = 'Подготовка процесса RX/PHY • радио ещё не запущено';
            drawnow;
            preparationSeconds = toc(startupClock);
            worker.submit(jobDirectory,@()control.requestStop());
            lastLoopEnd = toc(obj.Clock);
            while ~worker.finished()
                if ~readerPrimed
                    preview = sdr.ofdm.viewerMailbox("read",paths.Preview);
                    if ~isempty(preview)
                        primeClock = tic; snapshotReader.prime(preview.Diagnostics);
                        readerPrimeSeconds = toc(primeClock); readerPrimed = true;
                        fid = fopen(paths.ViewerReady,'w');
                        assert(fid>=0,'sdr:ofdm:ViewerReady','Cannot acknowledge viewer readiness.');
                        fclose(fid);
                    end
                end
                entered = toc(obj.Clock); outside = entered-lastLoopEnd;
                obj.NativeGUIService.MaxOutsideLoopSeconds = max(obj.NativeGUIService.MaxOutsideLoopSeconds,outside);
                if outside>0.2
                    obj.traceGUIStall("loop-entry",entered,received,outside,NaN, ...
                        struct('Metrics',struct(),'ReadCount',obj.UpdateCount));
                end
                loopTimer = tic; accounted = 0;
                mailboxTimer = tic;
                if mappedSnapshot
                    message = snapshotReader.read(received);
                else
                    message = sdr.ofdm.viewerMailbox("read",paths.Snapshot);
                end
                obj.Profile.stop('GUIMailboxRead',mailboxTimer);
                accounted = accounted+obj.recordGUIService('Mailbox',mailboxTimer);
                if ~isempty(message) && message.ID>received
                    if ~isfinite(firstSnapshotSeconds), firstSnapshotSeconds = toc(startupClock); end
                    received = message.ID;
                    arrival = toc(obj.Clock);
                    if isfinite(obj.LastSnapshotArrivalSeconds)
                        gap = arrival-obj.LastSnapshotArrivalSeconds;
                        sourceGap = message.Snapshot.ElapsedSeconds-obj.LastSnapshotSourceSeconds;
                        obj.NativeGUIService.MaxReceiptGapSeconds = max(obj.NativeGUIService.MaxReceiptGapSeconds,gap);
                        obj.NativeGUIService.MaxSourceGapSeconds = max(obj.NativeGUIService.MaxSourceGapSeconds,sourceGap);
                        if gap>0.2, obj.traceGUIStall("snapshot",arrival,received,gap,sourceGap,message.Snapshot); end
                    end
                    obj.LastSnapshotArrivalSeconds = arrival;
                    obj.LastSnapshotSourceSeconds = message.Snapshot.ElapsedSeconds;
                    obj.NativeGUIService.SnapshotMessages = obj.NativeGUIService.SnapshotMessages+1;
                    % Ask for the next snapshot before rendering this one.
                    % Radio/PHY may prepare it while the UI processes graphics.
                    if ~requestedStop
                        controlTimer = tic;
                        request = request+1; requestedStop = wantsStop();
                        control.write(request,requestedStop);
                        accounted = accounted+obj.recordGUIService('Control',controlTimer);
                    end
                    if ~wantsStop()
                        guiTimer = tic; obj.acceptNative(message.Snapshot);
                        obj.Profile.stop('GUIProcessUpdate',guiTimer);
                        accounted = accounted+obj.recordGUIService('Process',guiTimer);
                    end
                end
                outerDrawTimer = tic;
                drawnow limitrate;
                accounted = accounted+obj.recordGUIService('OuterDrawnow',outerDrawTimer);
                if wantsStop() && ~requestedStop
                    requestedStop = true;
                    control.requestStop();
                end
                pauseTimer = tic; pause(0.02);
                accounted = accounted+obj.recordGUIService('Pause',pauseTimer);
                elapsed = toc(loopTimer);
                obj.NativeGUIService.LoopIterations = obj.NativeGUIService.LoopIterations+1;
                obj.NativeGUIService.MaxLoopSeconds = max(obj.NativeGUIService.MaxLoopSeconds,elapsed);
                obj.NativeGUIService.MaxUnattributedSeconds = max(obj.NativeGUIService.MaxUnattributedSeconds,max(0,elapsed-accounted));
                lastLoopEnd = toc(obj.Clock);
            end
            worker.check();
            result = sdr.ofdm.viewerMailbox("read",paths.Result);
            assert(~isempty(result),'sdr:ofdm:ViewerWorker','MATLAB radio session ended without a result.');
            assert(strlength(result.Error)==0,'sdr:ofdm:ViewerWorker','%s',result.Error);
            output = result.output;
            output.ViewerStartup = worker.statistics();
            output.ViewerStartup.PreparationSeconds = preparationSeconds;
            output.ViewerStartup.ReaderPrimeSeconds = readerPrimeSeconds;
            output.ViewerStartup.FullWarmupsInGUI = 0;
            output.ViewerStartup.FirstSnapshotSeconds = firstSnapshotSeconds;
            clear cleanup;
            if ~isgraphics(obj.Figure) && obj.OwnWorker, worker.close(); end
            function stopped = wantsStop()
                stopped = ~isvalid(obj) || ~obj.Running || ~isgraphics(obj.Figure);
            end

        end

        function acceptNative(obj,snapshot,trackCadence)
            if nargin<3, trackCadence = true; end
            if ~isvalid(obj) || ~obj.Running || ~isgraphics(obj.Figure), return; end
            for k = 1:numel(snapshot.Diagnostics)
                item = snapshot.Diagnostics(k);
                if item.Sequence<=obj.LastNativeSequence, continue; end
                frame = item.Frame;
                orders = [2 4 16 64 256 1024];
                reference = struct('Bits',frame.Bits,'Symbols', ...
                    reshape(sdr.ofdm.modulatePayload(frame.Bits,orders(item.MCS+1),obj.Config),size(frame.Symbols)), ...
                    'MCS',item.MCS,'DecisionDirected',true);
                reference.Calibrating = isfield(item,'Calibrating') && item.Calibrating;
                obj.appendFrames(frame,reference);
                obj.LastNativeSequence = item.Sequence;
            end
            obj.UpdateCount = snapshot.ReadCount;
            obj.Delivery = snapshot.Metrics; obj.LastLink = snapshot.Link;
            decodedFrames = snapshot.Metrics.DeliveredFrames;
            if isfield(snapshot.Metrics,'DecodedFrames'), decodedFrames = snapshot.Metrics.DecodedFrames; end
            obj.ViewerSkippedFrames = max(0,decodedFrames-obj.FrameCount);
            if ~trackCadence || obj.Paused || toc(obj.Clock)-obj.LastNativeStatisticsSeconds>=0.2
                statisticsTimer = tic;
                obj.updateNativeStatistics(snapshot);
                obj.Profile.stop('GUIStatistics',statisticsTimer);
                obj.LastNativeStatisticsSeconds = toc(obj.Clock);
            end
            obj.StatusLabel.Text = 'NATIVE • сеанс работает';
            if isfield(snapshot.Metrics,'LastDecodedDataAgeSeconds') && ...
                    streamRole(obj.Config)=="receiver" && ...
                    snapshot.Metrics.LastDecodedDataAgeSeconds>0.3
                obj.StatusLabel.Text = sprintf('NATIVE • RX/TX работают • новых DATA нет %.2f с', ...
                    snapshot.Metrics.LastDecodedDataAgeSeconds);
            elseif isfield(snapshot.Metrics,'FeedbackPendingSeconds') && ...
                    streamRole(obj.Config)=="sender" && snapshot.Metrics.FeedbackPending
                if isfield(obj.Config,'StreamPipelinedFeedback') && obj.Config.StreamPipelinedFeedback
                    obj.StatusLabel.Text = sprintf('NATIVE • DATA идут независимо от ACK • возраст ответа %.2f с', ...
                        snapshot.Metrics.FeedbackPendingSeconds);
                else
                    obj.StatusLabel.Text = sprintf('NATIVE • ожидается обратная связь %.2f с', ...
                        snapshot.Metrics.FeedbackPendingSeconds);
                end
            end
            if obj.Paused
                obj.StatusLabel.Text = 'NATIVE • RX/TX работают, просмотр на паузе';
            end
            if obj.FrameCount~=obj.LastNativeRenderedCount && ~obj.Paused
                previousRenderCount = obj.RenderCount;
                renderTimer = tic;
                obj.render(false);
                obj.Profile.stop('GUIRender',renderTimer);
                if obj.RenderCount>previousRenderCount
                    elapsed = toc(obj.Clock);
                    if trackCadence && isfinite(obj.LastNativeRenderSeconds)
                        renderGap = elapsed-obj.LastNativeRenderSeconds;
                        obj.NativeRenderGapCount = obj.NativeRenderGapCount+1;
                        obj.MaxNativeRenderGapSeconds = max(obj.MaxNativeRenderGapSeconds, ...
                            renderGap);
                        if renderGap>0.2, obj.traceGUIStall("render",elapsed,snapshot.Link.Sequence,renderGap,NaN,snapshot); end
                    end
                    if trackCadence, obj.LastNativeRenderSeconds = elapsed; end
                    obj.LastNativeRenderedCount = obj.FrameCount;
                end
            end
            drawTimer = tic;
            drawnow limitrate;
            obj.Profile.stop('GUIDrawnow',drawTimer);
        end

        function elapsed = recordGUIService(obj,name,clock)
            elapsed = toc(clock); field = ['Max' name 'Seconds'];
            obj.NativeGUIService.(field) = max(obj.NativeGUIService.(field),elapsed);
        end

        function traceGUIStall(obj,kind,elapsed,id,gap,sourceGap,snapshot)
            age = NaN;
            if isfield(snapshot.Metrics,'LastDecodedDataAgeSeconds'), age = snapshot.Metrics.LastDecodedDataAgeSeconds; end
            item = struct('Kind',kind,'ElapsedSeconds',elapsed,'ID',id,'GapSeconds',gap, ...
                'SourceGapSeconds',sourceGap,'DataAgeSeconds',age,'ReadCount',snapshot.ReadCount);
            if isempty(obj.NativeGUITrace), obj.NativeGUITrace = item;
            elseif numel(obj.NativeGUITrace)<256, obj.NativeGUITrace(end+1) = item;
            else
                obj.NativeGUIService.TraceOmittedCount = obj.NativeGUIService.TraceOmittedCount+1;
                [minimum,index] = min([obj.NativeGUITrace.GapSeconds]);
                if gap>minimum, obj.NativeGUITrace(index) = item; end
            end
        end

        function updateNativeStatistics(obj,snapshot)
            h = snapshot.Hardware;
            overflow = "н/д"; underflow = "н/д";
            if h.HardwareOverflowAvailable, overflow = string(h.RxOverflowIntervals); end
            if h.HardwareUnderflowAvailable, underflow = string(h.TxUnderflowIntervals); end
            payloadFrames = snapshot.Metrics.DeliveredFrames;
            if isfield(snapshot.Metrics,'PayloadDeliveredFrames'), payloadFrames = snapshot.Metrics.PayloadDeliveredFrames; end
            data = nativeSessionRows(obj.Config);
            data{1,2} = char(upper(obj.Source)); data{1,4} = sprintf('%.1f',snapshot.ElapsedSeconds);
            data{2,2} = sprintf('%d',snapshot.Link.MCS); data{2,4} = char(snapshot.Link.Stage);
            data{3,2} = sprintf('%d',payloadFrames); data{3,4} = sprintf('%d',snapshot.Metrics.FeedbackAccepted);
            role = streamRole(obj.Config);
            if role=="sender"
                data{1,2} = 'FDD DATA TX';
                data{3,1} = 'DATA ACK удалённо'; data{3,3} = 'FB принято';
                title(obj.ConstellationAxes,'DATA декодируется удалённым приёмником');
                obj.MetricsLabel.Text = sprintf( ...
                    'FDD sender • DATA подтверждено ACK: %d • FB принято: %d • созвездие DATA доступно в окне receiver', ...
                    payloadFrames,snapshot.Metrics.FeedbackAccepted);
            elseif role=="receiver"
                data{1,2} = 'FDD DATA RX';
                data{2,1} = 'RX DATA MCS';
                data{3,1} = 'DATA CRC OK (RX)'; data{3,3} = 'FB отправлено';
                data{3,4} = 'н/д';
                if isfield(snapshot.Metrics,'FeedbackSent')
                    data{3,4} = sprintf('%d',snapshot.Metrics.FeedbackSent);
                end
            end
            data{4,2} = sprintf('%d',snapshot.Metrics.CRCFailures); data{4,4} = sprintf('%d',h.RxDroppedBlocks);
            data{5,2} = char(overflow); data{5,4} = char(underflow);
            if isfield(snapshot.Metrics,'PeakLimitedPackets')
                data{6,2} = sprintf('%d',snapshot.Metrics.PeakLimitedPackets);
            end
            data{6,4} = char(obj.Config.Radio.Normalization);
            state = 'Ручной уровень TX';
            if role~="self"
                state = sprintf('FDD %s • RMS %.3f • TX %.3f / RX %.3f MHz', ...
                    upper(role),obj.Config.Radio.RMSAmplitude, ...
                    obj.Config.Radio.TxFrequencyHz/1e6,obj.Config.Radio.RxFrequencyHz/1e6);
                data{7,1} = 'Ручной TX RMS';
                data{7,2} = sprintf('%.3f',obj.Config.Radio.RMSAmplitude);
                if isfield(h,'Model'), state = string(state)+" • "+string(h.Model); end
            end
            if isfield(snapshot.Metrics,'AutoTXLevel') && snapshot.Metrics.AutoTXLevel.Enabled
                level = snapshot.Metrics.AutoTXLevel;
                data{7,2} = sprintf('%.3f',level.RMSAmplitude);
                if isfinite(level.MeasuredRxRMSAmplitude), data{7,4} = sprintf('%.3f',level.MeasuredRxRMSAmplitude); end
                state = "AUTO TX • "+autoLevelDescription(level.State);
            end
            obj.SessionTable.Data = data;
            obj.SessionStateLabel.Text = state;
            if obj.Paused
                obj.SessionStateLabel.Text = string(state)+' • просмотр на паузе';
            end
        end

        function runSimulation(obj)
            while obj.Running && isgraphics(obj.Figure) && toc(obj.Clock)<obj.MaxSeconds
                cfg = obj.Config;
                waveform = sdr.ofdm.transmit(cfg);
                if obj.AdaptiveEnabled
                    if obj.Link.Finished
                        break;
                    end
                    waveform = obj.Link.getWaveform();
                    p = cfg.Adaptive;
                    index = mod(obj.Link.Sequence,numel(p.ForwardSNRdB))+1;
                    cfg.Simulation.SNRdB = p.ForwardSNRdB(index);
                    if obj.Link.Stage=="feedback"
                        index = mod(obj.Link.Sequence,numel(p.ReverseSNRdB))+1;
                        cfg.Simulation.SNRdB = p.ReverseSNRdB(index);
                    end
                end
                cfg.Seed = mod(cfg.Seed+3*obj.UpdateCount,2^32);
                cfg.Simulation.NumFrames = max(3,ceil(obj.BlockSamples/numel(waveform)));
                iq = sdr.ofdm.impair(waveform,cfg);
                if obj.AdaptiveEnabled && obj.Link.Stage=="feedback" && ...
                        ismember(obj.Link.Sequence+1,obj.Config.Adaptive.DropFeedbackCycles)
                    iq(:) = 0;
                end
                meta = struct('Block',obj.UpdateCount+1,'ElapsedSeconds',toc(obj.Clock), ...
                    'ReadLog',struct('Overflow',false), ...
                    'RMS',sqrt(mean(abs(iq).^2)),'Peak',max(abs(iq)));
                obj.acceptBlock(iq,meta);
                drawnow;
                pause(1/obj.FrameRate);
            end
            obj.LastHardware = struct('HardwareUsed',false,'TxStopped',true, ...
                'AcceptedBlocks',obj.UpdateCount);
        end

        function appendFrames(obj,frames,receivedReference)
            if isempty(frames)
                return;
            end
            template = struct('ID',0,'Symbols',[],'EVMPercent',0,'BER',0, ...
                'ReferenceSymbols',[],'ComparedBits',0,'ModulationOrder',4,'MCS',NaN, ...
                'BitErrors',0,'CFOHz',0,'TrainingSNRdB',NaN,'SmoothedSNRdB',NaN, ...
                'IQCalibrationStatus',"нет данных", ...
                'InputPSD',[],'EqualizedCarriers',[]);
            template.Calibrating = false;
            records = repmat(template,1,numel(frames));
            for k = 1:numel(frames)
                frame = frames(k);
                reference = obj.Reference;
                if nargin>=3, reference = receivedReference; end
                errors = NaN; ber = NaN; compared = 0;
                if ~isfield(reference,'DecisionDirected')
                    errors = nnz(frame.Bits~=reference.Bits);
                    compared = numel(reference.Bits); ber = errors/compared;
                end
                snrDb = NaN;
                if isfield(frame,'TrainingSNRdB')
                    snrDb = frame.TrainingSNRdB;
                end
                if isfield(frame,'SmoothedSNRdB')
                    smoothedSNRdB = frame.SmoothedSNRdB;
                else
                    elapsedSeconds = toc(obj.Clock);
                    if obj.Source=="replay"
                        elapsedSeconds = (obj.FrameCount+k-1)/obj.FrameRate;
                    end
                    smoothedSNRdB = obj.SNRSmoother.update(snrDb,elapsedSeconds);
                end
                iqStatus = "нет данных";
                if isfield(frame,'IQTrainingState')
                    iqStatus = frame.IQTrainingState;
                    if frame.IQTrainingState=="accepted"
                        iqStatus = sprintf('согласована (%d/%d копий)', ...
                            nnz(frame.IQTrainingCopiesUsed),numel(frame.IQTrainingCopiesUsed));
                    elseif startsWith(frame.IQTrainingState,"fallback")
                        iqStatus = "не подтверждена; обычная EQ";
                    elseif frame.IQTrainingState=="single"
                        iqStatus = "одиночное обучение";
                    elseif frame.IQTrainingState=="unchecked"
                        iqStatus = "проверка отключена";
                    elseif frame.IQTrainingState=="off"
                        iqStatus = "выключена";
                    end
                end
                records(k) = struct('ID',obj.FrameCount+k,'Symbols',frame.Symbols, ...
                    'ReferenceSymbols',reference.Symbols,'ComparedBits',compared, ...
                    'ModulationOrder',2^(numel(reference.Bits)/numel(reference.Symbols)), ...
                    'MCS',referenceMCS(reference), ...
                    'EVMPercent',100*sqrt(mean(abs(frame.Symbols-reference.Symbols).^2,'all')), ...
                    'BER',ber,'BitErrors',errors, ...
                    'CFOHz',frame.CFOHz,'TrainingSNRdB',snrDb,'SmoothedSNRdB',smoothedSNRdB, ...
                    'Calibrating',isfield(reference,'Calibrating') && reference.Calibrating, ...
                    'IQCalibrationStatus',string(iqStatus), ...
                    'InputPSD',frame.InputPSD,'EqualizedCarriers',frame.EqualizedCarriers);
            end
            obj.FrameCount = obj.FrameCount+numel(frames);
            obj.History = [obj.History,records];
            if numel(obj.History)>obj.HistoryLimit
                obj.History = obj.History(end-obj.HistoryLimit+1:end);
            end
            if ~obj.Paused
                obj.SelectedIndex = numel(obj.History);
            end
        end

        function frames = viewFrames(obj)
            if obj.Paused
                frames = obj.FrozenHistory;
            else
                frames = obj.History;
            end
        end

        function render(obj,force)
            if ~isgraphics(obj.Figure)
                return;
            end
            frames = obj.viewFrames();
            if isempty(frames)
                return;
            end
            if ~force && toc(obj.Clock)-obj.LastRenderSeconds<1/obj.FrameRate
                return;
            end
            if ~isempty(obj.Clock)
                obj.LastRenderSeconds = toc(obj.Clock);
            end
            obj.RenderCount = obj.RenderCount+1;
            obj.SelectedIndex = max(1,min(numel(frames),obj.SelectedIndex));
            frame = frames(obj.SelectedIndex);
            symbols = frame.Symbols;
            symbol = obj.SymbolMenu.Value;
            inputPower = frame.InputPSD;
            outputPower = abs(frame.EqualizedCarriers).^2/obj.Config.SampleRateHz;
            description = "весь кадр";
            if symbol>0
                symbols = symbols(:,symbol);
                inputPower = inputPower(:,symbol);
                outputPower = outputPower(:,symbol);
                description = "символ "+symbol;
            end
            obj.Points.XData = real(symbols(:));
            obj.Points.YData = imag(symbols(:));
            ideal = sdr.ofdm.constellation(frame.ModulationOrder);
            obj.IdealPoints.XData = real(ideal);
            obj.IdealPoints.YData = imag(ideal);
            limit = max(1.15,1.05*max(abs([real(symbols(:));imag(symbols(:))])));
            xlim(obj.ConstellationAxes,[-limit limit]);
            ylim(obj.ConstellationAxes,[-limit limit]);
            rateLabel = "M="+frame.ModulationOrder;
            if isfinite(frame.MCS)
                rateLabel = "MCS "+frame.MCS+" / "+rateLabel;
            end
            if frame.Calibrating, rateLabel = "Калибровка / "+rateLabel; end
            title(obj.ConstellationAxes,sprintf('Кадр #%d • %s • %s • SNR по LTF (сглаж.) %.1f дБ', ...
                frame.ID,rateLabel,description,frame.SmoothedSNRdB));
            obj.InputSpectrumLine.XData = (-obj.Config.Nfft/2:obj.Config.Nfft/2-1) ...
                /obj.Config.Nfft*obj.Config.SampleRateHz/1e3;
            obj.InputSpectrumLine.YData = 10*log10(max(mean(inputPower,2),realmin));
            if obj.Backend=="legacy"
                frequency = (-obj.Config.Nfft/2:obj.Config.Nfft/2-1).' ...
                    /obj.Config.Nfft*obj.Config.SampleRateHz/1e3;
                displayedPower = NaN(obj.Config.Nfft,1);
                bins = obj.Config.ActiveCarriers+obj.Config.Nfft/2+1;
                displayedPower(bins) = 10*log10(max(mean(outputPower,2),realmin));
                obj.OutputSpectrumLine.XData = frequency;
                obj.OutputSpectrumLine.YData = displayedPower;
            end
            obj.HistoryLine.XData = [frames.ID];
            obj.HistoryLine.YData = [frames.SmoothedSNRdB];
            obj.SelectedPoint.XData = frame.ID;
            obj.SelectedPoint.YData = frame.SmoothedSNRdB;
            obj.Slider.Value = 1;
            obj.Slider.Limits = [1,max(2,numel(frames))];
            obj.Slider.Value = obj.SelectedIndex;
            obj.Slider.Enable = 'off';
            if numel(frames)>1
                obj.Slider.Enable = 'on';
            end
            mode = "ИСТОРИЯ";
            if obj.Running
                mode = upper(obj.Source);
            end
            if obj.Paused
                mode = "ПАУЗА ПРОСМОТРА";
            end
            obj.MetricsLabel.Text = sprintf( ...
                '%s  |  кадр #%d (%d/%d)\nSNR по LTF (сглаж.) %.1f дБ   BER %.3g (%d/%d)   CFO %.1f Hz\nI/Q-калибровка: %s', ...
                mode,frame.ID,obj.SelectedIndex,numel(frames),frame.SmoothedSNRdB,frame.BER, ...
                frame.BitErrors,frame.ComparedBits,frame.CFOHz, ...
                frame.IQCalibrationStatus);
            if obj.Backend=="native"
                obj.MetricsLabel.Text = sprintf( ...
                    '%s | кадр #%d (%d/%d)\nSNR по LTF (сглаж.) %.1f дБ • BER недоступен • CFO %.1f Hz\nI/Q-калибровка: %s', ...
                    mode,frame.ID,obj.SelectedIndex,numel(frames),frame.SmoothedSNRdB, ...
                    frame.CFOHz,frame.IQCalibrationStatus);
            end
        end

        function finish(obj)
            if ~isvalid(obj)
                return;
            end
            obj.Running = false;
            if ~isempty(obj.Profile)
                if obj.Backend=="legacy", obj.LastPerformance = obj.Profile.snapshot(); end
                elapsed = toc(obj.Clock);
                if obj.AdaptiveEnabled && obj.Backend=="legacy"
                    obj.Delivery = struct('AttemptedFrames',obj.Link.AttemptedFrames, ...
                        'DeliveredFrames',obj.Link.DeliveredFrames, ...
                        'DeliveredPayloadBits',obj.Link.DeliveredBits, ...
                        'CompletedCycles',obj.Link.CompletedCycles, ...
                        'PendingStage',obj.Link.Stage, ...
                        'PendingSequence',obj.Link.Sequence, ...
                        'FailedOrLostFrames',obj.Link.AttemptedFrames-obj.Link.DeliveredFrames, ...
                        'PER',1-obj.Link.DeliveredFrames/max(1,obj.Link.AttemptedFrames), ...
                        'ElapsedSeconds',elapsed, ...
                        'GoodputBitsPerSecond',obj.Link.DeliveredBits/elapsed);
                end
            end
            if isgraphics(obj.Figure)
                obj.Settings.lock(obj.Source=="replay");
                obj.StartButton.Enable = 'on';
                obj.settingsChanged(obj.Settings.Report);
                obj.StopButton.Enable = 'off';
                if strlength(obj.LastError)>0
                    obj.StatusLabel.Text = "Ошибка сеанса: "+obj.LastError;
                else
                    radioState = "TX остановлен";
                    if obj.Source~="pluto"
                        radioState = upper(obj.Source)+": радио не использовалось";
                    end
                    obj.StatusLabel.Text = sprintf( ...
                        'Сеанс остановлен • %d кадров, %d блоков • %s • история доступна', ...
                        obj.FrameCount,obj.UpdateCount,radioState);
                    if streamRole(obj.Config)=="sender" && isfield(obj.Delivery,'FeedbackAccepted')
                        obj.StatusLabel.Text = sprintf('FDD sender остановлен • FB принято %d • %s', ...
                            obj.Delivery.FeedbackAccepted,radioState);
                    end
                end
                obj.render(true);
                drawnow;
            end
        end
    end
end

function gridOn(ax)
ax.XGrid = 'on';
ax.YGrid = 'on';
end

function rows = nativeSessionRows(cfg)
rows = {'Источник','—','Время, с','—'; ...
    'TX MCS','—','Слот','—'; ...
    'DATA CRC OK','—','BPSK ответы','—'; ...
    'CRC fail','—','RX drops','—'; ...
    'RX ovf','н/д','TX uf','н/д'; ...
    'Пик ограничил, пак.','—','Нормировка TX','—'; ...
    'AUTO TX RMS','—','RX RMS','—'};
if nargin<1 || streamRole(cfg)=="self", return; end
role = streamRole(cfg);
rows{1,2} = char("FDD "+upper(role));
rows{7,1} = 'Ручной TX RMS'; rows{7,2} = sprintf('%.3f',cfg.Radio.RMSAmplitude);
if role=="sender"
    rows{3,1} = 'DATA ACK удалённо'; rows{3,3} = 'FB принято';
else
    rows{2,1} = 'RX DATA MCS';
    rows{3,1} = 'DATA CRC OK (RX)'; rows{3,3} = 'FB отправлено';
end
end

function label = autoLevelDescription(state)
switch string(state)
    case "calibrating", label = "калибровка перед передачей";
    case "fixed", label = "нормировка зафиксирована";
    case "calibration-failed", label = "нет пригодной точки калибровки";
    case {"searching","acquiring","adjusting"}, label = "подбор уровня";
    case "tracking", label = "слежение";
    case {"tx-limit","digital-limit"}, label = "предел TX";
    case "rx-peak-backoff", label = "снижение по пикам RX";
    case "no-lock", label = "нет синхронизации";
    case "minimum-level", label = "минимальный уровень";
    case "rx-agc", label = "уровень RX задаёт АРУ";
    case "adaptive-hold", label = "АРУ: выдержка уровня";
    case "adaptive-probe", label = "АРУ: проба уровня";
    case "adaptive-limit", label = "АРУ: предел TX";
    otherwise, label = "ожидание";
end
end

function mcs = referenceMCS(reference)
mcs = NaN;
if isfield(reference,'MCS')
    mcs = reference.MCS;
end
end

function finishNativeViewerProcess(worker,paths,jobDirectory,control,snapshotReader)
if ~worker.finished()
    control.requestStop();
    while ~worker.finished(), drawnow; pause(0.05); end
end
worker.release();
control.close();
if ~isempty(snapshotReader), snapshotReader.close(); end
names = fieldnames(paths);
for k = 1:numel(names)
    file = paths.(names{k});
    if isfile(file), delete(file); end
    staged = string(file)+".writing.mat";
    if isfile(staged), delete(staged); end
end
if isfolder(jobDirectory), rmdir(jobDirectory); end % Only this own empty dir.
end

function role = streamRole(cfg)
role = "self";
if isfield(cfg,'StreamRole'), role = string(cfg.StreamRole); end
end

function yes = managedPair(cfg)
yes = isfield(cfg,'StreamReadyFile') && isfield(cfg,'StreamStartFile');
end

function service = emptyGUIService()
service = struct('LoopIterations',0,'SnapshotMessages',0,'MaxLoopSeconds',0, ...
    'TraceOmittedCount',0, ...
    'MaxMailboxSeconds',0,'MaxControlSeconds',0,'MaxProcessSeconds',0, ...
    'MaxOuterDrawnowSeconds',0,'MaxPauseSeconds',0,'MaxUnattributedSeconds',0, ...
    'MaxOutsideLoopSeconds',0, ...
    'MaxReceiptGapSeconds',0,'MaxSourceGapSeconds',0);
end

function text = fddHeading(cfg)
role = streamRole(cfg);
traffic = "DATA TX / BPSK FB RX";
if role=="receiver", traffic = "DATA RX / BPSK FB TX"; end
text = sprintf('OFDM FDD / %s / %s\nTX %.3f MHz / RX %.3f MHz • FFT %d • Fs %.3f MS/s • %s', ...
    upper(role),string(cfg.Radio.RadioID),cfg.Radio.TxFrequencyHz/1e6, ...
    cfg.Radio.RxFrequencyHz/1e6,cfg.Nfft,cfg.SampleRateHz/1e6,traffic);
end
