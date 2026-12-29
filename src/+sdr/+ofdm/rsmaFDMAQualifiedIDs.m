function ok=rsmaFDMAQualifiedIDs(ids)
%RSMAFDMAQUALIFIEDIDS Match the qualified RF devices in BS, UE1, UE2 order.
% Keep this restriction independent of the simulation and user profile.
ok=false;
if ~isstring(ids) || ~isequal(size(ids),[1 3]) || any(ismissing(ids)), return; end
for id=ids
    if isempty(regexp(char(id),'^sn:[0-9a-f]{16}$','once')), return; end
end
algorithm=System.Security.Cryptography.SHA256.Create();
cleanup=onCleanup(@()algorithm.Dispose());
digest=uint8(algorithm.ComputeHash(uint8(char(join(ids,"|")))));
ok=strcmpi(reshape(dec2hex(digest,2).',1,[]), ...
    '29d28b048bc77bddf1a8d02a20e7e7badb219e2cf53b31b04124153ff3767d6e');
end
