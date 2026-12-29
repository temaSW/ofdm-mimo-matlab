function rsmaRadioReceiveProcess(directory)
%RSMARADIORECEIVEPROCESS Prepared RX1-only bounded capture; UE TX never starts.
saved=load(fullfile(directory,'config.mat'),'native','Mode'); native=saved.native;
assert(string(saved.Mode)=="pluto" && native.Mock==0 && string(native.Direction)=="rx" ...
    && isequal(native.RxChannels,1) && native.BlockSamples==8192 && native.MaxSeconds<=5, ...
    'sdr:ofdm:RSMARadioRX','Explicit bounded physical RX1-only job required.');
build=sdr.buildNativeTransport(); priorPath=getenv('PATH');
restore=onCleanup(@()setenv('PATH',priorPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
cleanup=onCleanup(@stopNative);
output=struct('Error',"",'Stats',struct(),'IQ',complex(zeros(0,1)), ...
    'BlockIndices',zeros(0,1),'ReadBlocks',0,'Gaps',0,'TXNeverEnabled',true);
sdr.ofdm.viewerMailbox('write',fullfile(directory,'prepared.mat'),struct('Prepared',true));
clock=tic;
while ~isfile(fullfile(directory,'arm')) && ~isfile(fullfile(directory,'stop')) && toc(clock)<90
    pause(.01);
end
if isfile(fullfile(directory,'stop')), return; end
assert(isfile(fullfile(directory,'arm')),'sdr:ofdm:RSMARadioArm','RX arm timeout.');
try
    sdr.nativeTransport('start',native);
    status=sdr.nativeTransport('stats'); sdr.ofdm.rsmaRadioIdentity(status,native);
    sdr.ofdm.viewerMailbox('write',fullfile(directory,'ready.mat'),status);
    buffer=complex(zeros(64*native.BlockSamples,1)); indices=zeros(64,1); count=0; last=0;
    clock=tic;
    while toc(clock)<native.MaxSeconds && ~isfile(fullfile(directory,'stop'))
        [iq,meta]=sdr.nativeTransport('read');
        if ~isempty(iq)
            if last>0 && meta.Index~=last+1, output.Gaps=output.Gaps+1; count=0; end
            last=meta.Index; output.ReadBlocks=output.ReadBlocks+1;
            if count==64
                buffer(1:end-native.BlockSamples)=buffer(native.BlockSamples+1:end);
                indices(1:end-1)=indices(2:end); count=63;
            end
            buffer(count*native.BlockSamples+(1:native.BlockSamples))=iq;
            count=count+1; indices(count)=meta.Index;
        else
            pause(.001);
        end
        status=sdr.nativeTransport('stats');
        assert(isempty(status.Error) && status.Running,'sdr:ofdm:RSMANative','RX stopped or faulted.');
    end
    output.IQ=buffer(1:count*native.BlockSamples); output.BlockIndices=indices(1:count);
catch exception
    output.Error=string(getReport(exception,'extended','hyperlinks','off'));
end
sdr.nativeTransport('quiesce'); output.Stats=sdr.nativeTransport('stop');
sdr.ofdm.viewerMailbox('write',fullfile(directory,'result.mat'),output);
end

function stopNative()
try
    sdr.nativeTransport('stop');
catch
end
end
