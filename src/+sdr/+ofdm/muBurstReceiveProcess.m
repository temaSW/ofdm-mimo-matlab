function muBurstReceiveProcess(directory)
%MUBURSTRECEIVEPROCESS Bounded RX-only capture in an isolated native host.
saved = load(fullfile(directory,'config.mat'),'native','Mode');
native = saved.native;
assert(isscalar(string(saved.Mode)) && any(string(saved.Mode)==["simulation","pluto"]) ...
    && isa(native.Mock,'double') && isscalar(native.Mock) ...
    && native.Mock==double(string(saved.Mode)=="simulation"), ...
    'sdr:ofdm:MUBurstMode','Explicit mode and native Mock must agree.');
assert(string(native.Direction)=="rx" && isequal(native.RxChannels,[1 2]) ...
    && native.BlockSamples==8192 && native.MaxSeconds<=5, ...
    'sdr:ofdm:MUBurstConfig','Bounded two-channel RX-only profile required.');
priorPath = getenv('PATH');
restore = onCleanup(@()setenv('PATH',priorPath));
build = sdr.buildNativeTransport();
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(priorPath)],string(pathsep))));
active = false;
cleanup = onCleanup(@stopNative);
output = struct('Error',"",'Stats',struct(),'IQ',complex(zeros(0,2)), ...
    'BlockIndices',zeros(0,1),'ReadBlocks',0,'Gaps',0,'TxStarted',false, ...
    'FaultDiagnostic',struct());
try
    sdr.nativeTransport('start',native); active = true;
    sdr.ofdm.viewerMailbox("write",fullfile(directory,'ready.mat'),struct('Ready',true));
    clock = tic; last = 0;
    while toc(clock)<native.MaxSeconds && ~isfile(fullfile(directory,'stop'))
        [iq,meta] = sdr.nativeTransport('read');
        if ~isempty(iq)
            if last>0 && meta.Index~=last+1
                output.Gaps = output.Gaps+1;
                output.IQ = complex(zeros(0,2)); output.BlockIndices = zeros(0,1);
            end
            last = meta.Index; output.ReadBlocks = output.ReadBlocks+1;
            output.IQ = [output.IQ;iq];
            output.BlockIndices(end+1,1) = meta.Index;
            if numel(output.BlockIndices)>64
                output.IQ(1:native.BlockSamples,:) = [];
                output.BlockIndices(1) = [];
            end
        else
            pause(.001);
        end
        status = sdr.nativeTransport('stats');
        assert(isempty(status.Error),'sdr:ofdm:MUBurstNative','RX native fault: %s',status.Error);
        if ~status.Running, break; end
    end
catch exception
    output.Error = string(getReport(exception,'extended','hyperlinks','off'));
end
if active
    sdr.nativeTransport('quiesce');
    if strlength(output.Error)>0
        output.FaultDiagnostic = sdr.nativeTransport('fault');
    end
    output.Stats = sdr.nativeTransport('stop');
end
sdr.ofdm.viewerMailbox("write",fullfile(directory,'result.mat'),output);
end

function stopNative()
try
    sdr.nativeTransport('stop');
catch
    % Normal stop or an earlier native fault can already have released I/O.
end
end
