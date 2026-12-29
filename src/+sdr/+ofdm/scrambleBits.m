function output = scrambleBits(bits)
%SCRAMBLEBITS Additive PRBS15; the same operation restores the input bits.
% Reset per frame: seed 0x4A35, LSB first, feedback polynomial x^15+x^14+1.
% Includes CRC and padding, excludes training and pilots. No RNG is consumed.
arguments
    bits (:,1) logical
end
persistent mask
count = numel(bits);
if isempty(mask) || numel(mask)<count
    mask = false(max(15,count),1);
    % A mixed seed avoids the biased startup of an all-one PRBS15 state.
    mask(1:15) = bitget(uint16(hex2dec('4A35')),1:15)~=0;
    for k = 16:numel(mask)
        mask(k) = xor(mask(k-15),mask(k-14));
    end
end
output = xor(bits,mask(1:count));
end
