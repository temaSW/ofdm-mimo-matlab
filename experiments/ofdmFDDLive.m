function app = ofdmFDDLive(pair,options)
%OFDMFDDLIVE Open the two-radio controller; Start explicitly enables TX/RX.
arguments
    pair (1,1) struct
    options.Visible (1,1) string = "on"
end
app = sdr.ofdm.FDDPair(pair,Visible=options.Visible);
end
