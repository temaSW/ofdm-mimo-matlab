function out=rsmaLiveModel(c,cycles,previous)
%RSMALIVEMODEL Drive the same three PHY owners on a deterministic IQ clock.
assert(c.Mode=="simulation",'sdr:ofdm:RSMAModelOnly','Simulation only.');
% The synchronous IQ reference has no asynchronous producer processes.
if isfield(c.Fast,'IndependentBS')
    c.Fast=rmfield(c.Fast,'IndependentBS');
    c.Fast.CycleStartIntervalSeconds=.075;
end
if nargin<2, cycles=c.Fast.MaxCycles; end
if nargin<3, previous=[]; end
validateattributes(cycles,{'double'},{'scalar','finite','integer','positive'});
validateattributes(c.RSMA.ChannelTaps,{'double'},{'finite','size',[NaN 2 2],'nonempty'});
validateattributes(c.RSMA.DelaySamples,{'double'},{'integer','nonnegative','size',[1 2],'<=',4096});
validateattributes(c.RSMA.NoiseVariance,{'double'},{'real','finite','nonnegative','row'});
assert(size(c.RSMA.ChannelTaps,1)<=c.CyclicPrefix+1,'sdr:ofdm:RSMAChannelLength','Channel exceeds CP.');
bs=sdr.ofdm.RSMAEngine(c,0);
ue={sdr.ofdm.RSMAEngine(c,1),sdr.ofdm.RSMAEngine(c,2)};
embedded=sdr.ofdm.muFastEmbeddedCSI(c);
if embedded && ~isempty(previous)
    % A one-cycle GUI tick uses a new local time origin.
    previous.Seconds=-max(c.Fast.CycleStartIntervalSeconds,previous.EndSeconds-previous.Seconds);
end
bs.begin(0,previous); ue{1}.begin(0); ue{2}.begin(0);
stream=RandStream('mt19937ar','Seed',mod(double(c.Seed)+c.Fast.Sequence,2^32));
now=0; p=c.RSMA;
pipeline=isfield(c.Fast,'PipelineDepth');
for k=1:min(cycles,c.Fast.MaxCycles)
    if k>1
        now=max(now,bs.Current.Seconds+c.Fast.CycleStartIntervalSeconds+1e-6);
        bs.poll(now);
    end
    for stage=(1+embedded):2
        w=bs.takeTX(); if isempty(w), break; end
        if pipeline
            bs.recordAge(now+c.Fast.TXLeadSeconds);
            bs.observePermits(repmat(bs.Current.Sequence,1,2),repmat(bs.Current.Sequence-2,1,2));
        end
        for u=1:2
            signal=filter(p.ChannelTaps(:,u,1),1,w(:,1))+filter(p.ChannelTaps(:,u,2),1,w(:,2));
            y=[zeros(p.DelaySamples(u),1);signal];
            y=y.*exp(2j*pi*p.CFOHz(u)*(0:numel(y)-1)'/c.SampleRateHz);
            noise=p.NoiseVariance+zeros(1,2);
            y=y+sqrt(noise(u)/2)*c.Radio.RMSAmplitude*(randn(stream,size(y))+1j*randn(stream,size(y)));
            if stage==2 && p.CorruptDATA(u)
                layout=sdr.ofdm.rsmaFrameLayout(c);
                first=layout.HeaderSamples+layout.PhysicalSymbols*layout.Reference.SymbolLength;
                y(p.DelaySamples(u)+first+1:end)=0;
            end
            ue{u}.push(y,now+.01);
        end
        fdma=sdr.ofdm.rsmaFDMAEnabled(c);
        if fdma, mix=complex(zeros(16384,2)); end
        for u=1:2
            ul=ue{u}.takeTX();
            if fdma
                if ~isempty(ul)
                    ue{u}.reportSubmitted(now+.012);
                    if ~any(p.DropUL(:,u))
                        idx=4096+37*u+(1:numel(ul));
                        mix(idx,:)=mix(idx,:)+ul*[1 .6j];
                    end
                end
                continue
            end
            if isempty(ul) || p.DropUL(stage,u) || (embedded && p.DropUL(1,u))
                ul=complex(zeros(4096,1));
            end
            bs.push([ul .6j*ul],now+.02*u);
        end
        if fdma
            for offset=0:4096:12288
                bs.push(mix(offset+(1:4096),:),now+.02+offset/c.SampleRateHz);
            end
        end
        now=now+.04;
        if pipeline, bs.poll(now); break; end
        if bs.Phase=="wait", break; end
        if stage==2 || bs.Phase~="ack"
            now=now+c.Fast.PacketTimeoutSeconds;
            bs.poll(now); ue{1}.poll(now); ue{2}.poll(now); break
        end
    end
end
out=struct('BS',bs.snapshot(),'UEs',{{ue{1}.snapshot(),ue{2}.snapshot()}}, ...
    'EffectiveConfig',c,'Error',"",'metrics',bs.Totals,'Seconds',now);
out.BS.CycleLog=sdr.ofdm.rsmaJoinLTF(out.BS.CycleLog,out.UEs);
if ~isempty(bs.QPC)
    out.BS.QPC=bs.QPC.snapshot();
    for u=1:2, out.UEs{u}.QPC=ue{u}.QPC.snapshot(); end
end
end
