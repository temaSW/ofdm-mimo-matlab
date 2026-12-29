function muFastValidateGUIConfig(cfg)
%MUFASTVALIDATEGUICONFIG Validate a complete draft without build, USB or RF.
sdr.ofdm.muFastLimits(cfg); sdr.ofdm.muFastDeploymentConfig(cfg);
local=cfg; local.Mode="simulation"; local.Fast.UseNativeMock=true;
sdr.ofdm.muFastOwnerProfiles(local);
assert(cfg.SampleRateHz==1e6 && cfg.Nfft==64,'sdr:ofdm:MUSettings','Current MU PHY requires FFT64/Fs1MHz.');
validateattributes(cfg.NumDataSymbols,{'double'},{'scalar','finite','integer','>=',4,'<=',64});
validateattributes(cfg.MU.DownlinkFrequencyHz,{'double'},{'scalar','finite','>=',70e6,'<=',6e9});
validateattributes(cfg.MU.UplinkFrequencyHz,{'double'},{'scalar','finite','>=',70e6,'<=',6e9});
assert(cfg.MU.DownlinkFrequencyHz~=cfg.MU.UplinkFrequencyHz,'sdr:ofdm:MUSettings','FDD frequencies must differ.');
validateattributes(cfg.MU.MaxCSIAgeSeconds,{'double'},{'scalar','real','positive','nonnan'});
ref=sdr.ofdm.training(cfg); control=sdr.ofdm.controlConfig(cfg);
control.NumDataSymbols=max(control.NumDataSymbols,ceil(253/numel(ref.DataBins)));
header=sdr.ofdm.training(control);
assert(header.FrameLength+(cfg.NumDataSymbols+8)*ref.SymbolLength+cfg.GuardSamples<=8192, ...
    'sdr:ofdm:MUSettings','DATA exceeds the bounded native frame capacity.');
end
