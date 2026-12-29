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
if profile==""
    ids = string(sdr.e316Radios(char(mode)));
    bs = ids(1);
    ue = ids(2);
    if mode=="rsma" || mode=="mu"
        assert(sdr.ofdm.rsmaFDMAQualifiedIDs(ids),'sdr:LabRadios','Unexpected E316 roles.');
        base = sdr.ofdm.muFastThreeRadioConfig();
        base.Mode = "pluto";
        base.Radio.RadioID = bs;
        base.PeerRadioID = ue;
        for k = 1:3, base.Fast.Nodes.Devices(k).RadioID = ids(k); end
    end
    parent = getenv('LOCALAPPDATA');
    assert(~isempty(parent),'sdr:LabProfile','LOCALAPPDATA is unavailable.');
    folder = string(sdr.e316Runtime(fullfile(parent,'ofdm-mimo-matlab')));
else
    % Explicit and previously installed profiles keep their original RF policy.
    assert(isfile(profile),'sdr:LabProfile','Stand profile not found.');
    [ok,info] = fileattrib(profile);
    assert(ok && isscalar(info) && ~info.directory,'sdr:LabProfile','Cannot resolve the stand profile.');
    folder = string(fileparts(info.Name));
    saved = load(info.Name,'cfg');
    assert(isfield(saved,'cfg'),'sdr:LabProfile','Expected a MAT file with a stand cfg.');
    base = saved.cfg;
    nodes = sdr.ofdm.muFastNodes(base);
    assert(nodes.Topology=="independent" && base.Radio.Connection=="antennas" ...
        && ~base.Fast.UseNativeMock,'sdr:LabProfile','Expected the E316 antenna profile.');
    owners = [nodes.Devices.OwnerID];
    bs = nodes.Devices(owners==nodes.BSOwnerID).RadioID;
    ue = nodes.Devices(owners==nodes.UEs(1).OwnerID).RadioID;
end
sdr.installE316Modules(folder);

switch mode
    case "rsma"
        stand = struct('cfg',base,'Root',folder);
        app = ofdmRSMAFDMALive(ContinuousUE=true,RadioProfile=stand, ...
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
        cfg = sdr.ofdm.muFastThreeRadioFullConfig(base,DurationSeconds=5);
        cfg.Fast.RuntimeRoot = fullfile(folder,'mu_runtime_libusb130');
        cfg.Mode = "pluto";
        app = ofdmMUThreeRadioLive(cfg,Visible=opt.Visible);
end
end
