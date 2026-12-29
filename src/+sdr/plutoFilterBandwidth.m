function applied = plutoFilterBandwidth(radio,options)
%PLUTOFILTERBANDWIDTH Set/read RF bandwidth while no SDR object owns USB.
% Used before initialization and after release of an authorized burst capture.
% Does not start I/O, replace FIR coefficients, or change gain/LO/sample rate.
arguments
    radio (1,1) struct
    options.Apply (1,1) logical = true
    options.CheckSampleRate (1,1) logical = true
end
plan = sdr.plutoRatePlan(radio);
serial = string(radio.RadioID);
assert(~isempty(regexp(serial,'^sn:[0-9a-fA-F]+$','once')), ...
    'sdr:PlutoFilterSerial','Explicit burst RF bandwidth requires a Pluto serial RadioID.');
serial = extractAfter(serial,3);
paths = sdr.nativeIIOPaths();
folder = paths.DLLDirectory;
attr = string(fullfile(folder,'iio_attr.exe'));
info = string(fullfile(folder,'iio_info.exe'));
assert(isfile(attr) && isfile(info),'sdr:PlutoFilterTools','Bundled libiio tools are unavailable.');
quote = string(char(34));
assert(~any(contains([attr,info],[quote,string(newline),string(char(13))])), ...
    'sdr:PlutoFilterTools','Invalid libiio tool path.');
[~,listing] = system(char(quote+info+quote+" -S usb"));
lines = splitlines(string(listing));
lines = lines(contains(lines,"serial="+serial+" "));
uris = regexp(strjoin(lines,newline),'\[(usb:[0-9.]+)\]','tokens');
assert(isscalar(uris),'sdr:PlutoFilterSerial','Expected exactly one USB Pluto matching the explicit serial.');
uri = string(uris{1}{1});
actualSerial = strtrim(erase(invoke("-C hw_serial"),"hw_serial:"));
assert(actualSerial==serial,'sdr:PlutoFilterSerial','USB context serial mismatch.');
if options.Apply
    for direction = ["-i","-o"]
        invoke(direction+" -c ad9361-phy voltage0 rf_bandwidth "+compose('%.0f',plan.RFBandwidthHz));
    end
end
applied = struct('URI',uri,'Serial',serial,'RFBandwidthHz',plan.RFBandwidthHz);
directions = ["-i","-o"]; names = ["Rx","Tx"];
for k = 1:2
    prefix = directions(k)+" -c ad9361-phy voltage0 ";
    bandwidth = number(prefix+"rf_bandwidth");
    rate = number(prefix+"sampling_frequency");
    fir = number(prefix+"filter_fir_en");
    assert(bandwidth==plan.RFBandwidthHz && ...
        (~options.CheckSampleRate || rate==plan.HardwareSampleRateHz), ...
        'sdr:PlutoFilterReadback','RF bandwidth or sample rate does not match the requested burst profile.');
    applied.("Applied"+names(k)+"BandwidthHz") = bandwidth;
    applied.("Applied"+names(k)+"SampleRateHz") = rate;
    applied.("Applied"+names(k)+"FIREnabled") = logical(fir);
end
    function output = invoke(args)
        command = quote+attr+quote+" -u "+quote+uri+quote+" "+args;
        [code,output] = system(char(command));
        assert(code==0,'sdr:PlutoFilterAttribute','libiio attribute command failed: %s',output);
        output = string(output);
    end
    function value = number(args)
        value = str2double(strtrim(invoke(args)));
        assert(isscalar(value) && isfinite(value),'sdr:PlutoFilterReadback','Invalid libiio numeric readback.');
    end
end
