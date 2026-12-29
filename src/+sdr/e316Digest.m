function value = e316Digest(bytes)
%E316DIGEST Match a registered radio or a release artifact by SHA-256.
algorithm = System.Security.Cryptography.SHA256.Create();
cleanup = onCleanup(@()algorithm.Dispose());
digest = uint8(algorithm.ComputeHash(uint8(bytes(:).')));
value = lower(reshape(dec2hex(digest,2).',1,[]));
end
