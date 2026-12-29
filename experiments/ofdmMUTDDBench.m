function output = ofdmMUTDDBench(cfg)
%OFDMMUTDDBENCH Run the synchronous MU-TDD model without opening any radio.
output = sdr.ofdm.muTDDModel(cfg);
end
