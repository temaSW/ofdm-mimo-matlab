classdef RSMABSWorkers < handle
    %RSMABSWORKERS Two ordered DATA producers and one streaming FDMA receiver.
    % Only the owner touches the radio. Each local SPSC map publishes the
    % ticket last and cannot reuse a column until its result is consumed.
    properties (Access=private)
        Hosts=cell(1,3)
        Folders=strings(1,3)
        Maps=cell(1,3)
        Samples=cell(1,3)
        Token
        Written=zeros(1,3)
        Read=zeros(1,3)
        Peak=zeros(1,3)
        Service={[],[],[]}
        TraceUL=false
        DisplayUL=false
        Wake=cell(1,3)
        ULTiming=zeros(0,7)
        ULBase=0
    end
    methods
        function start(o,c,cancel)
            o.Token=c.Fast.SessionToken;
            o.TraceUL=traceEnabled(c);
            folder=c.Fast.Live.Directory;
            o.DisplayUL=isfield(c.Fast,'ContinuousUE') && strlength(folder)>0 && ...
                isfile(fullfile(folder,'live-bs.bin'));
            if o.TraceUL
                o.ULTiming=nan(128+ceil(c.Fast.MaxSeconds/.008192),7);
            end
            for k=1:3
                folder=string(tempname); mkdir(folder); o.Folders(k)=folder;
                save(fullfile(folder,'job.mat'),'c');
                [o.Maps{k},o.Samples{k}]=channel(folder,k,c,true);
                o.Wake{k}=workerWake(folder,k,c);
                o.Hosts{k}=sdr.ofdm.SessionProcess("rsmabs",k);
                o.Hosts{k}.submit(folder);
            end
            t=tic;
            while any(o.pids()==0)
                o.check();
                assert(toc(t)<120 && ~cancel(),'sdr:ofdm:BSWorker','BS startup cancelled or timed out.');
                pause(.03);
            end
            assert(numel(unique(o.pids()))==3);
        end
        function check(o)
            for k=1:3
                if o.Hosts{k}.finished()
                    o.Hosts{k}.check();
                    error('sdr:ofdm:BSWorker','BS worker %d stopped early.',k);
                end
            end
        end
        function ids=pids(o)
            ids=cellfun(@(m)m.Data.Ready,o.Maps);
        end
        function n=pendingUL(o)
            % Includes replies that still own a slot until the BS takes them.
            n=o.Written(3)-o.Read(3);
        end
        function yes=canSubmitUL(o)
            yes=o.pendingUL()<depth(3);
        end
        function submit(o,k,job)
            m=o.Maps{k}; ticket=o.Written(k)+1;
            capacity=depth(k);
            assert(ticket-o.Read(k)<=capacity,'sdr:ofdm:BSQueue','BS worker %d queue full.',k);
            i=1+mod(ticket-1,capacity);
            if isfield(job,'IQ')
                % Transfer each complete complex block without byte indexing.
                o.Samples{k}.Data(i).IQ=[real(job.IQ) imag(job.IQ)];
                job=rmfield(job,'IQ');
            end
            job.Ticket=ticket; job.Token=o.Token;
            bytes=getByteStreamFromArray(job);
            assert(numel(bytes)<=inputSize(k),'sdr:ofdm:BSQueue','Oversized BS job.');
            m.Data.In(1:numel(bytes),i)=bytes(:); m.Data.N(i)=numel(bytes);
            if o.TraceUL && k==3 && ticket-o.ULBase<=size(o.ULTiming,1)
                o.ULTiming(ticket-o.ULBase,1)=stamp();
            end
            m.Data.Request=ticket;
            if ~isempty(o.Wake{k}), o.Wake{k}.Set(); end
            o.Written(k)=ticket;
            o.Peak(k)=max(o.Peak(k),ticket-o.Read(k));
        end
        function r=take(o,k)
            r=[];
            if o.Read(k)==o.Written(k), return; end
            m=o.Maps{k}; ticket=o.Read(k)+1;
            if m.Data.Reply<ticket, return; end
            i=1+mod(ticket-1,depth(k));
            r=getArrayFromByteStream(m.Data.Out(1:m.Data.M(i),i).');
            assert(r.Ticket==ticket && isequal(r.Token,o.Token),'sdr:ofdm:BSQueue','Wrong BS reply.');
            if o.TraceUL && k==3 && ticket-o.ULBase<=size(o.ULTiming,1)
                o.ULTiming(ticket-o.ULBase,2:7)=[r.ULTrace stamp()];
            end
            if k<=2 && isfield(r,'Sequence')
                v=o.Samples{k}.Data(i).IQ;
                r.Wave=complex(v(:,1:2),v(:,3:4));
            elseif k==3 && o.DisplayUL && isfield(r,'Reports') && any(~cellfun(@isempty,r.Reports))
                % The input slot still belongs to this reply until Read advances.
                v=o.Samples{k}.Data(i).IQ;
                r.DisplayIQ=complex(v(:,1:2),v(:,3:4));
            end
            o.Service{k}(end+1)=r.Seconds;
            o.Read(k)=ticket;
        end
        function activate(o)
            for k=1:3, o.Maps{k}.Data.Active=1; end
        end
        function s=stats(o)
            base=cellfun(@(m)m.Data.Base,o.Maps);
            s=struct('PID',o.pids(),'Submitted',o.Written-base,'Collected',o.Read-base, ...
                'Peak',o.Peak,'ServiceSeconds',{o.Service});
            if o.TraceUL
                n=min(s.Submitted(3),size(o.ULTiming,1));
                s.ULTiming=o.ULTiming(1:n,:);
                s.ULTimingDropped=s.Submitted(3)-n;
                s.ULTimingColumns={'Submit','Start','ReceiveBegin','ReceiveEnd','DesignSeconds','PackBegin','Collected'};
                s.ULPublished=o.Maps{3}.Data.Reply-base(3);
            end
        end
        function reset(o)
            % Separate the synthetic startup exchange from the live session.
            for k=1:3, o.submit(k,struct('Reset',true)); end
            t=tic;
            for k=1:3
                while o.Read(k)<o.Written(k)
                    if isempty(o.take(k))
                        o.check(); assert(toc(t)<10); pause(.001);
                    end
                end
            end
            o.Peak(:)=0; o.Service={[],[],[]};
            o.ULBase=o.Read(3); o.ULTiming(:)=NaN;
            for k=1:3
                o.Maps{k}.Data.Base=o.Read(k);
                o.Maps{k}.Data.Active=0;
            end
        end
        function close(o)
            for k=1:3
                if ~isempty(o.Maps{k}), o.Maps{k}.Data.Stop=1; end
                if ~isempty(o.Wake{k})
                    o.Wake{k}.Set(); o.Wake{k}.Dispose(); o.Wake{k}=[];
                end
            end
            o.Maps=cell(1,3); o.Samples=cell(1,3);
            for k=1:3
                if ~isempty(o.Hosts{k})
                    o.Hosts{k}.close();
                    if strlength(o.Hosts{k}.ActiveDirectory)>0, continue; end
                end
                folder=o.Folders(k);
                if strlength(folder)==0 || ~isfolder(folder), continue; end
                files=dir(folder);
                for f=files(~[files.isdir]).', delete(fullfile(folder,f.name)); end
                rmdir(folder);
            end
        end
    end
    methods (Static)
        function run(folder,k,parentPID)
            x=load(fullfile(folder,'job.mat'),'c'); c=x.c;
            guard=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
            [m,samples]=channel(folder,k,c,false);
            wake=workerWake(folder,k,c);
            if ~isempty(wake)
                releaseWake=onCleanup(@()wake.Dispose()); %#ok<NASGU>
            end
            link=sdr.ofdm.rsmaFDMALink(c);
            warm=c; warm.Mode="simulation"; warm.RSMA.DropUL(:)=false; warm.RSMA.CorruptDATA(:)=false;
            sdr.ofdm.rsmaLiveModel(warm,4);
            if k<=2
                t=tic;
                sdr.ofdm.rsmaWarmAdaptiveNR(warm,@()toc(t),0,c.Fast.Readiness);
            end
            ticket=0; state=[]; last=-Inf; pairs=cell(8,2); csiState=[];
            trace=k==3 && traceEnabled(c);
            traceDATA=k<=2 && traceEnabled(c);
            m.Data.Ready=feature('getpid');
            t=tic; check=-Inf;
            while toc(t)<c.Fast.MaxSeconds+480 && ~m.Data.Stop
                if toc(t)-check>.5
                    parent=System.Diagnostics.Process.GetProcessById(parentPID);
                    alive=~parent.HasExited; parent.Dispose();
                    if ~alive, return; end
                    check=toc(t);
                end
                if m.Data.Request==ticket
                    if isempty(wake)
                        System.Threading.Thread.Sleep(int32(1+9*(m.Data.Active==0)));
                    else
                        % The ticket is authoritative even if signals coalesce.
                        wake.WaitOne(int32(50));
                    end
                    continue
                end
                if trace
                    started=stamp(); rxStart=NaN; rxEnd=NaN; designSeconds=0;
                end
                timer=tic; ticket=ticket+1;
                i=1+mod(ticket-1,depth(k));
                job=getArrayFromByteStream(m.Data.In(1:m.Data.N(i),i).');
                assert(job.Ticket==ticket && isequal(job.Token,c.Fast.SessionToken));
                if isfield(job,'Reset')
                    state=[]; last=-Inf; pairs=cell(8,2); csiState=[]; r=struct();
                elseif k<=2
                    c.RSMA.Sequence=job.Sequence; c.RSMA.MCS=job.MCS;
                    [w,tx]=sdr.ofdm.rsmaDataTransmit(c,job.Weights);
                    samples.Data(i).IQ=[real(w) imag(w)];
                    r=struct('Sequence',job.Sequence,'UsefulBits',tx.UsefulBits, ...
                        'ActiveStreams',tx.ActiveStreams,'TxScale',tx.TxScale);
                    if traceDATA, r.ReadyTick=stamp(); end
                else
                    if job.Index~=last+2, state=[]; end
                    last=job.Index;
                    c.RSMA.PendingULSequences=job.Allowed;
                    v=samples.Data(i).IQ;
                    if trace, rxStart=stamp(); end
                    [reports,~,~,~,state]=sdr.ofdm.rsmaFDMAReceive(complex(v(:,1:2),v(:,3:4)),c, ...
                        link.Control,link.CentersHz,link.Filter,state);
                    if trace, rxEnd=stamp(); end
                    r=struct('Reports',{reports},'Design',[],'Source',NaN,'Index',job.Index);
                    for u=1:2
                        p=reports{u}; if isempty(p), continue; end
                        state.Reports{u}=[]; state.Branch(u)=0;
                        assert(ismember(p.Sequence,job.Allowed{u}) && mod(p.Sequence-c.Fast.Sequence,6)==0);
                        j=1+mod((p.Sequence-c.Fast.Sequence)/6,8);
                        if ~isempty(pairs{j,u}) && pairs{j,u}.Sequence==p.Sequence
                            r.Reports{u}=[]; continue
                        end
                        pairs{j,u}=p;
                        other=pairs{j,3-u};
                        if ~isempty(other) && other.Sequence==p.Sequence && ...
                                (~isfinite(r.Source) || p.Sequence>r.Source)
                            r.Source=p.Sequence;
                            if trace, designClock=tic; end
                            [r.Design,csiState]=adaptive(c,pairs(j,:),csiState);
                            if trace, designSeconds=designSeconds+toc(designClock); end
                        end
                    end
                end
                r.Ticket=ticket; r.Token=c.Fast.SessionToken; r.Seconds=toc(timer);
                if trace, r.ULTrace=[started rxStart rxEnd designSeconds stamp()]; end
                bytes=getByteStreamFromArray(r);
                assert(numel(bytes)<=outputSize(k),'sdr:ofdm:BSQueue','Oversized BS result.');
                m.Data.Out(1:numel(bytes),i)=bytes(:); m.Data.M(i)=numel(bytes);
                m.Data.Reply=ticket;
            end
        end
    end
end

function yes=traceEnabled(c)
yes=isfield(c.Fast,'ContinuousUE') && isfield(c.Fast,'ProfileRSMAQPC') && c.Fast.ProfileRSMAQPC;
end

function tick=stamp()
tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
end

function event=workerWake(folder,k,c)
event=[];
if ~isfield(c.Fast,'ContinuousUE') || ...
        (k<=2 && ~(isfield(c.Fast,'EarlyCSIOrder') && c.Fast.EarlyCSIOrder)), return; end
name=['rsma_bs_' regexprep(char(folder),'[^a-zA-Z0-9]','_')];
event=System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,name);
end

function [d,csiState]=adaptive(c,reports,csiState)
p=c.RSMA; p.Sequence=reports{1}.Sequence;
try
    [d,csiState]=sdr.ofdm.rsmaFeedbackDesign(reports,p,p.Sequence,csiState);
catch ex
    if ~strcmp(ex.identifier,'sdr:ofdm:RSMAPower'), rethrow(ex); end
    d=[]; return
end
if ~d.Transmit, d=[]; return; end
d.ModeGoodputKbps=d.ModeExpectedBits/(1000*c.Fast.CycleStartIntervalSeconds);
d.CSISINRdB=[d.CommonSINRdB(:) d.PrivateSINRdB(:)];
d.CSISINRdB(d.MCS([1 2;1 3])<0)=NaN;
end

function n=depth(k)
n=2; if k==3, n=32; end
end
function n=inputSize(k)
n=16384; if k==3, n=4096; end
end
function n=outputSize(k)
n=4096; if k==3, n=128*1024; end
end
function [m,samples]=channel(folder,k,c,create)
path=fullfile(folder,'bs.bin');
n=depth(k); a=inputSize(k); b=outputSize(k);
rows=2*c.Fast.BlockSamples;
if k<=2, rows=sdr.ofdm.rsmaFrameLayout(c).FrameSamples; end
offset=8*(6+2*n)+(a+b)*n;
if create
    fid=fopen(path,'w'); assert(fid>=0);
    guard=onCleanup(@()fclose(fid));
    bytes=offset+8*rows*4*n;
    assert(fwrite(fid,zeros(bytes,1,'uint8'),'uint8')==bytes);
    clear guard
end
m=memmapfile(char(path),'Format',{'double',[1 1],'Ready';'double',[1 1],'Stop'; ...
    'double',[1 1],'Request';'double',[1 1],'Reply';'double',[1 1],'Active'; ...
    'double',[1 1],'Base';'double',[1 n],'N';'double',[1 n],'M'; ...
    'uint8',[a n],'In';'uint8',[b n],'Out'},'Repeat',1,'Writable',true);
samples=memmapfile(char(path),'Offset',offset,'Format',{'double',[rows 4],'IQ'}, ...
    'Repeat',n,'Writable',true);
end
