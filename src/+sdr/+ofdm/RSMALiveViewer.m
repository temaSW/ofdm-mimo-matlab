classdef RSMALiveViewer < handle
    %RSMALIVEVIEWER Session-bound monitor. Native I/O lives in mufastlive.
    properties (SetAccess=private)
        Config
        Figure
        Running=false
        Paused=false
        History={}
        CycleLog={}
        Frozen={}
        LastError=""
        ArtifactPath=""
        Controls
    end
    properties (Access=private)
        Worker=[]
        Job=""
        Timer=[]
        Clock
        Count=0
        Polling=false
        Closing=false
        Ax=gobjects(2,5)
        Pending={[],[],[]}
    end
    methods
        function o=RSMALiveViewer(c,visible)
            sdr.ofdm.rsmaLiveValidate(c); o.Config=c;
            f=figure('Name','RSMA   /   BS + UE1 + UE2','NumberTitle','off', ...
                'MenuBar','none','ToolBar','none','Color',[.95 .96 .98], ...
                'Units','normalized','Position',[.04 .09 .92 .82],'Visible',visible, ...
                'CloseRequestFcn',@(~,~)o.close());
            o.Figure=f;
            ui=@(style,label,x,y,w,cb)uicontrol(f,'Style',style,'String',label, ...
                'Units','normalized','Position',[x y w .04],'Callback',cb,'FontSize',10);
            a.Mode=ui('popupmenu',{'Модель','SDR'},.01,.944,.08,[]);
            a.Mode.Value=1+(c.Mode=="pluto");
            ui('text','Мощности',.1,.94,.068,[]);
            split='auto'; if ~isempty(c.RSMA.PowerFractions), split=num2str(c.RSMA.PowerFractions,10); end
            a.Split=ui('edit',split,.17,.944,.135,[]);
            ui('text','M C/P1/P2',.31,.94,.065,[]);
            a.Orders=ui('edit',ordersText(c.RSMA),.38,.944,.09,[]);
            ui('pushbutton','Применить',.48,.944,.09,@(~,~)o.applySettings());
            ui('pushbutton','Старт',.58,.944,.067,@(~,~)o.start());
            ui('pushbutton','Стоп',.65,.944,.067,@(~,~)o.stop());
            a.Pause=ui('pushbutton','Пауза',.72,.944,.07,@(~,~)o.togglePause());
            ui('pushbutton','Сохранить',.8,.944,.09,@(~,~)o.saveEpisode());
            ui('pushbutton','Открыть',.9,.944,.09,@(~,~)o.choose());
            a.Menu=ui('popupmenu',{'—'},.01,.894,.2,@(~,~)o.select());
            ui('text','Запись, с',.215,.89,.065,[]);
            a.Duration=ui('edit',num2str(c.Fast.MaxSeconds,15),.28,.894,.052,[]);
            a.Duration.TooltipString='От 0,1 до 600 секунд. Подготовка SDR в это время не входит.';
            ui('pushbutton','Журнал',.34,.894,.075,@(~,~)o.showLog());
            ui('text','LDPC R',.42,.89,.05,[]);
            a.Rates=ui('edit',rateText(c.RSMA),.47,.894,.155,[]);
            a.Rates.TooltipString='auto — 32 символа, выбор MCS и мощностей. Вручную 0.5 0.5 0.5 или off без FEC.';
            a.Status=ui('text','Готово',.63,.888,.365,[]);
            a.Status.HorizontalAlignment='left';
            a.Info=ui('text','',.01,.70,.98,[]);
            a.Info.Position(4)=.19; a.Info.HorizontalAlignment='left';
            a.Info.FontName='Consolas'; a.Info.FontSize=9;
            o.Controls=a;
            for u=1:2
                for k=1:5
                    o.Ax(u,k)=axes(f,'Units','normalized','Position',[.045+.196*(k-1) .39-.33*(u-1) .15 .234]);
                end
            end
            o.render();
        end
        function ok=applySettings(o)
            ok=false; if o.Running, return; end
            try
                a=o.Controls; c=o.Config; modes=["simulation","pluto"]; c.Mode=modes(a.Mode.Value);
                duration=str2double(strrep(a.Duration.String,',','.'));
                assert(isreal(duration) && isfinite(duration) && duration>=.1 && duration<=600, ...
                    'sdr:ofdm:RSMADuration','Введите время записи от 0,1 до 600 с.');
                if duration~=c.Fast.MaxSeconds
                    budget=sdr.ofdm.muFastLiveConfig(c,DurationSeconds=duration, ...
                        CycleIntervalSeconds=c.Fast.CycleStartIntervalSeconds);
                    c.Fast.MaxSeconds=duration; c.Fast.Live.DurationSeconds=duration;
                    c.Fast.MaxCycles=budget.Fast.MaxCycles; c.Fast.MaxTXBlocks=budget.Fast.MaxTXBlocks;
                end
                split=strtrim(string(a.Split.String)); c.RSMA.PowerFractions=[];
                if ~strcmpi(split,"auto"), c.RSMA.PowerFractions=str2double(strsplit(split)); end
                rates=strtrim(string(a.Rates.String));
                if strcmpi(rates,"auto")
                    assert(isempty(c.RSMA.PowerFractions),'sdr:ofdm:RSMAAdaptive','Для адаптации MCS задайте мощности auto.');
                    if ~isfield(c.RSMA,'Goodput'), c=sdr.ofdm.rsmaGoodputConfig(c); end
                else
                    if isfield(c.RSMA,'Goodput'), c.RSMA=rmfield(c.RSMA,'Goodput'); end
                    orders=strtrim(string(a.Orders.String));
                    if strcmpi(orders,"auto") || startsWith(orders,"auto ≤"), orders="4 4 4"; end
                    c.RSMA.ModulationOrders=str2double(strsplit(orders));
                    c.RSMA.NRCodeRates=[];
                    if ~strcmpi(rates,"off")
                        c.RSMA.NRCodeRates=str2double(strsplit(replace(rates,",",".")));
                    end
                end
                sdr.ofdm.rsmaLiveValidate(c); o.Config=c; o.LastError=""; ok=true;
                a.Orders.String=ordersText(c.RSMA);
                o.Controls.Status.String='Настройки применены к следующему запуску';
            catch e
                o.LastError=string(e.message); o.Controls.Status.String=o.LastError;
            end
        end
        function start(o)
            if ~o.applySettings(), return; end
            o.CycleLog={}; o.History={}; o.Frozen={}; o.Paused=false; o.Count=0; o.ArtifactPath="";
            o.Controls.Pause.String='Пауза'; o.Pending={[],[],[]};
            cfg=o.Config; o.Running=true; o.Controls.Duration.Enable='off';
            o.Controls.Rates.Enable='off';
            o.Controls.Status.String='Подготовка'; o.render();
            try
                if cfg.Mode=="pluto" || cfg.Fast.UseNativeMock
                    o.Job=string(tempname); mkdir(o.Job);
                    Mode=cfg.Mode; SaveResults=true;
                    save(fullfile(o.Job,'config.mat'),'cfg','Mode','SaveResults');
                    o.Worker=sdr.ofdm.SessionProcess('mufastlive');
                    o.Worker.submit(o.Job,@()o.signal());
                else
                    id=erase(char(java.util.UUID.randomUUID()),'-');
                    o.Config.Fast.SessionToken=uint32(hex2dec(reshape(id,8,4).')).';
                    o.Config.RSMA.SessionToken=o.Config.Fast.SessionToken;
                end
                o.Timer=timer('ExecutionMode','fixedSpacing','Period',.15,'TimerFcn',@(~,~)o.poll());
                o.Clock=tic;
                start(o.Timer);
            catch e
                o.LastError=string(e.message); o.signal();
                if ~isempty(o.Worker) && ~o.Worker.finished()
                    o.Worker.close();
                end
                o.release(); o.Controls.Status.String=o.LastError;
            end
        end
        function poll(o)
            if ~o.Running || o.Polling, return; end
            o.Polling=true;
            pollingGuard=onCleanup(@()o.endPoll());
            try
                if isempty(o.Worker)
                    c=o.Config;
                    if toc(o.Clock)>=c.Fast.MaxSeconds || o.Count>=c.Fast.MaxCycles, o.stop(); return; end
                    if toc(o.Clock)<o.Count*c.Fast.CycleStartIntervalSeconds, return; end
                    c.Fast.Sequence=c.Fast.Sequence+2*o.Count; c.RSMA.Sequence=c.Fast.Sequence;
                    o.Count=o.Count+1;
                    prior=[];
                    if ~isempty(o.History), prior=o.History{end}.BS; end
                    r=sdr.ofdm.rsmaLiveModel(c,1,prior);
                    if ~isempty(o.History)
                        previous=o.History{end}.Totals;
                        for key=string(fieldnames(previous)).'
                            r.BS.Totals.(key)=r.BS.Totals.(key)+previous.(key);
                        end
                        r.BS.Current.Totals=r.BS.Totals;
                        r.BS.Current.Duration=r.BS.Current.Duration+o.History{end}.BS.Duration ...
                            +max(0,c.Fast.CycleStartIntervalSeconds-o.History{end}.BS.CycleSeconds);
                    end
                    r.BS.Current.CycleSeconds=r.Seconds;
                    row=r.BS.CycleLog{end}; row.EndSeconds=r.BS.Current.Duration;
                    o.CycleLog{end+1}=row;
                    o.add(r.BS,r.UEs,c);
                else
                    files=["live-bs.mat","live-ue1.mat","live-ue2.mat"];
                    for i=1:3
                        snap=sdr.ofdm.viewerMailbox('read',fullfile(o.Job,files(i)));
                        if isstruct(snap) && isfield(snap,'Current'), o.Pending{i}=snap; end
                    end
                    if ~isempty(o.Pending{1}), o.add(o.Pending{1},o.Pending(2:3),o.Config); end
                    if o.Worker.finished()
                        msg=sdr.ofdm.viewerMailbox('read',fullfile(o.Job,'result.mat'));
                        o.Worker.check();
                        o.ArtifactPath=msg.ArtifactPath; o.LastError=msg.Error;
                        o.release();
                        if isfile(o.ArtifactPath), o.loadRun(o.ArtifactPath); end
                    end
                end
                if ~o.Paused, o.render(); end
                if strlength(o.LastError)>0, o.Controls.Status.String=o.LastError; end
            catch e
                o.LastError=string(e.message); o.Controls.Status.String=o.LastError; o.stop();
                if ~isempty(o.Worker) && o.Worker.finished(), o.release(); end
            end
            if o.Closing && ~o.Running, delete(o); end
        end
        function stop(o)
            if ~isempty(o.Worker), o.signal(); o.Controls.Status.String='Остановка SDR'; return; end
            o.release();
            if ~isempty(o.History) && ~o.Closing, o.render(); end
        end
        function togglePause(o)
            o.Paused=~o.Paused;
            if o.Paused
                o.Frozen=o.History; o.Controls.Pause.String='Далее'; o.render();
            else
                o.Frozen={}; o.Controls.Pause.String='Пауза'; o.render();
            end
        end
        function x=selectedFrame(o)
            h=o.History; if o.Paused, h=o.Frozen; end
            x=[]; if ~isempty(h), x=h{min(numel(h),o.Controls.Menu.Value)}; end
        end
        function showLog(o)
            if isempty(o.CycleLog)
                o.Controls.Status.String='Журнал доступен после завершения циклов. При работе SDR дождитесь остановки.';
                return
            end
            rows=o.CycleLog;
            data=cell(numel(rows),33);
            for k=1:numel(rows)
                v=rows{k}; missed=string(v.MissedPhase);
                if isfield(v,'CSISourceSequence')
                    data(k,31:32)={v.CSISourceSequence,char(v.BootstrapReason)};
                    if v.Bootstrap || v.CSISourceSequence~=v.Sequence
                        data{k,33}=mat2str(double(v.NextCSIReceived));
                    end
                end
                if missed=="ack", missed="status"; end
                data(k,1:13)={v.Sequence,char(string(v.UTC,'HH:mm:ss.SSS')),round(v.EndSeconds,3), ...
                    char(missed),round(v.AgeMs,1),mat2str(v.Power,3),round(v.SE,2), ...
                    round(v.SNRdB(1),2),round(v.SNRdB(2),2),stateText(v.Status(1,:)), ...
                    stateText(v.Status(2,:)),mat2str(v.EVMPercent(1,:),3),mat2str(v.EVMPercent(2,:),3)};
                if isfield(v,'MCS') && all(isfinite(v.MCS))
                    data(k,14:15)={mat2str(v.MCS),mat2str(100*v.PredictedBLER,3)};
                end
                if isfield(v,'ModeGoodputKbps') && ~all(isnan(v.ModeGoodputKbps))
                    data(k,16:18)={round(v.ChannelCorrelation,4),round(v.ConditionNumber,2),round(v.ZFLossDB,2)};
                    rates=round(v.ModeGoodputKbps,2);
                    data(k,19:22)=num2cell(rates);
                    for j=find(~isfinite(rates)), data{k,18+j}='—'; end
                end
                if isfield(v,'LTFSINRdB')
                    for u=1:2
                        data(k,22+4*(u-1)+(1:4))={mat2str(round(v.CSISINRdB(u,:),2)), ...
                            mat2str(round(v.LTFSINRdB(u,:),2)),round(v.LTFPrivateSIRdB(u),2), ...
                            round(v.LTFMUIINRdB(u),2)};
                    end
                end
            end
            f=figure('Name','RSMA   /   Журнал BS   /   Статусы и DD-EVM в порядке common, private', ...
                'NumberTitle','off','MenuBar','none','ToolBar','none','Units','normalized', ...
                'Position',[.05 .2 .9 .6],'Visible',o.Figure.Visible);
            uitable(f,'Units','normalized','Position',[0 0 1 1],'Data',data, ...
                'ColumnName',{'Seq','UTC','Конец, с','Пропуск','CSI, мс','Pc P1 P2','СЭ', ...
                'SNR1, дБ','SNR2, дБ','UE1 C/P','UE2 C/P','EVM1, %','EVM2, %','MCS C/P1/P2','Прогноз BLER UE, %', ...
                'ρ','κ','Потери ZF, дБ','SDMA, кбит/с','C+P, кбит/с','Только C, кбит/с','Один P, кбит/с', ...
                'UE1 CSI SINR C/P, дБ','UE1 LTF SINR C/P, дБ','UE1 SIR P, дБ','UE1 INR, дБ', ...
                'UE2 CSI SINR C/P, дБ','UE2 LTF SINR C/P, дБ','UE2 SIR P, дБ','UE2 INR, дБ', ...
                'Seq использованной CSI','Без CSI, причина','Новая CSI UE1/2'}, ...
                'ColumnWidth',{55 105 80 75 70 145 60 80 80 110 110 115 115 115 155 65 65 105 110 105 125 120 ...
                155 155 110 105 155 155 110 105 150 140 130});
        end
        function path=saveEpisode(o)
            x=o.selectedFrame(); path=""; if isempty(x), return; end
            payload=struct('Episode',x,'EffectiveConfig',x.Config,'metrics',x.Totals, ...
                'NativeArtifact',o.ArtifactPath,'CycleLog',{o.CycleLog});
            r=sdr.runExperiment(@(~)payload,x.Config,SaveResults=true);
            path=r.artifactPath; o.Controls.Status.String=path;
        end
        function replay(o,path)
            assert(~o.Running,'sdr:ofdm:RSMAReplay','Stop before replay.');
            o.Paused=false; o.Frozen={}; o.History={}; o.CycleLog={}; o.ArtifactPath=string(path);
            o.Controls.Pause.String='Пауза'; o.loadRun(path);
            if ~isempty(o.History)
                o.Controls.Duration.String=num2str(o.History{end}.Config.Fast.MaxSeconds,15);
                p=o.History{end}.Config.RSMA;
                o.Controls.Rates.String=rateText(p);
                o.Controls.Orders.String=ordersText(p);
                o.Controls.Split.String='auto';
                if ~isempty(p.PowerFractions), o.Controls.Split.String=num2str(p.PowerFractions,15); end
            end
            o.Controls.Mode.Value=1; o.render();
        end
        function close(o)
            o.Closing=true; o.stop();
            if ~o.Running, delete(o); else, o.Figure.Visible='off'; end
        end
        function delete(o)
            o.signal();
            if ~isempty(o.Timer) && isvalid(o.Timer), stop(o.Timer); delete(o.Timer); end
            if ~isempty(o.Worker)
                clock=tic;
                while ~o.Worker.finished() && toc(clock)<150, pause(.05); end
                if o.Worker.finished(), o.release(); else, warning('sdr:ofdm:RSMAStop','Shutdown pending: %s',o.Job); end
            end
            if isgraphics(o.Figure), delete(o.Figure); end
        end
    end
    methods (Access=private)
        function endPoll(o)
            if isvalid(o), o.Polling=false; end
        end
        function signal(o)
            if isfolder(o.Job)
                fid=fopen(fullfile(o.Job,'stop'),'w'); if fid>=0, fclose(fid); end
            end
        end
        function release(o)
            o.Running=false; o.Controls.Duration.Enable='on';
            o.Controls.Rates.Enable='on';
            if ~isempty(o.Timer) && isvalid(o.Timer), stop(o.Timer); delete(o.Timer); end
            if ~isempty(o.Worker), o.Worker.close(); o.Worker=[]; end
            if strlength(o.Job)>0 && isfolder(o.Job), rmdir(o.Job,'s'); o.Job=""; end
            o.Controls.Status.String='Остановлено';
        end
        function choose(o)
            if o.Running, return; end
            [name,folder]=uigetfile('*.mat');
            if ~isequal(name,0), o.replay(fullfile(folder,name)); end
        end
        function loadRun(o,path)
            s=load(path,'result'); r=s.result.output;
            if isfield(r,'Episode')
                o.History={r.Episode};
                if isfield(r,'CycleLog'), o.CycleLog=r.CycleLog; end
                return
            end
            if ~isfield(r.BS,'Engine') || ~isfield(r.BS.Engine,'History'), return; end
            bs=r.BS.Engine; c=r.EffectiveConfig;
            if isfield(bs,'CycleLog'), o.CycleLog=bs.CycleLog; end
            if isfield(r.BS,'Stats'), bs.Stats=r.BS.Stats; end
            histories={[],[]};
            for u=1:2
                if isfield(r.UEs{u},'Engine') && isfield(r.UEs{u}.Engine,'History')
                    histories{u}=episodes(r.UEs{u}.Engine);
                end
            end
            for row=episodes(bs)
                bs.Current=row{1}; users={[],[]};
                if bs.Current.Complete
                    bs.Phase="complete";
                elseif isfield(r.BS.Engine,'Phase')
                    bs.Phase=r.BS.Engine.Phase;
                end
                for u=1:2
                    for frame=histories{u}
                        if frame{1}.Sequence==bs.Current.Sequence
                            users{u}=struct('Current',frame{1},'Stats',r.UEs{u}.Stats);
                        end
                    end
                end
                o.add(bs,users,c);
            end
        end
        function add(o,bs,users,c)
            b=bs.Current; if isempty(b), return; end
            c.RSMA.Sequence=b.Sequence; c.RSMA.SessionToken=b.Token; c.Fast.SessionToken=b.Token;
            x=struct('Config',c,'BS',b,'UE',{{[],[]}},'Phase',bs.Phase,'Totals',bs.Totals);
            if isfield(b,'Totals'), x.Totals=b.Totals; end
            nodes=sdr.ofdm.muFastNodes(c);
            if isfield(bs,'Stats'), x.Native.(nodes.BSOwnerID)=bs.Stats; end
            for u=1:2
                if isempty(users{u}), continue; end
                d=users{u}.Current;
                if ~isempty(d) && isequal(d.Token,b.Token) && d.Sequence==b.Sequence
                    x.UE{u}=d;
                    if isfield(users{u},'Stats'), x.Native.(nodes.UEs(u).OwnerID)=users{u}.Stats; end
                end
            end
            i=find(cellfun(@(v)v.BS.Sequence==b.Sequence && isequal(v.BS.Token,b.Token),o.History),1);
            if isempty(i), i=numel(o.History)+1;
            else
                old=o.History{i};
                for u=1:2
                    if isempty(x.UE{u}), x.UE{u}=old.UE{u}; end
                end
            end
            o.History{i}=x;
            [~,ix]=sort(cellfun(@(v)v.BS.Sequence,o.History)); o.History=o.History(ix);
            o.History=o.History(max(1,end-c.Fast.Live.HistoryPackets+1):end);
        end
        function select(o)
            if ~o.Paused, o.togglePause(); end
            o.render();
        end
        function render(o)
            if ~o.Paused
                if isempty(o.History), labels={'—'};
                else, labels=cellfun(@(x)sprintf('#%d   %s',x.BS.Sequence,string(x.BS.UTC,'HH:mm:ss.SSS')),o.History,'UniformOutput',false); end
                set(o.Controls.Menu,'String',labels,'Value',numel(labels));
            end
            x=o.selectedFrame();
            o.Controls.Info.String=sdr.ofdm.rsmaDisplay(o.Ax,x,o.Config);
            if ~isempty(x)
                b=x.BS;
                status="остановлено"; if o.Running, status="сеанс"; end
                if o.Paused, status=status+" · пауза просмотра"; end
                mode=x.Config.Mode;
                if x.Config.Fast.UseNativeMock, mode="native mock"; end
                o.Controls.Status.String=sprintf('%s   %s   %s   #%d   UTC %s   %s   %s', ...
                    status,mode,sprintf('%08X',b.Token),b.Sequence,string(b.UTC,'HH:mm:ss.SSS'),x.Phase,b.MissedPhase);
            end
        end
    end
end

function text=ordersText(p)
if ~isfield(p,'Goodput'), text=num2str(p.ModulationOrders); return; end
text='auto';
if isfield(p.Goodput,'MaxModulationOrder')
    text=sprintf('auto ≤%d',p.Goodput.MaxModulationOrder);
end
end

function text=rateText(p)
text='off';
if isfield(p,'Goodput')
    text='auto';
elseif isfield(p,'NRCodeRates') && ~isempty(p.NRCodeRates)
    text=strtrim(sprintf('%.12g ',p.NRCodeRates));
end
end

function rows=episodes(engine)
rows=engine.History;
if ~isempty(engine.Current) && ~engine.Current.Complete, rows{end+1}=engine.Current; end
end

function text=stateText(state)
names=["выкл","NACK","ACK","?"];
state(isnan(state))=3;
text=char(join(names(state+1),"/"));
end
