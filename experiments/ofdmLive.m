function app = ofdmLive(cfg,options)
%OFDMLIVE Open a per-frame OFDM viewer. Start explicitly enables the radio.
arguments
    cfg (1,1) struct = struct()
    options.Source (1,1) string {mustBeMember(options.Source,["","pluto","replay","simulation"])} = ""
    options.Backend (1,1) string {mustBeMember(options.Backend,["native","legacy"])} = "native"
    options.Adaptive (1,1) logical = true
    options.ReplayResult = []
    options.MaxSeconds (1,1) double {mustBePositive,mustBeFinite} = 300
    options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 10
    options.HistoryFrames (1,1) double {mustBeInteger,mustBePositive} = 200
    options.BlockSamples (1,1) double {mustBeInteger,mustBePositive} = 32768
    options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
    options.NativeWorker = []
    options.AutoStart (1,1) logical = false
    options.RememberSettings (1,1) logical = true
    options.SettingsFile (1,1) string = ""
end
if isfield(cfg,'MIMO') && isfield(cfg.MIMO,'NumStreams') && cfg.MIMO.NumStreams==2
    assert(options.Backend=="native" && options.Source~="replay" && isempty(options.NativeWorker), ...
        'sdr:ofdm:MIMOLiveBackend','MIMO uses its native two-node runtime and simulation/pluto sources.');
    assert(isfield(cfg,'StreamSeconds'),'sdr:ofdm:MIMOLiveConfig', ...
        'Use sdr.ofdm.mimoRealtimeConfig() for the streaming MIMO GUI.');
    if options.Source~="", cfg.Mode = options.Source; end
    if options.MaxSeconds~=300, cfg.StreamSeconds = options.MaxSeconds; end
    app = ofdmMIMOLive(cfg,Visible=options.Visible,FrameRate=min(5,options.FrameRate), ...
        HistoryFrames=options.HistoryFrames,AutoStart=options.AutoStart, ...
        RememberSettings=options.RememberSettings,SettingsFile=options.SettingsFile);
    return;
end
if options.Source=="", options.Source = "pluto"; end
if isempty(fieldnames(cfg))
    cfg = sdr.ofdm.config("antennas");
    if options.Backend=="native" && options.Adaptive && options.Source~="replay"
        cfg.Radio.RateConversion = "pluto";
    end
end
% Preference options belong to the MIMO entry point only.
viewerOptions = rmfield(options,{'RememberSettings','SettingsFile'});
pairs = namedargs2cell(viewerOptions);
app = sdr.ofdm.LiveViewer(cfg,pairs{:});
end
