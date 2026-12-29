function identity=rsmaFDMABackend(c,nodes)
%RSMAFDMABACKEND Independent E316 deployment constraints, without an RF test.
radios=c.Fast.OwnerRadio;
assert(sdr.ofdm.rsmaFDMAQualifiedIDs([nodes.Devices.RadioID]) ...
    && isequal([radios.OwnerID],["bs" "ue1" "ue2"]) && all([radios.TxGainDb]==0) ...
    && all([radios.RxGainDb]==45) && all([radios.PeakAmplitude]==.4) ...
    && all([radios.RMSAmplitude]==.08) && ismember(c.Fast.TxKernelBuffers,[4 8]) ...
    && ismember([c.MU.DownlinkFrequencyHz c.MU.UplinkFrequencyHz],sdr.ofdm.rsmaFDMACarriers(),'rows') ...
    && c.MU.MaxCSIAgeSeconds>0 && c.MU.MaxCSIAgeSeconds<=.5, ...
    'sdr:ofdm:FDMAProfile','FDMA requires the configured three-owner E316 antenna profile.');
file=fullfile(c.Fast.RuntimeRoot,'fdma-backend.json');
assert(isfile(file),'sdr:ofdm:FDMABackend','Missing FDMA deployment hashes in the selected runtime.');
identity=jsondecode(fileread(file));
% Resolve portable entries beside this manifest. Keep legacy absolute paths
% and all qualification hashes intact for the checks in muFastULConfig.
for k=1:numel(identity.RuntimeDLLs)
    path=identity.RuntimeDLLs(k).Path;
    parts=regexp(path,'^(MinGW64|compiler)/([A-Za-z0-9._+-]+\.dll)$','tokens','once');
    if ~isempty(parts)
        identity.RuntimeDLLs(k).Path=char(fullfile(fileparts(file),parts{1},parts{2}));
    end
end
end
