function app=ofdmMUThreeRadioLive(cfg,options)
%OFDMMUTHREERADIOLIVE Open full independent-UE MU/ACM without radio I/O.
arguments
    cfg (1,1) struct = struct()
    options.Visible (1,1) string {mustBeMember(options.Visible,["on","off"])} = "on"
    options.FrameRate (1,1) double {mustBePositive,mustBeFinite} = 1
    options.Precoder (1,1) string {mustBeMember(options.Precoder,["","zf","rzf"])} = ""
    options.RZFAlpha (1,1) double {mustBeFinite,mustBeNonnegative} = .001
    options.LocalOwners (1,:) string = strings(1,0)
    options.ActiveUsers (1,:) logical = false(1,0)
end
if isempty(fieldnames(cfg))
    cfg=sdr.ofdm.muFastThreeRadioFullConfig();
end
if strlength(options.Precoder)>0
    cfg.MU.Precoder=options.Precoder;
    if options.Precoder=="rzf"
        cfg.MU.Alpha=options.RZFAlpha;
        cfg.MU.AlphaMode="relative";
    end
end
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent",'sdr:ofdm:MUThreeRadioProfile', ...
    'Two physical UE owners are required.');
cfg=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=cfg.Fast.MaxSeconds, ...
    CycleIntervalSeconds=cfg.Fast.CycleStartIntervalSeconds);
assert(isempty(options.ActiveUsers) || numel(options.ActiveUsers)==2, ...
    'sdr:ofdm:MUDeployment','ActiveUsers requires two logical values.');
deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
active=options.ActiveUsers;
if isempty(active), active=deployment.ActiveUsers; end
if ~isempty(options.LocalOwners) || ~isequal(active,deployment.ActiveUsers)
    local=options.LocalOwners;
    if isempty(local), local=[nodes.BSOwnerID nodes.UEs(active).OwnerID]; end
    cfg=sdr.ofdm.muFastRadioConfig(cfg,LocalOwners=local,ActiveUsers=active);
end
app=ofdmMUFastLive(cfg,Visible=options.Visible,FrameRate=options.FrameRate,SaveResults=true);
app.Figure.Name='MU-MIMO: BS + 2 physical UE';
if cfg.MU.AdaptMCS && isfield(cfg.Adaptive,'CRCOuterLoopEnabled') ...
        && cfg.Adaptive.CRCOuterLoopEnabled
    app.Figure.Name='MU-MIMO: 3 SDR, ACM + CRC OL';
end
deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
if deployment.Transport=="radio"
    app.Figure.Name=char("MU-MIMO: локально "+join(deployment.LocalOwners,', '));
end
end
