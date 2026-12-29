classdef MUFastSettingsPanel < handle
    %MUFASTSETTINGSPANEL Atomic MU draft, explicit USB inventory and LED identity.
    properties (SetAccess=private)
        Figure
        Inputs = struct()
        Inventory = struct('Serial',{},'URI',{})
        Busy = false
        Locked = false
        LastError = ""
        Dirty = false
    end
    properties (Access=private)
        Config
        Changed
        BusyChanged
        ApplyError
        ScanFcn
        IdentifyFcn
        Status
        DeviceTable
        RoleTable
        SelectedRow = 0
        AppliedDraft = struct()
    end
    methods
        function obj=MUFastSettingsPanel(cfg,changed,options)
            arguments
                cfg (1,1) struct
                changed (1,1) function_handle
                options.Visible (1,1) string = "on"
                options.ScanFcn (1,1) function_handle = @()sdr.scanNativeUSB(AllowEmpty=true)
                options.IdentifyFcn (1,1) function_handle = @(id)sdr.identifyRadio(id,Seconds=5)
                options.BusyChanged (1,1) function_handle = @()[]
                options.ApplyErrorFcn (1,1) function_handle = @(message)[]
            end
            obj.Config=cfg; obj.Changed=changed; obj.ScanFcn=options.ScanFcn;
            obj.IdentifyFcn=options.IdentifyFcn; obj.BusyChanged=options.BusyChanged;
            obj.ApplyError=options.ApplyErrorFcn;
            obj.Figure=figure('Name','MU: настройки и локальные SDR','NumberTitle','off', ...
                'MenuBar','none','ToolBar','none','Position',[120 90 1120 780], ...
                'Visible',options.Visible,'Tag','MUFastSettings','CloseRequestFcn',@(~,~)obj.hide());
            tabs=uitabgroup(obj.Figure,'Units','normalized','Position',[.015 .12 .97 .86]);
            link=uitab(tabs,'Title','Обмен и прекодер'); radio=uitab(tabs,'Title','Устройства и роли');
            obj.add(link,'LocalComposition','Состав этого ПК', ...
                {'Все: BS + UE1 + UE2','BS + UE1','BS + UE2','UE1 + UE2 (два RX)', ...
                'Только BS','Только UE1 (RX)','Только UE2 (RX)','Выберите локальные роли'},[.03 .90 .94 .065]);
            obj.Inputs.LocalComposition.Callback=@(~,~)obj.selectLocalComposition();
            obj.add(link,'Transport','Согласование (для частичного состава RF выбирается автоматически)', ...
                {'Прежний host: только все три локально','Радио: автономные узлы, без LAN'},[.03 .80 .94 .065]);
            obj.add(link,'Precoder','Прекодер',{'ZF','RZF'},[.03 .68 .28 .095]);
            obj.add(link,'Alpha','RZF α','',[.35 .68 .28 .095]);
            obj.add(link,'AlphaMode','Масштаб α',{'relative','absolute'},[.67 .68 .28 .095]);
            obj.add(link,'Normalization','Нормировка',{'equal-stream-power','total-power'},[.03 .56 .44 .095]);
            obj.add(link,'InitialMCS','Начальный MCS',{'0 BPSK','1 QPSK','2 16-QAM','3 64-QAM','4 256-QAM','5 1024-QAM'},[.51 .56 .44 .095]);
            obj.add(link,'AdaptMCS','Адаптивная модуляция',false,[.03 .48 .28 .06]);
            obj.add(link,'RankFallback','SU при плохом cond(H)',false,[.35 .48 .29 .06]);
            obj.add(link,'UE1','UE1 во всём стенде',true,[.68 .48 .14 .06]);
            obj.add(link,'UE2','UE2 во всём стенде',true,[.83 .48 .14 .06]);
            set([obj.Inputs.UE1 obj.Inputs.UE2],'TooltipString', ...
                'Глобальные участники, включая другие ПК. Отключите UE, отсутствующий во всём стенде.');
            obj.add(link,'Duration','Длительность, с','',[.03 .37 .20 .095]);
            obj.add(link,'Interval','Интервал DATA, с','',[.27 .37 .20 .095]);
            obj.add(link,'DownlinkMHz','DL BS → UE, МГц','',[.51 .37 .20 .095]);
            obj.add(link,'UplinkMHz','UL UE → BS, МГц','',[.75 .37 .20 .095]);
            obj.add(link,'DataSymbols','OFDM symbols DATA','',[.03 .25 .20 .095]);
            obj.add(link,'CSIAge','Максимальный CSI age, с','',[.27 .25 .20 .095]);
            obj.add(link,'PollTimeout','Таймаут RF-ответа, с','',[.51 .25 .20 .095]);
            obj.add(link,'Guard','RF guard, с','',[.75 .25 .20 .095]);
            obj.add(link,'Thresholds','ACM пороги SNR, dB (6 значений)','',[.03 .13 .44 .095]);
            obj.add(link,'Smoothing','Сглаживание SNR, с','',[.51 .13 .20 .095]);
            obj.add(link,'Hysteresis','Гистерезис ACM, dB','',[.75 .13 .20 .095]);
            uicontrol(link,'Style','text','Units','normalized','Position',[.03 .015 .94 .095], ...
                'HorizontalAlignment','left','String',sprintf(['FFT64 / Fs1MHz. Текущий PHY: BS + максимум два UE.\n' ...
                'Флаги UE — участники всего стенда, включая другие ПК; отсутствующий UE отключить.\n' ...
                'На других ПК сначала Start RX, затем BS. Локальные RX запускаются до BS автоматически.']));
            uicontrol(radio,'Style','pushbutton','Units','normalized','Position',[.025 .91 .19 .06], ...
                'String','Найти USB SDR','Tag','MUFastScanUSB','Callback',@(~,~)obj.discoverDevices());
            uicontrol(radio,'Style','pushbutton','Units','normalized','Position',[.235 .91 .22 .06], ...
                'String','LED выбранного SDR','Tag','MUFastIdentify','Callback',@(~,~)obj.identifySelected());
            uicontrol(radio,'Style','text','Units','normalized','Position',[.48 .9 .49 .075], ...
                'HorizontalAlignment','left','String','Поиск и LED не включают TX/RX. Выберите строку устройства; роль назначается в последнем столбце.');
            obj.DeviceTable=uitable(radio,'Units','normalized','Position',[.025 .62 .95 .265], ...
                'ColumnName',{'Локальный serial','USB URI','Назначение'},'RowName',{}, ...
                'ColumnWidth',{280 230 220},'ColumnEditable',[false false true], ...
                'ColumnFormat',{'char','char',{'Не используется','BS','UE1','UE2'}}, ...
                'Data',cell(0,3),'Tag','MUFastDevices','CellSelectionCallback',@(~,event)obj.selectEvent(event), ...
                'CellEditCallback',@(~,event)obj.assignDevice(event));
            obj.RoleTable=uitable(radio,'Units','normalized','Position',[.025 .30 .95 .28], ...
                'ColumnName',{'Роль','На этом ПК','Serial (sn:...)','RX ch','TX ch','RX gain dB','TX gain dB','RMS','Peak'}, ...
                'ColumnEditable',[false true true true true true true true true], ...
                'ColumnWidth',{55 85 245 75 75 110 110 65 65},'RowName',{},'Tag','MUFastAssignments');
            obj.RoleTable.CellEditCallback=@(~,~)obj.assignmentsChanged();
            obj.add(radio,'Connection','Подключение',{'antennas','cable'},[.025 .19 .20 .085]);
            obj.add(radio,'RuntimeRoot','Локальный runtime (пусто = установленный)','',[.26 .19 .71 .085]);
            obj.add(radio,'Qualification','Артефакт tail qualification (.mat), локальный путь','',[.025 .07 .945 .085]);
            obj.Status=uicontrol(obj.Figure,'Style','text','Units','normalized','Position',[.025 .065 .95 .045], ...
                'HorizontalAlignment','left','Tag','MUFastSettingsStatus','String','USB не сканировался. Настройки применяются целиком после проверки.');
            obj.button('Применить',[.025 .015 .17 .045],@(~,~)obj.apply(),'MUFastApply');
            obj.button('Сохранить cfg',[.22 .015 .18 .045],@(~,~)obj.saveDialog(),'MUFastSaveConfig');
            obj.button('Загрузить cfg',[.42 .015 .18 .045],@(~,~)obj.loadDialog(),'MUFastLoadConfig');
            obj.button('Закрыть',[.79 .015 .18 .045],@(~,~)obj.hide(),'MUFastSettingsClose');
            obj.setConfiguration(cfg);
        end
        function setConfiguration(obj,cfg)
            obj.Config=cfg; deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
            obj.Inputs.Transport.Value=1+double(deployment.Transport=="radio");
            obj.Inputs.Precoder.Value=1+double(string(cfg.MU.Precoder)=="rzf");
            obj.Inputs.Alpha.String=num2str(cfg.MU.Alpha,17);
            obj.Inputs.AlphaMode.Value=1+double(isfield(cfg.MU,'AlphaMode') && string(cfg.MU.AlphaMode)=="absolute");
            obj.Inputs.Normalization.Value=1+double(string(cfg.MU.PrecoderNormalization)=="total-power");
            obj.Inputs.InitialMCS.Value=cfg.MU.InitialMCS+1;
            obj.Inputs.AdaptMCS.Value=cfg.MU.AdaptMCS; obj.Inputs.RankFallback.Value=cfg.MU.RankFallbackEnabled;
            obj.Inputs.UE1.Value=deployment.ActiveUsers(1); obj.Inputs.UE2.Value=deployment.ActiveUsers(2);
            values=struct('Duration',cfg.Fast.MaxSeconds,'Interval',cfg.Fast.CycleStartIntervalSeconds, ...
                'DownlinkMHz',cfg.MU.DownlinkFrequencyHz/1e6,'UplinkMHz',cfg.MU.UplinkFrequencyHz/1e6, ...
                'DataSymbols',cfg.NumDataSymbols,'CSIAge',cfg.MU.MaxCSIAgeSeconds, ...
                'PollTimeout',deployment.PollTimeoutSeconds,'Guard',deployment.GuardSeconds, ...
                'Smoothing',cfg.Adaptive.SNRSmoothingSeconds,'Hysteresis',cfg.Adaptive.HysteresisDb);
            for name=string(fieldnames(values)).', obj.Inputs.(name).String=num2str(values.(name),12); end
            obj.Inputs.Thresholds.String=mat2str(cfg.Adaptive.ThresholdsSNRdB);
            obj.Inputs.Connection.Value=1+double(string(cfg.Radio.Connection)~="antennas");
            obj.Inputs.RuntimeRoot.String=char(optional(cfg.Fast,'RuntimeRoot',""));
            obj.Inputs.Qualification.String=char(optional(cfg.Fast.ULArbitration,'QualificationArtifact',""));
            nodes=sdr.ofdm.muFastNodes(cfg); profiles=cfg.Fast.OwnerRadio; data=cell(3,9);
            ownerIDs=[nodes.BSOwnerID nodes.UEs.OwnerID];
            for index=1:3
                device=nodes.Devices([nodes.Devices.OwnerID]==ownerIDs(index));
                radio=profiles(string({profiles.OwnerID})==device.OwnerID);
                data(index,:)={char(roleName(index)),ismember(device.OwnerID,deployment.LocalOwners), ...
                    char(device.RadioID),mat2str(device.RXChannels),mat2str(device.TXChannels), ...
                    mat2str(radio.RxGainDb),mat2str(radio.TxGainDb),radio.RMSAmplitude,radio.PeakAmplitude};
            end
            obj.RoleTable.Data=data;
            obj.synchronizeLocalComposition();
            obj.AppliedDraft=obj.snapshotDraft();
            obj.Dirty=false;
        end
        function selectLocalComposition(obj,index)
            if obj.Locked || obj.Busy, return; end
            if nargin<2, index=obj.Inputs.LocalComposition.Value; end
            validateattributes(index,{'double'},{'scalar','integer','>=',1,'<=',8});
            obj.Inputs.LocalComposition.Value=index;
            if index==8, obj.markDirty(); return; end
            masks=[7 3 5 6 1 2 4]; local=logical(bitget(masks(index),1:3));
            data=obj.RoleTable.Data;
            for role=1:3, data{role,2}=local(role); end
            obj.RoleTable.Data=data;
            if local(2), obj.Inputs.UE1.Value=1; end
            if local(3), obj.Inputs.UE2.Value=1; end
            obj.synchronizeLocalComposition(); obj.markDirty();
        end
        function cfg=draft(obj)
            cfg=obj.Config;
            precoders=["zf","rzf"]; cfg.MU.Precoder=precoders(obj.Inputs.Precoder.Value);
            cfg.MU.Alpha=obj.number('Alpha'); modes=["relative","absolute"]; cfg.MU.AlphaMode=modes(obj.Inputs.AlphaMode.Value);
            norms=["equal-stream-power","total-power"]; cfg.MU.PrecoderNormalization=norms(obj.Inputs.Normalization.Value);
            cfg.MU.InitialMCS=obj.Inputs.InitialMCS.Value-1; cfg.MU.AdaptMCS=logical(obj.Inputs.AdaptMCS.Value);
            cfg.MU.RankFallbackEnabled=logical(obj.Inputs.RankFallback.Value);
            cfg.MU.DownlinkFrequencyHz=obj.number('DownlinkMHz')*1e6; cfg.MU.UplinkFrequencyHz=obj.number('UplinkMHz')*1e6;
            cfg.NumDataSymbols=obj.number('DataSymbols'); cfg.MU.MaxCSIAgeSeconds=obj.number('CSIAge');
            cfg.Adaptive.ThresholdsSNRdB=vector(obj.Inputs.Thresholds.String);
            cfg.Adaptive.SNRSmoothingSeconds=obj.number('Smoothing'); cfg.Adaptive.HysteresisDb=obj.number('Hysteresis');
            connections=["antennas","cable"]; cfg.Radio.Connection=connections(obj.Inputs.Connection.Value);
            cfg.Fast.RuntimeRoot=string(obj.Inputs.RuntimeRoot.String);
            cfg.Fast.ULArbitration.QualificationArtifact=string(obj.Inputs.Qualification.String);
            nodes=sdr.ofdm.muFastNodes(cfg); ids=[nodes.BSOwnerID nodes.UEs.OwnerID];
            data=obj.RoleTable.Data; local=strings(1,0);
            for index=1:3
                device=find(string({cfg.Fast.Nodes.Devices.OwnerID})==ids(index));
                cfg.Fast.Nodes.Devices(device).RadioID=string(data{index,3});
                if logical(data{index,2}), local(end+1)=ids(index); end %#ok<AGROW>
                rx=vector(data{index,4}); tx=vector(data{index,5});
                if index==1
                    assert(isequal(rx,[1 2]) && isequal(tx,[1 2]),'sdr:ofdm:MUSettings','BS requires physical channels [1 2].');
                else
                    ue=find([cfg.Fast.Nodes.UEs.UEID]==index-1);
                    cfg.Fast.Nodes.UEs(ue).RXChannel=rx; cfg.Fast.Nodes.UEs(ue).TXChannel=tx;
                end
                entry=find(string({cfg.Fast.OwnerRadio.OwnerID})==ids(index));
                cfg.Fast.OwnerRadio(entry).RxGainDb=vector(data{index,6});
                cfg.Fast.OwnerRadio(entry).TxGainDb=vector(data{index,7});
                cfg.Fast.OwnerRadio(entry).RMSAmplitude=scalar(data{index,8});
                cfg.Fast.OwnerRadio(entry).PeakAmplitude=scalar(data{index,9});
            end
            bs=cfg.Fast.OwnerRadio(string({cfg.Fast.OwnerRadio.OwnerID})==nodes.BSOwnerID);
            cfg.Radio.RadioID=cfg.Fast.Nodes.Devices(deviceIndex(cfg,nodes.BSOwnerID)).RadioID;
            cfg.PeerRadioID=cfg.Fast.Nodes.Devices(deviceIndex(cfg,nodes.UEs(1).OwnerID)).RadioID;
            cfg.Radio.TxGainDb=bs.TxGainDb(1); cfg.Radio.RMSAmplitude=bs.RMSAmplitude; cfg.Radio.PeakAmplitude=bs.PeakAmplitude;
            cfg=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=obj.number('Duration'),CycleIntervalSeconds=obj.number('Interval'));
            active=logical([obj.Inputs.UE1.Value obj.Inputs.UE2.Value]);
            if obj.Inputs.Transport.Value==2 || numel(local)<numel(ids) || ~all(active)
                cfg=sdr.ofdm.muFastRadioConfig(cfg,LocalOwners=local,ActiveUsers=active, ...
                    PollTimeoutSeconds=obj.number('PollTimeout'),GuardSeconds=obj.number('Guard'));
                cfg.Fast.Diagnostic.USBTraceEnabled=false;
            else
                cfg.Fast.Deployment=struct('Transport',"host",'LocalOwners',local,'ActiveUsers',active);
                cfg.Fast.ULArbitration.Mode="host-permit-v1";
            end
            sdr.ofdm.muFastValidateGUIConfig(cfg);
        end
        function accepted=apply(obj)
            accepted=false;
            if obj.Locked || obj.Busy, return; end
            try
                cfg=obj.draft(); obj.Changed(cfg);
                obj.setConfiguration(cfg);
                obj.LastError=""; obj.Status.String='Настройки применены. Открытие окна и Применить не включают радио.';
                accepted=true;
            catch exception
                obj.LastError=string(exception.message); obj.Status.String=char(obj.LastError);
                obj.ApplyError(obj.LastError);
            end
        end
        function discoverDevices(obj)
            if obj.Locked || obj.Busy, return; end
            obj.setBusy(true); cleanup=onCleanup(@()obj.setBusy(false));
            try
                inventory=obj.ScanFcn(); obj.Inventory=inventory; obj.SelectedRow=0;
                data=cell(numel(inventory),3); assignments=obj.RoleTable.Data;
                serials="sn:"+string({inventory.Serial});
                for role=1:3
                    assignments{role,2}=logical(assignments{role,2}) ...
                        && any(strcmpi(serials,string(assignments{role,3})));
                end
                obj.RoleTable.Data=assignments;
                obj.synchronizeLocalComposition(); obj.markDirty();
                for index=1:numel(inventory)
                    id="sn:"+string(inventory(index).Serial); role='Не используется';
                    match=find(strcmpi(string(assignments(:,3)),id));
                    if isscalar(match) && assignments{match,2}, role=char(roleName(match)); end
                    data(index,:)={char(id),char(inventory(index).URI),role};
                end
                obj.DeviceTable.Data=data;
                obj.Status.String=sprintf('На этом ПК найдено SDR: %d. Назначьте роли; лишние устройства не запускаются.',numel(inventory));
                obj.LastError="";
            catch exception
                obj.LastError=string(exception.message); obj.Status.String=char(obj.LastError);
            end
        end
        function selectDevice(obj,row)
            validateattributes(row,{'double'},{'scalar','integer','>=',1,'<=',numel(obj.Inventory)});
            obj.SelectedRow=row;
        end
        function identifySelected(obj)
            if obj.Locked || obj.Busy, return; end
            if obj.SelectedRow<1, obj.Status.String='Сначала выберите строку найденного SDR.'; return; end
            obj.setBusy(true); cleanup=onCleanup(@()obj.setBusy(false));
            try
                obj.IdentifyFcn("sn:"+string(obj.Inventory(obj.SelectedRow).Serial));
                obj.LastError=""; obj.Status.String='LED: индикация завершена, исходное состояние восстановлено.';
            catch exception
                obj.LastError=string(exception.message); obj.Status.String=char(obj.LastError);
            end
        end
        function setLocked(obj,locked)
            obj.Locked=locked; controls=findall(obj.Figure,'-property','Enable');
            if locked || obj.Busy, value='off'; else, value='on'; end
            for index=1:numel(controls), controls(index).Enable=value; end
        end
        function changed=hasUnappliedChanges(obj)
            changed=~isequaln(obj.snapshotDraft(),obj.AppliedDraft);
            obj.Dirty=changed;
        end
        function saveConfig(obj,path)
            assert(~obj.Locked && ~obj.Busy,'sdr:ofdm:MUSettings','Settings are locked.');
            cfg=obj.draft(); save(path,'cfg','-v7');
        end
        function loadConfig(obj,path)
            assert(~obj.Locked && ~obj.Busy,'sdr:ofdm:MUSettings','Settings are locked.');
            names=string({whos('-file',path).name});
            if any(names=="cfg")
                stored=load(path,'cfg'); cfg=stored.cfg;
            else
                stored=load(path,'result'); cfg=stored.result.config;
            end
            sdr.ofdm.muFastValidateGUIConfig(cfg);
            nodes=sdr.ofdm.muFastNodes(cfg);
            assert(nodes.Topology=="independent",'sdr:ofdm:MUSettings','Three-owner cfg required.');
            applied=obj.AppliedDraft;
            obj.setConfiguration(cfg); obj.AppliedDraft=applied;
            obj.hasUnappliedChanges();
            obj.Status.String='cfg загружена в черновик. Проверьте локальные роли и пути, затем Применить.';
        end
        function delete(obj)
            if isgraphics(obj.Figure), obj.Figure.CloseRequestFcn=''; delete(obj.Figure); end
        end
    end
    methods (Access=private)
        function out=add(obj,parent,name,label,value,position)
            uicontrol(parent,'Style','text','Units','normalized','Position',position+[0 position(4)*.52 0 -position(4)*.52], ...
                'String',label,'HorizontalAlignment','left');
            style='edit'; if iscell(value), style='popupmenu'; elseif islogical(value), style='checkbox'; end
            out=uicontrol(parent,'Style',style,'Units','normalized','Position',position.*[1 1 1 .52], ...
                'Tag',char("MUSetting"+name));
            if islogical(value), out.Value=value; else, out.String=value; end
            obj.Inputs.(name)=out;
            out.Callback=@(~,~)obj.markDirty();
        end
        function button(obj,label,position,callback,tag)
            uicontrol(obj.Figure,'Style','pushbutton','Units','normalized','Position',position, ...
                'String',label,'Callback',callback,'Tag',tag);
        end
        function value=number(obj,name), value=str2double(obj.Inputs.(name).String); end
        function setBusy(obj,busy)
            if ~isvalid(obj), return; end
            obj.Busy=busy; obj.setLocked(obj.Locked); obj.BusyChanged();
        end
        function selectEvent(obj,event)
            if ~isempty(event.Indices), obj.SelectedRow=event.Indices(1,1); end
        end
        function assignDevice(obj,event)
            if obj.Locked || obj.Busy || event.Indices(2)~=3, return; end
            index=find(["BS","UE1","UE2"]==string(event.NewData));
            data=obj.RoleTable.Data; serial=string(obj.DeviceTable.Data{event.Indices(1),1});
            previous=find(strcmpi(string(data(:,3)),serial));
            if isempty(index)
                for role=reshape(previous,1,[]), data{role,2}=false; end
            else
                if isscalar(previous) && previous~=index
                    data{previous,3}=data{index,3}; data{previous,2}=data{index,2};
                end
                data{index,3}=char(serial); data{index,2}=true;
            end
            obj.RoleTable.Data=data;
            obj.synchronizeLocalComposition(); obj.markDirty();
            inventory=obj.DeviceTable.Data;
            for row=1:size(inventory,1)
                role=find(strcmpi(string(data(:,3)),string(inventory{row,1})) & cell2mat(data(:,2)));
                inventory{row,3}='Не используется';
                if isscalar(role), inventory{row,3}=char(roleName(role)); end
            end
            obj.DeviceTable.Data=inventory;
        end
        function assignmentsChanged(obj)
            obj.synchronizeLocalComposition(); obj.markDirty();
        end
        function synchronizeLocalComposition(obj)
            data=obj.RoleTable.Data;
            mask=sum(double(cell2mat(data(:,2))).'.*[1 2 4]);
            index=find([7 3 5 6 1 2 4]==mask,1);
            if isempty(index), index=8; end
            obj.Inputs.LocalComposition.Value=index;
            if mask~=7, obj.Inputs.Transport.Value=2; end
        end
        function markDirty(obj)
            if obj.hasUnappliedChanges()
                obj.Status.String='Есть неприменённые настройки. Нажмите Применить перед Start.';
            end
        end
        function state=snapshotDraft(obj)
            state=struct('BaseConfig',obj.Config,'Roles',{obj.RoleTable.Data},'Inputs',struct());
            for name=string(fieldnames(obj.Inputs)).'
                input=obj.Inputs.(name);
                state.Inputs.(name)=struct('String',{input.String},'Value',input.Value);
            end
        end
        function hide(obj)
            if isgraphics(obj.Figure), obj.Figure.Visible='off'; end
        end
        function saveDialog(obj)
            [file,path]=uiputfile('*.mat','Сохранить MU cfg');
            if isequal(file,0), return; end
            try
                obj.saveConfig(fullfile(path,file));
            catch exception
                obj.Status.String=exception.message;
            end
        end
        function loadDialog(obj)
            [file,path]=uigetfile('*.mat','Загрузить MU cfg');
            if isequal(file,0), return; end
            try
                obj.loadConfig(fullfile(path,file));
            catch exception
                obj.Status.String=exception.message;
            end
        end
    end
end
function value=optional(input,name,default)
value=default; if isfield(input,name), value=input.(name); end
end
function value=roleName(index)
names=["BS","UE1","UE2"]; value=names(index);
end
function values=vector(text)
if isnumeric(text), values=text; return; end
parts=split(strip(regexprep(string(text),'[\[\],;]',' ')));
parts=parts(strlength(parts)>0); values=reshape(str2double(parts),1,[]);
assert(~isempty(values) && all(isfinite(values)),'sdr:ofdm:MUSettings','Enter a finite numeric vector.');
end
function value=scalar(input)
value=input; if ~isnumeric(input), value=str2double(string(input)); end
validateattributes(value,{'double'},{'scalar','finite','real'});
end
function index=deviceIndex(cfg,owner)
index=find(string({cfg.Fast.Nodes.Devices.OwnerID})==owner);
end
