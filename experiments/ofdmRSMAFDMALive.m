function app=ofdmRSMAFDMALive(opt)
%OFDMRSMAFDMALIVE Monitor paced RSMA with two simultaneous IQ reports.
arguments
    opt.DataSymbols (1,1) double {mustBeMember(opt.DataSymbols,[32 256])}=32
    opt.AsyncUSB (1,1) logical=true
    opt.ContinuousUE (1,1) logical=false
    opt.RadioProfile=""
    opt.Adaptation (1,1) double {mustBeMember(opt.Adaptation,[1 2 3])}=1
    opt.ProfileUE1Prefix (1,1) logical=false
    opt.ProfileUE2SIC (1,1) logical=false
    opt.PipelineDepth (1,1) double {mustBeMember(opt.PipelineDepth,[1 3])}=1
    opt.RingFDMAUL (1,1) logical=false
    opt.CompareUL (1,1) logical=false
    opt.CIR8LDPC (1,1) logical
    opt.UplinkFrequencyHz (1,1) double {mustBeReal}=2462e6
    opt.Visible (1,1) string {mustBeMember(opt.Visible,["on","off"])}="on"
end
pairs=sdr.ofdm.rsmaFDMACarriers();
mustBeMember(opt.UplinkFrequencyHz,pairs(:,2));
pairLabels=compose("DL %d / UL %d МГц",pairs/1e6).';
if opt.ContinuousUE, opt.DataSymbols=256; end
assert(opt.Adaptation==1 || opt.DataSymbols==256,'sdr:ofdm:PrivateProtection', ...
    'Private protection requires DATA 256.');
assert(~opt.ProfileUE1Prefix || opt.ContinuousUE,'sdr:ofdm:PrefixTrace', ...
    'UE1 prefix profiling requires ContinuousUE.');
assert(~opt.ProfileUE2SIC || opt.ContinuousUE,'sdr:ofdm:SICTrace', ...
    'UE2 SIC profiling requires ContinuousUE.');
if opt.DataSymbols==256, opt.PipelineDepth=3; end
if ~isfield(opt,'CIR8LDPC'), opt.CIR8LDPC=~opt.CompareUL; end
assert(~(opt.CIR8LDPC && opt.CompareUL),'Choose a single UL experiment.');
assert(opt.PipelineDepth==1 || (opt.AsyncUSB && opt.CIR8LDPC && ~opt.RingFDMAUL), ...
    'sdr:ofdm:PipelineConfig','RF pipeline requires AsyncUSB and CIR8 + LDPC without ring capture.');
ulFormat="полная CSI";
if opt.CIR8LDPC, ulFormat="CIR8 + LDPC"; end
if opt.CompareUL, ulFormat="сравнение 4 форм"; end
fig=uifigure('Visible','off','Name','RSMA  /  FDMA     •     IQ-модель', ...
    'Position',[60 60 1220 740],'Color',[.94 .96 .98]);
movegui(fig,'center');
grid=uigridlayout(fig,[4 1],'RowHeight',{42,40,'1x',36},'Padding',[16 12 16 12]);
bar=uigridlayout(grid,[1 5],'ColumnWidth',{'1x',175,125,100,150},'Padding',[0 0 0 0]);
uilabel(bar,'Text','RSMA   /   FDMA     •     BS + 2 UE','FontSize',21,'FontWeight','bold');
source=uidropdown(bar,'Items',{'IQ-модель','RF · 3 SDR','Диагностика UL'},'ValueChangedFcn',@changeMode);
go=uibutton(bar,'Text','Старт','BackgroundColor',[.02 .4 .37],'FontColor','white','ButtonPushedFcn',@launch);
halt=uibutton(bar,'Text','Стоп','Enable','off','ButtonPushedFcn',@cancel);
export=uibutton(bar,'Text','Сохранить MAT','Enable','off','ButtonPushedFcn',@saveResult);
settings=uigridlayout(grid,[1 12],'ColumnWidth',{80,64,65,56,70,80,110,52,48,60,190,'1x'}, ...
    'ColumnSpacing',6,'Padding',[0 3 0 3]);
uilabel(settings,'Text','Интервалы');
cycles=number(300,12000);
uilabel(settings,'Text','Прогрев');
warm=number(40,200);
uilabel(settings,'Text','Приём UL');
mode=uidropdown(settings,'Items',{'blocks','batch'});
uilabel(settings,'Text','Потоки на узел');
threads=number(2,64);
if opt.ContinuousUE, threads.Value=1; end
uilabel(settings,'Text','RF, с');
duration=uieditfield(settings,'numeric','Limits',[.1 600],'Value',3,'Enable','off');
carrier=uidropdown(settings,'Items',pairLabels,'ItemsData',pairs(:,2).', ...
    'Value',opt.UplinkFrequencyHz,'Enable','off','ValueChangedFcn',@changeMode);
