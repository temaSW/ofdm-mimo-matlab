function control=rsmaULControl(control,c)
%RSMAULCONTROL Select the experimental feedback waveform by DATA sequence.
% Absolute sequence keeps both ends aligned even after missed reports.
if isfield(c.Fast,'ULWaveformSchedule')
    order=c.Fast.ULWaveformSchedule;
    k=1+mod(floor(double(c.RSMA.Sequence)/2),numel(order));
    mode=order(k);
    assert(ismember(mode,1:4) && control.ModulationOrder==2,'Invalid UL waveform.');
    control.ULWaveform=mode;
end
end
