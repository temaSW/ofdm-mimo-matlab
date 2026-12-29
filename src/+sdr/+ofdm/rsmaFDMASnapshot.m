function f=rsmaFDMASnapshot(d,u,i,seq)
% Keep receiver observations only. Never substitute transmitted symbols.
f=struct('Index',i,'Sequence',seq,'Header',~isempty(d) && d.HeaderValid && d.Sequence==seq, ...
    'Points',{cell(1,3)},'Orders',[0 0],'State',[NaN NaN],'EVMPercent',[NaN NaN], ...
    'SINRdB',[NaN NaN],'CFOHz',NaN,'Channel',[],'Phase',[],'Cancelled',false);
if ~f.Header, return; end
report=sdr.ofdm.rsmaStatus(d,u);
f.State=report.State; f.EVMPercent=100*report.EVM;
f.Orders=d.ModulationOrders([1 u+1]); f.Orders(f.State==0)=0;
f.CFOHz=d.CFOHz; f.Channel=d.EffectiveChannel; f.Phase=d.PilotPhaseRadians;
if ~isempty(d.DataLTF), f.SINRdB=d.DataLTF.SINRdB; end
if isempty(d.SIC), return; end
% Retain the saved snapshot layout without publishing pre-SIC symbols.
f.Points={d.SIC.CommonEqualized,[],d.SIC.PrivateEqualized};
f.Cancelled=d.SIC.CommonCancelled;
end
