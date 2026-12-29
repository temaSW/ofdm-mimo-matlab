function profiles = rsmaRadioProfiles(cfg)
%RSMARADIOPROFILES Pure construction of one BS TX and two UE RX-only profiles.
assert(~isfield(cfg.RSMA,'NRCodeRates') || isempty(cfg.RSMA.NRCodeRates), ...
    'sdr:ofdm:RSMANROffline','NR LDPC is unavailable in the separate DL-only runner.');
assert(cfg.SampleRateHz==1e6 && cfg.Nfft==64 && string(cfg.Radio.Connection)=="antennas" ...
    && cfg.Radio.RMSAmplitude<=.08 && cfg.Radio.PeakAmplitude<=.4 ...
    && string(cfg.Radio.RxGainSource)=="Manual", ...
    'sdr:ofdm:RSMARadioConfig','Use the explicit FFT64/1MHz manual antenna profile.');
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent",'sdr:ofdm:RSMARadioConfig','Two physical UE required.');
ids=[nodes.BSOwnerID nodes.UEs.OwnerID];
assert(numel(unique(ids))==3,'sdr:ofdm:RSMAIdentity','Three distinct radio owners required.');
base=sdr.ofdm.mimoConfig(); base.Radio=cfg.Radio; base.FeedbackRadio=cfg.Radio;
prototype=sdr.ofdm.mimoNativeConfig(base,MaxSeconds=cfg.RSMA.Radio.CaptureSeconds, ...
    RxCapacity=64,TxCapacity=4);
fir=sdr.plutoFIR(4); prototype.FIRFactor=4; prototype.FIRConfig=fir.Config;
prototype.Mock=double(string(cfg.Mode)=="simulation");
prototype.RxChannels=1; prototype.RxGainDb=cfg.Radio.RxGainDb;
prototype.RxRFPorts={'A_BALANCED'}; prototype.RxKernelBuffers=16;
prototype.TxKernelBuffers=4;
prototype.TxFrequencyHz=cfg.MU.DownlinkFrequencyHz;
prototype.RxFrequencyHz=cfg.MU.DownlinkFrequencyHz;
profiles=repmat(prototype,1,3);
for index=1:3
    device=nodes.Devices([nodes.Devices.OwnerID]==ids(index));
    entry=cfg.Fast.OwnerRadio([cfg.Fast.OwnerRadio.OwnerID]==ids(index));
    assert(isscalar(entry) && isscalar(device),'sdr:ofdm:RSMAIdentity','Missing exact owner profile.');
    validateattributes(entry.TxGainDb,{'double'},{'real','finite','>=',-40,'<=',0});
    validateattributes(entry.RxGainDb,{'double'},{'real','finite','>=',0,'<=',45});
    profiles(index).Serial=char(erase(device.RadioID,"sn:"));
    profiles(index).TxGainDb=entry.TxGainDb;
    profiles(index).PeakAmplitude=repmat(entry.PeakAmplitude,1,numel(entry.TxGainDb));
    profiles(index).RxGainDb=entry.RxGainDb(1);
    if index==1
        profiles(index).Direction='tx';
        assert(isequal(entry.TxGainDb,cfg.Radio.TxGainDb+[0 0]) ...
            && entry.RMSAmplitude==cfg.Radio.RMSAmplitude ...
            && entry.PeakAmplitude==cfg.Radio.PeakAmplitude, ...
            'sdr:ofdm:RSMARadioConfig','BS waveform and owner RF levels must agree.');
    else
        profiles(index).Direction='rx'; profiles(index).TxChannels=1;
        profiles(index).TxRFPorts={'A'};
    end
end
assert(numel(unique(string({profiles.Serial})))==3,'sdr:ofdm:RSMAIdentity','Distinct serials required.');
end
