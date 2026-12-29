function factor = plutoHostFactor(radio)
%PLUTOHOSTFACTOR Rate conversion performed on the host, without SDR access.
factor = 1;
if isfield(radio,'OversamplingFactor'), factor = radio.OversamplingFactor; end
if isfield(radio,'RateConversion') && string(radio.RateConversion)=="pluto"
    factor = 1;
end
end