adaptation=uidropdown(settings,'Items',{'Базовая адаптация · v9', ...
    'Защита Private · v9','Защита Private + доли Common · v10'}, ...
    'ItemsData',[1 2 3],'Value',opt.Adaptation,'Enable','off', ...
    'Tooltip','Выбор алгоритма для следующего старта RF с DATA 256');
if opt.DataSymbols~=256, adaptation.Visible='off'; end
rf=false; diagnostic=false;
transport="USB · libusb130";
if opt.AsyncUSB, transport="USB · асинхронный"; end
body=uigridlayout(grid,[2 2],'ColumnWidth',{'1x',315},'Padding',[0 0 0 0]);
colors=[.09 .32 .68;.01 .53 .42;.86 .38 .08];
view=uigridlayout(body,[2 1],'RowHeight',{30,'1x'},'Padding',[0 0 0 0]);
view.Layout.Row=[1 2]; view.Layout.Column=1;
selector=uigridlayout(view,[1 3],'ColumnWidth',{'1x',140,170},'Padding',[0 0 0 0]);
caption=uilabel(selector,'Text','Ожидание DATA','FontWeight','bold');
freeze=uicheckbox(selector,'Text','Стоп-кадр','ValueChangedFcn',@selectFrame);
picker=uidropdown(selector,'Items',{'—'},'Enable','off','ValueChangedFcn',@selectFrame);
tabs=uitabgroup(view);
iq=diagnostics(tabs,colors);
history=uigridlayout(uitab(tabs,'Title','Время и MCS'),[2 1]);
tabs.SelectionChangedFcn=@tabChanged;
ax=uiaxes(history);
timing=curves(ax,{'Период','Готовность'},'Время от старта DATA, мс');
periodGuide=yline(ax,50,'--','50 мс','HandleVisibility','off');
mx=uiaxes(history);
streams=curves(mx,{'Общий','UE1','UE2'},'СКК активных потоков, MCS');
xlabel(mx,'Интервал');
panel=uipanel(body,'BackgroundColor','white','BorderType','none');
panel.Layout.Row=[1 2]; panel.Layout.Column=2;
side=uigridlayout(panel,[10 1],'RowHeight',{25,38,38,38,36,26,32,32,32,'1x'}, ...
    'BackgroundColor','white','Padding',[16 12 16 10],'RowSpacing',5);
heading('Обратная связь');
freshLabel=metric(); readyLabel=metric(); periodLabel=metric(); ulLabel=metric();
heading('CRC OK / активные DATA');
common=metric(); private1=metric(); private2=metric();
detail=uilabel(side,'Text','','WordWrap','on','VerticalAlignment','top','FontSize',13);
status=uilabel(grid,'Text','Без радио. Старт запускает три фоновых процесса MATLAB.','FontSize',14);
host=sdr.ofdm.SessionProcess("rsmafdmabs");
folder=""; map=[]; result=[]; stopping=false; closing=false; busy=false;
ueMaps=cell(1,2); ueStamps=zeros(1,2,'uint64');
options=[]; last=-1; started=[];
frames={}; displayed=0; heldFrame=[]; radioCache=[];
viewerGuard=[]; bsStamp=int64(0); latestBS=[]; latestRows=[]; liveDrawing=false;
refreshSeconds=.1;
if opt.ContinuousUE, refreshSeconds=.2; duration.Limits=[1 600]; end
ticker=timer('ExecutionMode','fixedSpacing','Period',refreshSeconds,'TimerFcn',@poll);
fig.CloseRequestFcn=@closeWindow;
fig.DeleteFcn=@dispose;
resetView();
if isstruct(opt.RadioProfile) || string(opt.RadioProfile)~=""
    source.Value='RF · 3 SDR';
    changeMode([],[]);
