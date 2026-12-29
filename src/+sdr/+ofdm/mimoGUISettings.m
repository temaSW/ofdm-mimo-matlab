function [cfg,report] = mimoGUISettings(action,cfg,options)
%MIMOGUISETTINGS Read/write a whitelisted local GUI profile without radio I/O.
arguments
    action (1,1) string {mustBeMember(action,["load","save","path"])}
    cfg (1,1) struct
    options.File (1,1) string = ""
end
path = options.File;
if strlength(path)==0, path = string(fullfile(prefdir,'SDR','mimo-gui-settings.json')); end
if ~startsWith(path,filesep) && isempty(regexp(char(path),'^[A-Za-z]:[\\/]','once'))
    path = string(fullfile(pwd,path));
end
report = struct('Path',path,'Loaded',false,'Saved',false,'Problem',false,'Message',"");
if action=="path", return; end
try
    if action=="load"
        if ~isfile(path), return; end
        file = dir(path);
        assert(file.bytes<=262144,'sdr:ofdm:MIMOPreferences','Profile exceeds the 256 KiB limit.');
        document = jsondecode(fileread(path));
        assert(isstruct(document) && isscalar(document) ...
            && isfield(document,'SchemaVersion') && isequal(document.SchemaVersion,1) ...
            && isfield(document,'Settings') && isstruct(document.Settings) ...
            && isscalar(document.Settings),'sdr:ofdm:MIMOPreferences','Unsupported settings schema.');
        restored = merge(cfg,document.Settings);
        sdr.ofdm.validateMIMORealtimeConfig(restored);
        cfg = restored; report.Loaded = true;
        report.Message = "Настройки восстановлены: "+path;
    else
        assert(~isfolder(path),'sdr:ofdm:MIMOPreferences','SettingsFile names a directory, not a JSON file.');
        sdr.ofdm.validateMIMORealtimeConfig(cfg);
        settings = capture(cfg);
        % Validate the exact serializable representation as well as the input.
        check = merge(sdr.ofdm.mimoRealtimeConfig(),settings);
        sdr.ofdm.validateMIMORealtimeConfig(check);
        document = struct('SchemaVersion',1,'SavedUTC', ...
            string(datetime('now','TimeZone','UTC')),'Settings',settings);
        folder = fileparts(path);
        if strlength(folder)==0, folder = string(pwd); end
        if ~isfolder(folder), mkdir(folder); end
        temporary = string(tempname(folder))+".json";
        cleanup = onCleanup(@()removeTemporary(temporary));
        fid = fopen(temporary,'w','n','UTF-8');
        assert(fid>=0,'sdr:ofdm:MIMOPreferences','Cannot open temporary profile.');
        closeFile = onCleanup(@()fclose(fid));
        count = fprintf(fid,'%s',jsonencode(document,PrettyPrint=true));
        assert(count>0,'sdr:ofdm:MIMOPreferences','Cannot write profile.');
        clear closeFile;
        if ispc && isfile(path)
            System.IO.File.Replace(char(temporary),char(path),[]);
        else
            [ok,message] = movefile(temporary,path,'f');
            assert(ok,'sdr:ofdm:MIMOPreferences','Profile rename failed: %s',message);
        end
        report.Saved = true; report.Message = "Настройки сохранены: "+path;
    end
catch exception
    report.Problem = true;
    if action=="load"
        report.Message = "Сохранённые настройки не загружены; используются исходные значения. "+string(exception.message);
    else
        report.Message = "Настройки не сохранены. "+string(exception.message);
    end
end
end

function value = capture(cfg)
roots = rootFields(); value = pick(cfg,roots);
[data,feedback] = sdr.ofdm.mimoRealtimeProfiles(cfg);
value.Radio = pick(data,["RadioID",radioFields()]);
value.FeedbackRadio = pick(feedback,radioFields());
value.MIMO = pick(cfg.MIMO,["InitialMCS","AdaptMCS"]);
value.Adaptive = pick(cfg.Adaptive,["SNRSmoothingSeconds","ThresholdsSNRdB","HysteresisDb"]);
if isfield(cfg,'FaultDiagnostics')
    value.FaultDiagnostics = pick(cfg.FaultDiagnostics,["Enabled","RXRingBlocks","MaxIQBytes"]);
end
if ~isfield(value,'StreamNode'), value.StreamNode = "pair"; end
end

