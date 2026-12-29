function yes=muFastLivePublicationReady(pending,engine,ulControl,mappedUE)
% A mapped display may publish after both UL blocks are submitted.
% This does not acknowledge the fence or allow another transmission.
if nargin<4, mappedUE=false; end
yes=isempty(pending) && ~engine.hasPendingTX() ...
    && (isempty(ulControl) || ~ulControl.busy() || (mappedUE && ulControl.WaitingFence));
end
