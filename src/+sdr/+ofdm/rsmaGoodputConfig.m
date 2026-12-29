function c=rsmaGoodputConfig(c)
%RSMAGOODPUTCONFIG Opt in to the 32-symbol adaptive NR LDPC mode.
if nargin==0, c=sdr.ofdm.rsmaOFDMConfig(); end
c.NumDataSymbols=32;
c.PayloadScrambling=true;
c.RSMA.PowerFractions=[];
c.RSMA.NRCodeRates=[];
c.RSMA.ModulationOrders=[];
ref=sdr.ofdm.training(c);
c.RSMA.Goodput=struct('TargetBLER',.1,'DataPositions',ref.DataPositions, ...
    'MaxModulationOrder',64, ... % Temporary constellation study. Use 1024 for the full table.
    'MarginDB',[7 7]); % Initial IQ-model margins for common and private, in dB.
sdr.ofdm.rsmaFrameLayout(c);
end
