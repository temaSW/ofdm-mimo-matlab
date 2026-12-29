function rows=rsmaJoinLTF(rows,users)
%RSMAJOINLTF Join compact UE observations after the run. Never infer ACKs.
if isempty(rows), return; end
sequence=cellfun(@(r)r.Sequence,rows);
for u=1:2
    owner=users{u};
    if isfield(owner,'Engine'), owner=owner.Engine; end
    if ~isfield(owner,'CycleLog') || isempty(owner.CycleLog), continue; end
    records=owner.CycleLog;
    [matched,index]=ismember(cellfun(@(r)r.Sequence,records),sequence);
    for k=reshape(find(matched),1,[])
        r=records{k}; j=index(k); row=rows{j};
        if r.User~=u || ~isequal(r.Token,row.Token) || ~isequal(r.Active,row.Power>0)
            continue
        end
        row.LTFSINRdB(u,:)=r.SINRdB;
        row.LTFPrivateSIRdB(u)=r.PrivateSIRdB;
        row.LTFMUIINRdB(u)=r.MUIINRdB;
        row.LTFMUIPower(u)=r.MUIPower;
        row.LTFNoisePower(u)=r.NoisePower;
        row.LTFExcessMUIPower(u)=r.ExcessMUIPower;
        rows{j}=row;
    end
end
end
