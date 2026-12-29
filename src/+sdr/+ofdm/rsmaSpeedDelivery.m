function d=rsmaSpeedDelivery(seq,bits,mcs,reports,arrival,onTime,warm)
%RSMASPEEDDELIVERY Credit each (DATA, UE) once, from checked FDMA payloads only.
% A repeated status can cover a lost report. A zero pair never revokes a result.
n=numel(seq);
assert(all(diff(seq)==2) && isequal(size(bits),[n 2]) && isequal(size(mcs),[n 3]));
d.State=zeros(n,2,2);
d.FirstReport=zeros(n,2); d.Credited=false(n,2); d.Timely=false(n,2);
d.Repeats=zeros(1,2);
for u=1:2
    ix=find(~cellfun(@isempty,reports(:,u)) & (1:n)'>warm);
    [~,order]=sort(arrival(ix));
    for k=reshape(ix(order),1,[])
        r=reports{k,u};
        assert(r.Sequence==seq(k) && isfinite(arrival(k)),'sdr:ofdm:SpeedIdentity','Wrong report slot.');
        if isfield(r,'Window')
            state=r.Window;
        elseif isfinite(r.StatusSequence)
            assert(r.StatusSequence==seq(k)-2,'sdr:ofdm:SpeedIdentity','Wrong previous DATA.');
            state=r.State;
        else
            continue
        end
        for offset=find(any(state,2)).'
            j=k-offset; row=state(offset,:);
            assert(j>warm && all(ismember(row,0:2)) && isequal(row>0,mcs(j,[1 u+1])>=0), ...
                'sdr:ofdm:SpeedIdentity','Status outside the run or inconsistent stream mask.');
            if d.FirstReport(j,u)
                assert(isequal(reshape(d.State(j,u,:),1,2),row), ...
                    'sdr:ofdm:SpeedConflict','Conflicting decisions for the same DATA.');
                d.Repeats(u)=d.Repeats(u)+1;
            else
                d.State(j,u,:)=row;
                d.FirstReport(j,u)=k;
                d.Credited(j,u)=all(row==0 | row==2);
            end
            d.Timely(j,u)=d.Timely(j,u) || (d.Credited(j,u) && onTime(k));
        end
    end
end
d.UserBits=sum(bits.*d.Credited,1);
d.TimelyBits=sum(bits.*d.Timely,1);
end
