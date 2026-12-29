function rsmaFDMAWatch(status,baseline)
%RSMAFDMAWATCH Count only new hardware events after the common start.
assert(status.HardwareOverflowAvailable && status.HardwareUnderflowAvailable, ...
    'sdr:ofdm:FDMAFlags','Hardware monitoring unavailable.');
assert(status.RxOverflowIntervals==baseline(1) && status.TxUnderflowIntervals==baseline(2), ...
    'sdr:ofdm:FDMAContinuity','New RX overflow or TX underflow during FDMA Live.');
end
