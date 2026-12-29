function out=rsmaDecodeNRGrid(out,data,g,plans,own,cfg,qpc)
% Treat unresolved streams as interference. Zero-gain tones are erasures.
%RSMADECODENRGRID Decode pilot-corrected DATA with [common own other] gains.
detail=[];
if ~isempty(qpc) && qpc.TraceLDPC, detail=qpc; end
active=out.ActiveStreams;
noise=max(out.NoiseVariance+abs(g(:,3)).^2,eps);
sic=struct('CommonEqualized',[],'PrivateBeforeSIC',[],'PrivateEqualized',[], ...
    'CommonSymbols',[],'Residual',data,'CommonCancelled',false, ...
    'CommonIterations',[],'PrivateIterations',[],'DDEVM',[NaN NaN]);
if active(own), sic.PrivateBeforeSIC=equalize(data,g(:,2)); end
if active(1)
    sic.CommonEqualized=equalize(data,g(:,1));
    precision=abs(g(:,1)).^2./(noise+abs(g(:,2)).^2);
    if ~isempty(qpc), qpc.mark('CommonBegin',out.Sequence); end
    [out.CommonBits,ok,sic.CommonIterations,sic.DDEVM(1)]=sdr.ofdm.rsmaNRDecode( ...
        sic.CommonEqualized,precision,plans{1},cfg.PayloadScrambling,detail,out.Sequence,1);
    out.CommonCRCValid=ok && sdr.ofdm.rsmaPayloadIdentity(out.CommonBits,1,cfg.RSMA);
    if ~isempty(qpc), qpc.mark('CommonEnd',out.Sequence,own-1,0,double(out.CommonCRCValid)); end
    if ~out.CommonCRCValid, out.SIC=sic; return; end
    sic.CommonSymbols=reshape(sdr.ofdm.rsmaNREncode( ...
        out.CommonBits,plans{1},cfg.PayloadScrambling),size(data));
    if ~isempty(detail), detail.mark('SICEncoded',out.Sequence); end
    sic.Residual=data-g(:,1).*sic.CommonSymbols;
    sic.CommonCancelled=true;
    if ~isempty(qpc), qpc.mark('SICEnd',out.Sequence); end
end
if active(own)
    sic.PrivateEqualized=equalize(sic.Residual,g(:,2));
    if ~isempty(qpc), qpc.mark('PrivateBegin',out.Sequence); end
    [out.PrivateBits,ok,sic.PrivateIterations,sic.DDEVM(2)]=sdr.ofdm.rsmaNRDecode( ...
        sic.PrivateEqualized,abs(g(:,2)).^2./noise,plans{own},cfg.PayloadScrambling,detail,out.Sequence,own);
    out.PrivateCRCValid=ok && sdr.ofdm.rsmaPayloadIdentity(out.PrivateBits,own,cfg.RSMA);
    if ~isempty(qpc), qpc.mark('PrivateEnd',out.Sequence,own-1,0,double(out.PrivateCRCValid)); end
end
out.SIC=sic;
end

function z=equalize(data,gain)
z=complex(zeros(size(data)));
use=abs(gain)>0;
z(use,:)=data(use,:)./gain(use);
end
