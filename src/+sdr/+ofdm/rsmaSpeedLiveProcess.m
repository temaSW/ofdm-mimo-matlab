function rsmaSpeedLiveProcess(folder)
%RSMASPEEDLIVEPROCESS Keep the MATLAB UI outside the measured pipeline.
s=load(fullfile(folder,'options.mat'),'opt');
opt=s.opt;
assert(opt.Mode=="simulation" && opt.ConcurrentUL && opt.DecodersPerUE==2);
opt.LiveFolder=folder;
try
    result=sdr.runExperiment(@ofdmRSMAHighSpeedBench,opt);
    save(fullfile(folder,'result.mat'),'result','-v7.3');
catch ex
    if ~strcmp(ex.identifier,'sdr:ofdm:SpeedStop'), rethrow(ex); end
end
end
