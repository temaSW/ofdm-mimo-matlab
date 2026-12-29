function mimoAvailabilityProcess(directory)
%MIMOAVAILABILITYPROCESS Isolated read-only probe; no TX/RX start path.
job = load(fullfile(directory,'availability-job.mat'),'Serial','InitialURI','Mode');
assert(any(string(job.Mode)==["simulation","pluto"]),'sdr:ofdm:AvailabilityMode','Invalid availability mode.');
if string(job.Mode)=="simulation"
    report = struct('Serial',erase(string(job.Serial),"sn:"),'InitialURI',string(job.InitialURI), ...
        'Status',"skipped-simulation",'HardwareTXRXStarted',false);
else
    report = sdr.probeRadioAvailability(job.Serial,job.InitialURI);
end
sdr.ofdm.viewerMailbox("write",fullfile(directory,'availability-result.mat'),report);
end
