function result=rsmaBLER256Merge(files,opt)
%RSMABLER256MERGE Audit disjoint MCS batches and export the DATA 256 fit.
arguments
    files (1,:) string {mustBeNonempty}
    opt.SaveResults (1,1) logical=false
end
parts=cell(size(files)); rows=parts;
for k=1:numel(files)
    a=load(files(k),'result'); r=a.result;
    assert(r.config.Name=="rsma_bler256" && r.config.Mode=="simulation" && ...
        r.config.Symbols==256 && r.config.Tones==48 && r.config.Scramble, ...
        'sdr:ofdm:BLERParts','Expected a DATA 256 AWGN calibration.');
    if k==1
        result=r; start=r.metadata.startedUTC; finish=r.metadata.finishedUTC;
    end
    assert(isequaln(rmfield(r.config,'Indices'),rmfield(result.config,'Indices')) && ...
        isequaln(r.metadata.sourceSnapshot,result.metadata.sourceSnapshot) && ...
        isequal(r.output.Levels,result.output.Levels) && ...
        isequal(r.output.metrics.MCS,r.config.Indices(:)), ...
        'sdr:ofdm:BLERParts','Different configuration, sources or MCS indices.');
    start=min(start,r.metadata.startedUTC); finish=max(finish,r.metadata.finishedUTC);
    parts{k}=r.output.Points; rows{k}=r.output.metrics;
end
v=sortrows(vertcat(parts{:}),'MCS'); t=sortrows(vertcat(rows{:}),'MCS');
c=result.config; m=sdr.ofdm.rsmaMCS32();
assert(isequal(t.MCS,(0:31).') && isequal(t.M,m.M.') && isequal(t.R,m.R.') && ...
    isequal(result.output.Levels,m.BLER) && isequal(size(t.SNRdB),[32 7]) && ...
    all(isfinite(t.SNRdB),'all') && all(diff(t.SNRdB,1,2)>0,'all'), ...
    'sdr:ofdm:BLERParts','Expected one increasing SNR curve for each wire MCS.');
assert(height(v)==32*19 && numel(unique(v.Seed))==height(v) && ...
    all(v.Errors>=v.Undetected & v.Undetected>=0 & v.Errors<=v.Blocks) && ...
    isequal(v.BLER,v.Errors./v.Blocks) && all(v.Lower95<=v.BLER+eps & v.BLER<=v.Upper95+eps), ...
    'sdr:ofdm:BLERParts','Invalid trial counts, seed reuse or intervals.');
% Keep each check sample separate from the fit, even at matching SNR.
check=v(v.Stage=="check",:); targets=c.ValidationLevels(:);
[found,col]=ismember(targets,m.BLER);
assert(all(found) && height(check)==32*numel(targets),'sdr:ofdm:BLERParts','Missing check points.');
inside=false(32,numel(targets)); errors=zeros(size(inside));
outside=false(size(t.SNRdB));
for i=1:32
    p=sdr.ofdm.rsmaNRPlan(256*48,t.M(i),t.R(i));
    a=v(v.MCS==i-1,:); b=check(check.MCS==i-1,:);
    assert(t.TransportBits(i)==p.TransportBits && t.CodeBlocks(i)==p.Info.C && ...
        nnz(a.Stage=="probe")==9 && isequal(a.Blocks(a.Stage=="fit"),c.Blocks(:)) && ...
        isequal(b.Blocks,c.ValidationBlocks(:)) && isequal(b.EsN0dB,t.SNRdB(i,col).') && ...
        all(abs(b.FittedBLER-targets)<1e-10),'sdr:ofdm:BLERParts','Wrong plan or validation data.');
    grid=a.EsN0dB(a.Stage=="fit");
    outside(i,:)=t.SNRdB(i,:)<min(grid) | t.SNRdB(i,:)>max(grid);
    inside(i,:)=(b.Lower95<=targets & targets<=b.Upper95).';
    errors(i,:)=b.Errors.';
end
n=32*c.ValidationBlocks(:); e=sum(errors,1).'; rate=e./n; z=1.959963984540054;
center=(e+z^2/2)./(n+z^2);
span=z*sqrt(e.*(1-rate)+z^2/4)./(n+z^2);
summary=table(targets,n,e,rate,max(0,center-span),min(1,center+span),sum(inside,1).', ...
    'VariableNames',{'Target','Blocks','Errors','BLER','Lower95','Upper95','CoveredMCS'});
result.config.Indices=0:31; result.config.Name="rsma_bler256_all";
result.metadata.PartFiles=files;
result.metadata.startedUTC=start; result.metadata.finishedUTC=finish;
result.metadata.MergeSource=string(fileread([mfilename('fullpath') '.m']));
result.output.Points=v; result.output.metrics=t; result.output.Validation=summary;
result.output.DeltaDB=t.SNRdB-m.SNRdB;
result.output.OutsideFitRange=outside;
result.artifactPath="";
if opt.SaveResults
    folder=fileparts(files(1)); [~,key]=fileparts(tempname(folder));
    base=fullfile(folder,result.config.Name+"_"+string(key));
    result.artifactPath=base+".mat";
    save(result.artifactPath,'result','-v7.3');
    names={'SNR_10pct','SNR_5pct','SNR_2pct','SNR_1pct','SNR_0p5pct','SNR_0p2pct','SNR_0p1pct'};
    writetable([removevars(t,'SNRdB') array2table(t.SNRdB,'VariableNames',names)],base+"_thresholds.csv");
    writetable(v,base+"_points.csv");
    writetable(summary,base+"_validation.csv");
end
end
