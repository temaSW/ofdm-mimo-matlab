function report=muFastWarmLivePublication(cfg,snapshot)
%MUFASTWARMLIVEPUBLICATION Warm MAT publication in an isolated temporary job.
% The caller supplies a synthetic snapshot with the real owner schema.
arguments
    cfg (1,1) struct
    snapshot (1,1) struct
end
report=struct('Enabled',false,'SyntheticWarmup',true,'NativeInvoked',false, ...
    'HardwareUsed',false,'Published',0,'ReadbackVerified',false, ...
    'WarmDirectory',"",'CleanupComplete',true,'PublicationSeconds',zeros(1,0), ...
    'ElapsedSeconds',0);
if strlength(string(cfg.Fast.Live.Directory))==0, return; end
clock=tic;
directory=string(tempname); mkdir(directory);
cleanup=onCleanup(@()removeWarmDirectory(directory));
report.Enabled=true; report.WarmDirectory=directory;
report.CleanupComplete=false;
local=cfg; local.Fast.Live.Directory=directory;
durations=zeros(1,2);
for index=1:2
    timer=tic;
    [published,status]=sdr.ofdm.muFastLivePublish(local,snapshot);
    durations(index)=toc(timer);
    assert(status.Published,'sdr:ofdm:MUFastLiveWarm', ...
        'Synthetic live publication warmup failed: %s',status.Error);
    files=dir(fullfile(directory,'live-*.mat'));
    assert(isscalar(files),'sdr:ofdm:MUFastLiveWarm', ...
        'Synthetic live publication did not create one complete mailbox.');
    stored=sdr.ofdm.viewerMailbox('read',fullfile(directory,files(1).name));
    assert(isequaln(stored,published),'sdr:ofdm:MUFastLiveWarm', ...
        'Synthetic live publication readback differs.');
    report.Published=report.Published+1;
end
report.ReadbackVerified=true; report.PublicationSeconds=durations;
clear cleanup;
report.CleanupComplete=~isfolder(directory);
assert(report.CleanupComplete,'sdr:ofdm:MUFastLiveWarm', ...
    'Synthetic live publication directory was not removed.');
report.ElapsedSeconds=toc(clock);
end

function removeWarmDirectory(directory)
if ~isfolder(directory), return; end
files=dir(directory);
for index=1:numel(files)
    if ~files(index).isdir, delete(fullfile(directory,files(index).name)); end
end
rmdir(directory);
end
