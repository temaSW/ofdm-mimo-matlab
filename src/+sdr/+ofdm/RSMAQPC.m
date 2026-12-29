classdef RSMAQPC < handle
    %RSMAQPC Bounded local timestamps, no inter-owner messages or disk I/O.
    properties (SetAccess=private)
        FrequencyHz
        User
        Token
        Count=0
        Dropped=0
        TraceLDPC=false
    end
    properties (Access=private)
        Rows
        Labels
        Block=[]
        Polls
        PollCount=0
    end
    methods
        function o=RSMAQPC(c,user,traceLDPC)
            if nargin>=3, o.TraceLDPC=traceLDPC; end
            o.FrequencyHz=double(System.Diagnostics.Stopwatch.Frequency);
            o.Token=c.Fast.SessionToken; o.User=user;
            capacity=128+48*c.Fast.MaxCycles+ceil(90*c.Fast.MaxSeconds);
            o.Rows=zeros(capacity,5); o.Labels=cell(capacity,1);
            o.Polls=zeros(128+ceil(160*c.Fast.MaxSeconds),5);
        end
        function mark(o,name,seq,user,generation,value,tick)
            if nargin<7, tick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            if nargin<6, value=0; end
            if nargin<5, generation=0; end
            if nargin<4, user=o.User; end
            n=o.Count+1;
            if n>size(o.Rows,1), o.Dropped=o.Dropped+1; return; end
            o.Rows(n,:)=[tick seq user generation value];
            o.Labels{n}=name; o.Count=n;
        end
        function ul(o,name,packet,value)
            if nargin<4, value=0; end
            o.mark(name,mod(packet.Sequence,32768),packet.UEID,packet.Generation,value);
        end
        function anchor(o,before,after,status)
            % Native timestamps are elapsed since native start. Bracket stats().
            n=o.PollCount+1;
            if n>size(o.Polls,1), o.Dropped=o.Dropped+1; return; end
            o.Polls(n,:)=[before after status.ElapsedSeconds status.CompletedDataBlocks status.RxQueueDepth];
            o.PollCount=n;
        end
        function block(o,meta,tick)
            if nargin<3, tick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            o.Block=[tick meta.Index meta.ElapsedSeconds];
        end
        function mergeDecode(o,s)
            assert(s.User==o.User && isequal(s.Token,o.Token) && s.FrequencyHz==o.FrequencyHz);
            names=cellstr(s.Names);
            for k=1:size(s.Events,1)
                r=s.Events(k,:);
                o.mark(names{r(6)},r(2),r(3),r(4),r(5),r(1));
            end
            o.Dropped=o.Dropped+s.Dropped;
        end
        function slow(o,name,startTick)
            tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
            elapsed=(tick-startTick)/o.FrequencyHz;
            if elapsed>.008, o.mark(name,0,o.User,0,elapsed,tick); end
        end
        function matched(o,seq,user)
            % Attribute the last required RX block only after identity checks.
            if isempty(o.Block), return; end
            o.mark('RXDispatch',seq,user,0,o.Block(2),o.Block(1));
            o.mark('RXNativeSeconds',seq,user,0,o.Block(3),o.Block(1));
        end
        function s=snapshot(o)
            % Retrospective stamps need not be in append order.
            ix=1:o.Count;
            [names,~,codes]=unique(o.Labels(ix,1));
            s=struct('FrequencyHz',o.FrequencyHz,'Token',o.Token,'User',o.User, ...
                'Dropped',o.Dropped,'Capacity',size(o.Rows,1),'Names',char(names), ...
                'Columns','Tick Sequence User Generation Value EventID', ...
                'PollColumns','BeforeTick AfterTick NativeSeconds CompletedDataBlocks RxQueueDepth', ...
                'Polls',o.Polls(1:o.PollCount,:), ...
                'Events',[o.Rows(ix,:) reshape(codes,[],1)]);
        end
    end
end
