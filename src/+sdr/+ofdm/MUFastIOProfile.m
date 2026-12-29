classdef MUFastIOProfile < handle
    %MUFASTIOPROFILE Bounded host QPC timing; no MATLAB profiler or hot-path I/O.
    % An injected clock returns seconds (FrequencyHz=1). Production ticks are
    % native Stopwatch ticks. Native elapsed values are host refill timestamps,
    % not RF/sample timestamps and cannot establish delivery age by themselves.
    properties (SetAccess=private)
        Settings
        Role
        FrequencyHz
    end
    properties (Access=private)
        ClockFcn=[]
        OriginTick
        CurrentContext=struct('Phase',"",'Cycle',0,'Sequence',0,'RXIndex',0)
        Counts=zeros(13,1)
        Totals=zeros(13,1)
        Maxima=zeros(13,1)
        Histogram=zeros(13,12)
        Edges=[0 .0001 .0005 .001 .002 .005 .01 .02 .05 .1 .5 1 Inf]
        SlowRecords
        SlowCount=0
        FeedbackRecords
        FeedbackCount=0
        EventNames=strings(128,1)
        EventCounts=zeros(128,1)
        EventNameCount=0
        UncataloguedEvents=0
        ReadCalls=0
        DataReads=0
        EmptyReads=0
        LastReadBefore=NaN
        LastReadAfter=NaN
        LastDataAfter=NaN
        LastDataIndex=NaN
        FirstDataIndex=NaN
        CallGapCount=0
        ServiceGapCount=0
        DataGapCount=0
        IndexGapCount=0
        MissingIndices=0
        MaxInterReadCallSeconds=0
        MaxInterReadServiceSeconds=0
        MaxInterDataReadSeconds=0
        MaxReadSeconds=0
        MaxQueueDepth=0
        NativeDropsLatest=0
        NativeDropsMax=0
    end
    methods
        function obj=MUFastIOProfile(settings,role,clockFcn)
            if nargin<3, clockFcn=[]; end
            % Accept the validated settings struct, not an entire PHY config.
            obj.Settings=sdr.ofdm.muFastIOProfileConfig(struct('Fast',struct('IOProfile',settings)));
            validateattributes(role,{'char','string'},{'nonempty'});
            obj.Role=string(role);
            assert(isscalar(obj.Role),'sdr:ofdm:MUFastIOProfile','Role must be scalar.');
            assert(isempty(clockFcn) || isa(clockFcn,'function_handle'), ...
                'sdr:ofdm:MUFastIOProfile','Invalid clock callback.');
            obj.ClockFcn=clockFcn;
            if isempty(clockFcn), obj.FrequencyHz=double(System.Diagnostics.Stopwatch.Frequency);
            else, obj.FrequencyHz=1; end
            obj.OriginTick=obj.nowTick();
            obj.SlowRecords=repmat(slowTemplate(),obj.Settings.MaxRecords,1);
            obj.FeedbackRecords=repmat(feedbackTemplate(),obj.Settings.MaxFeedbackRecords,1);
        end
        function tick=nowTick(obj)
            if isempty(obj.ClockFcn), tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
            else, tick=obj.ClockFcn(); end
        end
        function reset(obj)
            %RESET Exclude preparation/startup from the measured service window.
            obj.OriginTick=obj.nowTick();
            obj.CurrentContext=struct('Phase',"",'Cycle',0,'Sequence',0,'RXIndex',0);
            obj.Counts(:)=0; obj.Totals(:)=0; obj.Maxima(:)=0; obj.Histogram(:)=0;
            obj.SlowCount=0; obj.FeedbackCount=0;
            obj.EventNames(:)=""; obj.EventCounts(:)=0;
            obj.EventNameCount=0; obj.UncataloguedEvents=0;
            obj.ReadCalls=0; obj.DataReads=0; obj.EmptyReads=0;
            obj.LastReadBefore=NaN; obj.LastReadAfter=NaN; obj.LastDataAfter=NaN;
            obj.LastDataIndex=NaN; obj.FirstDataIndex=NaN;
            obj.CallGapCount=0; obj.ServiceGapCount=0; obj.DataGapCount=0;
            obj.IndexGapCount=0; obj.MissingIndices=0;
            obj.MaxInterReadCallSeconds=0; obj.MaxInterReadServiceSeconds=0;
            obj.MaxInterDataReadSeconds=0; obj.MaxReadSeconds=0;
            obj.MaxQueueDepth=0; obj.NativeDropsLatest=0; obj.NativeDropsMax=0;
        end
        function context(obj,phase,cycle,sequence,rxIndex)
            obj.CurrentContext=struct('Phase',string(phase),'Cycle',cycle,'Sequence',sequence,'RXIndex',rxIndex);
        end
        function elapsedSeconds=finish(obj,stageID,startTick)
            tick=obj.nowTick(); elapsedSeconds=(tick-startTick)/obj.FrequencyHz;
            assert(isscalar(stageID) && stageID>=1 && stageID<=13 && stageID==fix(stageID) ...
                && isscalar(elapsedSeconds) && isfinite(elapsedSeconds) && elapsedSeconds>=0, ...
                'sdr:ofdm:MUFastIOProfile','Invalid stage or clock interval.');
            obj.Counts(stageID)=obj.Counts(stageID)+1;
            obj.Totals(stageID)=obj.Totals(stageID)+elapsedSeconds;
            obj.Maxima(stageID)=max(obj.Maxima(stageID),elapsedSeconds);
            bin=find(elapsedSeconds<obj.Edges(2:end),1);
            obj.Histogram(stageID,bin)=obj.Histogram(stageID,bin)+1;
            if elapsedSeconds>=obj.Settings.SlowSeconds
                obj.appendSlow("SlowStage",stageID,tick,elapsedSeconds,NaN,NaN,NaN,NaN,NaN,NaN,NaN);
            end
        end
        function record(obj,name,value)
            if nargin<3, value=0; end
            obj.feedback(name,obj.CurrentContext,"",0,0,value);
        end
        function feedback(obj,name,context,branch,user,packetSequence,value)
            if nargin<6, packetSequence=0; end
            if nargin<7, value=0; end
            name=string(name); tick=obj.nowTick();
            assert(isscalar(name) && strlength(name)>0 && isstruct(context) && isscalar(context), ...
                'sdr:ofdm:MUFastIOProfile','Feedback requires a name and scalar context struct.');
            obj.FeedbackCount=obj.FeedbackCount+1;
            match=find(obj.EventNames(1:obj.EventNameCount)==name,1);
            if isempty(match)
                if obj.EventNameCount<numel(obj.EventNames)
                    obj.EventNameCount=obj.EventNameCount+1; match=obj.EventNameCount;
                    obj.EventNames(match)=name;
                else
                    obj.UncataloguedEvents=obj.UncataloguedEvents+1;
                end
            end
            if ~isempty(match), obj.EventCounts(match)=obj.EventCounts(match)+1; end
            if obj.Settings.MaxFeedbackRecords==0, return; end
            slot=1+mod(obj.FeedbackCount-1,obj.Settings.MaxFeedbackRecords);
            obj.FeedbackRecords(slot)=struct('Name',name,'Context',context,'Branch',string(branch), ...
                'User',user,'PacketSequence',packetSequence,'Value',value,'Tick',tick, ...
                'HostElapsedSeconds',(tick-obj.OriginTick)/obj.FrequencyHz);
        end
        function read(obj,index,nativeElapsed,hasData,before,after,queueDepth,nativeDrops)
            obj.ReadCalls=obj.ReadCalls+1;
            obj.MaxReadSeconds=max(obj.MaxReadSeconds,(after-before)/obj.FrequencyHz);
            obj.MaxQueueDepth=max(obj.MaxQueueDepth,queueDepth);
            obj.NativeDropsLatest=nativeDrops; obj.NativeDropsMax=max(obj.NativeDropsMax,nativeDrops);
            callGap=NaN; serviceGap=NaN; dataGap=NaN; indexGap=false;
            if isfinite(obj.LastReadBefore)
                callGap=(before-obj.LastReadBefore)/obj.FrequencyHz;
                serviceGap=(before-obj.LastReadAfter)/obj.FrequencyHz;
                obj.MaxInterReadCallSeconds=max(obj.MaxInterReadCallSeconds,callGap);
                obj.MaxInterReadServiceSeconds=max(obj.MaxInterReadServiceSeconds,serviceGap);
                if callGap>=obj.Settings.ServiceGapSeconds, obj.CallGapCount=obj.CallGapCount+1; end
                if serviceGap>=obj.Settings.ServiceGapSeconds, obj.ServiceGapCount=obj.ServiceGapCount+1; end
            end
            obj.LastReadBefore=before; obj.LastReadAfter=after;
            if hasData
                obj.DataReads=obj.DataReads+1;
                if isfinite(obj.LastDataAfter)
                    dataGap=(after-obj.LastDataAfter)/obj.FrequencyHz;
                    obj.MaxInterDataReadSeconds=max(obj.MaxInterDataReadSeconds,dataGap);
                    if dataGap>=obj.Settings.ServiceGapSeconds, obj.DataGapCount=obj.DataGapCount+1; end
                    indexGap=index~=obj.LastDataIndex+1;
                    if indexGap
                        obj.IndexGapCount=obj.IndexGapCount+1;
                        obj.MissingIndices=obj.MissingIndices+max(0,index-obj.LastDataIndex-1);
                    end
                else
                    obj.FirstDataIndex=index;
                end
                obj.LastDataAfter=after; obj.LastDataIndex=index;
            else
                obj.EmptyReads=obj.EmptyReads+1;
            end
            if callGap>=obj.Settings.ServiceGapSeconds || serviceGap>=obj.Settings.ServiceGapSeconds ...
                    || dataGap>=obj.Settings.ServiceGapSeconds || indexGap
                obj.appendSlow("ReadServiceGap",1,after,(after-before)/obj.FrequencyHz, ...
                    index,nativeElapsed,callGap,serviceGap,dataGap,queueDepth,nativeDrops);
            end
        end
        function output=snapshot(obj)
            elapsedSeconds=(obj.nowTick()-obj.OriginTick)/obj.FrequencyHz;
            names=["ReadRX","Stats","TakeTX","Enqueue","PHY","Poll","LiveSnapshot", ...
                "MailboxSave","MailboxMove","Loop","FeedbackGate","FeedbackOFDM","FeedbackCSI"];
            stages=repmat(struct('StageID',0,'Name',"",'Count',0,'TotalSeconds',0, ...
                'MaxSeconds',0,'HistogramCounts',zeros(1,12)),13,1);
            for k=1:13
                stages(k)=struct('StageID',k,'Name',names(k),'Count',obj.Counts(k), ...
                    'TotalSeconds',obj.Totals(k),'MaxSeconds',obj.Maxima(k), ...
                    'HistogramCounts',obj.Histogram(k,:));
            end
            events=repmat(struct('Name',"",'Count',0),obj.EventNameCount,1);
            for k=1:obj.EventNameCount
                events(k)=struct('Name',obj.EventNames(k),'Count',obj.EventCounts(k));
            end
            gaps=struct('ReadCalls',obj.ReadCalls,'DataReads',obj.DataReads,'EmptyReads',obj.EmptyReads, ...
                'CallGapCount',obj.CallGapCount,'ServiceGapCount',obj.ServiceGapCount,'DataGapCount',obj.DataGapCount, ...
                'IndexGapCount',obj.IndexGapCount,'MissingIndices',obj.MissingIndices, ...
                'FirstDataIndex',obj.FirstDataIndex,'LastDataIndex',obj.LastDataIndex, ...
                'MaxInterReadCallSeconds',obj.MaxInterReadCallSeconds, ...
                'MaxInterReadServiceSeconds',obj.MaxInterReadServiceSeconds, ...
                'MaxInterDataReadSeconds',obj.MaxInterDataReadSeconds,'MaxReadSeconds',obj.MaxReadSeconds, ...
                'MaxQueueDepth',obj.MaxQueueDepth,'NativeDropsLatest',obj.NativeDropsLatest, ...
                'NativeDropsMax',obj.NativeDropsMax);
            output=struct('Enabled',obj.Settings.Enabled,'Role',obj.Role,'Settings',obj.Settings, ...
                'Clock',"QPC host monotonic",'FrequencyHz',obj.FrequencyHz,'OriginTick',obj.OriginTick, ...
                'ElapsedSeconds',elapsedSeconds, ...
                'HostClockCalibrationAvailable',false,'NativeElapsedIsRFTime',false, ...
                'HostDeliveryAgeSeconds',NaN,'StageTotals',stages,'HistogramEdgesSeconds',obj.Edges, ...
                'SlowRecords',chronological(obj.SlowRecords,obj.SlowCount,obj.Settings.MaxRecords), ...
                'SlowRecordCount',obj.SlowCount,'SlowRecordsTruncated',max(0,obj.SlowCount-obj.Settings.MaxRecords), ...
                'FeedbackRecords',chronological(obj.FeedbackRecords,obj.FeedbackCount,obj.Settings.MaxFeedbackRecords), ...
                'FeedbackRecordCount',obj.FeedbackCount, ...
                'FeedbackRecordsTruncated',max(0,obj.FeedbackCount-obj.Settings.MaxFeedbackRecords), ...
                'FeedbackCounters',events,'UncataloguedEvents',obj.UncataloguedEvents,'ServiceGaps',gaps);
        end
    end
    methods (Access=private)
        function appendSlow(obj,kind,stageID,tick,seconds,index,nativeElapsed,callGap,serviceGap,dataGap,depth,drops)
            obj.SlowCount=obj.SlowCount+1;
            if obj.Settings.MaxRecords==0, return; end
            slot=1+mod(obj.SlowCount-1,obj.Settings.MaxRecords);
            obj.SlowRecords(slot)=struct('Kind',kind,'StageID',stageID,'Tick',tick, ...
                'HostElapsedSeconds',(tick-obj.OriginTick)/obj.FrequencyHz,'Seconds',seconds, ...
                'Context',obj.CurrentContext,'Index',index,'NativeElapsedSeconds',nativeElapsed, ...
                'InterReadCallSeconds',callGap,'InterReadServiceSeconds',serviceGap, ...
                'InterDataReadSeconds',dataGap,'QueueDepth',depth,'NativeDrops',drops, ...
                'HostDeliveryAgeSeconds',NaN);
        end
    end
end
function records=chronological(records,count,capacity)
if capacity==0 || count==0, records=records([]); return; end
if count<=capacity, records=records(1:count);
else, next=1+mod(count,capacity); records=records([next:capacity 1:next-1]); end
end
function value=slowTemplate()
value=struct('Kind',"",'StageID',0,'Tick',0,'HostElapsedSeconds',0,'Seconds',0, ...
    'Context',struct('Phase',"",'Cycle',0,'Sequence',0,'RXIndex',0), ...
    'Index',NaN,'NativeElapsedSeconds',NaN,'InterReadCallSeconds',NaN, ...
    'InterReadServiceSeconds',NaN,'InterDataReadSeconds',NaN,'QueueDepth',NaN, ...
    'NativeDrops',NaN,'HostDeliveryAgeSeconds',NaN);
end
function value=feedbackTemplate()
value=struct('Name',"",'Context',struct('Phase',"",'Cycle',0,'Sequence',0,'RXIndex',0), ...
    'Branch',"",'User',0,'PacketSequence',0,'Value',0,'Tick',0,'HostElapsedSeconds',0);
end
