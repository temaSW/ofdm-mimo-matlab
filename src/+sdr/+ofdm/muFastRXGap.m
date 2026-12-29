function missing=muFastRXGap(lastIndex,nextIndex,nativeDrops,accountedDrops,recoveryEnabled)
%MUFASTRXGAP Accept only forward loss confirmed by the native drop counter.
missing=0;
if nextIndex>0 && nextIndex==lastIndex+1, return; end
gap=nextIndex-lastIndex-1;
assert(recoveryEnabled && gap>0 && nativeDrops>=accountedDrops+gap, ...
    'sdr:ofdm:MUFastGap','Unconfirmed RX discontinuity: expected %d, got %d.',lastIndex+1,nextIndex);
missing=gap;
end
