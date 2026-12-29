function [report,snapshots]=muFastWarmRadioEndpoint(cfg)
%MUFASTWARMRADIOENDPOINT Exercise RF control framing before opening native I/O.
clock=tic; cfg.Fast.MaxCycles=2; cfg.Fast.MaxTXBlocks=max(32,cfg.Fast.MaxTXBlocks);
cfg.Fast.CycleStartIntervalSeconds=.1; % Warm PHY paths without waiting for operator pacing.
deployment=sdr.ofdm.muFastDeploymentConfig(cfg); nodes=sdr.ofdm.muFastNodes(cfg);
bs=sdr.ofdm.MUFastRadioEndpoint(cfg,nodes.BSOwnerID); peers=cell(1,2);
for user=find(deployment.ActiveUsers)
    peers{user}=sdr.ofdm.MUFastRadioEndpoint(cfg,nodes.UEs(user).OwnerID);
end
bs.begin(0); now=0; channel=[1 .35;.2 1];
for step=1:2000
    wave=bs.takeTX(now);
    for user=find(deployment.ActiveUsers)
        if ~isempty(wave), peers{user}.push(wave*channel(user,:).',now); end
        feedback=peers{user}.takeTX(now);
        if ~isempty(feedback), bs.push([feedback .8*feedback],now); end
    end
    now=now+.005; if bs.Done, break; end
end
correct=bs.Done && strlength(bs.Error)==0 && bs.Engine.PacketStatistics.CompletedDataCycles==2;
report=struct('Correct',correct,'ElapsedSeconds',toc(clock),'ModelOnly',true, ...
    'NativeInvoked',false,'HardwareUsed',false,'CompletedDataCycles',bs.Engine.PacketStatistics.CompletedDataCycles);
assert(correct,'sdr:ofdm:MURadioWarm','Pure IQ RF control warmup did not complete.');
snapshots=struct('BS',bs.snapshot(now),'UEs',{{struct(),struct()}});
for user=find(deployment.ActiveUsers), snapshots.UEs{user}=peers{user}.snapshot(now); end
end
