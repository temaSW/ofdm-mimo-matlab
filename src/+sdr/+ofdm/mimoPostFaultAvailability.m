function output = mimoPostFaultAvailability(output,checkFcn)
%MIMOPOSTFAULTAVAILABILITY Keep post-stop availability separate from first fault.
arguments
    output (1,1) struct
    checkFcn (1,1) function_handle
end
for name = ["Sender","Receiver"]
    if ~isfield(output,name) || isempty(fieldnames(output.(name).IO)), continue; end
    io = output.(name).IO;
    serial = string(output.Config.Radio.RadioID);
    if name=="Receiver", serial = string(output.Config.PeerRadioID); end
    initialURI = "";
    if isfield(io,'NativeStats') && isfield(io.NativeStats,'URI'), initialURI = string(io.NativeStats.URI); end
    report = struct('SchemaVersion',1,'Serial',erase(serial,"sn:"), ...
        'InitialURI',initialURI,'CurrentURI',"",'Status',"not-checked", ...
        'USBFound',NaN,'IIOResponding',NaN,'Error',"",'HardwareTXRXStarted',false);
    if strlength(string(output.Error))==0
        report.Status = "not-requested";
    elseif string(output.Config.Mode)=="simulation"
        report.Status = "skipped-simulation";
    elseif isfield(output.Config,'FaultDiagnostics') && ~output.Config.FaultDiagnostics.Enabled
        report.Status = "skipped-disabled";
    elseif ~output.metrics.AllStopped
        report.Status = "skipped-not-stopped";
    else
        try
            report = checkFcn(serial,initialURI,name);
            assert(isstruct(report) && isscalar(report) && isfield(report,'Status') ...
                && isfield(report,'Serial') && strcmpi(erase(string(report.Serial),"sn:"),erase(serial,"sn:")), ...
                'sdr:ofdm:AvailabilityIdentity','Invalid availability report identity.');
        catch exception
            report = struct('SchemaVersion',1,'Serial',erase(serial,"sn:"), ...
                'InitialURI',initialURI,'CurrentURI',"",'Status',"check-failed", ...
                'USBFound',NaN,'IIOResponding',NaN,'Error', ...
                string(getReport(exception,'extended','hyperlinks','off')),'HardwareTXRXStarted',false);
        end
    end
    output.(name).IO.AvailabilityDiagnostics = report;
end
end
