function out=ofdmRSMAFDMAReplay(cfg)
%OFDMRSMAFDMAREPLAY Counterfactual DATA replay on recorded three-stream frames.
% Reuse measured effective gains and the post-pilot additive residual.
% No SDR access. Timing, pilot tracking, channel errors and noise are frozen.
assert(string(cfg.Mode)=="simulation",'sdr:ofdm:ReplayMode','Offline only.');
caps=cfg.PrivateCaps(:);
offsets=zeros(size(caps));
if isfield(cfg,'SeedOffsets')
    offsets=cfg.SeedOffsets(:);
    validateattributes(offsets,{'double'},{'size',size(caps),'integer','nonnegative','finite'});
end
offsets=[0;offsets];
validateattributes(caps,{'double'},{'nonempty','integer','>=',0,'<=',31});
s=load(cfg.Source,'result'); o=s.result.output;
c=o.EffectiveConfig; c.Mode="simulation"; originalSeed=double(c.Seed);
assert(o.metrics.HardwareUsed && sdr.ofdm.rsmaFDMAEnabled(c),'sdr:ofdm:ReplaySource','Expected FDMA RF data.');
bs=o.BS.Engine.History;
bs=bs(cellfun(@(x)all(x.Active) && x.Complete,bs));
assert(~isempty(bs),'sdr:ofdm:ReplaySource','No completed three-stream frames.');
n=numel(bs); m=1+numel(caps);
seq=zeros(n,1); common=false(n,2,m); private=common; served=common;
bits=zeros(n,2,m); indices=zeros(n,3,m); power=indices;
for k=1:n
    x=bs{k}; seq(k)=x.Sequence;
    c.RSMA.Sequence=x.Sequence; c.RSMA.SessionToken=x.Token;
    c.Seed=originalSeed; c.RSMA.MCS=x.Design.MCS;
    [~,original]=sdr.ofdm.rsmaDataTransmit(c,x.Design.Weights);
    assert(abs(original.TxScale-x.TxScale)<1e-10,'sdr:ofdm:ReplaySource','TX scale mismatch.');
    tones=original.Layout.Reference.DataPositions;
    for u=1:2
        h=o.UEs{u}.Engine.History;
        ix=find(cellfun(@(z)z.Sequence==x.Sequence && isequal(z.Token,x.Token),h));
        assert(isscalar(ix),'sdr:ofdm:ReplaySource','Missing or ambiguous UE recording.');
        d=sdr.ofdm.rsmaDataReceive(h{ix}.IQ,c,u,x.Sequence);
        saved=h{ix}.Decoded;
        assert(d.HeaderValid && d.CommonCRCValid && d.CommonCRCValid==saved.CommonCRCValid ...
            && d.PrivateCRCValid==saved.PrivateCRCValid && isequal(d.MCS,x.Design.MCS), ...
            'sdr:ofdm:ReplayCRC','Original IQ did not reproduce the saved CRC.');
        measured{u}=d; %#ok<AGROW>
        g=d.EffectiveChannel(tones,:);
        received=d.SIC.Residual+g(:,1).*d.SIC.CommonSymbols;
        residual{u}=received-project(g,original); %#ok<AGROW>
    end
    p=c.RSMA; p.NoiseVariance=[x.CSI{1}.Noise x.CSI{2}.Noise];
    if isfield(x.Design,'ZFLeakageFraction')
        % The previous CSI pair may have left the bounded history.
        p.Goodput.ZFLeakageFraction=x.Design.ZFLeakageFraction;
    end
    channel=permute(cat(3,x.CSI{1}.H,x.CSI{2}.H),[1 3 2]);
    for j=1:m
        if j>1, p.Goodput.MaxPrivateMCS=caps(j-1); end
        a=sdr.ofdm.rsmaDesign(channel,p);
        assert(a.Transmit && max(abs(a.Directions-x.Design.Directions),[],'all')<1e-9, ...
            'sdr:ofdm:ReplayBeam','Expected the original beam directions.');
        if j==1
            assert(isequal(a.MCS,x.Design.MCS) && isequal(a.StreamPower,x.Design.StreamPower), ...
                'sdr:ofdm:ReplayDesign','Original decision mismatch.');
        end
        c.Seed=mod(originalSeed+offsets(j),2^32); c.RSMA.MCS=a.MCS;
        [~,tx]=sdr.ofdm.rsmaDataTransmit(c,a.Weights);
        plans=cell(1,3);
        for b=find(tx.ActiveStreams), plans{b}=tx.Reference{b}.Plan; end
        gain=sqrt(a.StreamPower./x.Design.StreamPower)*tx.TxScale/original.TxScale;
        indices(k,:,j)=a.MCS; power(k,:,j)=a.PowerFractions;
        for u=1:2
            d=measured{u}; g=d.EffectiveChannel(tones,:).*gain;
            data=residual{u}+project(g,tx);
            z=struct('ActiveStreams',tx.ActiveStreams,'Sequence',x.Sequence, ...
                'NoiseVariance',d.NoiseVariance,'CommonCRCValid',false,'PrivateCRCValid',false);
            z=sdr.ofdm.rsmaDecodeNRGrid(z,data,g(:,[1 u+1 4-u]),plans,u+1,c,[]);
            if j==1
                assert(z.CommonCRCValid==d.CommonCRCValid && z.PrivateCRCValid==d.PrivateCRCValid, ...
                    'sdr:ofdm:ReplayCRC','Residual replay CRC mismatch.');
            end
            common(k,u,j)=z.CommonCRCValid || ~tx.ActiveStreams(1);
            served(k,u,j)=tx.ActiveStreams(u+1);
            private(k,u,j)=z.PrivateCRCValid;
            bits(k,u,j)=a.UserBits(u)*common(k,u,j)*(z.PrivateCRCValid || ~served(k,u,j));
        end
    end
end
totals=@(x)reshape(sum(x,1),2,m).';
out=struct('Sequence',seq,'MCS',indices,'Power',power,'CommonOK',common, ...
    'PrivateActive',served,'PrivateOK',private,'DeliveredBits',bits);
out.metrics=table([NaN;caps],offsets,totals(~common),totals(served),totals(served & ~private), ...
    totals(bits),sum(totals(bits),2),sum(reshape(all(private & common,2),n,m),1).', ...
    'VariableNames',{'Cap','SeedOffset','CommonErrors','PrivateCount','PrivateErrors','UserBits','SumBits','JointOK'});
end

function y=project(g,tx)
y=0;
for b=find(tx.ActiveStreams)
    y=y+g(:,b).*tx.Reference{b}.Symbols;
end
end
