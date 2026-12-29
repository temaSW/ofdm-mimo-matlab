classdef MUFastACKCapture < handle
    %MUFASTACKCAPTURE Bounded failed-ACK flight windows, independent of files/I/O.
    % Candidates retain their first post-DATA blocks until the attempt ends.
    % Only incomplete Timeout/Stop windows commit IQ to the global capture.
    properties (Access=private)
        Capacity
        PreBlocks
        PostBlocks
        WindowCapacity
        Cycles
        Rows
        Indices
        Bytes
        Count=0
        PreRows
        PreIndices
        PreBytes
        PreCount=0
        CandidateRows
        CandidateIndices=zeros(1,0)
        CandidateBytes
        CandidateCount=0
        Pending=struct([])
        Windows
        WindowCount=0
        LastIndex=NaN
        LastReadTick=NaN
        LastFinishedWindow=struct([])
        Counters=struct('StartedAttempts',0,'FinishedAttempts',0,'CompletedAttempts',0, ...
            'TimeoutAttempts',0,'StoppedAttempts',0,'InterruptedAttempts',0, ...
            'IncompleteAttempts',0,'FailedAttempts',0,'StoredWindows',0, ...
            'DroppedWindows',0,'FilteredWindows',0,'IQDisabledWindows',0, ...
            'UncapturedWindows',0,'UncapturedBlocks',0,'TruncatedWindows',0, ...
            'SourceGaps',0,'SourceMissingBlocks',0,'IgnoredFinishes',0)
    end
    methods
        function obj=MUFastACKCapture(settings)
            arguments
                settings (1,1) struct
            end
            obj.Capacity=setting(settings,'MaxCaptureBlocks',128);
            obj.PreBlocks=setting(settings,'CapturePreBlocks',2);
            obj.PostBlocks=setting(settings,'CapturePostBlocks',24);
            obj.WindowCapacity=setting(settings,'CaptureMaxWindows',32);
            obj.Cycles=setting(settings,'CaptureCycles',[]);
            validateattributes(obj.Capacity,{'double'},{'scalar','real','finite','integer','>=',0,'<=',256});
            validateattributes(obj.PreBlocks,{'double'},{'scalar','real','finite','integer','>=',0,'<=',64});
            validateattributes(obj.PostBlocks,{'double'},{'scalar','real','finite','integer','>=',1,'<=',128});
            validateattributes(obj.WindowCapacity,{'double'},{'scalar','real','finite','integer','>=',1,'<=',256});
            assert(isa(obj.Cycles,'double') && isreal(obj.Cycles) && (isempty(obj.Cycles) || isvector(obj.Cycles)) ...
                && all(isfinite(obj.Cycles) & obj.Cycles>=1 & obj.Cycles<=flintmax/2 & obj.Cycles==fix(obj.Cycles),'all') ...
                && numel(obj.Cycles)<=256 && numel(unique(obj.Cycles))==numel(obj.Cycles), ...
                'sdr:ofdm:MUFastACKCaptureConfig','CaptureCycles must contain at most 256 distinct positive integer cycles.');
            obj.Cycles=unique(obj.Cycles(:).');
            obj.Rows=cell(1,obj.Capacity); obj.Indices=NaN(1,obj.Capacity); obj.Bytes=zeros(1,obj.Capacity);
            obj.PreRows=cell(1,obj.PreBlocks); obj.PreIndices=NaN(1,obj.PreBlocks); obj.PreBytes=zeros(1,obj.PreBlocks);
            count=obj.PreBlocks+obj.PostBlocks;
            obj.CandidateRows=cell(1,count); obj.CandidateBytes=zeros(1,count);
            obj.Windows=repmat(windowTemplate(),1,obj.WindowCapacity);
        end
        function start(obj,sequence,cycle,tick)
            validateSequence(sequence);
            validateattributes(cycle,{'numeric'},{'scalar','real','finite','integer','positive'});
            validateTick(tick);
            if ~isempty(obj.Pending)
                obj.finish(obj.Pending.Sequence,"Interrupted",tick,[true true]);
            end
            window=windowTemplate(); window.Sequence=double(sequence); window.Cycle=double(cycle);
            window.StartTick=double(tick); window.AnchorIndex=obj.LastIndex;
            window.LastObservedIndex=obj.LastIndex; window.LastReadTick=obj.LastReadTick;
            window.ExpectedBlocks=obj.PreBlocks+obj.PostBlocks;
            window.MissingPreBlocks=obj.PreBlocks-obj.PreCount;
            window.CycleSelected=isempty(obj.Cycles) || any(obj.Cycles==cycle);
            window.IQEnabled=obj.Capacity>0;
            window.SourceMissingBlocks=sum(max(diff(obj.PreIndices(1:obj.PreCount))-1,0));
            window.Gap=window.SourceMissingBlocks>0;
            obj.Pending=window;
            obj.CandidateIndices=obj.PreIndices(1:obj.PreCount);
            obj.CandidateCount=0;
            if window.CycleSelected && window.IQEnabled
                obj.CandidateCount=obj.PreCount;
                obj.CandidateRows(1:obj.PreCount)=obj.PreRows(1:obj.PreCount);
                obj.CandidateBytes(1:obj.PreCount)=obj.PreBytes(1:obj.PreCount);
            end
            obj.Counters.StartedAttempts=obj.Counters.StartedAttempts+1;
        end
        function append(obj,row)
            assert(isstruct(row) && isscalar(row) && all(isfield(row,{'IQ','Meta','ReadTick'})) ...
                && isstruct(row.Meta) && isscalar(row.Meta) && isfield(row.Meta,'Index'), ...
                'sdr:ofdm:MUFastACKCaptureRow','Expected one IQ/Meta.Index/ReadTick row.');
            validateattributes(row.IQ,{'double'},{'size',[4096 2],'finite'});
            index=double(row.Meta.Index); tick=double(row.ReadTick);
            validateattributes(index,{'double'},{'scalar','real','finite','integer','positive'});
            validateTick(tick);
            assert(isnan(obj.LastIndex) || index>obj.LastIndex, ...
                'sdr:ofdm:MUFastACKCaptureIndex','RX capture indices must increase.');
            assert(isnan(obj.LastReadTick) || tick>=obj.LastReadTick, ...
                'sdr:ofdm:MUFastACKCaptureTick','RX read ticks cannot move backwards.');
            missing=0;
            if isfinite(obj.LastIndex), missing=index-obj.LastIndex-1; end
            if missing>0
                obj.Counters.SourceGaps=obj.Counters.SourceGaps+1;
                obj.Counters.SourceMissingBlocks=obj.Counters.SourceMissingBlocks+missing;
            end
            bytes=0;
            if obj.Capacity>0, bytes=iqBytes(row.IQ); end
            if ~isempty(obj.Pending)
                obj.Pending.ObservedPostBlocks=obj.Pending.ObservedPostBlocks+1;
                obj.Pending.LastObservedIndex=index; obj.Pending.LastReadTick=tick;
                obj.Pending.SourceMissingBlocks=obj.Pending.SourceMissingBlocks+missing;
                obj.Pending.Gap=obj.Pending.Gap || missing>0;
                if obj.Pending.ObservedPostBlocks<=obj.PostBlocks
                    obj.CandidateIndices(end+1)=index; % Bounded by PreBlocks+PostBlocks.
                    if obj.Pending.CycleSelected && obj.Pending.IQEnabled
                        obj.CandidateCount=obj.CandidateCount+1;
                        obj.CandidateRows{obj.CandidateCount}=row;
                        obj.CandidateBytes(obj.CandidateCount)=bytes;
                    end
                end
            end
            obj.LastIndex=index; obj.LastReadTick=tick;
            if obj.PreBlocks>0
                if obj.PreCount<obj.PreBlocks
                    obj.PreCount=obj.PreCount+1;
                else
                    obj.PreRows(1:end-1)=obj.PreRows(2:end);
                    obj.PreIndices(1:end-1)=obj.PreIndices(2:end);
                    obj.PreBytes(1:end-1)=obj.PreBytes(2:end);
                end
                obj.PreIndices(obj.PreCount)=index;
                if obj.Capacity>0
                    obj.PreRows{obj.PreCount}=row; obj.PreBytes(obj.PreCount)=bytes;
                end
            end
        end
        function matched=finish(obj,sequence,outcome,tick,missingUsers)
            if nargin<5, missingUsers=[true true]; end
            validateSequence(sequence); validateTick(tick);
            assert((ischar(outcome) && isrow(outcome)) || (isstring(outcome) && isscalar(outcome)), ...
                'sdr:ofdm:MUFastACKCaptureOutcome','Outcome must be scalar text.');
            outcome=string(outcome);
            assert(any(outcome==["Complete","Timeout","Stop","Interrupted"]), ...
                'sdr:ofdm:MUFastACKCaptureOutcome','Unknown ACK attempt outcome.');
            assert(islogical(missingUsers) && isequal(size(missingUsers),[1 2]), ...
                'sdr:ofdm:MUFastACKCaptureUsers','Expected two logical missing-user flags.');
            matched=~isempty(obj.Pending) && obj.Pending.Sequence==sequence;
            if ~matched
                obj.Counters.IgnoredFinishes=obj.Counters.IgnoredFinishes+1; return;
            end
            assert(tick>=obj.Pending.StartTick,'sdr:ofdm:MUFastACKCaptureTick','Finish precedes DATA enqueue.');
            obj.Counters.FinishedAttempts=obj.Counters.FinishedAttempts+1;
            counter="CompletedAttempts";
            if outcome=="Timeout"
                counter="TimeoutAttempts";
            elseif outcome=="Stop"
                counter="StoppedAttempts";
            elseif outcome=="Interrupted"
                counter="InterruptedAttempts";
            end
            obj.Counters.(counter)=obj.Counters.(counter)+1;
            if outcome=="Complete", missingUsers=[false false]; end
            window=obj.Pending; window.Outcome=outcome; window.FinishTick=double(tick);
            window.MissingUsers=missingUsers;
            window.AvailableBlocks=numel(obj.CandidateIndices);
            window.CandidateIndices=obj.CandidateIndices;
            incomplete=any(missingUsers) && outcome~="Complete";
            eligible=incomplete && any(outcome==["Timeout","Stop"]);
            if incomplete, obj.Counters.IncompleteAttempts=obj.Counters.IncompleteAttempts+1; end
            if eligible, obj.Counters.FailedAttempts=obj.Counters.FailedAttempts+1; end
            keepSummary=eligible || outcome=="Interrupted";
            if keepSummary && obj.WindowCount<obj.WindowCapacity
                if eligible && window.CycleSelected && window.IQEnabled
                    for k=1:obj.CandidateCount
                        row=obj.CandidateRows{k}; index=double(row.Meta.Index);
                        if ~any(obj.Indices(1:obj.Count)==index)
                            if obj.Count==obj.Capacity, continue; end
                            obj.Count=obj.Count+1; obj.Rows{obj.Count}=row;
                            obj.Indices(obj.Count)=index; obj.Bytes(obj.Count)=obj.CandidateBytes(k);
                        end
                        window.CaptureIndices(end+1)=index; % Bounded by PreBlocks+PostBlocks.
                    end
                end
                window=completeWindow(obj,window);
                obj.WindowCount=obj.WindowCount+1; obj.Windows(obj.WindowCount)=window;
                obj.Counters.StoredWindows=obj.Counters.StoredWindows+1;
            elseif keepSummary
                window=completeWindow(obj,window);
                obj.Counters.DroppedWindows=obj.Counters.DroppedWindows+1;
            else
                window=completeWindow(obj,window);
            end
            if eligible
                obj.Counters.FilteredWindows=obj.Counters.FilteredWindows+double(~window.CycleSelected);
                obj.Counters.IQDisabledWindows=obj.Counters.IQDisabledWindows+double(~window.IQEnabled);
                obj.Counters.UncapturedWindows=obj.Counters.UncapturedWindows+double(window.CapturedBlocks==0);
                obj.Counters.UncapturedBlocks=obj.Counters.UncapturedBlocks+window.MissingBlocks;
                obj.Counters.TruncatedWindows=obj.Counters.TruncatedWindows+double(window.Truncated);
            end
            obj.LastFinishedWindow=window;
            obj.Pending=struct([]); obj.CandidateIndices=zeros(1,0); obj.CandidateCount=0;
            obj.CandidateRows(:)={[]}; obj.CandidateBytes(:)=0;
        end
        function out=snapshot(obj)
            capture=struct([]);
            if obj.Count>0
                [~,order]=sort(obj.Indices(1:obj.Count)); capture=[obj.Rows{order}];
            end
            pending=obj.Pending;
            if ~isempty(pending)
                pending.AvailableBlocks=numel(obj.CandidateIndices);
                pending.CandidateIndices=obj.CandidateIndices;
                if obj.CandidateCount>0, pending.CaptureIndices=obj.CandidateIndices; end
                pending=completeWindow(obj,pending);
                pending.Capture=struct([]);
                if obj.CandidateCount>0, pending.Capture=[obj.CandidateRows{1:obj.CandidateCount}]; end
            end
            maxBytes=0;
            if obj.Capacity>0
                maxBytes=(obj.Capacity+2*obj.PreBlocks+obj.PostBlocks)*4096*2*16;
            end
            retainedBytes=sum(obj.Bytes(1:obj.Count))+sum(obj.PreBytes(1:obj.PreCount)) ...
                +sum(obj.CandidateBytes(1:obj.CandidateCount));
            out=struct('Capture',capture,'Windows',obj.Windows(1:obj.WindowCount), ...
                'PendingWindow',pending,'LastFinishedWindow',obj.LastFinishedWindow, ...
                'Counters',obj.Counters,'CapturedBlocks',obj.Count,'MaxCaptureBlocks',obj.Capacity, ...
                'PreBlocks',obj.PreBlocks,'PostBlocks',obj.PostBlocks,'MaxWindows',obj.WindowCapacity, ...
                'MaxCandidateBlocks',obj.PreBlocks+obj.PostBlocks,'CandidateBlocks',obj.CandidateCount, ...
                'PreRingBlocks',obj.PreCount*double(obj.Capacity>0), ...
                'RetainedBytes',retainedBytes,'MaxRetainedBytes',maxBytes, ...
                'DroppedWindows',obj.Counters.DroppedWindows, ...
                'UncapturedWindows',obj.Counters.UncapturedWindows, ...
                'UncapturedBlocks',obj.Counters.UncapturedBlocks);
        end
    end
    methods (Access=private)
        function window=completeWindow(obj,window)
            window.CapturedBlocks=numel(window.CaptureIndices);
            window.MissingPostBlocks=max(0,obj.PostBlocks-window.ObservedPostBlocks);
            window.UncapturedBlocks=max(0,window.AvailableBlocks-window.CapturedBlocks);
            window.MissingBlocks=max(0,window.ExpectedBlocks-window.CapturedBlocks);
            window.TailNotCapturedBlocks=max(0,window.ObservedPostBlocks-obj.PostBlocks);
            window.Truncated=window.MissingPreBlocks>0 || window.MissingPostBlocks>0 ...
                || window.UncapturedBlocks>0 || window.Gap;
            window.CaptureComplete=window.CapturedBlocks==window.ExpectedBlocks && ~window.Truncated;
            if ~isempty(window.CaptureIndices)
                window.FirstIndex=min(window.CaptureIndices); window.LastIndex=max(window.CaptureIndices);
            end
        end
    end
end
function value=setting(settings,name,fallback)
value=fallback; if isfield(settings,name), value=settings.(name); end
end
function validateSequence(sequence)
validateattributes(sequence,{'numeric'},{'scalar','real','finite','integer','>=',0,'<=',65535});
end
function validateTick(tick)
validateattributes(tick,{'numeric'},{'scalar','real','finite','nonnegative'});
end
function bytes=iqBytes(iq)
bytes=numel(iq)*8*(1+double(~isreal(iq)));
end
function value=windowTemplate()
value=struct('Sequence',NaN,'Cycle',NaN,'Outcome',"",'StartTick',NaN,'FinishTick',NaN, ...
    'MissingUsers',[true true],'AnchorIndex',NaN,'FirstIndex',NaN,'LastIndex',NaN, ...
    'LastObservedIndex',NaN,'LastReadTick',NaN,'ExpectedBlocks',0,'AvailableBlocks',0, ...
    'CapturedBlocks',0,'MissingBlocks',0,'UncapturedBlocks',0,'MissingPreBlocks',0, ...
    'MissingPostBlocks',0,'ObservedPostBlocks',0,'TailNotCapturedBlocks',0, ...
    'CandidateIndices',zeros(1,0),'CaptureIndices',zeros(1,0),'CycleSelected',true, ...
    'IQEnabled',true,'SourceMissingBlocks',0,'Gap',false,'Truncated',false,'CaptureComplete',false);
end
