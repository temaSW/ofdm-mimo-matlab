function bindings=muFastResolveLocalUSB(cfg,radios)
%MUFASTRESOLVELOCALUSB Bind only configured local owners to an existing scan.
% Pure metadata validation; no discovery, IIO context or RF is requested here.
deployment=sdr.ofdm.muFastDeploymentConfig(cfg); nodes=sdr.ofdm.muFastNodes(cfg);
devices=nodes.Devices(ismember([nodes.Devices.OwnerID],deployment.LocalOwners));
bindings=repmat(struct('OwnerID',"",'Serial',"",'URI',""),1,numel(devices));
available=string({radios.Serial}); listing=join(available,', ');
if isempty(available), listing="none"; end
for index=1:numel(devices)
    device=devices(index); serial=erase(device.RadioID,"sn:");
    match=find(strcmpi(available,serial));
    role="BS"; if device.Role=="ue", role="UE"+join(string(device.UEIDs),'+'); end
    assert(isscalar(match),'sdr:ofdm:MURadioIdentity', ...
        ['USB identity mismatch for %s (owner %s, serial %s): expected 1 match, found %d. ' ...
        'Available USB serials: %s. Check Settings / SDR and apply local assignments. ' ...
        'Host mode requires all configured SDR on this PC; remote owners require radio-only mode.'], ...
        role,device.OwnerID,serial,numel(match),listing);
    bindings(index)=struct('OwnerID',device.OwnerID,'Serial',serial,'URI',string(radios(match).URI));
end
end
