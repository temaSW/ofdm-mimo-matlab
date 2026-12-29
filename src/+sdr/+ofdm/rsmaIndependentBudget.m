function [cycles,blocks,period] = rsmaIndependentBudget(seconds,continuous)
%RSMAINDEPENDENTBUDGET One bounded session, with no reuse of grant identities.
assert(seconds>=1 && (seconds<=60 || (continuous && seconds<=600)), ...
    'sdr:ofdm:PipelineConfig','Only ContinuousUE supports independent DATA beyond 60 seconds, up to 600.');
period=6*4096/1e6;
% Bit 15 distinguishes the UL report. DATA numbers advance by two.
cycles=min(ceil(seconds/period),2^14);
blocks=6*cycles+4;
end
