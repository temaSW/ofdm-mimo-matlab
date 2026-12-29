function rsmaProbeRX(directory)
%RSMAPROBERX One finite RX-only job. Preserve the native 12-bit samples.
a=load(fullfile(directory,'probe-job.mat')); p=a.native;
assert(string(p.Direction)=="rx" && p.RxChannels==1 && p.BlockSamples==10000 ...
    && p.SampleRateHz==1e6 && p.RxGainDb==45 && p.RxFrequencyHz==2482e6 ...
    && p.MaxSeconds<=65 && p.MaxSeconds>0 && p.Mock==double(a.mode=="simulation") ...
    && any(a.mode==["pluto","simulation"]) && string(p.Connection)=="antennas");
build=sdr.buildNativeTransport(); path=getenv('PATH');
reset=onCleanup(@()setenv('PATH',path));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(path)],string(pathsep))));
cleanup=onCleanup(@stopNative);
rx=struct('Error',"",'Stats',struct(),'File',fullfile(directory,'iq.mat'));
limit=ceil(p.MaxSeconds*100);
raw=zeros(2,p.BlockSamples,limit,'int16'); meta=zeros(limit,2); k=0;
sdr.ofdm.viewerMailbox('write',fullfile(directory,'prepared.mat'),true);
arm=fullfile(directory,'arm'); stop=fullfile(directory,'stop');
t=tic;
while ~isfile(arm) && ~isfile(stop) && toc(t)<910, pause(.05); end
if isfile(stop), return; end
assert(isfile(arm),'No RX arm signal.');
try
    sdr.nativeTransport('start',p);
    st=sdr.nativeTransport('stats'); sdr.ofdm.rsmaRadioIdentity(st,p);
    if ~p.Mock, assert(st.AppliedRxGainDb==45); end
    sdr.ofdm.viewerMailbox('write',fullfile(directory,'ready.mat'),st);
    t=tic;
    while k<limit && toc(t)<p.MaxSeconds && ~isfile(stop)
        [x,b]=sdr.nativeTransport('read');
        if isempty(x)
            st=sdr.nativeTransport('stats');
            assert(isempty(st.Error) && st.Running,'RX failed: %s',st.Error);
            pause(.002); continue
        end
        k=k+1;
        raw(1,:,k)=int16(real(x)*2048);
        raw(2,:,k)=int16(imag(x)*2048);
        meta(k,:)=[b.Index b.ElapsedSeconds];
        assert(k==b.Index,'Non-contiguous RX block.');
    end
catch e
    rx.Error=string(getReport(e,'extended','hyperlinks','off'));
    sdr.ofdm.viewerMailbox('write',fullfile(directory,'failed.mat'),rx.Error);
end
try
    rx.Stats=sdr.nativeTransport('stop');
catch e
    rx.Error=rx.Error+" "+string(e.message);
end
rx.Meta=meta(1:k,:); raw=raw(:,:,1:k);
save(rx.File,'raw','-v7','-nocompression');
sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),rx);
end

function stopNative()
try
    sdr.nativeTransport('stop');
catch
end
end
