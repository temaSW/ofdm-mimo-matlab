function share=rsmaCommonShares(bits,balanced)
%RSMACOMMONSHARES Decode the boundary between the two Common prefixes.
% Inputs are useful bits per [Common Private1 Private2], one row per DATA.
half=bits(:,1)/2;
share=[half half];
if ~balanced, return; end
% v10 equalizes total message sizes when only one Private is present.
% Both UEs can reconstruct the shift from the CRC-checked header alone.
one=xor(bits(:,2)>0,bits(:,3)>0);
shift=one.*sign(bits(:,3)-bits(:,2)).*min(half,sum(bits(:,2:3),2)/2);
share=share+[shift -shift];
end
