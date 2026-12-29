function valid=rsmaPayloadIdentity(bits,source,p)
valid=unpack(bits(1:16))==p.Sequence && unpack(bits(17:18))==source-1 ...
    && isequal(uint32(unpack(reshape(bits(19:146),32,4))),p.SessionToken);
end

function values=unpack(bits)
values=(2.^((size(bits,1)-1):-1:0))*double(bits);
end
