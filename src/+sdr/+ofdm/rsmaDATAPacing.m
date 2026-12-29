function p=rsmaDATAPacing(c)
%RSMADATAPACING Continuous BS admission settings in equivalent RX blocks.
f=c.Fast;
base=f.CycleStartIntervalSeconds;
if ~isfield(f,'DATAPacing')
    % Older recordings have only the nominal six-block DATA period.
    p=struct('FreeBlocks',4,'SlowBlocks',28,'StopBlocks',40,'ResumeBlocks',24, ...
        'MaxIntervalSeconds',3*base,'RecoverySecondsPerBlock',3*f.BlockSamples/c.SampleRateHz);
    return
end
p=f.DATAPacing;
keys={'FreeBlocks','SlowBlocks','StopBlocks','ResumeBlocks', ...
    'MaxIntervalSeconds','RecoverySecondsPerBlock'};
assert(isstruct(p) && isscalar(p) && all(isfield(p,keys)) && ...
    all(cellfun(@(k)validScalar(p.(k)),keys)), ...
    'sdr:ofdm:DATAPacing','Expected finite scalar DATA pacing settings.');
blocks=[p.FreeBlocks p.SlowBlocks p.StopBlocks p.ResumeBlocks];
% BS RX and UL each have room for 64 blocks. Keep a safety margin.
assert(all(blocks==fix(blocks)) && 0<=p.FreeBlocks && p.FreeBlocks<p.SlowBlocks && ...
    p.SlowBlocks<p.StopBlocks && p.StopBlocks<64 && ...
    p.ResumeBlocks>=0 && p.ResumeBlocks<p.StopBlocks && ...
    p.MaxIntervalSeconds>base && p.MaxIntervalSeconds<f.PacketTimeoutSeconds && ...
    p.RecoverySecondsPerBlock>0,'sdr:ofdm:DATAPacing','Invalid DATA pacing limits.');
end

function yes=validScalar(x)
yes=isa(x,'double') && isreal(x) && isscalar(x) && isfinite(x);
end
