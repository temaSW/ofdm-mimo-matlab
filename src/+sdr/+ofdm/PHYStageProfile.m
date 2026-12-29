classdef PHYStageProfile < handle
    %PHYSTAGEPROFILE Bounded diagnostic wall/process-CPU spans; never touches I/O.
    properties (SetAccess=private)
        Role
        Count = 0
        Dropped = 0
        Replaced = 0
    end
    properties (Access=private)
        Records
        Capacity
        Epoch
        Order = 0
        Phase = 'unassigned'
        Cycle = 0
        Step = 0
        Samples = 0
    end
    methods
        function obj = PHYStageProfile(role,capacity)
            if nargin<2, capacity = 4096; end
            validateattributes(capacity,{'double'},{'scalar','integer','>=',1,'<=',16384});
            obj.Role = char(role); obj.Capacity = capacity;
            obj.Records = repmat(struct('Name','','Order',0,'Step',0,'Phase','', ...
                'Cycle',0,'User',0,'Samples',0,'StartSeconds',0,'WallSeconds',0, ...
                'ProcessCPUSeconds',0),capacity,1);
            obj.reset();
        end
        function reset(obj)
            obj.Count = 0; obj.Order = 0; obj.Dropped = 0; obj.Replaced = 0; obj.Epoch = tic;
        end
        function context(obj,phase,cycle,step,samples)
            obj.Phase = char(phase); obj.Cycle = cycle; obj.Step = step; obj.Samples = samples;
        end
        function guard = span(obj,name,user)
            if nargin<3, user = 0; end
            startSeconds = toc(obj.Epoch); cpu = cputime; wall = tic;
            guard = onCleanup(@()obj.finish(name,user,startSeconds,wall,cpu));
        end
        function stop(obj,name,timer)
            elapsed = toc(timer);
            obj.finish(['RX.' char(name)],0,toc(obj.Epoch)-elapsed,timer,NaN);
        end
        function out = snapshot(obj)
            out = struct('Role',obj.Role,'Records',obj.Records(1:obj.Count), ...
                'Dropped',obj.Dropped,'Replaced',obj.Replaced,'Capacity',obj.Capacity, ...
                'CPUSemantics','Process CPU includes native/background threads; wall spans may be nested.');
        end
    end
    methods (Access=private)
        function finish(obj,name,user,startSeconds,wall,cpu)
            elapsed = toc(wall); usedCPU = NaN;
            if isfinite(cpu), usedCPU = max(0,cputime-cpu); end
            obj.Order = obj.Order+1;
            row = struct('Name',char(name),'Order',obj.Order,'Step',obj.Step,'Phase',obj.Phase, ...
                'Cycle',obj.Cycle,'User',user,'Samples',obj.Samples,'StartSeconds',startSeconds, ...
                'WallSeconds',elapsed,'ProcessCPUSeconds',usedCPU);
            if obj.Count<obj.Capacity
                obj.Count = obj.Count+1; obj.Records(obj.Count) = row;
            else
                obj.Dropped = obj.Dropped+1;
                if elapsed>=.01
                    [minimum,index] = min([obj.Records.WallSeconds]);
                    if elapsed>minimum
                        obj.Records(index) = row; obj.Replaced = obj.Replaced+1;
                    end
                end
            end
        end
    end
end
