function app = ofdmLab(mode,opt)
%OFDMLAB Open a preconfigured E316 viewer. Only Start enables radio I/O.
% setup; app = ofdmLab;          % Choose a mode.
% setup; app = ofdmLab("rsma");  % Open ContinuousUE DATA 256 v10.
arguments
    mode (1,1) string {mustBeMember(mode,["","rsma","ofdm","fdd","mimo","mu"])} = ""
    opt.Profile (1,1) string = ""
    opt.Visible (1,1) string {mustBeMember(opt.Visible,["on","off"])} = "on"
end
app = [];
if mode==""
    modes = ["rsma" "ofdm" "fdd" "mimo" "mu"];
    labels = {'RSMA FDMA   ·   DATA 256, v10','OFDM   ·   одна плата', ...
        'SISO FDD   ·   две платы','MIMO 2×2   ·   две платы','MU-MIMO   ·   три платы'};
    [idx,ok] = listdlg('Name','Стенд ANTSDR E316','PromptString','Выберите режим', ...
        'ListString',labels,'SelectionMode','single','ListSize',[320 125], ...
        'OKString','Открыть','CancelString','Отмена');
    if ~ok, return; end
    mode = modes(idx);
end

profile = opt.Profile;
if profile==""
    root = fileparts(fileparts(mfilename('fullpath')));
    profile = string(sdr.e316Profile(root));
end
assert(isfile(profile),'sdr:LabProfile','Stand profile not found.');
[ok,info] = fileattrib(profile);
assert(ok && isscalar(info) && ~info.directory,'sdr:LabProfile','Cannot resolve the stand profile.');
profile = string(info.Name);
saved = load(profile,'cfg');
assert(isfield(saved,'cfg'),'sdr:LabProfile','Expected a MAT file with a stand cfg.');
nodes = sdr.ofdm.muFastNodes(saved.cfg);
assert(nodes.Topology=="independent" && saved.cfg.Radio.Connection=="antennas" ...
    && ~saved.cfg.Fast.UseNativeMock,'sdr:LabProfile','Expected the E316 antenna profile.');
owners = [nodes.Devices.OwnerID];
bs = nodes.Devices(owners==nodes.BSOwnerID).RadioID;
ue = nodes.Devices(owners==nodes.UEs(1).OwnerID).RadioID;
sdr.installE316Modules(fileparts(profile));

switch mode
    case "rsma"
        app = ofdmRSMAFDMALive(ContinuousUE=true,RadioProfile=profile, ...
            Adaptation=3,Visible=opt.Visible);
    case "ofdm"
        cfg = sdr.ofdm.config("antennas");
        cfg.Radio.RadioID = bs;
        cfg.Radio.RateConversion = "pluto";
        app = ofdmLive(cfg,Source="pluto",MaxSeconds=10,Visible=opt.Visible);
    case "fdd"
        pair = sdr.ofdm.fddConfig(extractAfter(bs,"sn:"),extractAfter(ue,"sn:"),Seconds=10);
        app = ofdmFDDLive(pair,Visible=opt.Visible);
    case "mimo"
        cfg = sdr.ofdm.mimoRealtimeConfig();
        cfg.Mode = "pluto";
        cfg.Radio.RadioID = bs;
        cfg.PeerRadioID = ue;
        app = ofdmMIMOLive(cfg,RememberSettings=false,Visible=opt.Visible);
    case "mu"
        cfg = sdr.ofdm.muFastThreeRadioFullConfig(saved.cfg,DurationSeconds=5);
        cfg.Fast.RuntimeRoot = fullfile(fileparts(profile),'mu_runtime_libusb130');
        cfg.Mode = "pluto";
        app = ofdmMUThreeRadioLive(cfg,Visible=opt.Visible);
end
end
