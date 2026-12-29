classdef FDDSettingsPanel < handle
    %FDDSETTINGSPANEL Atomic two-endpoint draft editor, without radio side effects.
    properties (SetAccess=private)
        Inputs = struct()
        Shared
        Report = struct('Valid',false,'Errors',strings(0,1),'Warnings',strings(0,1))
    end
    properties (Access=private)
        BasePair
        Changed
        Locked = false
        ScanButton
        SwapButton
        ScanStatus = ""
    end
    methods
        function obj = FDDSettingsPanel(parent,pair,changed)
            obj.BasePair = pair; obj.Changed = changed;
            hostGrid = uigridlayout(parent,[1 1]); hostGrid.Padding = [0 0 0 0];
            tabs = uitabgroup(hostGrid,'Tag','FDDSettingsTabs');
            radioTab = uitab(tabs,'Title','Устройства и радиоканал');
            ofdmTab = uitab(tabs,'Title','Общие параметры OFDM');
            grid = uigridlayout(radioTab,[2 3]);
            grid.RowHeight = {'1x',45}; grid.ColumnWidth = {'1x','1x','1x'};
            roles = ["Sender","Receiver"];
            titles = ["Узел A · DATA TX / FEEDBACK RX", ...
                "Узел B · DATA RX / FEEDBACK TX"];
            for k = 1:2
                role = roles(k); cfg = pair.(role);
                panel = uipanel(grid,'Title',titles(k),'FontWeight','bold');
                panel.Layout.Row = 1; panel.Layout.Column = k;
                fields = uigridlayout(panel,[11 2]);
                fields.RowHeight = [repmat({38},1,10),{'1x'}]; fields.ColumnWidth = {'1x',155};
                obj.add(fields,1,role,'RadioID','Устройство / serial',string(cfg.Radio.RadioID));
                obj.add(fields,3,role,'Connection','Подключение',string(cfg.Radio.Connection),["antennas","cable"]);
                obj.add(fields,4,role,'TxGainDb','TX gain, dB',cfg.Radio.TxGainDb);
                obj.add(fields,5,role,'RxGainSource','Усиление RX',string(cfg.Radio.RxGainSource), ...
                    ["Manual","AGC Slow Attack","AGC Fast Attack"]);
                obj.add(fields,6,role,'RxGainDb','RX manual gain, dB',cfg.Radio.RxGainDb);
                obj.add(fields,7,role,'Normalization','Нормировка TX',string(cfg.Radio.Normalization),["rms","peak"]);
                obj.add(fields,8,role,'RMSAmplitude','RMS TX',cfg.Radio.RMSAmplitude);
                obj.add(fields,9,role,'PeakAmplitude','Потолок пика TX',cfg.Radio.PeakAmplitude);
                note = uilabel(fields,'WordWrap','on','Text', ...
                    'Serial можно ввести вручную или выбрать после поиска. TX gain — настройка, не мощность в dBm. Кабельные ограничения проверяются при применении.');
                note.Layout.Row = [10 11]; note.Layout.Column = [1 2];
            end
            panel = uipanel(grid,'Title','Частоты и обмен','FontWeight','bold');
            panel.Layout.Row = 1; panel.Layout.Column = 3;
            fields = uigridlayout(panel,[9 2]); fields.ColumnWidth = {'1x',125};
            fields.RowHeight = [repmat({38},1,7),{65},{'1x'}];
            obj.add(fields,1,"Link",'DataFrequencyHz','DATA, MHz',pair.Sender.Radio.TxFrequencyHz/1e6);
            obj.add(fields,2,"Link",'FeedbackFrequencyHz','FEEDBACK, MHz',pair.Sender.Radio.RxFrequencyHz/1e6);
            obj.add(fields,3,"Link",'Seconds','Длительность, s',pair.Seconds);
            obj.add(fields,4,"Link",'DataIntervalSeconds','Интервал DATA, s',pair.Sender.StreamDataIntervalSeconds);
            obj.add(fields,5,"Link",'FeedbackTimeoutSeconds','Timeout ответа, s',pair.Sender.StreamFeedbackTimeoutSeconds);
            tau = 0.5;
            if isfield(pair.Receiver,'Adaptive') && isfield(pair.Receiver.Adaptive,'SNRSmoothingSeconds')
                tau = pair.Receiver.Adaptive.SNRSmoothingSeconds;
            end
            obj.add(fields,6,"Link",'SNRSmoothingSeconds','Сглаживание SNR, s',tau);
            note = uilabel(fields,'WordWrap','on','Text', ...
                'DATA: A TX → B RX; FEEDBACK: B TX → A RX. Частоты и OFDM согласуются автоматически. Настройки применяются только к следующему сеансу.');
            note.Layout.Row = [7 9]; note.Layout.Column = [1 2];
            obj.ScanButton = uibutton(grid,'Text','Найти USB-устройства','Tag','FDDDiscover', ...
                'ButtonPushedFcn',@(~,~)obj.discover()); obj.ScanButton.Layout.Row = 2;
            obj.SwapButton = uibutton(grid,'Text','Поменять устройства A ↔ B','Tag','FDDSwapDevices', ...
                'ButtonPushedFcn',@(~,~)obj.swapDevices()); obj.SwapButton.Layout.Row = 2;
            obj.SwapButton.Tooltip = 'Меняются только serial устройств; роли, частоты и усиления сохраняются.';
            note = uilabel(grid,'Text','Поиск не запускает TX/RX.','WordWrap','on'); note.Layout.Row = 2;
            obj.Shared = sdr.ofdm.SettingsPanel(ofdmTab,pair.Sender,"native",@()[],@()[], ...
                @(~)obj.refresh(),Scope="ofdm",PairEditor=true);
            obj.refresh();
        end
        function [pair,report] = draft(obj)
            pair = obj.BasePair;
            [shared,report] = obj.Shared.draft();
            fields = {'Nfft','CyclicPrefix','NumDataSymbols','LongPrefix','GuardSamples', ...
                'TimingBackoff','ShortRepeats','ShortPeriod','SampleRateHz','IQCalibration', ...
                'CompensateIQ','ActiveCarriers','PilotCarriers'};
            errors = report.Errors; warnings = report.Warnings;
            for role = ["Sender","Receiver"]
                cfg = pair.(role);
                for k = 1:numel(fields), cfg.(fields{k}) = shared.(fields{k}); end
                for name = ["OversamplingFactor","RateConversion","RFBandwidthHz","SampleRateHz"]
                    cfg.Radio.(name) = shared.Radio.(name);
                end
                cfg.StreamBlockSamples = shared.StreamBlockSamples;
                changes = struct(); names = fieldnames(obj.Inputs.(role));
                for k = 1:numel(names)
                    value = obj.Inputs.(role).(names{k}).Value;
                    if ischar(value), value = string(value); end
                    changes.(names{k}) = value;
                end
                serial = strtrim(string(changes.RadioID));
                if ~startsWith(serial,"sn:"), serial = "sn:"+serial; end
                changes.RadioID = serial;
                [cfg,nodeReport] = sdr.ofdm.configure(cfg,changes,Backend="native",Automatic=true);
                errors = [errors; role+": "+nodeReport.Errors(:)]; %#ok<AGROW> Two endpoints only.
                warnings = [warnings; role+": "+nodeReport.Warnings(:)]; %#ok<AGROW>
                if isfield(cfg.Radio,'NativeURI'), cfg.Radio = rmfield(cfg.Radio,'NativeURI'); end
                cfg.StreamSeconds = obj.Inputs.Link.Seconds.Value;
                cfg.StreamDataIntervalSeconds = obj.Inputs.Link.DataIntervalSeconds.Value;
                cfg.StreamFeedbackTimeoutSeconds = obj.Inputs.Link.FeedbackTimeoutSeconds.Value;
                if ~isfield(cfg,'Adaptive')
                    defaults = sdr.ofdm.adaptiveConfig(); cfg.Adaptive = defaults.Adaptive;
                end
                cfg.Adaptive.SNRSmoothingSeconds = obj.Inputs.Link.SNRSmoothingSeconds.Value;
                pair.(role) = cfg;
            end
            dataHz = obj.Inputs.Link.DataFrequencyHz.Value*1e6;
            feedbackHz = obj.Inputs.Link.FeedbackFrequencyHz.Value*1e6;
            pair.Sender.Radio.TxFrequencyHz = dataHz; pair.Receiver.Radio.RxFrequencyHz = dataHz;
            pair.Receiver.Radio.TxFrequencyHz = feedbackHz; pair.Sender.Radio.RxFrequencyHz = feedbackHz;
            pair.Sender.Radio.CenterFrequencyHz = feedbackHz; pair.Receiver.Radio.CenterFrequencyHz = dataHz;
            pair.Seconds = obj.Inputs.Link.Seconds.Value;
            try
                sdr.ofdm.validateFDDPair(pair);
            catch exception
                errors(end+1,1) = string(exception.message);
            end
            report.Errors = unique(errors,'stable'); report.Warnings = unique(warnings,'stable');
            report.Valid = isempty(report.Errors);
        end
        function setDraft(obj,changes)
            assert(~obj.Locked,'sdr:ofdm:SettingsLocked','Stop both sessions before changing settings.');
            allowed = ["Shared","Sender","Receiver","Link"];
            assert(all(ismember(string(fieldnames(changes)),allowed)), ...
                'sdr:ofdm:SettingName','Use Shared, Sender, Receiver or Link settings.');
            if isfield(changes,'Shared'), obj.Shared.setDraft(changes.Shared); end
            for role = ["Sender","Receiver","Link"]
                if ~isfield(changes,role), continue; end
                names = fieldnames(changes.(role));
                for k = 1:numel(names)
                    name = names{k};
                    assert(isfield(obj.Inputs.(role),name),'sdr:ofdm:SettingName','Unknown pair setting: %s.',name);
                    value = changes.(role).(name);
                    if role=="Link" && any(string(name)==["DataFrequencyHz","FeedbackFrequencyHz"]), value = value/1e6; end
                    control = obj.Inputs.(role).(name);
                    if ischar(value) || isstring(value)
                        value = string(value);
                        if name=="RadioID" && ~any(string(control.Items)==value)
                            control.Items = [control.Items,{char(value)}];
                        end
                        value = char(value);
                    end
                    control.Value = value;
                end
            end
            obj.refresh();
        end
        function accept(obj,pair)
            obj.BasePair = pair; obj.Shared.accept(pair.Sender); obj.refresh();
        end
        function lock(obj,locked)
            obj.Locked = locked; obj.Shared.lock(locked); obj.updateEnabled();
        end
        function swapDevices(obj)
            assert(~obj.Locked,'sdr:ofdm:SettingsLocked','Stop both sessions first.');
            first = obj.Inputs.Sender.RadioID.Value; second = obj.Inputs.Receiver.RadioID.Value;
            obj.setDraft(struct('Sender',struct('RadioID',second),'Receiver',struct('RadioID',first)));
        end
    end
    methods (Access=private)
        function add(obj,parent,row,role,name,label,value,choices)
            if nargin<8, choices = []; end
            caption = uilabel(parent,'Text',label); caption.Layout.Row = row; caption.Layout.Column = 1;
            args = {'ValueChangedFcn',@(~,~)obj.refresh(),'Tag',char("FDD"+role+name)};
            if name=="RadioID"
                control = uidropdown(parent,'Items',{char(value)},'Editable','on','Value',char(value),args{:});
            elseif ~isempty(choices)
                control = uidropdown(parent,'Items',cellstr(choices),'Value',char(value),args{:});
            else
                control = uieditfield(parent,'numeric','Value',value,'ValueDisplayFormat','%.9g',args{:});
            end
            control.Layout.Row = row; control.Layout.Column = 2;
            if name=="RadioID"
                caption.Layout.Column = [1 2];
                control.Layout.Row = row+1; control.Layout.Column = [1 2];
            end
            if role~="Link"
                help = sdr.ofdm.parameterHelp(string(name));
                caption.Tooltip = help.Summary; control.Tooltip = help.Summary;
            else
                tips = struct('DataFrequencyHz','A TX → B RX; меняет обе частоты DATA.', ...
                    'FeedbackFrequencyHz','B TX → A RX; разнос с DATA не меньше 5 MHz.', ...
                    'Seconds','Длительность обмена без подготовки MATLAB; 1–3600 s.', ...
                    'DataIntervalSeconds','Период DATA: 0.04–1 s; передача не ждёт ACK.', ...
                    'FeedbackTimeoutSeconds','Только учёт ответа, без остановки DATA; проверяется окно ожидаемых ответов.', ...
                    'SNRSmoothingSeconds','Постоянная EMA SNR в dB; 0 отключает сглаживание.');
                caption.Tooltip = tips.(name); control.Tooltip = tips.(name);
            end
            obj.Inputs.(role).(name) = control;
        end
        function refresh(obj)
            if isempty(obj.Shared), return; end
            [~,obj.Report] = obj.draft(); obj.updateEnabled();
            for role = ["Sender","Receiver"]
                obj.Inputs.(role).RadioID.Tooltip = string(obj.Inputs.(role).RadioID.Value);
            end
            if ~isempty(obj.Changed), obj.Changed(obj.Report,obj.ScanStatus); end
        end
        function updateEnabled(obj)
            state = 'on'; if obj.Locked, state = 'off'; end
            for role = ["Sender","Receiver","Link"]
                names = fieldnames(obj.Inputs.(role));
                for k = 1:numel(names), obj.Inputs.(role).(names{k}).Enable = state; end
            end
            for role = ["Sender","Receiver"]
                if string(obj.Inputs.(role).RxGainSource.Value)~="Manual", obj.Inputs.(role).RxGainDb.Enable = 'off'; end
                if string(obj.Inputs.(role).Normalization.Value)~="rms", obj.Inputs.(role).RMSAmplitude.Enable = 'off'; end
            end
            obj.ScanButton.Enable = state; obj.SwapButton.Enable = state;
        end
        function discover(obj)
            if obj.Locked, return; end
            try
                radios = sdr.scanNativeUSB(); ids = "sn:"+string({radios.Serial});
                for role = ["Sender","Receiver"]
                    control = obj.Inputs.(role).RadioID; current = string(control.Value);
                    control.Items = cellstr(unique([current,ids],'stable')); control.Value = char(current);
                end
                obj.ScanStatus = sprintf('Найдено USB-устройств: %d. Выберите разные serial для A и B.',numel(ids));
            catch exception
                obj.ScanStatus = "Поиск устройств: "+string(exception.message);
            end
            obj.refresh();
        end
    end
end
