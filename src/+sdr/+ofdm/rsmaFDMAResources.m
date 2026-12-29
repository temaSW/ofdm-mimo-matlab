function [guard,info]=rsmaFDMAResources(job,owner)
%RSMAFDMARESOURCES Apply a process-local limit after all hosts have started.
info=struct('PreviousThreads',maxNumCompThreads,'PreviousMask',int64(0),'Mask',int64(0));
affinity=[];
if isfield(job,'TraceAssembly')
    NET.addAssembly(char(job.TraceAssembly));
    previous=SdrDiagnostics.CoreMap.Current();
    info.PreviousMask=previous;
    if ~isempty(job.Masks)
        target=job.Masks(owner+1);
        assert(bitand(previous,target)==target,'sdr:ofdm:FDMACores','Requested CPUs unavailable.');
        affinity=onCleanup(@()SdrDiagnostics.CoreMap.Set(previous));
        SdrDiagnostics.CoreMap.Set(target);
    end
    info.Mask=SdrDiagnostics.CoreMap.Current();
end
threads=sdr.ofdm.muFastComputeGuard(job.Config);
info.Threads=maxNumCompThreads;
assert(info.Threads==job.Config.Fast.ComputeThreads,'sdr:ofdm:FDMAThreads','Thread limit readback failed.');
guard={affinity,threads};
end
