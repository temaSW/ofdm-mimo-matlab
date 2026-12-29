function app = ofdmMIMOLive(cfg,options)
%OFDMMIMOLIVE Open MIMO DATA and SISO feedback controls without starting RF.
arguments
    cfg (1,1) struct = struct()
    options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
    options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 5
    options.HistoryFrames (1,1) double {mustBeInteger,mustBePositive} = 200
    options.SaveResults (1,1) logical = true
    options.AutoStart (1,1) logical = false
    options.RememberSettings (1,1) logical = true
    options.SettingsFile (1,1) string = ""
    options.IdentifyFcn (1,1) function_handle = @(id)sdr.identifyRadio(id,Seconds=5)
    options.ScanFcn (1,1) function_handle = @sdr.scanNativeUSB
end
pairs = namedargs2cell(options);
app = sdr.ofdm.MIMOLiveViewer(cfg,pairs{:});
end
