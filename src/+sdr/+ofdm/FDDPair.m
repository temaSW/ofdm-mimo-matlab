classdef FDDPair < handle
    %FDDPAIR Coordinate independent GUI processes without sharing link data.
    properties (SetAccess=private)
        Figure
        Config
        Running = false
        LastResult = struct()
        ArtifactPath = ""
        Settings
        LastError = ""
    end
    properties (Access=private)
        Status
        StartButton
        StopButton
        ApplyButton
        Summary
        JobDirectory = ""
        Processes = {}
    end
    methods
        function obj = FDDPair(pair,options)
            arguments
                pair (1,1) struct
                options.Visible (1,1) string = "on"
            end
            sdr.ofdm.validateFDDPair(pair);
            obj.Config = pair;
            obj.Figure = uifigure('Name','OFDM · конфигурация пары SDR', ...
                'Position',[90 60 1320 900],'Visible',options.Visible, ...
                'CloseRequestFcn',@(~,~)obj.close());
            grid = uigridlayout(obj.Figure,[5 4]);
            grid.RowHeight = {34,48,'1x',76,42}; grid.ColumnWidth = {'1x',180,160,140};
            label = uilabel(grid,'Text','Пара SDR · настройки и управление', ...
                'FontSize',20,'FontWeight','bold'); label.Layout.Column = [1 4];
            obj.Summary = uilabel(grid,'WordWrap','on','Tag','FDDPairSummary');
            obj.Summary.Layout.Row = 2; obj.Summary.Layout.Column = [1 4];
            settingsHost = uipanel(grid,'BorderType','none');
            settingsHost.Layout.Row = 3; settingsHost.Layout.Column = [1 4];
            obj.Status = uilabel(grid,'WordWrap','on','Tag','FDDPairStatus');
            obj.Status.Layout.Row = 4; obj.Status.Layout.Column = [1 4];
            obj.ApplyButton = uibutton(grid,'Text','Применить к обоим','Tag','FDDApplySettings', ...
                'ButtonPushedFcn',@(~,~)obj.applySettings());
            obj.ApplyButton.Layout.Row = 5; obj.ApplyButton.Layout.Column = 2;
            obj.StartButton = uibutton(grid,'Text','Старт пары','Tag','FDDStart', ...
                'ButtonPushedFcn',@(~,~)obj.start());
            obj.StartButton.Layout.Row = 5; obj.StartButton.Layout.Column = 3;
            obj.StopButton = uibutton(grid,'Text','Stop обоих','Tag','FDDStop','Enable','off', ...
                'ButtonPushedFcn',@(~,~)obj.stop());
            obj.StopButton.Layout.Row = 5; obj.StopButton.Layout.Column = 4;
            note = uilabel(grid,'Text','Изменения применяются к следующему сеансу.','WordWrap','on');
            note.Layout.Row = 5; note.Layout.Column = 1;
            obj.Settings = sdr.ofdm.FDDSettingsPanel(settingsHost,pair,@(report,note)obj.settingsChanged(report,note));
            obj.updateSummary();
        end
        function report = configure(obj,changes)
            % Configure the same pair draft used by GUI, without starting SDR.
            assert(~obj.Running,'sdr:ofdm:SettingsLocked','Wait until both sessions have stopped.');
            obj.Settings.setDraft(changes); obj.applySettings(); report = obj.Settings.Report;
        end
        function applied = applySettings(obj)
            applied = false;
            if obj.Running, return; end
            [pair,report] = obj.Settings.draft();
            if ~report.Valid
                obj.LastError = strjoin(report.Errors,newline);
                obj.settingsChanged(report,""); return;
            end
            obj.Config = pair; obj.Settings.accept(pair);
            obj.LastError = ""; obj.updateSummary(); applied = true;
            obj.Status.Text = 'Настройки применены к обоим узлам. Радио выключено; Старт пары начнёт сеанс.';
        end
        function result = start(obj)
            assert(~obj.Running,'sdr:FDDRunning','The pair is already running.');
            result = struct();
            if ~obj.applySettings(), return; end
            startupClock = tic;
            obj.Running = true;
            obj.Settings.lock(true); obj.ApplyButton.Enable = 'off';
            obj.StartButton.Enable = 'off'; obj.StopButton.Enable = 'on';
            obj.Status.Text = 'Подготовка двух GUI и RX/PHY-процессов…'; drawnow;
            obj.Status.Tooltip = '';
            obj.JobDirectory = string(tempname);
            cleanup = onCleanup(@()obj.finish());
            pair = obj.Config;
            result = struct('Config',pair,'StartedUTC',datetime('now','TimeZone','UTC'), ...
                'Environment',sdr.checkEnvironment(),'Succeeded',false,'ExchangeConfirmed',false,'Nodes',{{}},'Error',"");
            root = fileparts(fileparts(fileparts(fileparts(mfilename('fullpath')))));
            try
            mkdir(obj.JobDirectory);
            % One discovery avoids concurrent libusb scans claiming each other's interfaces.
            assert(string(pair.Sender.Mode)==string(pair.Receiver.Mode), ...
                'sdr:FDDMode','Both nodes must use the same mode.');
            radios = struct('Serial',{},'URI',{});
            if string(pair.Sender.Mode)=="pluto", radios = sdr.scanNativeUSB(); end
            for name = ["Sender","Receiver"]
                if string(pair.(name).Mode)=="simulation", continue; end
                serial = erase(string(pair.(name).Radio.RadioID),"sn:");
                selected = find(string({radios.Serial})==serial);
                assert(isscalar(selected),'sdr:FDDDiscovery','Expected exactly one USB radio with serial %s.',serial);
                pair.(name).Radio.NativeURI = radios(selected).URI;
            end
            pair.NodeVisible = string(obj.Figure.Visible);
            save(fullfile(obj.JobDirectory,'pair.mat'),'pair','-v7');
            result.Config = pair; result.USBInventory = radios;
                result.Startup.PreparationSeconds = toc(startupClock);
                for index = [2 1]
                    if numel(obj.Processes)<index || isempty(obj.Processes{index})
                        obj.Processes{index} = sdr.ofdm.SessionProcess("fdd",index);
                    end
                    obj.Processes{index}.submit(obj.JobDirectory);
                end
                clock = tic; released = false;
                while any(cellfun(@(p)~p.finished(),obj.Processes))
                    if any(cellfun(@(p)p.finished(),obj.Processes)), obj.stop(); end
                    if ~released && ~isfile(fullfile(obj.JobDirectory,'stop')) && ...
                            isfile(fullfile(obj.JobDirectory,'ready1')) && ...
                            isfile(fullfile(obj.JobDirectory,'ready2'))
                        touch(fullfile(obj.JobDirectory,'go')); released = true;
                        result.Startup.ReadyToReleaseSeconds = toc(startupClock);
                        obj.Status.Text = 'Оба узла готовы. FDD-обмен запущен; Stop завершит оба сеанса.';
                    end
                    assert(toc(clock)<pair.Seconds+300,'sdr:FDDTimeout','FDD processes exceeded the bounded runtime.');
                    drawnow; pause(0.05);
                end
                for index = 1:2
                    path = fullfile(obj.JobDirectory,sprintf('node%d.mat',index));
                    assert(isfile(path),'sdr:FDDNodeResult','Node %d exited without a result.',index);
                    obj.Processes{index}.check();
                    result.Startup.Nodes{index} = obj.Processes{index}.statistics();
                    node = load(path,'record'); result.Nodes{index} = node.record;
                end
                result.Succeeded = all(cellfun(@(n)strlength(n.Error)==0 && ...
                    isfield(n.Output,'Succeeded') && n.Output.Succeeded,result.Nodes));
                if result.Succeeded
                    sender = result.Nodes{1}.Output.metrics;
                    receiver = result.Nodes{2}.Output.metrics;
                    result.ExchangeConfirmed = sender.FeedbackAccepted>0 && ...
                        sender.DeliveredFrames>0 && receiver.DeliveredFrames>0;
                end
            catch exception
                obj.stop();
                result.Error = string(getReport(exception,'extended','hyperlinks','off'));
            end
            result.FinishedUTC = datetime('now','TimeZone','UTC');
            [result.FailureSummary,failureDetail] = sdr.ofdm.FDDPair.failureMessage(result);
            if ~result.Succeeded && strlength(result.Error)==0
                result.Error = failureDetail;
            end
            files = [dir(fullfile(root,'src','**','*.m'));dir(fullfile(root,'src','**','*.cpp')); ...
                dir(fullfile(root,'experiments','**','*.m'))];
            result.SourceSnapshot = struct('Path',{},'Text',{});
            for k = 1:numel(files)
                path = fullfile(files(k).folder,files(k).name);
                result.SourceSnapshot(end+1) = struct('Path',string(path),'Text',string(fileread(path)));
            end
            obj.LastResult = result;
            folder = fullfile(root,'results'); if ~isfolder(folder), mkdir(folder); end
            obj.ArtifactPath = string(fullfile(folder,"ofdm_fdd_"+string(datetime('now','TimeZone','UTC','Format','yyyyMMdd_HHmmss_SSS'))+".mat"));
            save(obj.ArtifactPath,'result','-v7.3');
            if isgraphics(obj.Figure)
                if result.Succeeded && result.ExchangeConfirmed
                    obj.Status.Text = 'Сеанс завершён. Оба радио остановлены; результаты сохранены.';
                elseif result.Succeeded
                    obj.Status.Text = 'Радио остановлены. DATA/ACK обмен не подтверждён; см. результаты.';
                else
                    obj.Status.Text = char(result.FailureSummary);
                    obj.Status.Tooltip = char(failureDetail);
                end
            end
        end
        function stop(obj)
            if strlength(obj.JobDirectory)>0 && isfolder(obj.JobDirectory)
                touch(fullfile(obj.JobDirectory,'stop'));
            end
        end
        function delete(obj)
            obj.stop();
            if ~obj.Running, obj.closeHosts(); end
            if isgraphics(obj.Figure), delete(obj.Figure); end
        end
        function close(obj)
            obj.stop();
            if ~obj.Running, obj.closeHosts(); end
            if isgraphics(obj.Figure), delete(obj.Figure); end
        end
    end
    methods (Static)
        function [message,detail] = failureMessage(result)
            % Keep native failures visible even when no MATLAB exception was thrown.
            message = ""; detail = ""; context = "сеанса";
            if result.Succeeded, return; end
            if strlength(string(result.Error))>0
                detail = string(result.Error);
            else
                for k = 1:numel(result.Nodes)
                    node = result.Nodes{k}; reason = string(node.Error);
                    if strlength(reason)==0 && isfield(node.Output,'Succeeded') && ~node.Output.Succeeded
                        if isfield(node.Output,'StopReason'), reason = string(node.Output.StopReason); end
                        if strlength(reason)==0 && isfield(node.Output,'hardware') && isfield(node.Output.hardware,'Error')
                            reason = string(node.Output.hardware.Error);
                        end
                    end
                    if strlength(reason)==0, continue; end
                    roles = ["DATA TX","DATA RX"];
                    role = "узел "+k;
                    if k<=numel(roles), role = roles(k); end
                    context = role;
                    detail = role+": "+reason;
                    if contains(reason,'RX clipping')
                        message = "Перегрузка RX у узла "+role+". Оба радио остановлены.";
                    end
                    break;
                end
            end
            if strlength(detail)==0, detail = "Не получен успешный результат узлов. Подробности в сохранённом MAT."; end
            if strlength(message)==0
                lines = strtrim(splitlines(detail));
                lines = regexprep(lines,'^(DATA TX|DATA RX|узел \d+):\s*','');
                lines = lines(strlength(lines)>0 & ~startsWith(lines,["Error using ","Error in "]));
                first = "Подробности в сохранённом MAT.";
                if ~isempty(lines), first = lines(1); end
                if strlength(first)>150, first = extractBefore(first,148)+"…"; end
                message = "Ошибка "+context+": "+first;
            end
        end
    end
    methods (Access=private)
        function updateSummary(obj)
            pair = obj.Config;
            obj.Summary.Text = sprintf('Применено · DATA %.6g MHz: A TX → B RX  ·  FEEDBACK %.6g MHz: B TX → A RX  ·  %.3g s\nA %s  ·  B %s  ·  FFT %d / Fs %.3g MS/s', ...
                pair.Sender.Radio.TxFrequencyHz/1e6,pair.Sender.Radio.RxFrequencyHz/1e6,pair.Seconds, ...
                pair.Sender.Radio.RadioID,pair.Receiver.Radio.RadioID,pair.Sender.Nfft,pair.Sender.SampleRateHz/1e6);
        end
        function settingsChanged(obj,report,note)
            if obj.Running || ~isgraphics(obj.Figure), return; end
            state = 'off'; if report.Valid, state = 'on'; end
            obj.StartButton.Enable = state; obj.ApplyButton.Enable = state;
            if report.Valid
                obj.Status.Text = 'Настройте устройства и общий OFDM, затем примените или нажмите Старт пары. Радио выключено.';
                if strlength(note)>0, obj.Status.Text = note; end
                obj.Status.Tooltip = strjoin(report.Warnings,newline);
            else
                obj.Status.Text = "Настройки не применены: "+strjoin(report.Errors,"  ·  ");
                obj.Status.Tooltip = strjoin(report.Errors,newline);
            end
        end
        function closeHosts(obj)
            for k = 1:numel(obj.Processes)
                if ~isempty(obj.Processes{k}), obj.Processes{k}.close(); end
            end
            if all(cellfun(@(p)isempty(p) || isempty(p.Process),obj.Processes))
                obj.Processes = {};
            end
        end
        function finish(obj)
            obj.stop();
            % Sessions finish and release radios; MATLAB hosts remain idle.
            clock = tic;
            while any(cellfun(@(p)~isempty(p) && ~p.finished(),obj.Processes)) && toc(clock)<30
                drawnow; pause(0.05);
            end
            if any(cellfun(@(p)~isempty(p) && ~p.finished(),obj.Processes))
                obj.closeHosts();
                if any(cellfun(@(p)~isempty(p) && ~p.finished(),obj.Processes))
                    warning('sdr:FDDProcess','Preserving active session directory: %s',obj.JobDirectory);
                    return;
                end
            end
            for k = 1:numel(obj.Processes)
                if ~isempty(obj.Processes{k}), obj.Processes{k}.release(); end
            end
            if strlength(obj.JobDirectory)>0 && isfolder(obj.JobDirectory)
                ownPath = string(java.io.File(char(obj.JobDirectory)).getCanonicalPath());
                tempRoot = string(java.io.File(tempdir).getCanonicalPath());
                assert(startsWith(lower(ownPath),lower(tempRoot)+filesep), ...
                    'sdr:FDDCleanup','Refusing to remove a directory outside the system temp.');
                rmdir(ownPath,'s');
            end
            obj.JobDirectory = ""; obj.Running = false;
            if ~isgraphics(obj.Figure), obj.closeHosts(); end
            if isgraphics(obj.Figure)
                statusText = obj.Status.Text; statusTip = obj.Status.Tooltip;
                obj.Settings.lock(false);
                obj.settingsChanged(obj.Settings.Report,"");
                obj.Status.Text = statusText; obj.Status.Tooltip = statusTip;
                obj.StopButton.Enable = 'off';
            end
        end
    end
end
function touch(path)
fid = fopen(path,'w'); assert(fid>=0,'sdr:FDDControl','Cannot write pair control file.'); fclose(fid);
end
