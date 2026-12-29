function report=rsmaStatus(d,u)
%RSMASTATUS Keep disabled streams separate from payload failures.
assert(d.HeaderValid,'sdr:ofdm:RSMAHeader','No status without a valid header.');
active=d.ActiveStreams([1 u+1]);
report.State=double(active).*(1+[d.CommonCRCValid d.PrivateCRCValid]);
report.EVM=[NaN NaN];
if isempty(d.SIC), return; end
s=d.SIC;
if isfield(s,'DDEVM')
    report.EVM=s.DDEVM;
    return
end
if active(1), report.EVM(1)=estimate(s.CommonEqualized,s.CommonSymbols,s.CommonActive); end
if active(2), report.EVM(2)=estimate(s.PrivateEqualized,s.PrivateSymbols,s.PrivateActive); end
end

function e=estimate(x,y,mask)
e=norm(x(mask,:)-y(mask,:),'fro')/norm(y(mask,:),'fro');
end
