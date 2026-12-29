function [selected,age]=rsmaSpeedSelect(current,latest,refresh,nowTick,sourceTicks,hz,c)
%RSMASPEEDSELECT Hold W/MCS until the next boundary unless freshness requires a switch.
% Zero means a safe Common-only bootstrap. A pair always comes from one DATA.
selected=current;
reserve=c.Fast.TXLeadSeconds+c.Fast.BlockSamples/c.SampleRateHz;
if selected==0 || refresh || (nowTick-sourceTicks(selected))/hz+reserve>c.MU.MaxCSIAgeSeconds
    selected=max(current,latest);
end
age=NaN;
if selected==0, return; end
age=(nowTick-sourceTicks(selected))/hz+reserve;
assert(isfinite(age) && age>=reserve,'sdr:ofdm:SpeedClock','Invalid CSI source time.');
if age>c.MU.MaxCSIAgeSeconds
    selected=0; age=NaN;
end
end
