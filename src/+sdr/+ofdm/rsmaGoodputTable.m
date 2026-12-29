function t=rsmaGoodputTable(goodput)
%RSMAGOODPUTTABLE Keep the calibration length separate from the DATA length.
% Older DATA 256 recordings used the DATA 32 curves with long payloads.
t=sdr.ofdm.rsmaMCS32();
symbols=32; t.BLERSymbols=32;
if isfield(goodput,'DataSymbols'), symbols=goodput.DataSymbols; end
if isfield(goodput,'BLERSymbols'), t.BLERSymbols=goodput.BLERSymbols; end
assert(isequal(symbols,32) || isequal(symbols,256), ...
    'sdr:ofdm:RSMAAdaptive','Unsupported adaptive DATA length.');
assert(isequal(t.BLERSymbols,32) || (isequal(symbols,256) && isequal(t.BLERSymbols,256)), ...
    'sdr:ofdm:RSMACalibration','Expected DATA 32 curves or DATA 256 curves on a long frame.');
if symbols==256
    t.UsefulBits=8*floor(48*symbols*log2(t.M).*t.R/8)-146;
end
if t.BLERSymbols==256
    t.SNRdB=sdr.ofdm.rsmaBLER256();
end
end
