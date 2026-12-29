function guard=muFastComputeGuard(cfg)
%MUFASTCOMPUTEGUARD Bound worker compute parallelism and restore the caller.
guard=[];
if ~isfield(cfg.Fast,'ComputeThreads'), return; end
count=cfg.Fast.ComputeThreads;
validateattributes(count,{'double'},{'scalar','finite','integer','>=',1,'<=',64}, ...
    mfilename,'ComputeThreads');
previous=maxNumCompThreads;
maxNumCompThreads(count);
guard=onCleanup(@()maxNumCompThreads(previous));
end
