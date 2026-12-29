classdef SettingsPanel < handle
    %SETTINGSPANEL Draft editor; validation and editing never access SDR.
    properties (SetAccess=private)
        Inputs = struct()
        Report = struct()
    end
    properties (Access=private)
        BaseConfig
        Backend
        Summary
        Buttons
        Changed
        Locked = false
        Distributed = false
    end
    methods
        function obj = SettingsPanel(parent,cfg,backend,apply,start,changed,options)
            arguments
                parent
                cfg
                backend
                apply
                start
                changed
                options.Scope (1,1) string = "all"
                options.PairEditor (1,1) logical = false
            end
            obj.BaseConfig = cfg; obj.Backend = backend; obj.Changed = changed;
            obj.Distributed = ~options.PairEditor && isfield(cfg,'StreamRole') && string(cfg.StreamRole)~="self";
            grid = uigridlayout(parent,[3 3]);
            grid.RowHeight = {'1x',205,42}; grid.ColumnWidth = {'1x','1x','1x'};
            if options.Scope=="ofdm"
                grid.ColumnWidth = {'1x','1x',0}; grid.RowHeight = {'1x',145,0};
            end
            waveform = group(grid,'OFDM: несущие и временная структура',1,11);
            rates = group(grid,'Полосы, Fs и фильтры',2,9);
            radio = group(grid,'Pluto: частота и усиления',3,11);
            obj.add(waveform,1,'Nfft','Размер FFT',cfg.Nfft,1,[32 64 128 256 512 1024]);
            obj.add(waveform,2,'ActiveCarrierCount','Активные несущие (без DC)',numel(cfg.ActiveCarriers));
            obj.add(waveform,3,'PilotCount','Пилоты (в активных)',numel(cfg.PilotCarriers));
            obj.add(waveform,4,'CyclicPrefix','CP, отсчётов',cfg.CyclicPrefix);
            obj.add(waveform,5,'GuardSamples','Межкадровый guard, отсч.',cfg.GuardSamples);
            obj.add(waveform,6,'NumDataSymbols','Символов DATA',cfg.NumDataSymbols);
            obj.add(waveform,7,'LongPrefix','Префикс LTF, отсчётов',cfg.LongPrefix);
            obj.add(waveform,8,'TimingBackoff','Отступ FFT, отсчётов',cfg.TimingBackoff);
            obj.add(waveform,9,'ShortRepeats','Повторов STF',cfg.ShortRepeats);
            obj.add(waveform,10,'IQCalibration','Обучение I/Q',cfg.IQCalibration);
            obj.add(waveform,11,'CompensateIQ','Компенсация I/Q',cfg.CompensateIQ);
            obj.add(rates,1,'SampleRateHz','Fs OFDM, MS/s',cfg.SampleRateHz,1e6);
            occupied = (2*max(abs(cfg.ActiveCarriers))+1)*cfg.SampleRateHz/cfg.Nfft;
            obj.add(rates,2,'OccupiedBandwidthHz','Полоса OFDM, MHz¹',occupied,1e6);
            obj.add(rates,3,'OversamplingFactor','Передискретизация OS',cfg.Radio.OversamplingFactor,1,[1 2 4]);
            bw = 1.6*cfg.SampleRateHz;
            if isfield(cfg.Radio,'RFBandwidthHz'), bw = cfg.Radio.RFBandwidthHz; end
            obj.add(rates,4,'RFBandwidthHz','RF-полоса, MHz (авто)',bw,1e6);
            block = 32768;
            if isfield(cfg,'StreamBlockSamples'), block = cfg.StreamBlockSamples/sdr.plutoHostFactor(cfg.Radio); end
            obj.add(rates,5,'BlockSamples','Блок IQ, отсч. (авто)',block);
            conversion = "host";
            if isfield(cfg.Radio,'RateConversion'), conversion = string(cfg.Radio.RateConversion); end
            obj.add(rates,6,'RateConversion','Где выполнять OS',conversion,1,["host","pluto"]);
            note = uilabel(rates,'WordWrap','on','Text', ...
                sprintf(['¹ По внешним краям активных FFT-бинов, включая DC.\n' ...
                'Fs и полоса OFDM связаны. host: USB Fs = Fs OFDM × OS.\n' ...
                'pluto: USB Fs = Fs OFDM; OS выполняет аппаратный FIR.\n' ...
                'RF bandwidth = 1,6 × Fs OFDM. Блок IQ — минимум для HEADER + DATA.']));
            note.Layout.Row = [7 9]; note.Layout.Column = [1 2];
            if options.Scope~="ofdm"
            obj.add(radio,1,'RadioID','RadioID / serial',string(cfg.Radio.RadioID));
            obj.add(radio,2,'Connection','Физическая схема',string(cfg.Radio.Connection),1,["antennas","cable"]);
            obj.add(radio,3,'CenterFrequencyHz','Частота LO, MHz',cfg.Radio.CenterFrequencyHz,1e6);
            obj.add(radio,4,'TxGainDb','TX gain, dB',cfg.Radio.TxGainDb);
            obj.add(radio,5,'PeakAmplitude','Цифровой пик TX',cfg.Radio.PeakAmplitude);
            level = sdr.txLevelPlan(cfg.Radio);
            rms = 0.15*cfg.Radio.PeakAmplitude;
            if level.Mode=="rms", rms = level.RMSAmplitude; end
            obj.add(radio,6,'Normalization','Нормировка TX',level.Mode,1,["auto","rms","peak"]);
            obj.add(radio,7,'RMSAmplitude','RMS TX (ручной)',rms);
            obj.add(radio,8,'RxGainSource','RX / АРУ',string(cfg.Radio.RxGainSource),1, ...
                ["Manual","AGC Slow Attack","AGC Fast Attack"]);
            obj.add(radio,9,'RxGainDb','RX manual gain, dB',cfg.Radio.RxGainDb);
            note = uilabel(radio,'WordWrap','on','Text', ...
                'Схема должна соответствовать подключению. TX gain — настройка аттенюатора, не мощность в dBm. При АРУ ручное усиление не применяется.');
            note.Layout.Row = [10 11]; note.Layout.Column = [1 2];
            else
                radio.Visible = 'off';
            end
            obj.Summary = uitextarea(grid,'Editable','off','Tag','SettingsReport');
            obj.Summary.Layout.Row = 2; obj.Summary.Layout.Column = [1 3];
            controls = uigridlayout(grid,[1 3]); controls.Layout.Row = 3;
            if options.Scope=="ofdm", controls.Visible = 'off'; end
            controls.Layout.Column = [1 3]; controls.ColumnWidth = {'1x',180,180}; controls.Padding = [0 0 0 0];
            uilabel(controls,'Text','Изменения применяются до запуска. Несогласованный набор блокирует Старт.');
            obj.Buttons = {uibutton(controls,'Text','Применить','Tag','ApplySettings', ...
                'ButtonPushedFcn',@(~,~)apply()), ...
                uibutton(controls,'Text','Старт','Tag','StartWithSettings', ...
                'ButtonPushedFcn',@(~,~)start())};
            obj.refresh('');
        end
        function [cfg,report] = draft(obj)
            changes = struct(); names = fieldnames(obj.Inputs);
            for k = 1:numel(names)
                name = names{k}; control = obj.Inputs.(name);
                if ismember(name,{'OccupiedBandwidthHz','RFBandwidthHz','BlockSamples'}), continue; end
                changes.(name) = control.Value;
                if isnumeric(control.Value)
                    changes.(name) = control.Value*scale(name);
                elseif ischar(control.Value) || isstring(control.Value)
                    changes.(name) = string(control.Value);
                end
            end
            [cfg,report] = sdr.ofdm.configure(obj.BaseConfig,changes, ...
                Backend=obj.Backend,Automatic=true);
        end
        function setDraft(obj,changes)
            assert(~obj.Locked,'sdr:ofdm:SettingsLocked','Stop the session before changing settings.');
            assert(~obj.Distributed,'sdr:ofdm:FDDSettingsLocked', ...
                'Edit both endpoints in the FDD pair controller before Start.');
            names = fieldnames(changes);
            for k = 1:numel(names)
                name = names{k}; value = changes.(name);
                if ischar(value), value = string(value); end
                assert(isfield(obj.Inputs,name),'sdr:ofdm:SettingName','Unknown live setting.');
                if isnumeric(value), value = value/scale(name); end
                obj.Inputs.(name).Value = value;
            end
            trigger = '';
            if isfield(changes,'OccupiedBandwidthHz'), trigger = 'OccupiedBandwidthHz'; end
            obj.refresh(trigger);
        end
        function accept(obj,cfg)
            obj.BaseConfig = cfg;
        end
        function lock(obj,locked)
            obj.Locked = locked; names = fieldnames(obj.Inputs);
            for k = 1:numel(names), obj.Inputs.(names{k}).Enable = onOff(~locked); end
            obj.updateEnabled();
        end
    end
    methods (Access=private)
        function add(obj,parent,row,name,label,value,unit,choices)
            if nargin<7, unit = 1; end
            help = sdr.ofdm.parameterHelp(string(name));
            caption = uilabel(parent,'Text',label,'Tooltip',help.Summary);
            caption.Layout.Row = row; caption.Layout.Column = 1;
            args = {'Tag',char("Setting"+name),'Tooltip',help.Summary, ...
                'ValueChangedFcn',@(~,~)obj.refresh(name)};
            if nargin>=8
                if isnumeric(choices)
                    control = uidropdown(parent,'Items',cellstr(string(choices)), ...
                        'ItemsData',choices,'Value',value,args{:});
                else
                    control = uidropdown(parent,'Items',cellstr(choices),'Value',value,args{:});
                end
            elseif islogical(value)
                control = uicheckbox(parent,'Text','','Value',value,args{:});
            elseif isstring(value)
                control = uieditfield(parent,'text','Value',char(value),args{:});
            else
                control = uieditfield(parent,'numeric','Value',value/unit, ...
                    'ValueDisplayFormat','%.9g',args{:});
            end
            control.Layout.Row = row; control.Layout.Column = 2; obj.Inputs.(name) = control;
        end
        function refresh(obj,name)
            nfft = obj.Inputs.Nfft.Value; active = obj.Inputs.ActiveCarrierCount.Value;
            if strcmp(name,'OccupiedBandwidthHz')
                obj.Inputs.SampleRateHz.Value = obj.Inputs.OccupiedBandwidthHz.Value*nfft/(active+1);
            else
                obj.Inputs.OccupiedBandwidthHz.Value = obj.Inputs.SampleRateHz.Value*(active+1)/nfft;
            end
            try
                [cfg,obj.Report] = obj.draft();
                if obj.Backend=="native" && isfinite(cfg.Radio.RFBandwidthHz)
                    obj.Inputs.RFBandwidthHz.Value = cfg.Radio.RFBandwidthHz/1e6;
                end
                if isfinite(cfg.StreamBlockSamples)
                    obj.Inputs.BlockSamples.Value = cfg.StreamBlockSamples/sdr.plutoHostFactor(cfg.Radio);
                end
            catch exception
                obj.Report = struct('Valid',false,'Errors',string(exception.message), ...
                    'Warnings',strings(0,1),'Derived',struct());
            end
            lines = strings(0,1);
            if obj.Distributed
                r = obj.BaseConfig.Radio;
                lines(end+1,1) = sprintf('FDD %s • %s • TX %.6f MHz / RX %.6f MHz', ...
                    upper(string(obj.BaseConfig.StreamRole)),string(r.RadioID),r.TxFrequencyHz/1e6,r.RxFrequencyHz/1e6);
                lines(end+1,1) = "Настройки доступны в контроллере пары: остановите оба узла, измените параметры и снова нажмите Старт пары. Здесь отображается конфигурация текущего сеанса. AUTO self-reception для FDD не применяется.";
            end
            if obj.Report.Valid
                d = obj.Report.Derived;
                lines(end+1,1) = sprintf('Согласовано. Δf %.3f kHz • OFDM %.6f MHz • Fs USB %.6f MS/s • RF %.6f MHz', ...
                    d.CarrierSpacingHz/1e3,d.OccupiedBandwidthHz/1e6,d.HardwareSampleRateHz/1e6,d.RFBandwidthHz/1e6);
                lines(end+1,1) = sprintf('DATA несущих %d • CP %.3f µs • символ %.3f µs • кадр %.3f ms • блок %.3f ms', ...
                    d.DataCarriers,d.CyclicPrefixSeconds*1e6,d.SymbolSeconds*1e6,d.FrameSeconds*1e3,d.BlockSeconds*1e3);
                lines(end+1,1) = sprintf('Хостовый FIR: граница Найквиста OFDM %.6f MHz. Реальная АЧХ зависит также от фильтров Pluto.',d.HostFIRCutoffHz/1e6);
                if isfield(d,'InternalSampleRateHz')
                    lines(end,1) = sprintf('Pluto FIR: OS %d, внутренняя Fs %.6f MS/s; 128 taps, полоса пропускания до ±0,42 Fs OFDM.', ...
                        cfg.Radio.OversamplingFactor,d.InternalSampleRateHz/1e6);
                end
                if obj.Backend=="native"
                    lines(end+1,1) = sprintf('Поток IQ TX + RX: %.3f MB/s, без накладных расходов USB.',d.FullDuplexBytesPerSecond/1e6);
                end
                level = sdr.txLevelPlan(cfg.Radio);
                if level.Mode=="auto"
                    lines(end+1,1) = sprintf('TX AUTO: пик ≤ %.4g; native выбирает RMS по SNR перед обменом. Manual: фиксировано до Stop; АРУ: редкая адаптация.',level.PeakAmplitude);
                elseif level.Mode=="rms"
                    lines(end+1,1) = sprintf('TX: RMS полезного OFDM %.4g; пик ≤ %.4g. Пиковое ограничение может уменьшить RMS.', ...
                        level.RMSAmplitude,level.PeakAmplitude);
                else
                    lines(end+1,1) = sprintf('TX: прежняя нормировка по пику %.4g; средняя мощность зависит от PAPR.',level.PeakAmplitude);
                end
            else
                lines(end+1,1) = "Старт заблокирован. Исправьте параметры:";
                lines = [lines; "ОШИБКА: "+obj.Report.Errors(:)];
            end
            lines = [lines; "ПРЕДУПРЕЖДЕНИЕ: "+obj.Report.Warnings(:)];
            if obj.Backend~="native", lines(end+1,1) = "Legacy: RF-фильтры автоматически задаёт support package; явная RF-полоса недоступна."; end
            obj.Summary.Value = cellstr(lines); obj.updateEnabled();
            if ~isempty(obj.Changed), obj.Changed(obj.Report); end
        end
        function updateEnabled(obj)
            if isfield(obj.Inputs,'RMSAmplitude')
            obj.Inputs.RMSAmplitude.Enable = onOff(~obj.Locked && string(obj.Inputs.Normalization.Value)=="rms");
            obj.Inputs.RxGainDb.Enable = onOff(~obj.Locked && string(obj.Inputs.RxGainSource.Value)=="Manual");
            end
            obj.Inputs.RFBandwidthHz.Enable = 'off';
            obj.Inputs.BlockSamples.Enable = 'off';
            if obj.Distributed
                names = fieldnames(obj.Inputs);
                for k = 1:numel(names), obj.Inputs.(names{k}).Enable = 'off'; end
            end
            for k = 1:numel(obj.Buttons)
                obj.Buttons{k}.Enable = onOff(~obj.Locked && obj.Report.Valid);
            end
            if obj.Distributed, obj.Buttons{1}.Enable = 'off'; end
            if isfield(obj.BaseConfig,'StreamReadyFile') && isfield(obj.BaseConfig,'StreamStartFile')
                obj.Buttons{2}.Enable = 'off';
                obj.Buttons{2}.Tooltip = 'Запуск обоих SDR — кнопкой «Старт пары» в общем контроллере FDD.';
            end
        end
    end
end
function grid = group(parent,title,column,rows)
panel = uipanel(parent,'Title',title,'FontWeight','bold');
panel.Layout.Row = 1; panel.Layout.Column = column;
grid = uigridlayout(panel,[rows+1 2]); grid.Scrollable = 'on'; grid.ColumnWidth = {'1x',130};
grid.RowHeight = [repmat({32},1,rows),{'1x'}];
end
function value = scale(name)
value = 1;
if ismember(string(name),["SampleRateHz","OccupiedBandwidthHz","RFBandwidthHz","CenterFrequencyHz"]), value = 1e6; end
end
function state = onOff(enabled)
state = 'off'; if enabled, state = 'on'; end
end