end
fig.Visible=opt.Visible;
app=struct('Figure',fig,'Start',go,'Stop',halt,'Cycles',cycles,'Warmup',warm, ...
    'ULMode',mode,'ComputeThreads',threads,'Status',status,'Result',@getResult, ...
    'Frame',picker,'Freeze',freeze,'Mode',source,'Duration',duration,'UplinkFrequencyHz',carrier, ...
    'Adaptation',adaptation,'RadioConfig',@radioConfig);

    function changeMode(~,~)
        if busy, return; end
        diagnostic=strcmp(source.Value,'Диагностика UL');
        rf=diagnostic || strcmp(source.Value,'RF · 3 SDR');
        configure();
        if diagnostic
            status.Text="Старт диагностики включает передачу UE1 и UE2 по очереди на "+ ...
                carrier.Value/1e6+" МГц. BS только принимает.";
        elseif rf
            status.Text="Старт RF включает передачу на трёх E316. "+pairLabels(pairs(:,2)==carrier.Value)+ ...
                ". Диагностика UL выполняется отдельно.";
        else
            status.Text='IQ-модель без радио.';
        end
        if displayed>0 || ~isempty(result)
            status.Text=string(status.Text)+" Графики предыдущей серии.";
        end
    end
    function configure()
        periodGuide.Value=50; periodGuide.Label='50 мс';
        adaptation.Enable=rf && ~diagnostic && opt.DataSymbols==256;
        if rf
            fig.Name="RSMA / FDMA   •   RF   •   "+pairLabels(pairs(:,2)==carrier.Value)+ ...
                "   •   UL "+ulFormat+"   •   3 × ANTSDR E316   •   "+transport;
            go.Text='Старт RF'; go.BackgroundColor=[.72 .19 .08];
            if ~diagnostic && opt.ContinuousUE
                fig.Name=string(fig.Name)+"   •   ContinuousUE   / DATA 256   •   ранний заказ";
                if opt.ProfileUE1Prefix, fig.Name=string(fig.Name)+"   •   префикс UE1"; end
                if opt.ProfileUE2SIC, fig.Name=string(fig.Name)+"   •   SIC UE2"; end
                [~,~,period]=sdr.ofdm.rsmaIndependentBudget(duration.Value,true);
                periodGuide.Value=1000*period; periodGuide.Label=sprintf('Мин. %.3f мс',1000*period);
            elseif ~diagnostic && opt.PipelineDepth==3
                fig.Name=string(fig.Name)+"   •   Конвейер 3 / 75 мс";
                if opt.DataSymbols==256, fig.Name=string(fig.Name)+"   / DATA 256"; end
                periodGuide.Value=75; periodGuide.Label='75 мс';
            end
            set([cycles warm mode],'Enable','off'); set([duration carrier],'Enable','on');
            if diagnostic
                go.Text='Проверить UL'; duration.Enable='off';
                fig.Name='RSMA / FDMA   •   Диагностика UL с передачей';
            end
        else
            fig.Name='RSMA / FDMA   •   IQ-модель';
            go.Text='Старт'; go.BackgroundColor=[.02 .4 .37];
            set([cycles warm mode],'Enable','on'); set([duration carrier],'Enable','off');
        end
    end
    function selectFrame(~,~)
        if isempty(frames), return; end
        if busy && ~freeze.Value
            picker.Enable='off'; picker.Value=picker.Items{end};
        else
            picker.Enable='on';
        end
        j=find(strcmp(picker.Items,picker.Value),1);
        f=frames{j};
        if displayed==f{1}.Index && ~liveDrawing, return; end
        iq.Draw(f,liveDrawing,liveDrawing && ~freeze.Value);
        heldFrame=f;
        displayed=f{1}.Index;
        caption.Text=sprintf('Интервал %d    •    DATA № %d',displayed,f{1}.Sequence);
    end
    function tabChanged(~,~)
        if ~liveDrawing, return; end
        if tabs.SelectedTab==history.Parent
            drawTiming();
        elseif ~isempty(heldFrame)
            iq.Draw(heldFrame,true,~freeze.Value);
        end
    end
    function updateFrames()
        if isempty(frames), return; end
        picker.Items=cellfun(@(v)sprintf('DATA № %d',v{1}.Sequence),frames,'UniformOutput',false);
        picker.Value=picker.Items{end};
        selectFrame();
    end
    function readFrame()
        if freeze.Value && displayed>0, return; end
        v=cell(1,3);
        names=["spectrum.mat","iq1.mat","iq2.mat"];
        for j=1:3
            v{j}=sdr.ofdm.viewerMailbox("read",fullfile(folder,names(j)));
            if isempty(v{j}) || v{j}.Sequence~=v{1}.Sequence, return; end
        end
        if v{1}.Index<=displayed, return; end
        frames=[frames(max(1,end-6):end) {v}];
        updateFrames();
    end

    function field=number(value,limit)
        field=uieditfield(settings,'numeric','Limits',[1 limit],'RoundFractionalValues','on','Value',value);
    end
    function lines=curves(a,names,caption)
        hold(a,'on'); a.XGrid='on'; a.YGrid='on';
        title(a,caption); lines=gobjects(1,numel(names));
        for j=1:numel(names)
            lines(j)=plot(a,NaN,NaN,'.-','Color',colors(j,:),'LineWidth',1.25,'DisplayName',names{j});
        end
        legend(a,'Location','northoutside','Orientation','horizontal','AutoUpdate','off');
    end
    function heading(caption)
        uilabel(side,'Text',caption,'FontWeight','bold','FontSize',15);
    end
    function label=metric()
        label=uilabel(side,'Text','','FontSize',14);
    end
    function resetView()
        radioCache=[];
        bsStamp=int64(0); latestBS=[]; latestRows=[]; liveDrawing=false;
        frames={}; displayed=0; heldFrame=[]; freeze.Value=false; freeze.Enable='on';
        picker.Items={'—'}; picker.Enable='off'; caption.Text='Ожидание DATA';
        iq.Reset();
        set([timing streams],'XData',NaN,'YData',NaN);
        freshLabel.Text='Свежая CSI   —'; readyLabel.Text='К сетке   —';
        periodLabel.Text='Период ≤ 50 мс   —'; ulLabel.Text='UL   UE1 —    UE2 —';
        common.Text='Общий   —'; private1.Text='UE1   —'; private2.Text='UE2   —';
        detail.Text='Пропуски UL не засчитываются как успешный CRC. Выключенные потоки исключены.';
    end
    function cfg=radioConfig()
        % Preview the exact worker configuration without starting a process.
        assert(rf,'sdr:ofdm:FDMAProfile','Select an RF mode first.');
        depth=1; symbols=32;
        if ~diagnostic, depth=opt.PipelineDepth; symbols=opt.DataSymbols; end
        continuous=opt.ContinuousUE && ~diagnostic;
        protect=symbols==256 && adaptation.Value>=2;
        cfg=sdr.ofdm.rsmaFDMARadioConfig(Mode="pluto",RadioProfile=opt.RadioProfile, ...
            DurationSeconds=duration.Value, ...
            GroupedData=continuous,IndependentBS=continuous,ContinuousUE=continuous, ...
            ProtectPrivate=protect,BalanceCommon=protect && adaptation.Value==3, ...
            PipelineDepth=depth,DataSymbols=symbols, ...
            ComputeThreads=threads.Value,UplinkFrequencyHz=carrier.Value, ...
            AsyncUSB=opt.AsyncUSB && ~diagnostic);
        cfg.Fast.FDMADiagnostic=diagnostic;
        if continuous
            cfg.Fast.ProfileRSMAQPC=true;
            cfg.Fast.CaptureFDMAUL=false;
            if opt.ProfileUE1Prefix, cfg.Fast.ProfileUE1Prefix=true; end
            if opt.ProfileUE2SIC, cfg.Fast.ProfileUE2SIC=true; end
        end
        if opt.CIR8LDPC && ~diagnostic
            cfg.Fast.CIR8LDPC=true;
            cfg.Fast.Readiness.MaxSeconds=60;
        end
        if opt.CompareUL && ~diagnostic
            stream=RandStream('mt19937ar','Seed',20261221);
            [~,order]=sort(rand(stream,4,512),1);
            cfg.Fast.ULWaveformSchedule=order(:).';
            % Allow more offline warmup time without changing latency limits.
            cfg.Fast.Readiness.MaxSeconds=60;
        end
        if opt.RingFDMAUL && ~diagnostic
            cfg.Fast.RingFDMAUL=true;
            cfg.Fast.ProfileRSMAQPC=true;
        end
        if ~diagnostic, cfg.Fast.Live.UpdateSeconds=refreshSeconds; end
        sdr.ofdm.rsmaLiveValidate(cfg);
    end
    function launch(~,~)
        if busy, return; end
        busy=true; stopping=false; last=-1; result=[]; started=tic;
        set([source duration carrier adaptation cycles warm mode threads go export],'Enable','off'); halt.Enable='on';
        resetView();
        options=struct('Cycles',cycles.Value,'Warmup',warm.Value,'ULMode',string(mode.Value), ...
            'ComputeThreads',threads.Value);
        try
            if rf && ~diagnostic
                viewerGuard=sdr.ofdm.rsmaViewerPriority();
                % Skip missed ticks instead of adding rendering time to every period.
                ticker.ExecutionMode='fixedRate'; ticker.BusyMode='drop';
                ticker.Period=refreshSeconds;
            else
                ticker.ExecutionMode='fixedSpacing';
                ticker.Period=.4;
            end
            folder=string(tempname); mkdir(folder);
            if rf
                cfg=radioConfig();
                periodLabel.Text='Период BS, P95    —';
                if ~diagnostic
                    map=sdr.ofdm.RSMABSLiveView(folder,true);
                    ueStamps(:)=0;
                    for u=1:2, ueMaps{u}=sdr.ofdm.RSMAUELiveView(folder,u,true,cfg.NumDataSymbols); end
                end
                Mode=cfg.Mode; SaveResults=true;
                save(fullfile(folder,'config.mat'),'cfg','Mode','SaveResults');
                timing(1).DisplayName='Период BS'; timing(2).DisplayName='Возраст CSI';
                title(ax,'Интервал циклов BS и возраст CSI, мс');
                host=sdr.ofdm.SessionProcess("mufastlive");
                host.submit(folder,@requestStop);
                if diagnostic
                    status.Text='Диагностика UL · запись фона и отдельная проверка UE1 и UE2…';
                    detail.Text='Проверка CRC, повторов и помех после передачи. Результат не управляет Live.';
                else
                    status.Text='RF · Проверка профиля и подготовка BS и UE…';
                end
                start(ticker); return
            end
            timing(1).DisplayName='Период'; timing(2).DisplayName='Готовность';
            title(ax,'Время от старта DATA, мс');
            host=sdr.ofdm.SessionProcess("rsmafdmabs");
            save(fullfile(folder,'options.mat'),'options');
            path=fullfile(folder,'progress.bin');
            fid=fopen(path,'w'); assert(fid>=0,'Cannot create progress file.');
            guard=onCleanup(@()fclose(fid));
            fwrite(fid,zeros(2+13*options.Cycles,1),'double'); clear guard
            map=memmapfile(char(path),'Format','double','Writable',true);
            host.submit(folder,@requestStop);
            status.Text='Запуск BS и двух UE. Подготовка LDPC…';
            start(ticker);
        catch ex
            finish("Ошибка запуска. "+ex.message);
        end
    end
    function requestStop()
        if rf && strlength(folder)>0 && isfolder(folder)
            fid=fopen(fullfile(folder,'stop'),'w');
            if fid>=0, fclose(fid); end
        elseif ~isempty(map)
            map.Data(1)=1;
        end
    end
    function cancel(~,~)
        stopping=true; requestStop(); halt.Enable='off';
        status.Text='Остановка BS и UE…';
    end
    function poll(~,~)
        try
            done=host.finished();
            if rf, pollRadio(done); return; end
            k=map.Data(2);
            n=max(0,k-options.Warmup-1);
            if ~done && k>options.Warmup, readFrame(); end
            if n>0 && n~=last
                show(reshape(map.Data(3:2+13*n),13,n),n);
                last=n;
            end
            if done
                host.check();
                if stopping
                    finish("Остановлено. На графиках остались предварительные данные.");
                else
                    data=load(fullfile(folder,'result.mat'),'out');
                    result=data.out;
                    frames=cellfun(@(b,x,y){b,x,y},result.BS.Snapshots, ...
                        result.UEs{1}.Snapshots,result.UEs{2}.Snapshots,'UniformOutput',false);
                    if ~freeze.Value || isempty(heldFrame), updateFrames(); end
                    finish(sprintf('Готово   •   %d интервалов   •   %.2f с по меткам BS   •   модель без SDR', ...
                        n,sum(result.Paced.PeriodMs)/1000));
                end
            elseif ~stopping
                if k==0
                    status.Text=sprintf('Запуск процессов и подготовка LDPC   •   %.0f с',toc(started));
                elseif k<=options.Warmup
                    status.Text=sprintf('Прогрев   %d / %d',k,options.Warmup);
                else
                    status.Text=sprintf('Сетка 50 мс   •   %d / %d интервалов   •   %.1f %%',n,options.Cycles,100*n/options.Cycles);
                end
            end
        catch ex
            finish("Ошибка. "+ex.message);
        end
    end
    function pollRadio(done)
        if ~done
            if stopping || diagnostic, return; end
            [b,stamp]=map.read(bsStamp);
            if ~isempty(b)
                bsStamp=stamp;
                if ~b.HardwareUsed, return; end
                latestBS=b;
            end
            if isempty(latestBS), return; end
            fresh=latestBS.Totals.Cycles~=last;
            if ~fresh && displayed>=last, return; end
            users=cell(1,2);
            if ~freeze.Value || displayed==0
                for u=1:2
                    [users{u},version]=ueMaps{u}.read(ueStamps(u));
                    if ~isempty(users{u}), ueStamps(u)=version; end
                end
            end
            % A later UE publication can complete an already cached BS frame.
            if ~fresh && all(cellfun(@isempty,users)), return; end
            liveDrawing=true;
            if fresh
                showRadio(latestBS,users);
                if opt.ContinuousUE
                    status.Text=sprintf('RF · BS   %.2f / %g с   •   В очередь поставлено %d DATA', ...
                        latestBS.ElapsedSeconds,duration.Value,last);
                else
                    status.Text=sprintf('RF · BS   %.2f с   •   %d завершённых циклов',latestBS.ElapsedSeconds,last);
                end
            else
                updateRadioFrame(latestBS,users);
            end
            return
        end
        liveDrawing=false;
        host.check();
        msg=sdr.ofdm.viewerMailbox("read",fullfile(folder,'result.mat'));
        assert(~isempty(msg),'sdr:ofdm:FDMAResult','Missing RF completion record.');
        message="RF · "+string(msg.ArtifactPath);
        if stopping || msg.Cancelled, message="Остановлено. "+message; end
        if strlength(msg.Error)>0, message="Ошибка RF. "+msg.Error+" "+message; end
        if isfile(msg.ArtifactPath)
            saved=load(msg.ArtifactPath,'result');
            result=saved.result.output;
            if diagnostic && ~stopping && ~msg.Cancelled && isfield(result,'qualification')
                if result.qualification.Passed
                    message="Диагностика UL пройдена. "+string(msg.ArtifactPath);
                else
                    message="Диагностика UL не пройдена. "+string(msg.Error)+" "+string(msg.ArtifactPath);
                end
                linesText=strings(1,numel(result.Probes));
                for j=1:numel(result.Probes)
                    probe=result.Probes{j}; reason=string(probe.Error);
                    if isfield(probe,'Correlation'), reason=probe.Correlation.Decision; end
                    linesText(j)=sprintf('UE%d · CRC %d / %d · %s',j,probe.CRCFrameCounts,reason);
                end
                detail.Text=join(linesText,newline);
            end
            if isfield(result,'BS') && isfield(result.BS,'Engine') && isfield(result.BS.Engine,'Totals')
                users=cell(1,2);
                for u=1:2
                    if isfield(result.UEs{u},'Engine'), users{u}=result.UEs{u}.Engine; end
                end
                showRadio(result.BS.Engine,users);
            end
        end
        finish(message);
    end
    function showRadio(b,users)
        t=b.Totals; last=t.Cycles;
        freshLabel.Text=sprintf('CSI    UE1 %d    UE2 %d',t.CSI);
        readyLabel.Text=sprintf('Статусы    UE1 %d    UE2 %d',t.Status);
        ulLabel.Text=sprintf('Потери CSI    UE1 %d    UE2 %d',t.LostCSI);
        total=t.ACK+t.NACK+t.Unknown;
        common.Text=sprintf('Общий на обоих UE    %d / %d',t.ACK(1),total(1));
        private1.Text=sprintf('Приватный UE1    %d / %d',t.ACK(2),total(2));
        private2.Text=sprintf('Приватный UE2    %d / %d',t.ACK(3),total(3));
        note='Статус приходит в следующем UL.';
        if opt.ContinuousUE, note='UL раз в три DATA. Поздние статусы учитываются.'; end
        detail.Text=sprintf('Общий / UE1 / UE2\nNACK   %d / %d / %d\nНеизвестно   %d / %d / %d\n%s', ...
            t.NACK,t.Unknown,note);
        if isfield(b,'TimingMCS')
            latestRows=b.TimingMCS;
        elseif isfield(b,'CycleLog') && ~isempty(b.CycleLog)
            rows=[b.CycleLog{max(1,end-299):end}];
            latestRows=[[rows.StartSeconds].' [rows.AgeMs].' vertcat(rows.MCS)];
            if opt.ContinuousUE, latestRows(:,1)=[rows.EnqueueSeconds].'; end
        end
        if ~isempty(latestRows)
            periods=1000*diff(latestRows(:,1));
            if ~liveDrawing || tabs.SelectedTab==history.Parent, drawTiming(); end
            if ~isempty(periods), periodLabel.Text=sprintf('Период BS, P95    %.2f мс',prctile(periods,95)); end
        end
        updateRadioFrame(b,users);
    end
    function updateRadioFrame(b,users)
        if freeze.Value && displayed>0 && liveDrawing, return; end
        [next,radioCache]=sdr.ofdm.rsmaFDMARadioFrames(b,users,1e6,liveDrawing,radioCache,displayed);
        if liveDrawing && isempty(next)
            if isempty(heldFrame)
                caption.Text='Ожидание снимков BS и обоих UE';
            else
                caption.Text=sprintf('DATA № %d    •    ожидание снимков, отставание %d', ...
                    heldFrame{1}.Sequence,last-displayed);
            end
        end
        if ~isempty(next)
            frames=next;
            if ~freeze.Value || isempty(heldFrame), displayed=0; updateFrames(); end
        end
    end
    function drawTiming()
        if isempty(latestRows), return; end
        idx=last-size(latestRows,1)+(1:size(latestRows,1));
        set(timing(1),'XData',idx(2:end),'YData',1000*diff(latestRows(:,1)));
        set(timing(2),'XData',idx,'YData',latestRows(:,2));
        m=latestRows(:,3:5); m(m<0)=NaN;
        for j=1:3, set(streams(j),'XData',idx,'YData',m(:,j)); end
    end
    function show(d,n)
        ix=max(1,n-299):n;
        for j=1:2, set(timing(j),'XData',ix,'YData',d(j,ix)); end
        for j=1:3, set(streams(j),'XData',ix,'YData',d(6+j,ix)); end
        fresh=logical(d(4,:));
        freshLabel.Text=sprintf('Свежая CSI     %.1f %%   (%d/%d)',100*mean(fresh),sum(fresh),n);
        readyLabel.Text=sprintf('CSI и готовность к сетке    %.1f %%',100*mean(fresh & d(3,:)>=0));
        periodLabel.Text=sprintf('CSI и период ≤ 50 мс    %.1f %%',100*mean(fresh & d(1,:)<=50));
        ulLabel.Text=sprintf('UL    UE1  %.1f %%     UE2  %.1f %%',100*mean(d(5,:)),100*mean(d(6,:)));
        counts=sum(isfinite(d(7:9,:)),2);
        common.Text=sprintf('Общий на обоих UE    %d / %d',sum(all(d(10:11,:)==2,1)),counts(1));
        private1.Text=sprintf('Приватный UE1    %d / %d',nnz(d(12,:)==2),counts(2));
        private2.Text=sprintf('Приватный UE2    %d / %d',nnz(d(13,:)==2),counts(3));
        detail.Text=sprintf('P95 за всю серию\nПериод   %.2f мс\nГотовность   %.2f мс\n\nНа графиках последние %d интервалов.', ...
            prctile(d(1,:),95),prctile(d(2,:),95),numel(ix));
    end
    function finish(message)
        stop(ticker); halt.Enable='off';
        releaseJob();
        busy=false;
        if closing, delete(fig); return; end
        if freeze.Value && ~isempty(result) && ~isempty(heldFrame)
            iq.Draw(heldFrame,false);
            held=find(cellfun(@(v)v{1}.Index==displayed,frames),1);
            if isempty(held), frames=[{heldFrame} frames]; held=1; end
            picker.Items=cellfun(@(v)sprintf('DATA № %d',v{1}.Sequence),frames,'UniformOutput',false);
            picker.Value=picker.Items{held};
        end
        freeze.Enable='off';
        if ~isempty(frames), picker.Enable='on'; end
        set([source threads go],'Enable','on'); configure();
        if ~isempty(result) && ~rf, export.Enable='on'; end
        status.Text=message; status.Tooltip=message;
    end
    function releaseJob()
        viewerGuard=[]; liveDrawing=false;
        host.close(); map=[]; ueMaps=cell(1,2);
        if strlength(folder)>0 && isfolder(folder) && host.ActiveDirectory==""
            rmdir(folder,'s'); folder="";
        end
    end
    function closeWindow(~,~)
        if busy
            closing=true; cancel(); fig.Visible='off';
        else
            delete(fig);
        end
    end
    function dispose(~,~)
        stop(ticker); delete(ticker); releaseJob();
    end
    function out=getResult()
        out=result;
    end
    function saveResult(~,~)
        root=fileparts(fileparts(mfilename('fullpath')));
        dest=fullfile(root,'results');
        if ~isfolder(dest), mkdir(dest); end
        [file,path]=uiputfile('*.mat','Сохранить серию',fullfile(dest,'rsma_fdma.mat'));
        if isequal(file,0), return; end
        out=result;
        save(fullfile(path,file),'out','-v7.3');
        status.Text="Сохранено в "+string(fullfile(path,file));
    end
