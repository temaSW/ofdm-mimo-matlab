function d=rsmaFDMATailCheck(tx,pre,main,tail,limit)
%RSMAFDMATAILCHECK Match the actual report and narrowly classify background impulses.
assert(isequal(size(tx),[8192 1]) && size(tail,2)==2 && mod(size(tail,1),4096)==0 ...
    && size(tail,1)>=16*4096 && size(main,1)>=8192 && size(pre,1)>=4096 && mod(size(pre,1),4096)==0 ...
    && all(isfinite([pre;main;tail]),'all') && all(isfinite(tx)) ...
    && isequal(size(limit),[1 2]) && all(isfinite(limit) & limit>0));
% Four high-energy sections per native block, independent of sample alignment.
segments=reshape(tx,256,4,8);
[~,idx]=max(sum(abs(segments).^2,1),[],2);
templates=reshape(tx,256,[]);
templates=templates(:,idx(:)'+(0:7)*4);
assert(all(vecnorm(templates)>0));
offsets=256*(idx(:)'-1+(0:7)*4);
[d.MainPeak,alignment]=matched(main,templates,offsets);
d.Copy=copyCheck(main,tail,alignment);
d.TailPeak=matched(tail,templates);
d.ReportThreshold=.5;
d.BackgroundThreshold=.8;
d.RawRMS=reshape(sqrt(mean(abs(reshape(tail,4096,[])).^2,1)),[],2);
d.ResidualRMS=d.RawRMS;
d.BackgroundPeak=zeros(size(d.RawRMS));
d.Masked=false(size(d.RawRMS));
for b=1:2
    for k=find(d.RawRMS(:,b)>limit(b))'
        z=tail(4096*(k-1)+(1:4096),b);
        [~,j]=max(abs(z));
        if j<=96 || j>4000, continue; end
        w=j+(-96:95);
        a=z(w);
        % A transient must have comparable energy in the same pre-TX branch.
        e=movsum(abs(pre(:,b)).^2,[191 0],'Endpoints','discard');
        score=abs(conv(pre(:,b),flipud(conj(a)),'valid'))./sqrt(max(e,eps)*sum(abs(a).^2));
        score(e<sum(abs(a).^2)/2 | e>2*sum(abs(a).^2))=0;
        d.BackgroundPeak(k,b)=max(score);
        if d.BackgroundPeak(k,b)>=d.BackgroundThreshold
            z(w)=[];
            d.ResidualRMS(k,b)=sqrt(mean(abs(z).^2));
            d.Masked(k,b)=true;
        end
    end
end
% Only classify strong two-branch events seen on both inputs before TX.
% Use the same pre-TX block for both branches and never learn from the tail.
d.SpectralThreshold=.98;
d.SpectralScore=zeros(size(d.RawRMS));
d.SpectralReference=zeros(size(d.RawRMS,1),1);
d.RejectedBands=false(32,2,size(d.RawRMS,1));
d.RetainedTXFraction=ones(size(d.RawRMS));
d.FilteredTailPeak=d.TailPeak;
over=d.RawRMS>limit;
candidates=find(all(over,2) & ~any(d.Masked,2));
if ~isempty(candidates) && all(sum(over,1)<=2)
    filtered=tail;
    bg=bands(pre);
    energy=sum(bg,1);
    profile=bg./max(energy,eps);
    report=sum(bands([tx tx]),2);
    report=report./sum(report,1);
    for k=candidates'
        rows=(k-1)*4096+(1:4096);
        power=bands(tail(rows,:));
        total=sum(power,1);
        shape=power./total;
        score=sum(sqrt(profile.*shape),1);
        score(energy<total/2 | energy>total*2)=0;
        [similarity,j]=max(min(score,[],3));
        d.SpectralScore(k,:)=reshape(score(1,j,:),1,2);
        if similarity<d.SpectralThreshold || any(sum(sqrt(shape.*report),1)>.75,'all')
            continue
        end
        % Restrict removal to a quarter of the band. Keep at least half the
        % expected report energy and recheck the residual for weak repeats.
        % Rank by pre-TX power only, independently on each BS input.
        [strength,order]=maxk(reshape(profile(:,j,:),32,2),8,1);
        mask=false(32,2);
        mask(order+[0 32])=strength>=.005;
        reject=reshape(mask,32,1,2);
        keep=reshape(sum(report.*~reject,1),1,2);
        if any(sum(reject,1)>8,'all') || any(keep<.5), continue; end
        spectrum=fft(tail(rows,:),[],1);
        d.RejectedBands(:,:,k)=mask;
        spectrum(repelem(mask,128,1))=0;
        filtered(rows,:)=ifft(spectrum,[],1);
        d.ResidualRMS(k,:)=sqrt(mean(abs(filtered(rows,:)).^2,1));
        d.SpectralReference(k)=j;
        d.RetainedTXFraction(k,:)=keep;
        d.Masked(k,:)=true;
    end
    if any(d.SpectralReference)
        d.FilteredTailPeak=matched(filtered,templates);
    end
end
d.RepeatDetected=any(d.FilteredTailPeak>=d.ReportThreshold | d.TailPeak>=d.ReportThreshold) ...
    || any(d.Copy.Peak>=d.Copy.Threshold,'all');
d.BackgroundOK=all(sum(d.Masked,1)<=2) && all(d.ResidualRMS<=limit,'all');
d.Decision="quiet";
if d.RepeatDetected
    d.Decision="repeat";
elseif ~any(d.Copy.ValidBranch) || ~any(d.MainPeak>=d.ReportThreshold)
    d.Decision="no-reference";
elseif ~d.Copy.Observable
    d.Decision="masked";
elseif ~d.BackgroundOK
    d.Decision="unclassified-energy";
end
d.Passed=d.Decision=="quiet";
end

function power=bands(x)
% Signed frequency order as returned by FFT, 32 bands per native block.
z=fft(reshape(x,4096,[],2),[],1);
power=reshape(sum(reshape(abs(z).^2,128,[]),1),32,[],2);
end

function [peak,alignment]=matched(x,templates,offsets)
% Align all eight sections at a single delay, including the second half.
if nargout>1, alignment=nan(1,2); end
% Normalized sliding complex correlations, including native block boundaries.
n=size(templates,1);
peak=zeros(1,2);
for b=1:2
    power=movsum(abs(x(:,b)).^2,[n-1 0],'Endpoints','discard');
    if nargout>1, support=zeros(size(x,1)-8192+1,2); end
    for j=1:size(templates,2)
        ref=templates(:,j);
        c=conv(x(:,b),flipud(conj(ref)),'valid');
        score=abs(c)./sqrt(max(power,eps))/norm(ref);
        peak(b)=max(peak(b),max(score));
        if nargout>1
            half=ceil(j/4);
            support(:,half)=support(:,half)+score(offsets(j)+(1:size(support,1)));
        end
    end
    if nargout>1
        [quality,start]=max(min(support,[],2)/4);
        if quality>=.5, alignment(b)=start; end
    end
end
end

function d=copyCheck(main,tail,alignment)
% Detect replay of either measured block without a carrier or channel model.
% Bound the worst phase of a scaled copy at every complete sample offset.
n=4096;
d.Start=alignment; d.ValidBranch=isfinite(alignment);
d.Threshold=.16; d.TestLevelDB=-20;
d.Peak=zeros(2,2); d.MinScore=nan(2,2);
for b=find(d.ValidBranch)
    x=tail(:,b);
    energy=max(0,movsum(abs(x).^2,[n-1 0],'Endpoints','discard'));
    len=2^nextpow2(numel(x)+n-1);
    spectrum=fft(x,len);
    for half=1:2
        ref=main(alignment(b)+(half-1)*n+(0:n-1),b);
        amplitude=norm(ref);
        dotProduct=ifft(spectrum.*fft(conj(flipud(ref)),len));
        projection=abs(dotProduct(n:numel(x)))/amplitude;
        d.Peak(half,b)=max(projection./sqrt(max(energy,eps)));
        % Orthogonal energy is invariant when adding any copy of ref.
        orthogonal=max(0,energy-projection.^2);
        lower=max(0,amplitude*10^(d.TestLevelDB/20)-projection);
        d.MinScore(half,b)=min(lower./sqrt(max(lower.^2+orthogonal,eps)));
    end
end
d.Observable=any(all(d.MinScore>=d.Threshold,1));
end
