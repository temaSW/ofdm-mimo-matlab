function app=ofdmRSMALive(cfg,options)
%OFDMRSMALIVE Open an inert RSMA monitor. Radio requires explicit selection.
arguments
    cfg (1,1) struct=struct()
    options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])}="on"
    options.Replay (1,1) string=""
end
if isempty(fieldnames(cfg))
    cfg=sdr.ofdm.rsmaLiveConfig();
end
app=sdr.ofdm.RSMALiveViewer(cfg,options.Visible);
if strlength(options.Replay)>0, app.replay(options.Replay); end
end
