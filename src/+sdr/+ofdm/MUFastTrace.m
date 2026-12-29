classdef MUFastTrace < handle
    %MUFASTTRACE Bounded software observations on the common Windows QPC clock.
    properties (SetAccess=private)
        Role
        ClockFrequencyHz
        Count = 0
        Dropped = 0
    end
    properties (Access=private)
        Rows
        ClockFcn
        Capacity
    end
    methods
        function obj=MUFastTrace(role,capacity,clockFcn)
            if nargin<2, capacity=16384; end
            validateattributes(capacity,{'double'},{'scalar','integer','>=',16,'<=',16384});
            obj.Role=char(role); obj.Capacity=capacity;
            obj.ClockFrequencyHz=double(System.Diagnostics.Stopwatch.Frequency);
            obj.ClockFcn=@()double(System.Diagnostics.Stopwatch.GetTimestamp());
            if nargin>=3, obj.ClockFcn=clockFcn; end
            obj.Rows=repmat(struct('Name','','Tick',0,'Phase','','Cycle',0, ...
                'Sequence',0,'RXIndex',0,'Value',0),capacity,1);
            obj.nowTick(); % Resolve the .NET path before radio start.
        end
        function value=nowTick(obj)
            value=obj.ClockFcn();
        end
        function record(obj,name,phase,cycle,sequence,rxIndex,value)
            if obj.Count==obj.Capacity, obj.Dropped=obj.Dropped+1; return; end
            obj.Count=obj.Count+1;
            obj.Rows(obj.Count)=struct('Name',char(name),'Tick',obj.nowTick(), ...
                'Phase',char(phase),'Cycle',cycle,'Sequence',sequence, ...
                'RXIndex',rxIndex,'Value',value);
        end
        function out=snapshot(obj)
            out=struct('Role',obj.Role,'ClockFrequencyHz',obj.ClockFrequencyHz, ...
                'ClockKind','Windows QPC software observations; not RF timestamps', ...
                'Events',obj.Rows(1:obj.Count),'DroppedEvents',obj.Dropped);
        end
    end
end
