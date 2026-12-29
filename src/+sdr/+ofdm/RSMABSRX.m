classdef RSMABSRX < handle
    %RSMABSRX Bounded staging between native BS reads and ordered UL service.
    properties (SetAccess=private)
        Read=0
        Consumed=0
        Peak=0
        MaxBatch=0
        Ahead=0
    end
    properties (Access=private)
        Slots
        Limit
    end
    methods
        function o=RSMABSRX(limit,continuous)
            % Keep one batch for legacy FDMA. Continuous RX can use three
            % extra batches while a slow UL reply is being collected.
            o.Limit=limit;
            o.Slots=cell(1,limit*(1+3*continuous));
        end
        function n=depth(o)
            n=o.Read-o.Consumed;
        end
        function [count,empty]=service(o,available,read,process,allowed)
            % The cached native depth is only a hint. Never wait for IQ.
            count=0; empty=false;
            if o.Consumed==o.Read || (numel(o.Slots)>o.Limit && available>=o.Limit)
                [n,empty]=o.fill(read,allowed);
                available=available-n;
            end
            while count<o.Limit && o.Consumed<o.Read
                % Leave the head intact on Stop, TX preemption or UL pressure.
                if ~allowed(true), return; end
                slot=1+mod(o.Consumed,numel(o.Slots));
                item=o.Slots{slot};
                process(item.IQ,item.Meta);
                o.Slots{slot}=[];
                o.Consumed=o.Consumed+1; count=count+1;
                % Separate the two reads by PHY work. Never issue more
                % than Limit reads in a row or process more than Limit
                % blocks before polling the workers and the DATA gate.
                if count==1 && ~empty && available>=o.Limit && numel(o.Slots)>o.Limit
                    n=o.fill(read,allowed);
                    o.Ahead=o.Ahead+n;
                end
            end
            if count>0, empty=false; end
        end
        function s=stats(o)
            s=struct('Read',o.Read,'Consumed',o.Consumed,'Remaining',o.depth(), ...
                'MaxBatch',o.MaxBatch,'Capacity',numel(o.Slots),'PeakStaged',o.Peak, ...
                'ReadAhead',o.Ahead);
        end
    end
    methods (Access=private)
        function [n,empty]=fill(o,read,allowed)
            n=0; empty=false;
            for k=1:min(o.Limit,numel(o.Slots)-o.depth())
                if ~allowed(false), break; end
                item=read();
                if isempty(item), empty=true; break; end
                o.Slots{1+mod(o.Read,numel(o.Slots))}=item;
                o.Read=o.Read+1; n=n+1;
            end
            o.Peak=max(o.Peak,o.depth());
            o.MaxBatch=max(o.MaxBatch,n);
        end
    end
end
