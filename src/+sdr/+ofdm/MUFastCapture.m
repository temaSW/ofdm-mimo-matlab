classdef MUFastCapture < handle
    %MUFASTCAPTURE Bounded sequence windows; never writes files or opens I/O.
    properties (Access=private)
        Capacity
        PreBlocks
        PostBlocks
        WindowCapacity
        Rows
        Indices
        Count = 0
        PreRows
        PreCount = 0
        LastIndex = NaN
        Windows
        WindowIndices
        WindowCount = 0
        DroppedWindows = 0
    end
    methods
        function obj=MUFastCapture(maxBlocks,preBlocks,postBlocks,maxWindows)
            if nargin<2, preBlocks=2; end
            if nargin<3, postBlocks=4; end
            if nargin<4, maxWindows=16; end
            validateattributes(maxBlocks,{'double'},{'scalar','integer','>=',1,'<=',256});
            validateattributes(preBlocks,{'double'},{'scalar','integer','>=',0,'<=',64});
            validateattributes(postBlocks,{'double'},{'scalar','integer','>=',0,'<=',256});
            validateattributes(maxWindows,{'double'},{'scalar','integer','>=',1,'<=',256});
            assert(preBlocks+postBlocks>0,'sdr:ofdm:MUFastCapture','A window must contain blocks.');
            obj.Capacity=maxBlocks; obj.PreBlocks=preBlocks; obj.PostBlocks=postBlocks;
            obj.WindowCapacity=maxWindows;
            obj.Rows=cell(1,maxBlocks); obj.Indices=NaN(1,maxBlocks);
            obj.PreRows=cell(1,preBlocks);
            obj.Windows=repmat(windowTemplate(),1,maxWindows);
            obj.WindowIndices=cell(1,maxWindows);
        end
        function append(obj,row)
            index=row.Meta.Index;
            validateattributes(index,{'numeric'},{'scalar','finite','integer','positive'});
            assert(isnan(obj.LastIndex) || index>obj.LastIndex, ...
                'sdr:ofdm:MUFastCapture','Capture indices must increase.');
            for k=1:obj.WindowCount
                if obj.Windows(k).ObservedPostBlocks>=obj.PostBlocks, continue; end
                if isfinite(obj.Windows(k).LastObservedIndex) && index~=obj.Windows(k).LastObservedIndex+1
                    obj.Windows(k).Gap=true; obj.Windows(k).Truncated=true;
                end
                obj.Windows(k).LastObservedIndex=index;
                obj.Windows(k).ObservedPostBlocks=obj.Windows(k).ObservedPostBlocks+1;
                obj.include(k,row);
            end
            obj.LastIndex=index;
            if obj.PreBlocks>0
                if obj.PreCount<obj.PreBlocks
                    obj.PreCount=obj.PreCount+1;
                else
                    obj.PreRows(1:end-1)=obj.PreRows(2:end);
                end
                obj.PreRows{obj.PreCount}=row;
            end
        end
        function trigger(obj,kind,sequence,user,tick)
            if obj.WindowCount==obj.WindowCapacity
                obj.DroppedWindows=obj.DroppedWindows+1; return;
            end
            validateattributes(sequence,{'numeric'},{'scalar','finite','integer','nonnegative'});
            validateattributes(user,{'numeric'},{'scalar','finite','integer','>=',0,'<=',2});
            validateattributes(tick,{'numeric'},{'scalar','finite','nonnegative'});
            obj.WindowCount=obj.WindowCount+1; k=obj.WindowCount;
            window=windowTemplate(); window.Kind=string(kind);
            window.Sequence=double(sequence); window.User=double(user); window.Tick=double(tick);
            window.AnchorIndex=obj.LastIndex; window.LastObservedIndex=obj.LastIndex;
            window.ExpectedBlocks=obj.PreBlocks+obj.PostBlocks;
            window.MissingPreBlocks=obj.PreBlocks-obj.PreCount;
            window.Truncated=window.MissingPreBlocks>0;
            obj.Windows(k)=window; obj.WindowIndices{k}=zeros(1,0);
            previous=NaN;
            for j=1:obj.PreCount
                row=obj.PreRows{j}; index=row.Meta.Index;
                if isfinite(previous) && index~=previous+1
                    obj.Windows(k).Gap=true; obj.Windows(k).Truncated=true;
                end
                previous=index; obj.include(k,row);
            end
        end
        function out=snapshot(obj)
            capture=struct([]);
            if obj.Count>0
                [~,order]=sort(obj.Indices(1:obj.Count));
                capture=[obj.Rows{order}];
            end
            windows=obj.Windows(1:obj.WindowCount);
            for k=1:numel(windows)
                indices=obj.WindowIndices{k};
                windows(k).CapturedBlocks=numel(indices);
                windows(k).MissingBlocks=windows(k).ExpectedBlocks-numel(indices);
                windows(k).PendingPostBlocks=obj.PostBlocks-windows(k).ObservedPostBlocks;
                windows(k).Complete=windows(k).MissingBlocks==0 && ~windows(k).Truncated;
                if ~isempty(indices)
                    windows(k).FirstIndex=min(indices); windows(k).LastIndex=max(indices);
                end
            end
            out=struct('Capture',capture,'Windows',windows,'CapturedBlocks',obj.Count, ...
                'MaxCaptureBlocks',obj.Capacity,'PreBlocks',obj.PreBlocks,'PostBlocks',obj.PostBlocks, ...
                'MaxWindows',obj.WindowCapacity,'DroppedWindows',obj.DroppedWindows);
        end
    end
    methods (Access=private)
        function include(obj,k,row)
            index=row.Meta.Index;
            if any(obj.WindowIndices{k}==index), return; end
            if ~any(obj.Indices(1:obj.Count)==index)
                if obj.Count==obj.Capacity
                    obj.Windows(k).Truncated=true; return;
                end
                obj.Count=obj.Count+1; obj.Rows{obj.Count}=row; obj.Indices(obj.Count)=index;
            end
            obj.WindowIndices{k}(end+1)=index;
        end
    end
end

function value=windowTemplate()
value=struct('Kind',"",'Sequence',NaN,'User',0,'Tick',NaN, ...
    'AnchorIndex',NaN,'FirstIndex',NaN,'LastIndex',NaN,'ExpectedBlocks',0, ...
    'CapturedBlocks',0,'MissingBlocks',0,'MissingPreBlocks',0, ...
    'ObservedPostBlocks',0,'PendingPostBlocks',0,'LastObservedIndex',NaN, ...
    'Complete',false,'Truncated',false,'Gap',false);
end
