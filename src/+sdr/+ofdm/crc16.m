function remainder = crc16(bits)
%CRC16 CRC-16/XMODEM checksum using Communications Toolbox.
% MSB-first polynomial 0x1021, initial state zero, no reflection/final XOR.
bits = logical(bits(:));
if isempty(bits)
    % crcGenerate returns an empty codeword for an empty message.
    remainder = false(16,1);
    return;
end
persistent config
if isempty(config)
    config = crcConfig(Polynomial=[16 12 5 0],InitialConditions=0, ...
        DirectMethod=false,ReflectInputBytes=false,ReflectChecksums=false, ...
        FinalXOR=0,ChecksumsPerFrame=1);
end
codeword = crcGenerate(bits,config);
remainder = codeword(end-15:end);
end
