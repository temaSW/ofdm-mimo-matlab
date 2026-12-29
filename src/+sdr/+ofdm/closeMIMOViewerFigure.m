function closeMIMOViewerFigure(figureHandle,~,viewer)
%CLOSEMIMOVIEWERFIGURE Named callback survives edits to the viewer class file.
% Keep close() responsible for saving settings and stopping any active session.
if ~isgraphics(figureHandle,'figure'), return; end
if nargin>=3 && isa(viewer,'sdr.ofdm.MIMOLiveViewer') && isscalar(viewer) && isvalid(viewer)
    viewer.close();
else
    % A figure without a living owner cannot have a running viewer session.
    delete(figureHandle);
end
end
