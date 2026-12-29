function cfg = rsmaOFDMConfig()
%RSMAOFDMCONFIG Offline RSMA IQ frame with optional NR LDPC.
cfg=sdr.ofdm.config();
cfg.Name="ofdm_rsma_iq_model";
cfg.IQCalibration=false; cfg.CompensateIQ=false; cfg.TimingBackoff=0;
cfg.NumDataSymbols=16;
base=sdr.ofdm.rsmaConfig();
cfg.RSMA=rmfield(base.RSMA,{'Channel','NumSymbols'});
cfg.RSMA.ModulationOrders=[4 4 4];
cfg.RSMA.NRCodeRates=[]; % Empty: v1. Otherwise [common P1 P2] in units of 1/1024.
cfg.RSMA.PowerFractions=[]; % Empty selects the CSI-SE optimum; explicit is diagnostic.
cfg.RSMA.ChannelTaps=reshape([1 .25+.1j .2-.15j .9],1,2,2);
cfg.RSMA.Sequence=100;
cfg.RSMA.SessionToken=uint32([11 22 33 44]);
cfg.RSMA.NoiseVariance=[1e-4 1e-4]; % Complex AWGN variance before TX scaling.
cfg.RSMA.CFOHz=[350 -450];
cfg.RSMA.DelaySamples=[37 61];
end
