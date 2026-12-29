function masks=rsmaFDMAOwners(cores,allowed,rotation)
%RSMAFDMAOWNERS Equal disjoint process masks, preserving all SMT siblings.
cores=int64(cores(:)); allowed=int64(allowed);
assert(all(cores>0) && allowed>0,'sdr:ofdm:FDMACores','Expected positive single-group x64 masks.');
cores=cores(bitand(cores,allowed)==cores);
n=floor(numel(cores)/3);
assert(n>=1,'sdr:ofdm:FDMACores','Need three complete physical cores.');
masks=zeros(1,3,'int64'); used=int64(0);
for k=1:3*n
    assert(bitand(used,cores(k))==0,'sdr:ofdm:FDMACores','Physical masks overlap.');
    owner=1+mod(floor((k-1)/n)+rotation,3);
    masks(owner)=bitor(masks(owner),cores(k));
    used=bitor(used,cores(k));
end
end
