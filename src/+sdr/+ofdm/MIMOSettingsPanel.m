classdef MIMOSettingsPanel < handle
    %MIMOSETTINGSPANEL Draft radio/link editor without device access.
    properties (SetAccess=private)
        Inputs = struct()
        Locked = false
        Identifying = false
        Discovering = false
        IdentificationReports = struct('Sender',struct(),'Receiver',struct())
    end
    properties (Access=private)
        Changed
        DiagnosticText
        IndicatorStatus = gobjects(1,2)
        IdentifyButtons = gobjects(1,2)
        IdentifyFcn
        ScanFcn
        ScanButton
        ScanStatus
    end
    methods
        function obj = MIMOSettingsPanel(cfg,radioTab,ofdmTab,diagnosticTab,changed,identifyFcn,scanFcn)
            if nargin<6, identifyFcn = @(id)sdr.identifyRadio(id,Seconds=5); end
            if nargin<7, scanFcn = @sdr.scanNativeUSB; end
            obj.IdentifyFcn = identifyFcn;
            obj.ScanFcn = scanFcn;
            obj.Changed = changed;
            [data,feedback] = sdr.ofdm.mimoRealtimeProfiles(cfg);
            obj.ScanButton = uicontrol(radioTab,'Style','pushbutton','Units','normalized', ...
                'Position',[.025 .951 .165 .038],'String','Найти USB','Tag','MIMOScanUSB', ...
                'TooltipString','Найти подключённые SDR без запуска TX/RX.', ...
                'Callback',@(~,~)obj.discoverDevices());
            obj.ScanStatus = obj.caption(radioTab,[.20 .951 .775 .038], ...
                'Найти USB → выбрать DATA TX / DATA RX из списков → Определить.');
            obj.ScanStatus.Tag = 'MIMOScanStatus';
            obj.add(radioTab,'SenderSerial','DATA TX: serial устройства', ...
                char(cfg.Radio.RadioID),[.025 .845 .46 .10]);
            obj.add(radioTab,'ReceiverSerial','DATA RX: serial устройства', ...
                char(cfg.PeerRadioID),[.515 .845 .46 .10]);
            for k = 1:2
                roles = ["Sender","Receiver"];
                obj.Inputs.(roles(k)+"Serial").Position(3) = .345;
                obj.IdentifyButtons(k) = uicontrol(radioTab,'Style','pushbutton', ...
                    'Units','normalized','Position',[.38+(k-1)*.49 .845 .105 .052], ...
                    'String','Определить','Tag',char("MIMOIdentify"+roles(k)), ...
                    'TooltipString','Мигание LED 5 секунд по serial из поля; TX/RX не включаются.', ...
                    'Callback',@(~,~)obj.identifyDevice(roles(k)));
                obj.IndicatorStatus(k) = obj.caption(radioTab,[.025+(k-1)*.49 .785 .46 .05], ...
                    'Индикация только этого serial; TX/RX не включаются.');
                obj.IndicatorStatus(k).Tag = char("MIMOIdentify"+roles(k)+"Status");
            end
            obj.IdentifyButtons(1).Callback = @(~,~)obj.identifyDevice("Sender");
            obj.IdentifyButtons(2).Callback = @(~,~)obj.identifyDevice("Receiver");
            radios = {data,feedback}; groups = ["Data","Feedback"];
            titles = {'DATA 2×2: передатчик TX → приёмник RX', ...
                'FEEDBACK SISO: приёмник TX → передатчик RX'};
            for k = 1:2
                parent = uipanel(radioTab,'Units','normalized', ...
                    'Position',[.025+(k-1)*.49 .095 .46 .67], ...
                    'Title',titles{k},'FontWeight','bold');
                r = radios{k}; group = groups(k);
                obj.row(parent,group+"FrequencyMHz",'Частота LO, МГц',r.CenterFrequencyHz/1e6,1);
                obj.row(parent,group+"TxGainDb",'Усиление TX, дБ',r.TxGainDb,2);
                obj.row(parent,group+"RxGainDb",'Усиление RX, дБ',r.RxGainDb,3);
                obj.row(parent,group+"RxGainSource",'Режим усиления RX',r.RxGainSource,4, ...
                    ["Manual","AGC Slow Attack","AGC Fast Attack"]);
                obj.row(parent,group+"RMSAmplitude",'RMS передаваемого кадра',r.RMSAmplitude,5);
                obj.row(parent,group+"PeakAmplitude",'Потолок цифрового пика',r.PeakAmplitude,6);
                obj.row(parent,group+"Connection",'Соединение',r.Connection,7,["antennas","cable"]);
            end
            obj.caption(radioTab,[.025 .015 .95 .055], ...
                'TX gain не равен мощности в dBm. Прямой кабель: TX ≤ −40 дБ и peak ≤ 0,2. Профили DATA и FEEDBACK независимы.');
            a = uipanel(ofdmTab,'Units','normalized','Position',[.02 .17 .31 .79], ...
                'Title','Общий OFDM','FontWeight','bold');
            b = uipanel(ofdmTab,'Units','normalized','Position',[.345 .17 .31 .79], ...
                'Title','Обмен и адаптация','FontWeight','bold');
            c = uipanel(ofdmTab,'Units','normalized','Position',[.67 .17 .31 .79], ...
                'Title','Адреса и пороги','FontWeight','bold');
            names = ["Nfft","CyclicPrefix","NumDataSymbols","ActiveHalf", ...
                "PilotCarriers","LongPrefix","GuardSamples","TimingBackoff"];
            labels = {'FFT, отсчёты','Циклический префикс','DATA-символов в кадре', ...
                'Активные несущие: ±K','Пилотные несущие','Префикс обучения','Защитный интервал','FFT timing backoff'};
            values = {cfg.Nfft,cfg.CyclicPrefix,cfg.NumDataSymbols,max(cfg.ActiveCarriers), ...
                strtrim(sprintf('%g ',cfg.PilotCarriers)),cfg.LongPrefix,cfg.GuardSamples,cfg.TimingBackoff};
            for k = 1:numel(names), obj.row(a,names(k),labels{k},values{k},k); end
            obj.Inputs.Nfft.Callback = @(~,~)obj.fftChanged();
            obj.Inputs.Nfft.TooltipString = 'Смена FFT предлагает согласованные CP/несущие/пилоты; при необходимости отредактируйте их перед Применить.';
            obj.row(b,'DataIntervalSeconds','Интервал DATA, с',cfg.StreamDataIntervalSeconds,1);
            obj.row(b,'TailSeconds','Завершение после DATA, с',cfg.StreamTailSeconds,2);
            obj.row(b,'SNRSmoothingSeconds','Сглаживание SINR, с',cfg.Adaptive.SNRSmoothingSeconds,3);
            entries = sdr.ofdm.mcsTable();
            choices = string((0:5).')+" · "+entries.Modulation(1:6);
            obj.row(b,'InitialMCS','Начальная модуляция',choices(cfg.MIMO.InitialMCS+1),4,choices);
            obj.add(b,'AdaptMCS','Адаптация общего MCS',cfg.MIMO.AdaptMCS,[.035 .40 .93 .08]);
            obj.caption(b,[.035 .15 .93 .15], ...
                'Один MCS для двух DATA-потоков. При потере FEEDBACK модуляция удерживается.');
            obj.row(c,'DeviceAddress','Адрес DATA TX (0–15)',cfg.DeviceAddress,1);
            obj.row(c,'PeerAddress','Адрес DATA RX (0–15)',cfg.PeerAddress,2);
            obj.row(c,'ThresholdsSNRdB','Пороги MCS, дБ',strtrim(sprintf('%g ',cfg.Adaptive.ThresholdsSNRdB)),3);
            obj.row(c,'HysteresisDb','Гистерезис, дБ',cfg.Adaptive.HysteresisDb,4);
            obj.row(c,'Seed','Seed модели',cfg.Seed,5);
            obj.caption(ofdmTab,[.025 .04 .95 .09], ...
                'Общие параметры должны совпадать на обоих ПК. Fs USB = 1 MS/s; аппаратный FIR ×4; блок = 8192 отсчёта. Полный DATA-кадр должен помещаться в блок.');
            fault = struct('Enabled',true,'RXRingBlocks',8,'MaxIQBytes',1048576);
            if isfield(cfg,'FaultDiagnostics'), fault = cfg.FaultDiagnostics; end
            obj.add(diagnosticTab,'FaultEnabled','Сохранять аварийную диагностику и IQ', ...
                fault.Enabled,[.035 .80 .9 .09]);
            obj.add(diagnosticTab,'RXRingBlocks','Предыстория RX, блоков', ...
                fault.RXRingBlocks,[.035 .64 .44 .10]);
            obj.add(diagnosticTab,'MaxIQBytes','Ограничение памяти IQ, байт', ...
                fault.MaxIQBytes,[.525 .64 .44 .10]);
            obj.DiagnosticText = obj.caption(diagnosticTab,[.035 .10 .93 .46], ...
                {'При первом отказе сохраняются причина, параметры IIO и ограниченная предыстория IQ.'; ...
                'ADC clipping guard 0,1%, TX peak и кабельные ограничения сохраняются.'; ...
                'После отказа и Stop проверяются USB serial и read-only ответ IIO, без TX/RX.'; ...
                'Результат GUI сохраняется в MAT при включённом SaveResults (по умолчанию).'; ...
                'Открытие окна и Применить не ищут устройства и не включают радио.'});
            obj.DiagnosticText.Tag = 'MIMODiagnosticSummary';
            obj.lock(false);
        end
        function delete(obj)
            obj.Changed = [];
        end
        function cfg = draft(obj,cfg)
            [data,feedback] = sdr.ofdm.mimoRealtimeProfiles(cfg);
            data.RadioID = obj.selectedSerial("Sender");
            cfg.PeerRadioID = obj.selectedSerial("Receiver");
            radios = {data,feedback}; groups = ["Data","Feedback"];
            for k = 1:2
                r = radios{k}; group = groups(k);
                r.CenterFrequencyHz = obj.numeric(group+"FrequencyMHz")*1e6;
                for name = ["TxGainDb","RxGainDb","RMSAmplitude","PeakAmplitude"]
                    r.(name) = obj.numeric(group+name);
                end
                r.RxGainSource = obj.choice(group+"RxGainSource");
                r.Connection = obj.choice(group+"Connection");
                r.Normalization = "rms"; radios{k} = r;
            end
            cfg.Radio = radios{1}; cfg.FeedbackRadio = radios{2};
            cfg.Testbed.Connection = cfg.Radio.Connection;
            for name = ["Nfft","CyclicPrefix","NumDataSymbols","LongPrefix", ...
                    "GuardSamples","TimingBackoff","DeviceAddress","PeerAddress","Seed"]
                cfg.(name) = obj.numeric(name);
            end
            half = obj.numeric('ActiveHalf');
            assert(isfinite(half) && half==fix(half) && half>=4 && half<=511, ...
                'sdr:ofdm:MIMOSettings','K активных несущих должен быть целым числом от 4 до 511.');
            cfg.ActiveCarriers = [-half:-1,1:half].';
            cfg.PilotCarriers = obj.vector('PilotCarriers').';
            cfg.ShortPeriod = cfg.Nfft/4;
            cfg.StreamDataIntervalSeconds = obj.numeric('DataIntervalSeconds');
            cfg.StreamTailSeconds = obj.numeric('TailSeconds');
            cfg.Adaptive.SNRSmoothingSeconds = obj.numeric('SNRSmoothingSeconds');
            cfg.Adaptive.ThresholdsSNRdB = obj.vector('ThresholdsSNRdB');
            cfg.Adaptive.HysteresisDb = obj.numeric('HysteresisDb');
            cfg.MIMO.InitialMCS = obj.Inputs.InitialMCS.Value-1;
            cfg.MIMO.AdaptMCS = logical(obj.Inputs.AdaptMCS.Value);
            entries = sdr.ofdm.mcsTable(); cfg.ModulationOrder = entries.Order(cfg.MIMO.InitialMCS+1);
            cfg.FaultDiagnostics = struct('Enabled',logical(obj.Inputs.FaultEnabled.Value), ...
                'RXRingBlocks',obj.numeric('RXRingBlocks'),'MaxIQBytes',obj.numeric('MaxIQBytes'));
        end
        function lock(obj,value)
            obj.Locked = value;
            if ~isgraphics(obj.Inputs.SenderSerial), return; end
            available = ~value && ~obj.Identifying && ~obj.Discovering;
            names = fieldnames(obj.Inputs);
            for k = 1:numel(names), obj.Inputs.(names{k}).Enable = onOff(available); end
            set(obj.IdentifyButtons,'Enable',onOff(available));
            obj.ScanButton.Enable = onOff(available);
            for group = ["Data","Feedback"]
                obj.Inputs.(group+"RxGainDb").Enable = onOff(available && obj.choice(group+"RxGainSource")=="Manual");
            end
        end
        function identifyDevice(obj,role)
            if obj.Locked || obj.Identifying || obj.Discovering || ~all(isgraphics(obj.IndicatorStatus)), return; end
            assert(any(string(role)==["Sender","Receiver"]),'sdr:ofdm:MIMOIdentifyRole', ...
                'Choose Sender or Receiver.');
            id = obj.selectedSerial(role);
            index = find(["Sender","Receiver"]==string(role),1);
            label = obj.IndicatorStatus(index);
            obj.IdentificationReports.(role) = struct();
            obj.Identifying = true;
            cleanup = onCleanup(@()finishIndicator(obj));
            obj.notifyChanged();
            label.String = char("Подключение к "+id+" · запрос индикации LED только этого SDR.");
            drawnow;
            if ~isvalid(obj) || ~isgraphics(label), return; end
            try
                report = obj.IdentifyFcn(id);
                if ~isvalid(obj) || ~isgraphics(label), return; end
                if isfield(report,'Serial')
                    assert(strcmpi(erase(string(report.Serial),"sn:"),erase(id,"sn:")), ...
                        'sdr:ofdm:MIMOIdentifyMismatch','LED report belongs to a different serial.');
                end
                assert(report.BlinkStarted && report.Restored,'sdr:ofdm:MIMOIdentifyRestore', ...
                    'LED indication/restoration was not confirmed.');
                obj.IdentificationReports.(role) = report;
                label.String = char(id+": команда LED выполнена, прежний режим восстановлен.");
                label.TooltipString = label.String;
                if isfield(report,'ConsolePort')
                    label.TooltipString = char(id+" · USB console "+string(report.ConsolePort)+ ...
                        " · яркость 1 с вкл. / 1 с выкл.; программный readback не заменяет наблюдение LED.");
                end
            catch exception
                if isvalid(obj) && isgraphics(label)
                    label.String = char(id+": "+string(exception.message));
                    label.TooltipString = exception.message;
                end
            end
        end
        function finishIdentification(obj)
            obj.Identifying = false;
            obj.notifyChanged();
        end
        function discoverDevices(obj)
            if obj.Locked || obj.Identifying || obj.Discovering || ~isgraphics(obj.ScanStatus), return; end
            obj.Discovering = true;
            cleanup = onCleanup(@()finishDiscovery(obj));
            obj.notifyChanged();
            obj.ScanStatus.String = 'Поиск подключённых USB SDR; TX/RX не запускаются…';
            drawnow;
            if ~isvalid(obj) || ~isgraphics(obj.ScanStatus), return; end
            try
                radios = obj.ScanFcn();
                if ~isvalid(obj) || ~isgraphics(obj.ScanStatus), return; end
                assert(isstruct(radios) && ~isempty(radios) && all(isfield(radios,{'Serial','URI'})), ...
                    'sdr:ofdm:MIMODiscovery','USB SDR не найдены. Проверьте подключение и повторите поиск.');
                ids = lower(string({radios.Serial}));
                uris = string({radios.URI});
                assert(all(arrayfun(@(x)~isempty(regexp(char(x),'^[0-9a-f]+$','once')),ids)) ...
                    && all(startsWith(uris,"usb:")), ...
                    'sdr:ofdm:MIMODiscovery','Некорректный результат поиска USB SDR.');
                assert(numel(unique(ids))==numel(ids),'sdr:ofdm:MIMODiscovery', ...
                    'У нескольких устройств одинаковый serial; назначение неоднозначно.');
                ids = "sn:"+ids; labels = ids+" · "+uris;
                for role = ["Sender","Receiver"]
                    control = obj.Inputs.(role+"Serial"); current = obj.selectedSerial(role);
                    index = find(strcmpi(ids,current),1); choices = labels;
                    if isempty(index)
                        choices = [current+" (не найден на этом ПК)",labels]; index = 1;
                    end
                    control.String = cellstr(choices); control.Value = index;
                    control.TooltipString = char(current);
                end
                obj.ScanStatus.String = sprintf('Найдено USB SDR: %d. Выберите разные устройства DATA TX и DATA RX; выбор сохраняется.',numel(ids));
                obj.ScanStatus.TooltipString = char(strjoin(labels,newline));
            catch exception
                if isvalid(obj) && isgraphics(obj.ScanStatus)
                    obj.ScanStatus.String = ['Поиск USB: ' exception.message];
                    obj.ScanStatus.TooltipString = exception.message;
                end
            end
        end
        function finishDiscovery(obj)
            obj.Discovering = false;
            obj.notifyChanged();
        end
        function showResult(obj,result,path)
            lines = strings(0,1);
            for name = ["Sender","Receiver"]
                if ~isfield(result,name) || ~isfield(result.(name),'IO'), continue; end
                io = result.(name).IO;
                if isfield(io,'AvailabilityDiagnostics')
                    lines(end+1,1) = name+": после Stop — "+availabilityText(io.AvailabilityDiagnostics); %#ok<AGROW>
                end
                if isfield(io,'FaultDiagnosticsCaptureError') && strlength(string(io.FaultDiagnosticsCaptureError))>0
                    lines(end+1,1) = name+": ошибка сохранения диагностики: "+string(io.FaultDiagnosticsCaptureError); %#ok<AGROW>
                end
                if ~isfield(io,'FaultDiagnostics'), continue; end
                d = io.FaultDiagnostics;
                if isfield(d,'Event') && isstruct(d.Event) && isfield(d.Event,'HasFault') && d.Event.HasFault
                    reason = sprintf('код %g',d.Event.ReturnCode);
                    if string(d.Event.Operation)=="rx.clipping"
                        reason = 'клиппинг RX';
                    elseif d.Event.ReturnCode==0 && isfield(d.Event,'ActualBytes') ...
                            && isfield(d.Event,'ExpectedBytes') && d.Event.ActualBytes~=d.Event.ExpectedBytes
                        reason = sprintf('короткий блок %g / %g байт',d.Event.ActualBytes,d.Event.ExpectedBytes);
                    end
                    lines(end+1,1) = sprintf('%s: %s, %s, %.6f с.', ...
                        name,string(d.Event.Operation),reason,d.Event.ElapsedSeconds); %#ok<AGROW>
                    lines(end+1,1) = sprintf('Сохранено RX-блоков: %d; IQ: %g байт.', ...
                        numel(d.RXBlocks),d.RetainedIQBytes); %#ok<AGROW>
                else
                    lines(end+1,1) = name+": аварийного события нет."; %#ok<AGROW>
                end
            end
            if strlength(path)>0, lines(end+1,1) = "MAT: "+path; end
            if isempty(lines), lines = "Аварийная диагностика ожидает завершения сеанса."; end
            obj.DiagnosticText.String = cellstr(lines);
        end
    end
    methods (Access=private)
        function row(obj,parent,name,label,value,index,choices)
            if nargin<7, choices = strings(0,1); end
            obj.add(parent,name,label,value,[.035 .88-(index-1)*.105 .93 .093],choices);
        end
        function add(obj,parent,name,label,value,position,choices)
            if nargin<7, choices = strings(0,1); end
            if islogical(value)
                control = uicontrol(parent,'Style','checkbox','String',label,'Value',double(value), ...
                    'Units','normalized','Position',position,'FontSize',10);
            else
                obj.caption(parent,[position(1) position(2)+position(4)*.50 position(3) position(4)*.50],label);
                args = {'Units','normalized','Position',[position(1) position(2) position(3) position(4)*.52], ...
                    'FontSize',10};
                if any(string(name)==["SenderSerial","ReceiverSerial"])
                    control = uicontrol(parent,'Style','popupmenu','String',{char(value)},'Value',1,args{:});
                elseif isempty(choices)
                    if isnumeric(value), value = num2str(value,15); end
                    control = uicontrol(parent,'Style','edit','String',char(value), ...
                        'HorizontalAlignment','left',args{:});
                else
                    control = uicontrol(parent,'Style','popupmenu','String',cellstr(choices), ...
                        'Value',find(choices==string(value),1),args{:});
                end
            end
            control.Tag = char("MIMO"+name);
            control.Callback = @(~,~)obj.notifyChanged();
            obj.Inputs.(name) = control;
        end
        function h = caption(~,parent,position,text)
            h = uicontrol(parent,'Style','text','Units','normalized','Position',position, ...
                'String',text,'HorizontalAlignment','left','FontSize',10, ...
                'BackgroundColor',parent.BackgroundColor);
        end
        function value = numeric(obj,name)
            value = str2double(obj.Inputs.(name).String);
            assert(isscalar(value) && isreal(value) && isfinite(value), ...
                'sdr:ofdm:MIMOSettings','Поле %s должно содержать конечное число.',name);
        end
        function value = vector(obj,name)
            tokens = regexp(strtrim(obj.Inputs.(name).String),'[,;\s]+','split');
            value = str2double(tokens);
            assert(~isempty(value) && all(isfinite(value)), ...
                'sdr:ofdm:MIMOSettings','Поле %s должно содержать числа через пробел.',name);
        end
        function value = choice(obj,name)
            control = obj.Inputs.(name); choices = string(control.String);
            value = choices(control.Value);
        end
        function value = selectedSerial(obj,role)
            control = obj.Inputs.(string(role)+"Serial");
            choices = string(control.String);
            index = max(1,min(numel(choices),control.Value));
            value = strtrim(choices(index));
            id = regexp(char(value),'^sn:[0-9a-fA-F]+(?=\s|$)','match','once');
            if ~isempty(id), value = string(id); end
        end
        function fftChanged(obj)
            if obj.Locked, return; end
            n = str2double(obj.Inputs.Nfft.String);
            if any(n==[32 64 128 256 512 1024])
                half = floor(26*n/64); pilots = round([-21 -7 7 21]*n/64);
                obj.Inputs.CyclicPrefix.String = num2str(n/4);
                obj.Inputs.LongPrefix.String = num2str(n/2);
                obj.Inputs.GuardSamples.String = num2str(max(128,n/4));
                obj.Inputs.TimingBackoff.String = num2str(min(4,n/8));
                obj.Inputs.ActiveHalf.String = num2str(half);
                obj.Inputs.PilotCarriers.String = strtrim(sprintf('%g ',pilots));
            end
            obj.notifyChanged();
        end
        function notifyChanged(obj)
            obj.lock(obj.Locked);
            if ~isempty(obj.Changed), obj.Changed(); end
        end
    end
end

function value = onOff(condition)
value = 'off'; if condition, value = 'on'; end
end

function finishIndicator(obj)
if isvalid(obj), obj.finishIdentification(); end
end

function finishDiscovery(obj)
if isvalid(obj), obj.finishDiscovery(); end
end

function value = availabilityText(report)
switch string(report.Status)
    case "available", value = "SDR найден по serial, IIO отвечает.";
    case "usb-not-found", value = "serial не найден при повторном USB-поиске.";
    case "iio-unresponsive", value = "USB SDR найден, но проверка ответа IIO не прошла.";
    case "identity-mismatch", value = "USB URI отвечает другим serial; назначение не подтверждено.";
    case "ambiguous-serial", value = "несколько USB SDR имеют этот serial.";
    case "scan-failed", value = "ошибка USB-поиска; доступность неизвестна.";
    case "probe-timeout", value = "таймаут проверки; доступность неизвестна.";
    case "skipped-simulation", value = "mock; USB/IIO не проверялись.";
    case "skipped-disabled", value = "аварийная диагностика выключена.";
    case "skipped-not-stopped", value = "остановка всех потоков не подтверждена; USB не проверялся.";
    case "not-requested", value = "без отказа; повторная проверка не требовалась.";
    otherwise, value = "доступность проверить не удалось; подробности в MAT.";
end
if isfield(report,'CurrentURI') && strlength(string(report.CurrentURI))>0
    value = value+" "+string(report.CurrentURI);
end
end
