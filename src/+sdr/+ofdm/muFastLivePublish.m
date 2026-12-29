function [snapshot,publication]=muFastLivePublish(cfg,snapshot,observer)
%MUFASTLIVEPUBLISH One replaceable compact status; never writes raw IQ.
if nargin<3, observer=[]; end
publication=struct('Attempted',false,'Published',false,'MoveAttempts',0, ...
    'Error',"Live directory unavailable.");
directory=string(cfg.Fast.Live.Directory);
if strlength(directory)==0 || ~isfolder(directory), return; end
if isfield(snapshot,'ModelOnly') && snapshot.ModelOnly
    snapshot.ObservationSeconds=snapshot.ElapsedSeconds;
elseif isfield(cfg.Fast.Live,'AnchorTick') && cfg.Fast.Live.AnchorTick>0
    snapshot.ObservationSeconds=(double(System.Diagnostics.Stopwatch.GetTimestamp())-cfg.Fast.Live.AnchorTick) ...
        /double(System.Diagnostics.Stopwatch.Frequency);
end
name="live-bs.mat";
if strcmpi(string(snapshot.Role),"ue")
    name="live-ue.mat";
    if isscalar(snapshot.Users), name="live-ue"+snapshot.Users.UserID+".mat"; end
end
action="trywrite";
% Relative paths may resolve differently after a MATLAB directory change.
if isfield(cfg,'RSMA') && ispc && usejava('jvm') && java.io.File(char(directory)).isAbsolute()
    action="tryatomic";
end
[~,publication]=sdr.ofdm.viewerMailbox(action,fullfile(directory,name),snapshot,observer);
end