end

function ui=diagnostics(tabs,colors)
% Reuse the graphics handles across snapshots.
g=uigridlayout(uitab(tabs,'Title','Созвездия'),[4 2], ...
    'RowHeight',{'1x',24,'1x',24},'RowSpacing',2,'Padding',[4 6 4 4]);
names=["Общий","Приватный после SIC"];
pointIndex=[1 3]; % Keep snapshot indices, colors and line tags stable.
points=gobjects(2,2); refs=points; labels=gobjects(2,1);
for u=1:2
    for j=1:2
        a=uiaxes(g); a.Layout.Row=2*u-1; a.Layout.Column=j;
        hold(a,'on'); grid(a,'on'); axis(a,'equal'); a.FontSize=10;
        a.XLim=[-2 2]; a.YLim=[-2 2];
        xlabel(a,'I'); ylabel(a,'Q');
        title(a,"UE"+u+" · "+names(j),'FontSize',12);
        points(u,j)=plot(a,NaN,NaN,'.','Color',colors(pointIndex(j),:),'MarkerSize',5, ...
            'Tag',sprintf('IQ%d_%d',u,pointIndex(j)));
        refs(u,j)=plot(a,NaN,NaN,'+','Color',[.15 .15 .2],'MarkerSize',6,'LineWidth',1.2);
    end
    labels(u)=uilabel(g,'Text','','HorizontalAlignment','center','FontSize',13);
    labels(u).Layout.Row=2*u; labels(u).Layout.Column=[1 2];
