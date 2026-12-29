classdef RSMAOwnerLink < handle
    %RSMAOWNERLINK Local queue pressure only on RF. Mock adds an IQ-only wire.
    properties (Access=private)
        Config
        User
        Pressure
        Pacing
        LastTick=0
        FilteredDepth=0
        Holding=false
        Changed=0
        HeldAt=0
        HeldTime=0
        Samples=cell(1,3)
        Published=0
        Read=zeros(1,3)
        LastEnd=0
        Next=cell(1,3)
        Starts=zeros(1,3)
        Origin=0
        Epoch
        Hz
        Late=zeros(1,3)
        Trace=[]
        Entries=0
    end
    methods (Static)
        function create(root,c)
            assert(isfield(c.Fast,'ContinuousUE'));
            allocate(fullfile(root,'pressure.bin'),16);
            if isfield(c.Fast,'MockIQ')
                assert(c.Mode=="simulation" && c.Fast.UseNativeMock && c.Fast.MaxSeconds<=5);
                for k=1:3
                    [n,width]=shape(k);
                    allocate(fullfile(root,"wire"+k+".bin"),(8+4*n*width)*c.Fast.MaxCycles);
                end
            end
        end
    end
    methods
        function o=RSMAOwnerLink(root,c,u)
            o.Config=c; o.User=u;
            if u==0, o.Pacing=sdr.ofdm.rsmaDATAPacing(c); end
            if isfield(c.Fast,'ProfileRSMAQPC') && c.Fast.ProfileRSMAQPC
                o.Trace=zeros(128+ceil(c.Fast.MaxSeconds*1200),8+2*(u==0));
            end
            o.Pressure=memmapfile(char(fullfile(root,'pressure.bin')),'Format','uint64','Writable',u>0);
            if ~isfield(c.Fast,'MockIQ'), return; end
            assert(c.Mode=="simulation" && c.Fast.UseNativeMock && c.Fast.MockIQ);
            for k=1:3
                if u>0 && k>1 && k~=u+1, continue; end
                [n,width]=shape(k);
                o.Samples{k}=memmapfile(char(fullfile(root,"wire"+k+".bin")), ...
                    'Format',{'double',[1 1],'Start';'single',[n width],'IQ'}, ...
                    'Repeat',c.Fast.MaxCycles,'Writable',k==u+1);
            end
        end
        function begin(o,window,read,tick)
            o.Epoch=window.StartTick; o.Hz=window.FrequencyHz;
            o.LastTick=tick;
            o.Origin=round((tick-o.Epoch)*1e6/o.Hz)-4096*read;
        end
        function notify(o,rx,lastIndex,staged,tick,consumed,poll,idle)
            % Native read count and queue size are sampled under the same lock.
            % Reject stale pre-drain stats before publishing a false hold.
            assert(rx.ReadBlocks-lastIndex==rx.RxQueueDepth && rx.RxDroppedBlocks==0, ...
                'sdr:ofdm:RXPressure','Inconsistent continuous RX snapshot.');
            % Publish the timestamp and depth as one aligned word per UE.
            % The low byte covers both 64-block queues. Zero means no sample.
            depth=rx.RxQueueDepth+staged;
            assert(depth>=0 && depth<=255,'sdr:ofdm:RXPressure','RX depth outside the pressure word.');
            o.Pressure.Data(o.User)=bitor(bitshift(uint64(tick),8),uint64(depth));
            if nargin==8 && ~isempty(o.Trace)
                o.log([tick rx.RxQueueDepth staged consumed poll idle rx.ReadBlocks lastIndex]);
            end
        end
        function interval=pace(o,tick,bsDepth,ulPending)
            % Slow down immediately. Recover by elapsed time, not poll count.
            p=o.Pacing;
            peers=o.Pressure.Data(1:2);
            depths=double(bitand(peers,uint64(255)));
            last=double(bitshift(peers,-8));
            % Each independent UL job owns two RX blocks. Monitor worker
            % capacity separately from the receiver's unread blocks.
            depth=max([bsDepth 2*ulPending depths(:).']);
            release=(tick-o.LastTick)/o.Hz/p.RecoverySecondsPerBlock;
            o.LastTick=tick;
            o.FilteredDepth=min(p.SlowBlocks,max(depth,o.FilteredDepth-release));
            base=o.Config.Fast.CycleStartIntervalSeconds;
            fraction=max(0,o.FilteredDepth-p.FreeBlocks)/(p.SlowBlocks-p.FreeBlocks);
            interval=base+fraction*(p.MaxIntervalSeconds-base);
            % A missing heartbeat or a critically full queue still gates DATA.
            silent=any(last==0) || (tick-min(last))/o.Hz>.1;
            yes=silent || depth>=p.StopBlocks || (o.Holding && depth>p.ResumeBlocks);
            if yes, interval=Inf; end
            if ~isempty(o.Trace)
                o.log([tick yes depths(:).' last(:).' bsDepth ulPending o.FilteredDepth interval]);
            end
            if yes~=o.Holding
                if yes
                    o.HeldAt=tick; o.Changed=o.Changed+1;
                else
                    o.HeldTime=o.HeldTime+(tick-o.HeldAt)/o.Hz;
                end
                o.Holding=yes;
            end
        end
        function send(o,iq,tick)
            % Schedule only samples. No decisions, CSI or frame numbers cross.
            k=o.User+1; m=o.Samples{k};
            j=o.Published+1; assert(j<=o.Config.Fast.MaxCycles);
            m.Data(j).IQ=single([real(iq) imag(iq)]);
            if nargin<3, tick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            first=max(o.LastEnd,ceil((tick-o.Epoch)*1e6/o.Hz)+3*4096+37*k);
            m.Data(j).Start=first;
            o.Published=j; o.LastEnd=first+size(iq,1);
        end
        function y=receive(o,index)
            first=o.Origin+(index-1)*4096;
            u=o.User;
            if u==0, inputs=[2 3]; else, inputs=1; end
            y=complex(zeros(4096,1+(u==0)));
            for k=inputs
                m=o.Samples{k};
                for count=1:3
                    if isempty(o.Next{k})
                        j=o.Read(k)+1;
                        if j>o.Config.Fast.MaxCycles, break; end
                        start=m.Data(j).Start;
                        if start==0 || start>=first+4096, break; end
                        v=double(m.Data(j).IQ);
                        if u==0
                            z=complex(v(:,1),v(:,2))*[1 .6j];
                        else
                            z=sdr.ofdm.rsmaSpeedChannel(complex(v(:,1:2),v(:,3:4)),o.Config,u,j);
                        end
                        o.Read(k)=j; o.Next{k}=z; o.Starts(k)=start;
                        if start<first, o.Late(k)=o.Late(k)+1; end
                    end
                    start=o.Starts(k); last=start+size(o.Next{k},1);
                    ix=max(first,start):min(last,first+4096)-1;
                    y(ix-first+1,:)=y(ix-first+1,:)+o.Next{k}(ix-start+1,:);
                    if last>=first+4096
                        if last==first+4096, o.Next{k}=[]; end
                        break
                    end
                    o.Next{k}=[];
                end
            end
        end
        function s=snapshot(o,tick)
            seconds=o.HeldTime;
            if o.Holding, seconds=seconds+(tick-o.HeldAt)/o.Hz; end
            s=struct('Holds',o.Changed,'HeldSeconds',seconds,'MockPublished',o.Published, ...
                'MockRead',o.Read,'MockLate',o.Late);
            if ~isempty(o.Trace)
                n=min(size(o.Trace,1),o.Entries);
                s.Trace=o.Trace(1:n,:);
                s.Dropped=o.Entries-n;
                if o.User==0
                    s.Columns={'Tick','Holding','Depth1','Depth2','Tick1','Tick2','BSDepth','ULPending'};
                    s.Pacing=s.Trace;
                    s.PacingColumns=[s.Columns {'FilteredDepth','IntervalSeconds'}];
                    % Retain the transition-only layout for existing audits.
                    s.Trace=s.Pacing(diff([0;s.Pacing(:,2)])~=0,1:8);
                else
                    s.Columns={'Tick','NativeDepth','Staged','Consumed','PollSeconds','IdleSeconds', ...
                        'ReadBlocks','LastIndex'};
                end
            end
        end
    end
    methods (Access=private)
        function log(o,row)
            o.Entries=o.Entries+1;
            if o.Entries<=size(o.Trace,1), o.Trace(o.Entries,:)=row; end
        end
    end
end

function [n,width]=shape(k)
if k==1, n=24576; width=4; else, n=8192; width=2; end
end
function allocate(path,n)
assert(~isfile(path)); f=fopen(path,'w'); assert(f>=0);
guard=onCleanup(@()fclose(f));
assert(fwrite(f,zeros(n,1,'uint8'),'uint8')==n);
end
