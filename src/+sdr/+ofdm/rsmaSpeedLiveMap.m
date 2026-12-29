classdef rsmaSpeedLiveMap < handle
    %RSMASPEEDLIVEMAP Append-only telemetry. Each field has one writer.
    % The BS publishes Count last. UL publishes arrival after the two windows.
    properties (Access=private)
        Map
        Warm
        Frequency
    end
    methods
        function o=rsmaSpeedLiveMap(folder,warm,n,create)
            file=fullfile(folder,'monitor.bin');
            fmt={'double',[1 1],'Stop';'double',[1 1],'Ready';'double',[1 1],'Count'; ...
                'double',[1 1],'Start';'double',[13 n],'BS';'double',[32 n],'Window'; ...
                'double',[1 n],'Arrival';'double',[2 n],'Lane'};
            if create
                assert(~isfile(file));
                fid=fopen(file,'w'); assert(fid>=0);
                guard=onCleanup(@()fclose(fid));
                sizeWords=sum(cellfun(@prod,fmt(:,2)));
                assert(fwrite(fid,zeros(sizeWords,1),'double')==sizeWords);
                clear guard
            end
            o.Map=memmapfile(char(file),'Format',fmt,'Repeat',1,'Writable',true);
            o.Warm=warm;
            o.Frequency=double(System.Diagnostics.Stopwatch.Frequency);
        end
        function stop(o)
            o.Map.Data.Stop=1;
        end
        function yes=stopping(o)
            yes=o.Map.Data.Stop~=0;
        end
        function check(o)
            if o.stopping()
                error('sdr:ofdm:SpeedStop','Stopped before the minimum measurement window.');
            end
        end
        function ready(o,count)
            o.Map.Data.Ready=count;
        end
        function frame(o,b,k)
            if k>o.Warm
                if k==o.Warm+1, o.Map.Data.Start=b.Start; end
                o.Map.Data.BS(:,k)=[b.Ticks(k,2) b.MCS(k,:) b.AgeSeconds(k) b.Source(k) ...
                    b.Depth(k,:) b.Accepted(k,:) b.UserBits(k,:) b.Rebuilt(k)].';
            end
            o.Map.Data.Count=k;
        end
        function decoded(o,u,k,lane)
            o.Map.Data.Lane(u,k)=lane;
        end
        function report(o,k,pair,tick)
            if k<=o.Warm, return; end
            w=zeros(16,2);
            for u=1:2
                r=pair{u};
                if isempty(r), continue; end
                if isfield(r,'Window')
                    w(:,u)=r.Window*[3;1];
                elseif isfinite(r.StatusSequence)
                    w(1,u)=r.State*[3;1];
                end
            end
            o.Map.Data.Window(:,k)=w(:);
            o.Map.Data.Arrival(k)=tick;
        end
        function p=read(o,finalSeconds)
            if nargin<2, finalSeconds=[]; end
            k=o.Map.Data.Count;
            p=struct('Ready',o.Map.Data.Ready,'Warm',min(k,o.Warm),'Count',max(0,k-o.Warm));
            if ~p.Count, return; end
            rows=o.Warm+1:k;
            start=o.Map.Data.Start;
            bs=o.Map.Data.BS(:,rows).';
            p.Time=(bs(:,1)-start)/o.Frequency;
            p.MCS=bs(:,2:4); p.AgeMs=1000*bs(:,5);
            p.Source=max(0,bs(:,6)-o.Warm);
            p.Depth=bs(:,7:8); p.Drops=sum(bs(:,9:10)==0,1);
            p.Rebuilt=sum(bs(:,13)); p.Lane=o.Map.Data.Lane(:,rows).';
            arrival=o.Map.Data.Arrival(rows);
            reports=find(arrival>0);
            p.UL=reports; p.DelayMs=1000*(arrival(reports).'-bs(reports,1))/o.Frequency;
            windows=reshape(o.Map.Data.Window(:,rows),16,2,[]);
            p.Window=zeros(16,2);
            if ~isempty(reports), p.Window=windows(:,:,reports(end)); end
            % Reconstruct the first complete ACK from received windows only.
            % A repeated status cannot add bits. The final ledger verifies all decisions.
            p.AckAt=nan(p.Count,2);
            for u=1:2
                [offset,pos,code]=find(reshape(windows(:,u,reports),16,[]));
                idx=reshape(reports(pos),[],1)-offset;
                assert(all(idx>0),'sdr:ofdm:SpeedIdentity','Status outside measurement.');
                active=bs(idx,[2 2+u])>=0;
                state=[floor(code/3) mod(code,3)];
                assert(isequal(active,state>0),'sdr:ofdm:SpeedIdentity','Wrong stream mask.');
                ok=all(~active | state==2,2);
                when=reshape(arrival(reports(pos(ok))),[],1);
                p.AckAt(:,u)=accumarray(idx(ok),when,[p.Count 1],@min,NaN);
            end
            p.AckAt=(p.AckAt-start)/o.Frequency;
            p.Ack=sum(isfinite(p.AckAt),1);
            p.Bits=bs(:,11:12).*isfinite(p.AckAt);
            if isempty(finalSeconds)
                p.Elapsed=(double(System.Diagnostics.Stopwatch.GetTimestamp())-start)/o.Frequency;
            else
                p.Elapsed=finalSeconds;
            end
            p.Mbps=sum(p.Bits,1)/1e6/p.Elapsed;
        end
    end
end
