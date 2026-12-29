function app = ofdmMUFastLive(cfg,options)
%OFDMMUFASTLIVE Open an inert MU-fast observer; Start launches the worker.
arguments
    cfg (1,1) struct = struct()
    options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
    options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 5
    options.HistoryFrames (1,1) double {mustBeInteger,mustBePositive} = 200
    options.SaveResults (1,1) logical = true
    options.ScanFcn (1,1) function_handle = @()sdr.scanNativeUSB(AllowEmpty=true)
    options.IdentifyFcn (1,1) function_handle = @(id)sdr.identifyRadio(id,Seconds=5)
end
pairs=namedargs2cell(options);
app=sdr.ofdm.MUFastLiveViewer(cfg,pairs{:});
end
