function rsmaFDMAWorker(directory,u)
%RSMAFDMAWORKER One simulated UE per MATLAB host. IQ only across the link.
s=load(fullfile(directory,'job.mat'),'job'); job=s.job;
c=job.Config; p=c.RSMA; fs=c.SampleRateHz; L=job.Link;
assert(c.Mode=="simulation" && ismember(u,[1 2]),'sdr:ofdm:RSMAFDMAModel','Simulation only.');
[resources,resourceInfo]=sdr.ofdm.rsmaFDMAResources(job,u); %#ok<ASGLU>
control=sdr.ofdm.ViewerControl(fullfile(directory,'control.bin'));
sent=System.Threading.EventWaitHandle.OpenExisting(char(job.EventName+"dl"+u));
closeDL=onCleanup(@()sent.Dispose()); %#ok<NASGU>
returned=System.Threading.EventWaitHandle.OpenExisting(char(job.EventName+"ul"+u));
closeUL=onCleanup(@()returned.Dispose()); %#ok<NASGU>
dl=sdr.ofdm.NativeIQMailbox(fullfile(directory,"dl"+u+".bin"),job.DL,"tx",Role="consumer",FastMapping=true);
ul=sdr.ofdm.NativeIQMailbox(fullfile(directory,"ul"+u+".bin"),job.UL,"tx",FastMapping=true);
hz=double(System.Diagnostics.Stopwatch.Frequency);
assert(hz==job.FrequencyHz,'sdr:ofdm:FDMAClock','QPC frequencies differ.');
stream=RandStream('mt19937ar','Seed',c.Seed+u);
n=job.Count; pending=[]; times=nan(n,4); state=nan(n,2); valid=false(n,1);
dlOsc=exp(2j*pi*p.CFOHz(u)*(0:c.Fast.BlockSamples+p.DelaySamples(u)-1)'/fs);
ulOsc=exp(2j*pi*(L.CentersHz(u)+job.CFOHz(u))*(0:L.BurstSamples-1)'/fs);
noise=c.Radio.RMSAmplitude*sqrt(p.NoiseVariance(u)/2);
pid=double(feature('getpid'));
qpc=[]; tid=0;
if job.Profile~="off", qpc=sdr.ofdm.RSMAQPC(c,u,true); end
if job.Profile=="etw"
    tid=double(SdrDiagnostics.UeSchedule.GetCurrentThreadId());
end
warm=sdr.ofdm.rsmaWarmAdaptiveNR(c);
viewer=isfield(job,'ViewerDirectory');
if viewer
    snapshots=cell(1,8); serial=0;
    path=fullfile(job.ViewerDirectory,"iq"+u+".mat");
end
sdr.ofdm.viewerMailbox("write",fullfile(directory,"ready"+u+".mat"),tid);
try
    for k=1:n
        deadline=tic;
        while ~sent.WaitOne(int32(250))
            assert(~control.read().Stop && toc(deadline)<job.TimeoutSeconds, ...
                'sdr:ofdm:FDMAWait','Stopped or timed out waiting for DATA.');
        end
        assert(~control.read().Stop,'sdr:ofdm:FDMAWait','Stopped.');
        [wave,m]=dl.read();
        times(k,1)=stamp();
        assert(~isempty(wave) && m.Index==k && ~m.Discontinuity,'sdr:ofdm:FDMAGap','Non-contiguous DATA.');
        seq=job.Config.Fast.Sequence+2*(k-1);
        c.Fast.Sequence=seq; c.RSMA.Sequence=seq;
        y=filter(p.ChannelTaps(:,u,1),1,wave(:,1))+filter(p.ChannelTaps(:,u,2),1,wave(:,2));
        y=[zeros(p.DelaySamples(u),1);y].*dlOsc;
        y=y+noise*complex(randn(stream,size(y)),randn(stream,size(y)));
        waitUntil(m.ElapsedSeconds+L.Head/fs);
        times(k,2)=stamp();
        [burst,rx]=sdr.ofdm.rsmaFDMAReport(y,c,u,pending,L);
        if isempty(burst) || job.Drop(k,u)
            signal=complex(zeros(L.BurstSamples,1));
        else
            signal=burst.*ulOsc;
        end
        times(k,3)=stamp();
        assert(ul.writeBlock(signal,k,times(k,3),false),'sdr:ofdm:FDMAFull','UL ring full.');
        returned.Set();
        waitUntil(m.ElapsedSeconds+numel(y)/fs);
        if ~isempty(qpc), qpc.mark('DecodeBegin',seq); end
        d=sdr.ofdm.rsmaFDMAComplete(y,c,u,L,rx,qpc);
        if ~isempty(qpc), qpc.mark('DecodeEnd',seq); end
        pending=[];
        if d.HeaderValid && d.Sequence==seq
            pending=sdr.ofdm.rsmaStatus(d,u); pending.Sequence=seq;
            state(k,:)=pending.State; valid(k)=d.Valid;
        end
        times(k,4)=stamp();
        if viewer && k>job.WarmupCount && k<n
            i=k-job.WarmupCount;
            if i==job.SnapshotIndices(serial+1)
                frame=sdr.ofdm.rsmaFDMASnapshot(d,u,i,seq);
                frame.Spectrum=sdr.ofdm.rsmaFDMASpectrum(y,fs);
                serial=serial+1;
                snapshots{1+mod(serial-1,8)}=frame;
                sdr.ofdm.viewerMailbox("tryatomic",path,frame);
            end
        end
    end
    result=struct('PID',pid,'Times',times,'State',state,'Valid',valid,'Warmup',warm);
    result.ThreadID=tid;
    if viewer
        result.Snapshots=snapshots(1+mod(max(0,serial-8):serial-1,8));
    end
    result.Resources=resourceInfo;
    if ~isempty(qpc), result.QPC=qpc.snapshot(); end
    if tid~=0
        assert(tid==double(SdrDiagnostics.UeSchedule.GetCurrentThreadId()), ...
            'sdr:ofdm:UEThread','UE switched main threads.');
    end
    save(fullfile(directory,"ue"+u+".mat"),'result');
catch exception
    sdr.ofdm.viewerMailbox("write",fullfile(directory,"error"+u+".mat"),string(exception.message));
    rethrow(exception);
end
    function x=stamp()
        x=double(System.Diagnostics.Stopwatch.GetTimestamp())/hz;
    end
    function waitUntil(limit)
        while stamp()<limit
            % Busy wait for at most one short waveform on the shared QPC.
        end
    end
end