end
s=uigridlayout(uitab(tabs,'Title','Спектры'),[2 1]);
spectra=gobjects(2,2);
for j=1:2
    a=uiaxes(s); hold(a,'on'); grid(a,'on');
    if j==1
        title(a,'DL  ·  вход приёмников UE'); legendNames={'UE1','UE2'};
    else
        title(a,'UL  ·  смесь FDMA на BS до разделения полос'); legendNames={'BS RX1','BS RX2'};
        xline(a,-250,'--','UE1','HandleVisibility','off');
        xline(a,250,'--','UE2','HandleVisibility','off');
    end
    for u=1:2
        spectra(j,u)=plot(a,NaN,NaN,'Color',colors(u,:),'LineWidth',1.1, ...
            'DisplayName',legendNames{u},'Tag',sprintf('PSD%d_%d',j,u));
    end
    a.XLim=[-500 500]; ylabel(a,'PSD, дБ/Гц'); xlabel(a,'Частота относительно несущей, кГц');
    legend(a,'Location','northeast','Orientation','horizontal');
end
c=uigridlayout(uitab(tabs,'Title','Канал и фаза'),[2 2]);
gain=gobjects(2,3); phase=gobjects(2,1);
for u=1:2
    a=uiaxes(c); hold(a,'on'); grid(a,'on');
    title(a,"UE"+u+" · эффективный канал DATA");
    for j=1:3
        gain(u,j)=plot(a,NaN,NaN,'Color',colors(j,:),'LineWidth',1.2);
    end
    legend(a,{'Общий','P1','P2'},'Orientation','horizontal','Location','northoutside');
    xlabel(a,'Индекс активного тона'); ylabel(a,'Амплитуда, дБ');
    a=uiaxes(c); grid(a,'on'); hold(a,'on');
    phase(u)=plot(a,NaN,NaN,'.-','Color',colors(u,:));
    title(a,"UE"+u+" · фаза по пилотам"); xlabel(a,'Символ OFDM'); ylabel(a,'рад');
