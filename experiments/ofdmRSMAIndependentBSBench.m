function out=ofdmRSMAIndependentBSBench(c)
%OFDMRSMAINDEPENDENTBSBENCH Timed BS-only synthetic FDMA, no IIO or UE load.
assert(c.Mode=="simulation" && c.Fast.IndependentBS && c.Fast.MaxSeconds<=10);
sdr.ofdm.rsmaLiveValidate(c);
guard=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
pool=sdr.ofdm.RSMABSWorkers();
cleanup=onCleanup(@()pool.close());
pool.start(c,@()false);
out.Synthetic=sdr.ofdm.rsmaPrimeBS(c,pool);
% Generate the RF-independent input before timing. Use the same physical
% channel as in the reference. Never invent delivery decisions.
link=sdr.ofdm.rsmaFDMALink(c);
m=sdr.ofdm.rsmaLiveModel(c,4); src=m.BS.History{end}.CSI;
bursts=cell(1,ceil(c.Fast.MaxCycles/3));
for j=1:numel(bursts)
    wave=complex(zeros(16384,2)); cc=c;
    cc.RSMA.Sequence=c.Fast.Sequence+6*(j-1);
    for u=1:2
        v=sdr.ofdm.rsmaFDMAWave(cc,u,src{u},zeros(16,2),link);
        ix=4096+37*u+(1:numel(v));
        wave(ix,:)=wave(ix,:)+v*[1 .6j];
    end
    bursts{j}=wave;
end
for pass=1:2
    % Suppress three of four pairs in pass 2 to sustain input pressure
    % after the first complete pair. All ambiguous decisions stay unknown.
    e=sdr.ofdm.RSMAEngine(c,0);
    e.attachWorkers(pool);
    pause(.15);
    n=c.Fast.BlockSamples; block=n/c.SampleRateHz;
    count=floor(c.Fast.MaxSeconds/block);
    iq=complex(zeros((count+32)*n,2));
    idx=0; peak=0; issued=0; dropped=0;
    clock=tic; e.begin(0);
    while toc(clock)<c.Fast.MaxSeconds
        due=floor(toc(clock)/block);
        peak=max(peak,due-idx);
        for b=idx+1:min(idx+8,due)
            e.push(iq((b-1)*n+(1:n),:),toc(clock),struct('Index',b));
            idx=b;
        end
        e.poll(toc(clock));
        if e.hasPendingTX()
            w=e.takeTX(); assert(size(w,1)==6*n);
            now=toc(clock);
            if ~e.Current.Bootstrap && e.expiresAtEnqueue(now)
                e.discardStaleDATA(now); continue
            end
            e.recordAge(now+c.Fast.TXLeadSeconds);
            if mod(e.Cycle-1,3)==0
                issued=issued+1; seq=e.Current.Sequence;
                e.observePermits([seq seq],[seq-6 seq-6],idx);
                if pass==1 || mod(issued-1,4)==0
                    start=max(idx,floor(now/block))+3;
                    ix=start*n+(1:16384);
                    iq(ix,:)=iq(ix,:)+bursts{issued};
                else
                    dropped=dropped+1;
                end
            end
        elseif due==idx
            System.Threading.Thread.Sleep(int32(1));
        end
    end
    elapsed=toc(clock);
    snap=e.snapshot();
    assert(all(e.Totals.UserBits==0));
    out.Runs(pass)=struct('Seconds',elapsed,'PeakBacklog',peak,'Blocks',idx, ...
        'ReportsDue',issued,'SuppressedPairs',dropped,'Totals',e.Totals, ...
        'Scheduler',snap.Scheduler,'CycleLog',{snap.CycleLog});
    pool.reset();
end
out.metrics=struct('HardwareUsed',false,'Cycles',arrayfun(@(x)x.Totals.Cycles,out.Runs));
end
