function output=muFastDeploymentBench(cfg,workers,stopFile)
%MUFASTDEPLOYMENTBENCH Run only local owners; never wait for a remote host.
if nargin<2, workers={}; end
if nargin<3, stopFile=""; end
settings=sdr.ofdm.muFastDeploymentConfig(cfg);
assert(settings.Transport=="radio",'sdr:ofdm:MUDeployment','Radio deployment required.');
nodes=sdr.ofdm.muFastNodes(cfg);
[~,ownerOrder]=ismember(settings.LocalOwners,[nodes.Devices.OwnerID]);
owners=nodes.Devices(ownerOrder);
if cfg.Mode=="pluto" && any([owners.Role]=="bs")
    nonce=erase(string(char(java.util.UUID.randomUUID())),"-");
    cfg.Fast.SessionToken=uint32(hex2dec(reshape(char(nonce),8,4).')).';
end
output=struct('Error',"",'BS',struct(),'UEs',{{struct(),struct()}}, ...
    'LocalOwners',settings.LocalOwners,'WorkerRun',{{}},'metrics',struct());
output.SessionToken=cfg.Fast.SessionToken; output.USBScanCount=0;
if cfg.Mode=="simulation" && ~cfg.Fast.UseNativeMock
    output=runModel(output); return;
end
% Qualification is checked before any job can open native I/O.
sdr.ofdm.muFastOwnerProfiles(cfg);
ownWorkers=isempty(workers);
if ownWorkers
    workers=cell(1,3);
    for index=1:3, workers{index}=sdr.ofdm.SessionProcess('mufastnode',index); end
end
assert(iscell(workers) && numel(workers)==3,'sdr:ofdm:MUDeployment','Three owner-bound worker slots required.');
root=string(tempname); mkdir(root); jobs=strings(1,numel(owners)); selected=cell(size(jobs));
resources=containers.Map({'Root','Jobs','Selected','Workers','Owned','Failed'}, ...
    {root,jobs,selected,workers,ownWorkers,false});
cleanup=onCleanup(@()disposeResources(resources));
try
    usbBindings=struct('OwnerID',{},'Serial',{},'URI',{});
    if cfg.Mode=="pluto"
        % libiio discovery may claim USB interfaces temporarily. Scan once,
        % before any local native owner opens them, rather than in every child.
        output.USBInventory=sdr.scanNativeUSB(); output.USBScanCount=1;
        usbBindings=sdr.ofdm.muFastResolveLocalUSB(cfg,output.USBInventory);
    end
    for index=1:numel(owners)
        owner=owners(index); slot=1;
        if owner.Role=="ue", slot=owner.UEIDs+1; end
        selected{index}=workers{slot};
        assert(isa(selected{index},'sdr.ofdm.SessionProcess') ...
            && selected{index}.marker('host-done')==string(sprintf('host-done-mufastnode-%d.mat',slot)), ...
            'sdr:ofdm:MUDeployment','Use a distinct owner-bound mufastnode worker for each local slot.');
        jobs(index)=fullfile(root,"node"+slot); mkdir(jobs(index));
        resources('Jobs')=jobs; resources('Selected')=selected;
        OwnerID=owner.OwnerID; StopFile=stopFile;
        USBBinding=struct();
        if cfg.Mode=="pluto", USBBinding=usbBindings([usbBindings.OwnerID]==OwnerID); end
        % This barrier belongs only to this PC, never to remote peers.
        LocalStart=struct('Root',root,'Enabled',any([owners.Role]=="bs") && any([owners.Role]=="ue"), ...
            'UEIDs',[owners([owners.Role]=="ue").UEIDs]);
        save(fullfile(jobs(index),'config.mat'),'cfg','OwnerID','StopFile','LocalStart','USBBinding','-v7');
        selected{index}.submit(jobs(index),@requestStop);
    end
    clock=tic; collected=false(size(jobs));
    while ~all(collected)
        if isfile(stopFile), requestStop(); end
        if all(isfile(fullfile(jobs,'prepared'))) && ~isfile(fullfile(root,'native-go'))
            fid=fopen(fullfile(root,'native-go'),'w');
            assert(fid>=0,'sdr:ofdm:MULocalStart','Cannot release local startup barrier.'); fclose(fid);
        end
        assert(toc(clock)<cfg.Fast.MaxSeconds+150,'sdr:ofdm:MUDeployment','Local node completion timeout.');
        for index=find(~collected)
            if ~selected{index}.finished(), continue; end
            selected{index}.check();
            node=sdr.ofdm.viewerMailbox('read',fullfile(jobs(index),'result.mat'));
            assert(~isempty(node),'sdr:ofdm:MUDeployment','Local node result missing.');
            output.WorkerRun{end+1}=selected{index}.statistics();
            storeNode(owners(index),node); collected(index)=true;
            if strlength(node.Error)>0, output.Error=output.Error+newline+node.Error; requestStop(); end
        end
        drawnow; pause(.01);
    end
catch exception
    output.Error=output.Error+newline+string(getReport(exception,'extended','hyperlinks','off'));
    requestStop();
end
resources('Failed')=strlength(strtrim(output.Error))>0;
disposeResources(resources); clear cleanup;
output.WorkerLogs=cell(size(selected));
for index=1:numel(selected)
    if ~isempty(selected{index}), output.WorkerLogs{index}=selected{index}.processLogs(); end
end
output.metrics=summarize();
    function storeNode(owner,node)
        if owner.Role=="bs", output.BS=node; else, output.UEs{owner.UEIDs}=node; end
    end
    function metrics=summarize()
        entries=[{output.BS} output.UEs]; starts=zeros(1,numel(owners)); enqueued=starts;
        stopped=true; hardware=false; verified=true;
        for k=1:numel(owners)
            slot=1; if owners(k).Role=="ue", slot=owners(k).UEIDs+1; end
            node=entries{slot};
            if ~isfield(node,'NativeStartCount'), stopped=false; verified=false; continue; end
            starts(k)=node.NativeStartCount;
            if isfield(node,'EnqueuedBlocks'), enqueued(k)=node.EnqueuedBlocks; end
            if starts(k)>0
                hasStats=isfield(node,'Stats') && isfield(node.Stats,'Running');
                stopped=stopped && hasStats && ~node.Stats.Running;
                if hasStats
                    hardware=hardware || logical(node.Stats.HardwareUsed);
                    verified=verified && logical(node.Stats.FinalProfileVerified);
                else, verified=false;
                end
            end
        end
        metrics=struct('HardwareUsed',hardware,'NativeStartCount',starts,'AllStopped',stopped, ...
            'EnqueuedBlocks',enqueued, ...
            'USBScanCount',output.USBScanCount, ...
            'FinalProfilesVerified',hardware && verified,'LocalOwnerIDs',settings.LocalOwners, ...
            'LocalOnly',true,'CommonClockRequired',false,'HardRealtimeProven',false);
    end
    function requestStop()
        for item=1:numel(jobs)
            if strlength(jobs(item))==0 || ~isfolder(jobs(item)), continue; end
            fid=fopen(fullfile(jobs(item),'stop'),'w'); if fid>=0, fclose(fid); end
        end
    end
    function result=runModel(result)
        endpoints=cell(1,numel(owners)); now=0; clock=tic;
        for k=1:numel(owners)
            endpoints{k}=sdr.ofdm.MUFastRadioEndpoint(cfg,owners(k).OwnerID); endpoints{k}.begin(0);
        end
        h=reshape(cfg.MU.ChannelTaps(1,:,:),2,2);
        lastPublish=-Inf;
        while now<cfg.Fast.MaxSeconds && toc(clock)<cfg.Fast.MaxSeconds && ~isfile(stopFile)
            for sender=1:numel(owners)
                wave=endpoints{sender}.takeTX(now);
                if isempty(wave), continue; end
                for receiver=1:numel(owners)
                    if owners(sender).Role=="bs" && owners(receiver).Role=="ue"
                        endpoints{receiver}.push(wave*h(owners(receiver).UEIDs,:).',now);
                    elseif owners(sender).Role=="ue" && owners(receiver).Role=="bs"
                        channel=reshape(cfg.MU.UplinkChannelTaps(1,:,owners(sender).UEIDs),1,2);
                        endpoints{receiver}.push(wave*channel,now);
                    end
                end
            end
            if now-lastPublish>=cfg.Fast.Live.UpdateSeconds
                for k=1:numel(owners)
                    snapshot=endpoints{k}.snapshot(now); snapshot.ModelOnly=true;
                    sdr.ofdm.muFastLivePublish(cfg,snapshot);
                end
                lastPublish=now;
            end
            if all(cellfun(@(endpoint)endpoint.Done,endpoints)), break; end
            now=now+.005;
            if toc(clock)<now, pause(min(.01,now-toc(clock))); end
        end
        for k=1:numel(owners)
            snapshot=endpoints{k}.snapshot(now); snapshot.ModelOnly=true;
            node=struct('Error',endpoints{k}.Error,'NativeStartCount',0,'LiveSnapshot',snapshot);
            if owners(k).Role=="bs", result.BS=node; else, result.UEs{owners(k).UEIDs}=node; end
            result.Error=result.Error+node.Error;
        end
        result.metrics=struct('HardwareUsed',false,'NativeStartCount',zeros(1,numel(owners)), ...
            'AllStopped',true,'LocalOnly',true,'LocalOwnerIDs',settings.LocalOwners, ...
            'CommonClockRequired',false,'HardRealtimeProven',false);
    end
end
function removeJob(directory)
if ~isfolder(directory), return; end
entries=dir(directory);
for index=1:numel(entries)
    if ~entries(index).isdir, delete(fullfile(directory,entries(index).name)); end
end
rmdir(directory);
end

function disposeResources(resources)
root=resources('Root'); jobs=resources('Jobs'); selected=resources('Selected');
workers=resources('Workers'); preserve=false;
for index=1:numel(jobs)
    if strlength(jobs(index))>0 && isfolder(jobs(index))
        fid=fopen(fullfile(jobs(index),'stop'),'w'); if fid>=0, fclose(fid); end
    end
end
for index=1:numel(selected)
    worker=selected{index}; if isempty(worker), continue; end
    if ~worker.finished() || resources('Failed'), worker.close(); end
    if worker.finished(), worker.release(); else, preserve=true; end
end
if resources('Owned')
    for index=1:numel(workers), workers{index}.close(); end
end
if preserve, return; end
for index=1:numel(jobs)
    if strlength(jobs(index))>0, removeJob(jobs(index)); end
end
removeJob(root);
end
