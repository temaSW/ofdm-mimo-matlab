function report = probeRadioAvailability(serial,initialURI,options)
%PROBERADIOAVAILABILITY Rediscover identity and read IIO without sample buffers.
% Call only after all local streams stop. Use an isolated host for a hard deadline.
arguments
    serial (1,1) string
    initialURI (1,1) string = ""
    options.ScanFcn (1,1) function_handle = @()sdr.scanNativeUSB(AllowEmpty=true)
    options.ProbeFcn (1,1) function_handle = @probeContext
end
serial = lower(erase(serial,"sn:"));
assert(~isempty(regexp(char(serial),'^[0-9a-f]+$','once')), ...
    'sdr:AvailabilitySerial','Expected a hexadecimal SDR serial.');
clock = tic;
report = struct('SchemaVersion',1,'Serial',serial,'InitialURI',initialURI, ...
    'CurrentURI',"",'URIChanged',false,'CheckedUTC',utcNow(), ...
    'FinishedUTC',"",'ElapsedSeconds',0,'Status',"not-checked", ...
    'USBScanSucceeded',false,'USBFound',NaN,'IIOResponding',NaN, ...
    'IdentityVerified',false,'ScanError',"",'ProbeError',"", ...
    'Context',struct(),'HardwareTXRXStarted',false, ...
    'Observation',"Post-stop observation; does not establish availability at the fault instant.");
try
    radios = options.ScanFcn();
    assert(isstruct(radios) && all(isfield(radios,{'Serial','URI'})), ...
        'sdr:AvailabilityScan','Invalid USB scan report.');
    report.USBScanSucceeded = true;
    matches = find(strcmpi(string({radios.Serial}),serial));
    report.USBFound = ~isempty(matches);
    if isempty(matches)
        report.Status = "usb-not-found";
    elseif numel(matches)>1
        report.Status = "ambiguous-serial";
    else
        report.CurrentURI = string(radios(matches).URI);
        assert(startsWith(report.CurrentURI,"usb:"),'sdr:AvailabilityScan','Expected a USB URI.');
        report.URIChanged = strlength(initialURI)>0 && report.CurrentURI~=initialURI;
        try
            reply = options.ProbeFcn(report.CurrentURI,serial);
            assert(isstruct(reply) && isscalar(reply) && isfield(reply,'Serial'), ...
                'sdr:AvailabilityReply','Invalid IIO probe reply.');
            report.Context = reply;
            report.IIOResponding = true;
            report.IdentityVerified = strcmpi(string(reply.Serial),serial);
            if report.IdentityVerified, report.Status = "available";
            else, report.Status = "identity-mismatch"; end
        catch exception
            report.Status = "iio-unresponsive";
            report.IIOResponding = false;
            report.ProbeError = string(getReport(exception,'extended','hyperlinks','off'));
        end
    end
catch exception
    report.Status = "scan-failed";
    report.USBFound = NaN; report.USBScanSucceeded = false;
    report.ScanError = string(getReport(exception,'extended','hyperlinks','off'));
end
report.ElapsedSeconds = toc(clock); report.FinishedUTC = utcNow();
end

function reply = probeContext(uri,serial)
build = sdr.buildNativeTransport();
previousPath = getenv('PATH');
cleanup = onCleanup(@()setenv('PATH',previousPath));
setenv('PATH',char(strjoin([build.RuntimeDirectories,string(previousPath)],string(pathsep))));
reply = sdr.nativeTransport('probeUSB',char(uri),char(serial));
end

function value = utcNow()
value = string(datetime('now','TimeZone','UTC','Format',"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"));
end