end
tags=strings(2,2);
ui=struct('Reset',@reset,'Draw',@draw);
    function reset()
        tags(:)="";
        set([points(:);refs(:);spectra(:);gain(:);phase(:)],'XData',NaN,'YData',NaN);
        for user=1:2
            labels(user).Text='Ожидание DATA';
            for col=1:2
                title(points(user,col).Parent,"UE"+user+" · "+names(col));
            end
        end
    end
    function draw(v,visibleOnly,preview)
        if nargin<3, preview=false; end
        showSpectrum=~visibleOnly || tabs.SelectedTab==s.Parent;
        showChannel=~visibleOnly || tabs.SelectedTab==c.Parent;
        showIQ=~visibleOnly || tabs.SelectedTab==g.Parent;
        for user=1:2
            f=v{user+1};
            missing=isfield(f,'MissingSnapshot') && f.MissingSnapshot;
            if showSpectrum
                ps={f.Spectrum,v{1}.Spectrum(:,user)};
                for row=1:2
                    n=numel(ps{row});
                    set(spectra(row,user),'XData',(-n/2:n/2-1)*1000/n,'YData',ps{row});
                end
            end
            if showChannel
                set(phase(user),'XData',1:numel(f.Phase),'YData',f.Phase);
                for col=1:3
                    h=[];
                    if ~isempty(f.Channel) && any(f.Channel(:,col))
                        h=20*log10(abs(f.Channel(:,col)));
                    end
                    set(gain(user,col),'XData',1:numel(h),'YData',h);
                end
            end
            if ~showIQ, continue; end
            for col=1:2
                z=f.Points{pointIndex(col)};
                if preview && size(z,2)>32
                    % Span the whole frame and preserve every tone per selected symbol.
                    z=z(:,round(linspace(1,size(z,2),32)));
                end
                z=z(:);
                set(points(user,col),'XData',real(z),'YData',imag(z));
                m=f.Orders(col); ideal=[];
                if missing
                    tag="нет снимка";
                elseif ~f.Header
                    tag="нет заголовка";
                elseif m==0
                    tag="выкл";
                elseif isempty(z)
                    tag="нет точек";
                    if col==2 && f.State(1)==1, tag="ошибка CRC общего"; end
                else
                    if m==2
                        tag="BPSK"; ideal=[-1 1]*(1+1i)/sqrt(2);
                    else
                        tag=string(m)+"-QAM";
                        if m==4, tag="QPSK"; end
                        ideal=qammod((0:m-1)',m,'UnitAveragePower',true);
                    end
                end
                a=points(user,col).Parent;
                limit=max([1.6;abs(real(z));abs(imag(z))])*1.05;
                if preview, limit=ceil(limit*2)/2; end
                if a.XLim(2)~=limit || a.YLim(2)~=limit
                    a.XLim=[-limit limit]; a.YLim=[-limit limit];
                end
                if tags(user,col)~=tag
                    tags(user,col)=tag;
                    set(refs(user,col),'XData',real(ideal),'YData',imag(ideal));
                    a.Title.String="UE"+user+" · "+names(col)+" · "+tag;
                end
            end
            if missing
                labels(user).Text="UE"+user+"   •   нет снимка для этого DATA";
            elseif ~f.Header
                labels(user).Text="UE"+user+"   •   заголовок DATA не принят";
            else
                states=["выкл","ошибка","OK"];
                labels(user).Text=sprintf('UE%d    CRC общий / свой   %s / %s      DD-EVM   %.1f / %.1f %%      SINR   %.1f / %.1f дБ      CFO   %.0f Гц', ...
                    user,states(f.State(1)+1),states(f.State(2)+1),f.EVMPercent,f.SINRdB,f.CFOHz);
            end
        end
    end
end