function cfg = merge(cfg,value)
cfg = overlay(cfg,value,rootFields());
radioKeys = radioFields(); dataKeys = ["RadioID",radioKeys];
for name = ["Radio","FeedbackRadio"]
    if ~isfield(value,name), continue; end
    assert(isstruct(value.(name)) && isscalar(value.(name)), ...
        'sdr:ofdm:MIMOPreferences','Invalid radio profile.');
    if name=="Radio", fields = dataKeys; else, fields = radioKeys; end
    if ~isfield(cfg,name), [~,cfg.FeedbackRadio] = sdr.ofdm.mimoRealtimeProfiles(cfg); end
    cfg.(name) = overlay(cfg.(name),value.(name),fields);
end
for name = ["MIMO","Adaptive","FaultDiagnostics"]
    if ~isfield(value,name), continue; end
    assert(isstruct(value.(name)) && isscalar(value.(name)), ...
        'sdr:ofdm:MIMOPreferences','Invalid settings group.');
    if name=="MIMO"
        fields = ["InitialMCS","AdaptMCS"];
    elseif name=="Adaptive"
        fields = ["SNRSmoothingSeconds","ThresholdsSNRdB","HysteresisDb"];
    else
        fields = ["Enabled","RXRingBlocks","MaxIQBytes"];
    end
    cfg.(name) = overlay(cfg.(name),value.(name),fields);
end
for name = ["Mode","PeerRadioID","StreamNode"]
    cfg.(name) = string(cfg.(name));
end
for group = ["Radio","FeedbackRadio"]
    for name = ["CenterFrequencyHz","TxGainDb","RxGainDb","RMSAmplitude","PeakAmplitude"]
        assert(isnumeric(cfg.(group).(name)) && isscalar(cfg.(group).(name)), ...
            'sdr:ofdm:MIMOPreferences','Radio values must be numeric scalars.');
    end
    for name = ["Connection","RxGainSource"]
        cfg.(group).(name) = string(cfg.(group).(name));
    end
end
cfg.Radio.RadioID = string(cfg.Radio.RadioID);
cfg.ActiveCarriers = cfg.ActiveCarriers(:); cfg.PilotCarriers = cfg.PilotCarriers(:);
cfg.Adaptive.ThresholdsSNRdB = reshape(cfg.Adaptive.ThresholdsSNRdB,1,[]);
assert(islogical(cfg.MIMO.AdaptMCS) && isscalar(cfg.MIMO.AdaptMCS), ...
    'sdr:ofdm:MIMOPreferences','AdaptMCS must be logical.');
assert(islogical(cfg.FaultDiagnostics.Enabled) && isscalar(cfg.FaultDiagnostics.Enabled), ...
    'sdr:ofdm:MIMOPreferences','Fault capture setting must be logical.');
entries = sdr.ofdm.mcsTable();
validateattributes(cfg.MIMO.InitialMCS,{'double'},{'scalar','integer','>=',0,'<=',5});
cfg.ModulationOrder = entries.Order(cfg.MIMO.InitialMCS+1);
cfg.StreamMockAir = cfg.StreamNode=="pair";
cfg.Testbed.Connection = cfg.Radio.Connection;
end

function fields = rootFields()
fields = ["Mode","PeerRadioID","StreamNode","StreamSeconds", ...
    "StreamDataIntervalSeconds","StreamTailSeconds","Seed","Nfft","CyclicPrefix", ...
    "NumDataSymbols","ActiveCarriers","PilotCarriers","ShortPeriod","ShortRepeats", ...
    "LongPrefix","GuardSamples","TimingBackoff","DeviceAddress","PeerAddress"];
end
function fields = radioFields()
fields = ["CenterFrequencyHz","Connection","TxGainDb","RxGainDb", ...
    "RxGainSource","RMSAmplitude","PeakAmplitude"];
end
function result = pick(source,fields)
result = struct();
for name = fields
    if isfield(source,name)
        value = source.(name);
        assert((isnumeric(value) && isreal(value)) || islogical(value) || ...
            ischar(value) || isstring(value),'sdr:ofdm:MIMOPreferences','Only plain settings are saved.');
        result.(name) = value;
    end
end
end
function target = overlay(target,source,fields)
for name = fields
    if isfield(source,name), target.(name) = source.(name); end
end
end
function removeTemporary(path)
if isfile(path), delete(path); end
end
