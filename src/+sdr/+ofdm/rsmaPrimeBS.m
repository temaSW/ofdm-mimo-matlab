function result=rsmaPrimeBS(c,workers)
%RSMAPRIMEBS Closed synthetic IQ exchange before any native session starts.
% The artificial clock drives eight slots, including one lost UL band.
c.Mode="simulation"; c.RSMA.DropUL(:)=false; c.RSMA.CorruptDATA(:)=false;
bs=sdr.ofdm.RSMAEngine(c,0);
bs.attachWorkers(workers); bs.begin(0);
ue={sdr.ofdm.RSMAEngine(c,1),sdr.ofdm.RSMAEngine(c,2)};
ue{1}.begin(0); ue{2}.begin(0);
idx=0; p=c.RSMA; now=1e-6;
noise=p.NoiseVariance+zeros(1,2);
stream=RandStream('mt19937ar','Seed',double(c.Seed));
for j=1:8
    % begin may already have selected the first wave. Later deadlines use
    % the same number budget as the live BS, even on a synthetic clock.
    if j>1, now=bs.nextDATASeconds()+1e-6; end
    t=tic;
    while ~bs.hasPendingTX()
        bs.poll(now); waitWorker();
    end
    w=bs.takeTX(); seq=c.Fast.Sequence+2*(j-1);
    assert(bs.Current.Sequence==seq && size(w,1)==24576);
    bs.recordAge(now+c.Fast.TXLeadSeconds);
    due=mod(j-1,3)==0;
    if due, bs.observePermits([seq seq],[seq-6 seq-6],idx); end
    mix=complex(zeros(16384,2));
    for u=1:2
        y=filter(p.ChannelTaps(:,u,1),1,w(:,1))+filter(p.ChannelTaps(:,u,2),1,w(:,2));
        y=[zeros(p.DelaySamples(u),1);y];
        y=y.*exp(2j*pi*p.CFOHz(u)*(0:numel(y)-1)'/c.SampleRateHz);
        y=y+sqrt(noise(u)/2)*c.Radio.RMSAmplitude*(randn(stream,size(y))+1j*randn(stream,size(y)));
        ue{u}.push(y,now+.003);
        ul=ue{u}.takeTX(); assert(isempty(ul)~=due);
        if due
            ue{u}.reportSubmitted(now+.004);
            if j~=4 || u~=2
                ix=4096+37*u+(1:numel(ul));
                mix(ix,:)=mix(ix,:)+ul*[1 .6j];
            end
        end
    end
    if due
        for offset=0:4096:12288
            idx=idx+1;
            bs.push(mix(offset+(1:4096),:),now+.005+offset/c.SampleRateHz,struct('Index',idx));
        end
        t=tic;
        while true
            bs.poll(now+.02); s=workers.stats();
            if s.Collected(3)==s.Submitted(3), break; end
            waitWorker();
        end
    end
    bs.poll(now+.022); assert(~bs.hasPendingTX());
end
rows=[bs.CycleLog{:}]; result=bs.Totals;
assert(isequal(result.CSI,[3 2]) && isequal(result.Status,[6 6]) && ...
    all(result.UserBits>0) && all(result.NACK==0) && ...
    all([rows(4:8).CSISourceSequence]==c.Fast.Sequence) && ...
    all([rows(4:8).AgeMs]<=500),'sdr:ofdm:BSWorker','Synthetic grouped DATA check failed.');
workers.reset();
    function waitWorker()
        assert(toc(t)<15,'sdr:ofdm:BSWorker','Synthetic exchange timeout.');
        workers.check(); pause(.002);
    end
end
