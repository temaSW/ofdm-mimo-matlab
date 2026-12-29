function [bits,valid]=muSoundingGrant(cfg,bits,mode)
%MUSOUNDINGGRANT Optional protected kind tag in the existing control padding.
% Version0 preserves saved 77-bit grants. Version1 uses 101 bits, no extra symbols.
version=0;
if isfield(cfg,'Fast') && isfield(cfg.Fast,'GrantTagVersion'), version=cfg.Fast.GrantTagVersion; end
validateattributes(version,{'double'},{'scalar','integer','>=',0,'<=',1});
assert(any(string(mode)==["encode","validate"]),'sdr:ofdm:MUGrantTag','Unknown grant operation.');
valid=true;
if version==0, return; end
marker=logical(bitget(uint8(211),8:-1:1)).';
if string(mode)=="encode"
    assert(numel(bits)==77,'sdr:ofdm:MUGrantTag','Tagged grants require the addressed control header.');
    body=[bits(:);marker]; bits=[body;sdr.ofdm.crc16(body)];
else
    valid=numel(bits)>=101 && isequal(logical(bits(78:85)),marker) ...
        && sdr.ofdm.checkCRC16(bits(1:101));
end
end
