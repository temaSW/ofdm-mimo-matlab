function valid = checkCRC16(codeword)
%CHECKCRC16 Validate a complete message plus CRC-16/XMODEM checksum.
valid = false;
if numel(codeword)<16 || any(codeword(:)~=0 & codeword(:)~=1)
    return;
end
if numel(codeword)==16
    % crcDetect requires a nonempty message; empty-body CRC is all zeros.
    valid = ~any(codeword(:));
    return;
end
persistent config
if isempty(config)
    config = crcConfig(Polynomial=[16 12 5 0],InitialConditions=0, ...
        DirectMethod=false,ReflectInputBytes=false,ReflectChecksums=false, ...
        FinalXOR=0,ChecksumsPerFrame=1);
end
[~,errorDetected] = crcDetect(logical(codeword(:)),config);
valid = ~errorDetected;
end
