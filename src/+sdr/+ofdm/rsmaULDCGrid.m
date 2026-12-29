function [ref,cfg,channel]=rsmaULDCGrid(ref,cfg,channel)
%RSMAULDCGRID Simulation only. Keep the LTF and replace DATA tone -24 by DC.
assert(cfg.Mode=="simulation" && cfg.Nfft==64 && ~ref.HasIQTraining && ...
    isequal(cfg.ActiveCarriers,[-26:-1 1:26]') && ~ismember(-24,cfg.PilotCarriers) ...
    && ismember(cfg.ULWaveform,[3 4]));
old=cfg.ActiveCarriers;
if nargin==3
    % Interpolate across DC after removing the known FFT backoff phase ramp.
    h=channel(abs(old)==1).*exp(2j*pi*[-1;1]*cfg.TimingBackoff/cfg.Nfft);
    channel(old==-24)=mean(h);
end
old(old==-24)=0;
[cfg.ActiveCarriers,order]=sort(old);
if nargin==3, channel=channel(order); end
ref.ActiveBins=cfg.ActiveCarriers+33;
ref.DataCarriers=setdiff(cfg.ActiveCarriers,cfg.PilotCarriers);
ref.DataBins=ref.DataCarriers+33;
[~,ref.DataPositions]=ismember(ref.DataCarriers,cfg.ActiveCarriers);
[~,ref.PilotPositions]=ismember(cfg.PilotCarriers,cfg.ActiveCarriers);
end
