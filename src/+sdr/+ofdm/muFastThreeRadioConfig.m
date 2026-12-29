function cfg=muFastThreeRadioConfig(options)
%MUFASTTHREERADIOCONFIG Inert explicit three-owner qualification configuration.
arguments
    options.QualificationArtifact (1,1) string = ""
    options.DurationSeconds (1,1) double = 3
    options.CycleIntervalSeconds (1,1) double = .2
    options.EmbeddedCSI (1,1) logical = false
    options.AdaptMCS (1,1) logical = false
end
cfg=sdr.ofdm.muFastConfig();
cfg.Radio.Connection="antennas";
cfg.Radio.TxGainDb=0; cfg.Radio.RMSAmplitude=.08; cfg.Radio.PeakAmplitude=.4;
cfg.MURadio.RxGainsDb=[45 45;45 45];
cfg.MU.InitialMCS=1; cfg.MU.AdaptMCS=options.AdaptMCS;
cfg.Fast.EmbeddedCSI=options.EmbeddedCSI;
cfg.Fast.TxKernelBuffers=4;
cfg.Fast.TXLeadSeconds=5*4096/cfg.SampleRateHz;
cfg.Fast.FeedbackCopies=1;
cfg.Fast.ComputeThreads=3; % Preserve the known paired profile's owner compute cap.
cfg.Fast.RXDrainBlocks=8; % Amortize control-plane work while preserving bounded RX service.
cfg.Fast.RXClipping=struct('Mode',"observe"); % Preserve the user's explicit MU Live policy.
% Synthetic IDs for simulation. Bind physical radios explicitly before RF.
cfg.Fast.Nodes=struct('BSOwnerID',"bs", ...
    'Devices',struct('OwnerID',{"bs","ue1","ue2"}, ...
        'RadioID',{"sn:0000000000000001","sn:0000000000000002","sn:0000000000000003"}), ...
    'UEs',struct('UEID',{1,2},'OwnerID',{"ue1","ue2"},'RXChannel',{1,1},'TXChannel',{1,1}));
cfg.Fast.OwnerRadio=struct('OwnerID',{"bs","ue1","ue2"}, ...
    'RxGainDb',{[45 45],45,45},'TxGainDb',{[0 0],0,0}, ...
    'RMSAmplitude',{.08,.08,.08},'PeakAmplitude',{.4,.4,.4});
cfg=sdr.ofdm.muFastLiveConfig(cfg,DurationSeconds=options.DurationSeconds, ...
    CycleIntervalSeconds=options.CycleIntervalSeconds);
cfg.Fast.ULArbitration=struct('Enabled',true,'Mode',"host-permit-v1", ...
    'Transport',"mapped", ...
    'TimeoutSeconds',.5,'TailGuardSamples',4096, ...
    'QualificationArtifact',options.QualificationArtifact);
% Default remains simulation; explicit Mode="pluto" is required for all RF.
end
