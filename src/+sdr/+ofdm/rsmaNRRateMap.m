function map=rsmaNRRateMap(plan)
%RSMANRRATEMAP Cache RV0, one-layer permutations for 32/256-symbol DATA.
% Derive indices from the toolbox so segmented blocks and filler positions
% use exactly the same ordering as the reference rate recovery.
persistent maps
if isempty(maps), maps=cell(10,31,2); end
q=plan.BitsPerSymbol; slot=32*plan.Rate; G=plan.CodedBits;
map=[];
page=1+(G==12288*q);
if (G~=1536*q && page==1) || slot~=fix(slot) || slot<1 || slot>31, return; end
if isempty(maps{q,slot,page})
    positions=nrRateRecoverLDPC((1:G)',plan.TransportBits,plan.Rate,0,plan.Modulation,1);
    selected=find(isfinite(positions) & positions>0);
    % Repetition requires soft combining. Leave it to the toolbox.
    if numel(selected)==G && isequal(sort(positions(selected)),(1:G)')
        order=zeros(G,1);
        order(positions(selected))=selected;
        positions(selected)=0;
        maps{q,slot,page}=struct('Order',order,'Template',positions);
    else
        maps{q,slot,page}=false;
    end
end
entry=maps{q,slot,page};
if isstruct(entry), map=entry; end
end
