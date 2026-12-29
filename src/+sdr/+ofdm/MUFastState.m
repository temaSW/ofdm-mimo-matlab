classdef MUFastState < handle
    %MUFASTSTATE Pure IQ finite-state machine; persistent I/O is owned externally.
    properties (SetAccess=private)
        Config
        Role
        Phase = "sounding"
        Cycle = 1
        Done = false
        Error = ""
        Buffer = complex(zeros(0,2))
        History = {}
        Data = {}
        SentAt = NaN
        LastAgeSeconds = NaN
        TXBlocks = 0
        RXBlocks = 0
        ProtocolEpoch = 0
        Failures = {}
        NextSoundingAt = NaN
        DiagnosticDrops = {}
        CurrentMCS = [1 1]
        MCSChanges = [0 0]
        SoundingFrames = 0
        DataFrames = 0
        PacketStatistics = struct('CompletedDataCycles',0,'MUCycles',0,'AbandonedPacketCycles',0)
    end
    properties (Access=private)
        Outbox = {}
        Channels = cell(1,2)
        Reports
        Control
        Selected = [false false]
        StageAt = 0
        NowFcn = []
        Current = struct()
        StageProfiler = []
        IOProfiler = []
        FeedbackAuditEnabled = false
        ProfileRXIndex = NaN
        Trace = []
        Users = {}
        UserEpochs = [0 0]
        RecoveryEnabled = false
        CycleOriginSeconds = NaN
        CycleStartIntervalSeconds = 0
        DropACK = struct('Enabled',false,'Cycle',0,'User',0)
        LiveEnabled = false
        HistoryLimit = 200
        LiveCounters = struct('Data',[0 0],'ACK',[0 0],'NACK',[0 0],'Lost',[0 0])
        LastVisualSequence = NaN
        LastFeedbackSymbols = {[],[]}
        LastFeedbackSequences = [NaN NaN]
        LastConditionNumbers = []
        LastConditionSequence = NaN
        LastAgeSequence = NaN
        UserDataCounts = [0 0]
        FeedbackPreambleStates = {[],[]}
        FeedbackRemovedSamples = 0
        TxState
        EmbeddedCSI = false
        ChannelMeasuredAt = [NaN NaN]
        ActiveUsers = [true true]
        AcceptedFeedbackSequence = [NaN NaN]
        AcceptedFeedbackToken = {uint32.empty(1,0),uint32.empty(1,0)}
    end
    methods
        function obj = MUFastState(cfg,role,nowFcn,stageProfile,trace,ioProfile)
            if nargin>=3, obj.NowFcn = nowFcn; end
            if nargin>=4, obj.StageProfiler = stageProfile; end
            if nargin>=5, obj.Trace = trace; end
            if nargin>=6, obj.IOProfiler = ioProfile; end
            assert(any(string(role)==["bs","ue"]),'sdr:ofdm:MUFastRole','Unknown role.');
            obj.Config = cfg; obj.Role = string(role);
            deployment=sdr.ofdm.muFastDeploymentConfig(cfg);
            obj.ActiveUsers=deployment.ActiveUsers;
            audit=feedbackAuditSettings(cfg);
            if obj.Role=="bs" && isempty(obj.IOProfiler) && audit.Enabled
                settings=struct('Enabled',true,'MaxRecords',0, ...
                    'MaxFeedbackRecords',audit.MaxFeedbackRecords,'MaxCaptureBlocks',0);
                obj.IOProfiler=sdr.ofdm.MUFastIOProfile(settings,"bs",@()0);
                obj.FeedbackAuditEnabled=true;
            end
            obj.EmbeddedCSI=sdr.ofdm.muFastEmbeddedCSI(cfg);
            obj.RecoveryEnabled=sdr.ofdm.muFastRecoveryEnabled(cfg);
            validateattributes(cfg.MU.MaxCSIAgeSeconds,{'double'},{'scalar','real','nonnan','positive'});
            limits=sdr.ofdm.muFastLimits(cfg);
            obj.CurrentMCS=repmat(cfg.MU.InitialMCS,1,2);
            obj.TxState=repmat(struct('MCS',cfg.MU.InitialMCS,'MissedFeedback',0, ...
                'FeedbackAccepted',false,'LastReportedSNRdB',NaN),1,2);
            obj.LiveEnabled=limits.Enabled; obj.HistoryLimit=limits.HistoryPackets;
            validateattributes(cfg.Fast.MaxCycles,{'double'},{'scalar','integer','>=',1,'<=',limits.MaxCycles});
            validateattributes(cfg.Fast.Sequence,{'double'},{'scalar','integer','>=',0,'<=',32760});
            if isfield(cfg.Fast,'CycleStartIntervalSeconds')
                interval=cfg.Fast.CycleStartIntervalSeconds;
                assert(isa(interval,'double') && isscalar(interval) && isreal(interval) ...
                    && isfinite(interval) && interval>=0,'sdr:ofdm:MUFastPacing', ...
                    'CycleStartIntervalSeconds must be finite and nonnegative.');
                obj.CycleStartIntervalSeconds=interval;
            end
            if isfield(cfg.Fast,'DiagnosticDropACK')
                drop=cfg.Fast.DiagnosticDropACK; id='sdr:ofdm:MUFastDiagnosticDrop';
                assert(isstruct(drop) && isscalar(drop) && isfield(drop,'Enabled') ...
                    && islogical(drop.Enabled) && isscalar(drop.Enabled),id, ...
                    'DiagnosticDropACK requires a scalar logical Enabled field.');
                if drop.Enabled
                    assert(obj.RecoveryEnabled && all(isfield(drop,{'Cycle','User'})),id, ...
                        'Diagnostic ACK loss requires recovery and a target cycle/user.');
                    assert(isa(drop.Cycle,'double') && isscalar(drop.Cycle) && isreal(drop.Cycle) ...
                        && isfinite(drop.Cycle) && drop.Cycle==fix(drop.Cycle) ...
                        && drop.Cycle>=1 && drop.Cycle<=cfg.Fast.MaxCycles,id,'Invalid target cycle.');
                    assert(isa(drop.User,'double') && isscalar(drop.User) && isreal(drop.User) ...
                        && isfinite(drop.User) && any(drop.User==[1 2]),id,'Invalid target UE.');
                    obj.DropACK=drop;
                end
            end
            assert(cfg.MU.CSIQuantizationBits==8 && cfg.Nfft==64 && cfg.SampleRateHz==1e6, ...
                'sdr:ofdm:MUFastConfig','Use FFT64/Fs1MHz and 8-bit CSI.');
            obj.Channels = {ones(numel(cfg.ActiveCarriers),2),ones(numel(cfg.ActiveCarriers),2)};
            [~,obj.Control] = sdr.ofdm.muFastFeedbackPair(cfg,obj.Channels,0,cfg.Fast.SessionToken,[false false]);
            obj.resetReports();
            if obj.Role=="ue"
                for user = 1:2
                    obj.Users{user} = sdr.ofdm.MUFastUE(cfg,user,obj.NowFcn,obj.StageProfiler,obj.Trace);
                end
            end
        end
        function setProfileRXIndex(obj,index)
            obj.ProfileRXIndex=index;
        end
        function output=feedbackAudit(obj)
            % Explicit final-only accessor: never copy this ring into live snapshots.
            output=[];
            if ~obj.FeedbackAuditEnabled, return; end
            profile=obj.IOProfiler.snapshot();
            profile.Clock="constant zero clock; counts only";
            output=struct('CountsOnly',true,'TimingMeasured',false, ...
                'CountersScope',"engine-lifetime",'RecordsScope',"bounded-recent",'Profile',profile);
        end
        function state=feedbackStatus(obj)
            state=struct('Sequence',obj.sequence(),'Cycle',obj.Cycle,'Phase',obj.Phase, ...
                'Valid',[obj.Reports.Valid],'ACK',[obj.Reports.ACK],'Selected',obj.Selected, ...
                'AcceptedSequence',obj.AcceptedFeedbackSequence,'AcceptedToken',{obj.AcceptedFeedbackToken});
        end
        function begin(obj,now)
            obj.StageAt = now;
            obj.CycleOriginSeconds=now;
            if obj.Role=="bs", obj.sound(now); end
            for user = 1:numel(obj.Users), obj.Users{user}.begin(now); end
        end
        function [wave,packet] = takeTX(obj)
            wave = []; packet = struct([]);
            if obj.Role=="ue" && ~isempty(obj.NowFcn), obj.poll(obj.NowFcn()); end
            if isempty(obj.Outbox), return; end
            wave = obj.Outbox{1}; obj.Outbox(1) = [];
            if isstruct(wave)
                packet = rmfield(wave,'Waveform'); wave = wave.Waveform;
            end
            obj.TXBlocks = obj.TXBlocks+1;
            assert(obj.TXBlocks<=obj.Config.Fast.MaxTXBlocks,'sdr:ofdm:MUFastBudget','TX block budget exceeded.');
        end
        function yes = canDiscardRX(obj)
            yes=obj.Role=="ue" && obj.RecoveryEnabled && ~obj.Done && isempty(obj.Outbox);
            if yes
                yes=all(cellfun(@(ue)ue.Done || ue.canDiscardRX(),obj.Users));
            end
        end
        function yes = hasPendingTX(obj)
            yes=~isempty(obj.Outbox);
            if obj.Role=="ue"
                yes=yes || any(cellfun(@(ue)ue.hasPendingTX(),obj.Users));
            end
        end
        function resyncRX(obj)
            % Reports/Outbox/epoch belong to validated packets, not RX fragments.
            obj.Buffer=complex(zeros(0,2));
            obj.FeedbackPreambleStates={[],[]}; obj.FeedbackRemovedSamples=0;
            if obj.Role=="ue"
                for user=1:numel(obj.Users), obj.Users{user}.resyncRX(); end
            end
        end
        function changed = discardRX(obj,now)
            changed=false;
            if ~obj.canDiscardRX(), return; end
            for user=1:numel(obj.Users)
                if ~obj.Users{user}.Done, obj.Users{user}.discardRX(now); end
            end
            obj.Buffer=complex(zeros(0,2)); obj.syncUsers(); changed=true;
        end
        function push(obj,iq,now)
            if obj.Done, return; end
            assert(size(iq,2)==2,'sdr:ofdm:MUFastIQ','Expected two RX columns.');
            obj.RXBlocks = obj.RXBlocks+1;
            if obj.Role=="bs" && obj.Phase=="waiting"
                obj.poll(obj.now(now)); return;
            end
            guard = obj.span('Buffer.Append'); %#ok<NASGU>
            obj.Buffer = [obj.Buffer;iq];
            if size(obj.Buffer,1)>16384
                removed=size(obj.Buffer,1)-16384;
                obj.Buffer(1:removed,:) = [];
                if obj.Role=="bs", obj.FeedbackRemovedSamples=obj.FeedbackRemovedSamples+removed; end
            end
            clear guard;
            if obj.Role=="bs", obj.receiveBS(now); else, obj.receiveUE(iq,now); end
            obj.poll(obj.now(now));
        end
        function poll(obj,now)
            if obj.Done, return; end
            if obj.Role=="ue"
                changed=false;
                for user = 1:2
                    localChanged=obj.Users{user}.poll(now);
                    changed=changed || localChanged;
                end
                if changed, obj.syncUsers(); end
                return;
            end
            if obj.Phase=="waiting"
                if now>=obj.NextSoundingAt, obj.sound(now); end
                return;
            end
            if obj.Role=="bs" && obj.Phase=="csi" && now-obj.SentAt+obj.Config.Fast.TXLeadSeconds>obj.Config.MU.MaxCSIAgeSeconds
                if obj.RecoveryEnabled, obj.abandon("CSI age limit exceeded",now); return; end
                obj.Error = "CSI deadline exceeded before DATA admission."; obj.Done = true;
                obj.LastAgeSeconds = now-obj.SentAt+obj.Config.Fast.TXLeadSeconds;
                obj.LastAgeSequence=obj.sequence();
                obj.mark('Deadline',obj.LastAgeSeconds);
            elseif now-obj.StageAt>obj.Config.Fast.PacketTimeoutSeconds
                if obj.RecoveryEnabled, obj.abandon("Packet stage timeout: "+obj.Phase,now); return; end
                obj.Error = "Packet stage timeout: "+obj.Phase; obj.Done = true;
            end
        end
        function output = snapshot(obj)
            output = struct('Role',obj.Role,'Phase',obj.Phase,'Cycles',obj.Cycle, ...
                'Done',obj.Done,'Error',obj.Error,'History',{obj.History},'Data',{obj.Data}, ...
                'TXBlocks',obj.TXBlocks,'RXBlocks',obj.RXBlocks,'LastAgeSeconds',obj.LastAgeSeconds, ...
                'Selected',obj.Selected,'PartialReports',obj.Reports);
            output.ProtocolEpoch=obj.ProtocolEpoch; output.Failures=obj.Failures;
            output.SoundingFrames=obj.SoundingFrames; output.DataFrames=obj.DataFrames;
            output.PacketStatistics=obj.PacketStatistics;
            output.NextMCS=obj.CurrentMCS; output.MCSChanges=obj.MCSChanges;
            output.NextSoundingAt=obj.NextSoundingAt; output.DiagnosticDrops=obj.DiagnosticDrops;
            if obj.LiveEnabled || obj.Role=="bs", output.Counters=obj.LiveCounters; end
            if obj.Role=="ue"
                output.Users = cellfun(@(ue)ue.snapshot(),obj.Users,'UniformOutput',false);
            end
        end
        function output = liveSnapshot(obj,now)
            users=struct('UserID',{},'Sequence',{},'Valid',{},'HeaderValid',{},'Selected',{}, ...
                'Failure',{},'SINRdB',{},'EVMPct',{},'Symbols',{},'InputPSD',{},'FrequencyHz',{},'Phase',{},'Cycle',{}, ...
                'MCS',{},'RecommendedMCS',{},'SmoothedSINRdB',{});
            counters=obj.LiveCounters;
            sequence=obj.LastVisualSequence;
            if obj.Role=="ue"
                counters=struct('Data',[0 0],'ACK',[0 0],'NACK',[0 0],'Lost',[0 0]);
                for user=1:2
                    local=obj.Users{user}.liveSnapshot(now);
                    users(user)=local.Users;
                    names={'Data','ACK','NACK','Lost'};
                    for k=1:numel(names), counters.(names{k})=counters.(names{k})+local.Counters.(names{k}); end
                end
                sequences=[users.Sequence]; sequences=sequences(isfinite(sequences));
                if ~isempty(sequences), sequence=max(sequences); end
            end
            counters.TX=obj.TXBlocks; counters.RX=obj.RXBlocks;
            output=struct('Role',obj.Role,'ElapsedSeconds',now,'Phase',obj.Phase,'Cycle',obj.Cycle, ...
                'Sequence',sequence,'ExpectedSequence',obj.sequence(),'Counters',counters, ...
                'Users',users,'FeedbackSymbols',{obj.LastFeedbackSymbols}, ...
                'FeedbackSequences',obj.LastFeedbackSequences,'ConditionNumbers',obj.LastConditionNumbers, ...
                'ConditionSequence',obj.LastConditionSequence,'CSIage',obj.LastAgeSeconds, ...
                'CSIageSequence',obj.LastAgeSequence,'Done',obj.Done,'Error',obj.Error);
            output.NextMCS=obj.CurrentMCS; output.MCSChanges=obj.MCSChanges;
        end
    end
    methods (Access=private)
        function abandon(obj,reason,now)
            obj.PacketStatistics.AbandonedPacketCycles=obj.PacketStatistics.AbandonedPacketCycles+1;
            missing=~[obj.Reports.Valid] & obj.ActiveUsers;
            if obj.Phase=="ack", missing=missing & obj.Selected; end
            obj.LiveCounters.Lost=obj.LiveCounters.Lost+double(missing);
            obj.Failures{end+1}=struct('Cycle',obj.Cycle,'Sequence',obj.sequence(), ...
                'Phase',obj.Phase,'Reason',reason,'TimeSeconds',now, ...
                'CSIAgeSeconds',now-obj.SentAt+obj.Config.Fast.TXLeadSeconds, ...
                'PartialReports',obj.Reports,'Current',obj.Current);
            if obj.LiveEnabled, obj.Failures=obj.Failures(max(1,end-obj.HistoryLimit+1):end); end
            obj.mark('PacketAbandoned',obj.Cycle);
            obj.ProtocolEpoch=obj.ProtocolEpoch+1; obj.Outbox={};
            obj.Buffer=complex(zeros(0,2)); obj.resetReports();
            obj.Selected=[false false];
            obj.advance(now);
        end
        function advance(obj,now)
            if obj.Cycle>=obj.Config.Fast.MaxCycles
                obj.Done=true; obj.Phase="complete"; obj.NextSoundingAt=NaN; return;
            end
            obj.Cycle=obj.Cycle+1;
            obj.NextSoundingAt=obj.CycleOriginSeconds+(obj.Cycle-1)*obj.CycleStartIntervalSeconds;
            if obj.NextSoundingAt>now
                obj.Phase="waiting"; obj.StageAt=now; obj.Buffer=complex(zeros(0,2));
                obj.resetReports(); obj.Selected=[false false];
            else
                obj.sound(now);
            end
        end
        function mark(obj,name,value)
            if nargin<3, value=0; end
            if ~isempty(obj.Trace)
                obj.Trace.record(name,char(obj.Phase),obj.Cycle,obj.sequence(),obj.RXBlocks,value);
            end
            if ~isempty(obj.IOProfiler) && ~obj.FeedbackAuditEnabled
                index=obj.ProfileRXIndex;
                if ~isfinite(index), index=obj.RXBlocks; end
                expected=obj.sequence()+32768*double(obj.Phase=="ack");
                context=struct('Phase',obj.Phase,'Cycle',obj.Cycle,'Sequence',expected,'RXIndex',index);
                if strcmp(name,'PacketAbandoned')
                    value=sum(double(~[obj.Reports.Valid]).*[1 2]);
                end
                obj.IOProfiler.feedback("Protocol"+string(name),context,0,0,expected,value);
            end
        end
        function guard = span(obj,name,user)
            guard = [];
            if nargin<3, user = 0; end
            if ~isempty(obj.StageProfiler), guard = obj.StageProfiler.span(name,user); end
        end
        function value = now(obj,fallback)
            value = fallback;
            guard = obj.span('Clock.Callback'); %#ok<NASGU>
            if ~isempty(obj.NowFcn), value = obj.NowFcn(); end
        end
        function sequence = sequence(obj)
            sequence = obj.Config.Fast.Sequence+2*(obj.Cycle-1);
        end
        function cfg = phy(obj)
            cfg = obj.Config;
            cfg.MURadio.SoundingSequences = obj.sequence()+[0 1];
        end
        function resetReports(obj)
            obj.Reports = repmat(struct('Valid',false,'Channel',[],'ACK',false, ...
                'DetectionRX',0,'ControlBits',false(0,1)),1,2);
            obj.FeedbackPreambleStates={[],[]}; obj.FeedbackRemovedSamples=0;
        end
        function sound(obj,now)
            if obj.EmbeddedCSI, obj.embeddedDATA(now); return; end
            obj.NextSoundingAt=NaN;
            cfg = obj.phy(); [wave,~] = sdr.ofdm.muSounding(cfg);
            scale = min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(wave).^2,2))), ...
                cfg.Radio.PeakAmplitude/max(abs(wave(:))))*(1-8*eps);
            block = complex(zeros(8192,2)); block(1:size(wave,1),:) = wave*scale;
            obj.Outbox{end+1} = struct('Kind',"Pilot",'FrameSamples',size(wave,1),'Waveform',block);
            obj.SoundingFrames=obj.SoundingFrames+1;
            obj.SentAt = obj.now(now);
            obj.StageAt = obj.SentAt; obj.Phase = "csi"; obj.Buffer = complex(zeros(0,2));
            obj.resetReports(); obj.Current = struct('Cycle',obj.Cycle,'Sequence',obj.sequence(),'SoundingScale',scale);
            obj.mark('PilotReady',obj.SentAt);
        end
        function receiveBS(obj,now)
            guard = obj.span('BS.DecodeReports'); %#ok<NASGU>
            cfg = obj.Config;
            expected = obj.sequence();
            if obj.Phase=="ack", expected = expected+32768; end
            context=[]; previouslyValid=[obj.Reports.Valid];
            if ~isempty(obj.Trace) || obj.LiveEnabled || ~isempty(obj.IOProfiler)
                context=struct('Phase',char(obj.Phase),'Cycle',obj.Cycle, ...
                    'Sequence',expected,'RXIndex',obj.RXBlocks);
                if ~isempty(obj.IOProfiler) && isfinite(obj.ProfileRXIndex), context.RXIndex=obj.ProfileRXIndex; end
            end
            if obj.LiveEnabled
                [obj.Reports,consumed,frames,obj.FeedbackPreambleStates]=sdr.ofdm.muFastFeedbackReceive( ...
                    obj.Buffer,obj.Control,cfg,expected,cfg.Fast.SessionToken,obj.Reports,obj.Trace,context, ...
                    obj.FeedbackPreambleStates,obj.FeedbackRemovedSamples,obj.IOProfiler);
                for frame=frames
                    obj.LastFeedbackSymbols{frame.UserID}=frame.Symbols;
                    obj.LastFeedbackSequences(frame.UserID)=mod(frame.Sequence,32768);
                end
            else
                [obj.Reports,consumed,~,obj.FeedbackPreambleStates] = sdr.ofdm.muFastFeedbackReceive( ...
                    obj.Buffer,obj.Control,cfg,expected,cfg.Fast.SessionToken,obj.Reports,obj.Trace,context, ...
                    obj.FeedbackPreambleStates,obj.FeedbackRemovedSamples,obj.IOProfiler);
            end
            obj.FeedbackRemovedSamples=0;
            if obj.Phase=="ack" && obj.DropACK.Enabled && obj.Cycle==obj.DropACK.Cycle
                user=obj.DropACK.User;
                if obj.Reports(user).Valid && obj.Reports(user).ACK && isempty(obj.DiagnosticDrops)
                    obj.DiagnosticDrops{1}=struct('Cycle',obj.Cycle,'Sequence',obj.sequence(), ...
                        'User',user,'TimeSeconds',obj.now(now),'CRCValidated',true);
                    obj.mark('ACKIgnored',user);
                end
                % Overlapping windows must not restore the deliberately lost ACK.
                if ~isempty(obj.DiagnosticDrops)
                    obj.Reports(user).Valid=false; obj.Reports(user).ACK=false;
                end
            end
            accepted=find(~previouslyValid & [obj.Reports.Valid]);
            for user=accepted
                obj.AcceptedFeedbackSequence(user)=expected;
                obj.AcceptedFeedbackToken{user}=cfg.Fast.SessionToken;
            end
            if obj.EmbeddedCSI
                for user=accepted
                    obj.Channels{user}=obj.Reports(user).Channel;
                    obj.ChannelMeasuredAt(user)=obj.Current.TransmitAt;
                end
            end
            if obj.Phase=="ack"
                for user=accepted
                    if obj.Selected(user)
                        obj.applyFeedback(user,obj.Reports(user).ControlBits);
                        obj.LiveCounters.ACK(user)=obj.LiveCounters.ACK(user)+double(obj.Reports(user).ACK);
                        obj.LiveCounters.NACK(user)=obj.LiveCounters.NACK(user)+double(~obj.Reports(user).ACK);
                    end
                end
            end
            if ~isempty(obj.Trace) || obj.LiveEnabled
                for user=accepted
                    if obj.Phase=="csi", obj.mark('CSIValid',user);
                    else, obj.mark('ACKValid',user); end
                end
            end
            if ~all([obj.Reports.Valid] | ~obj.ActiveUsers)
                if consumed>0
                    % The receiver bounds this shared prefix so a partial
                    % frame on the other RX branch remains intact.
                    removed=min(consumed,size(obj.Buffer,1)); obj.Buffer(1:removed,:) = [];
                    obj.FeedbackRemovedSamples=removed;
                end
                return;
            end
            clear guard;
            if obj.Phase=="csi"
                obj.mark('CSIBothValid');
                guard = obj.span('BS.Precode'); %#ok<NASGU>
                h = complex(zeros(numel(cfg.ActiveCarriers),2,2));
                for user = 1:2, h(:,user,:) = reshape(obj.Reports(user).Channel,[],1,2); end
                if obj.LiveEnabled
                    obj.LastVisualSequence=obj.sequence();
                    obj.LastConditionSequence=obj.sequence();
                    obj.LastConditionNumbers=zeros(size(h,1),1);
                    for carrier=1:size(h,1)
                        singular=svd(reshape(h(carrier,:,:),2,2));
                        if singular(end)==0, obj.LastConditionNumbers(carrier)=Inf;
                        else, obj.LastConditionNumbers(carrier)=singular(1)/singular(end); end
                    end
                end
                [w,selected] = sdr.ofdm.muPrecode(h,obj.ActiveUsers,cfg.MU);
                obj.Selected = selected; clear guard;
                obj.mark('DATABuildBegin');
                guard = obj.span('BS.BuildDATA'); %#ok<NASGU>
                [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,obj.CurrentMCS,obj.sequence(),cfg.Fast.SessionToken);
                clear guard;
                age = obj.now(now)-obj.SentAt+cfg.Fast.TXLeadSeconds;
                obj.LastAgeSeconds = age;
                obj.LastAgeSequence=obj.sequence();
                obj.Current.CSIAgeSeconds = age; obj.Current.Channel = h;
                obj.Current.Selected = selected; obj.Current.Precoder = w;
                obj.Current.Frame = meta; obj.Current.Feedback = obj.Reports;
                if age>cfg.MU.MaxCSIAgeSeconds
                    if obj.RecoveryEnabled, obj.abandon("CSI age limit exceeded after DATA construction",obj.now(now)); return; end
                    obj.Error = "CSI deadline exceeded after precoder/DATA construction."; obj.Done = true;
                    obj.mark('Deadline',age);
                    obj.History{end+1} = obj.Current; return;
                end
                block = complex(zeros(8192,2)); block(1:size(wave,1),:) = wave;
                obj.Outbox{end+1} = struct('Kind',"DATA",'FrameSamples',size(wave,1),'Waveform',block);
                obj.DataFrames=obj.DataFrames+1;
                obj.LiveCounters.Data=obj.LiveCounters.Data+double(selected);
                obj.Phase = "ack"; obj.StageAt = obj.now(now); obj.Buffer = complex(zeros(0,2));
                obj.resetReports(); obj.mark('DATAReady',age);
            else
                obj.Current.ACK = [obj.Reports.ACK];
                obj.Current.NextMCS=obj.CurrentMCS;
                % Both reports complete the attempt, including negative ACKs.
                obj.PacketStatistics.CompletedDataCycles=obj.PacketStatistics.CompletedDataCycles+1;
                obj.PacketStatistics.MUCycles=obj.PacketStatistics.MUCycles+double(all(obj.Selected));
                obj.History{end+1} = obj.Current;
                if obj.LiveEnabled, obj.History=obj.History(max(1,end-obj.HistoryLimit+1):end); end
                obj.advance(obj.now(now));
            end
        end
        function applyFeedback(obj,user,bits)
            if ~obj.Config.MU.AdaptMCS, return; end
            local=obj.Config; local.PeerAddress=local.MU.UserAddresses(user);
            previous=obj.CurrentMCS(user);
            updated=sdr.ofdm.updateFeedback(obj.TxState(user),bits, ...
                obj.sequence()+32768,local.Adaptive,local);
            % Match streaming MIMO: missing/invalid feedback never changes MCS.
            if ~updated.FeedbackAccepted, return; end
            obj.TxState(user)=updated;
            obj.CurrentMCS(user)=obj.TxState(user).MCS;
            obj.MCSChanges(user)=obj.MCSChanges(user)+double(previous~=obj.CurrentMCS(user));
        end
        function embeddedDATA(obj,now)
            cfg=obj.Config; obj.NextSoundingAt=NaN;
            buildAt=obj.now(now);
            usable=all(isfinite(obj.ChannelMeasuredAt(obj.ActiveUsers))) ...
                && all(buildAt-obj.ChannelMeasuredAt(obj.ActiveUsers)+cfg.Fast.TXLeadSeconds<=cfg.MU.MaxCSIAgeSeconds);
            h=complex(zeros(numel(cfg.ActiveCarriers),2,2));
            for user=1:2, h(:,user,:)=reshape(obj.Channels{user},[],1,2); end
            if usable
                [w,selected]=sdr.ofdm.muPrecode(h,obj.ActiveUsers,cfg.MU);
                obj.SentAt=min(obj.ChannelMeasuredAt(obj.ActiveUsers));
            else
                % A single TX1 stream starts CSI acquisition without MU interference.
                w=complex(zeros(numel(cfg.ActiveCarriers),2,2));
                first=find(obj.ActiveUsers,1);
                w(:,1,first)=sqrt(cfg.MU.TotalGridPower); selected=false(1,2); selected(first)=true;
                obj.SentAt=buildAt;
            end
            obj.Selected=selected;
            obj.mark('DATABuildBegin');
            [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,selected,obj.CurrentMCS,obj.sequence(),cfg.Fast.SessionToken);
            age=obj.now(now)-obj.SentAt+cfg.Fast.TXLeadSeconds;
            obj.LastAgeSeconds=age; obj.LastAgeSequence=obj.sequence();
            obj.Current=struct('Cycle',obj.Cycle,'Sequence',obj.sequence(), ...
                'CSIAgeSeconds',age,'Channel',h,'Selected',selected,'Precoder',w, ...
                'Frame',meta,'Feedback',obj.Reports,'Bootstrap',~usable,'TransmitAt',buildAt);
            if usable && age>cfg.MU.MaxCSIAgeSeconds
                if obj.RecoveryEnabled
                    % The next attempt sees the expired cache and bootstraps;
                    % no stale waveform is queued, even with zero pacing.
                    obj.abandon("CSI age limit exceeded after embedded DATA construction",obj.now(now));
                    return;
                end
                error('sdr:ofdm:MUFastStaleCSI','Cached CSI expired during DATA construction.');
            end
            block=complex(zeros(8192,2)); block(1:size(wave,1),:)=wave;
            obj.Outbox{end+1}=struct('Kind',"DATA",'FrameSamples',size(wave,1),'Waveform',block);
            obj.DataFrames=obj.DataFrames+1;
            obj.LiveCounters.Data=obj.LiveCounters.Data+double(selected);
            if obj.LiveEnabled
                obj.LastVisualSequence=obj.sequence(); obj.LastConditionSequence=obj.sequence();
                obj.LastConditionNumbers=[];
                if usable
                    obj.LastConditionNumbers=zeros(size(h,1),1);
                    for carrier=1:size(h,1)
                        obj.LastConditionNumbers(carrier)=cond(reshape(h(carrier,:,:),2,2));
                    end
                end
            end
            obj.Phase="ack"; obj.StageAt=obj.now(now); obj.Buffer=complex(zeros(0,2));
            obj.resetReports(); obj.mark('DATAReady',age);
        end
        function receiveUE(obj,iq,now)
            % Pair adapter coalesces only reports ready in this push.
            % Each UE retains its own buffer, phase, channel and timeout.
            packets = cell(1,2); waves = []; count = 0;
            for user = 1:2
                peer = obj.Users{user}; peer.push(iq(:,user),now);
                [wave,packet] = peer.takeTX();
                if isempty(wave), continue; end
                if isempty(waves), waves=complex(zeros(8192,2,2)); end
                match = find(cellfun(@(p)p.Sequence==packet.Sequence,packets(1:count)),1);
                if isempty(match)
                    count = count+1; match = count; packets{match} = packet;
                end
                waves(:,user,match) = wave; %#ok<AGROW> Fixed 8192x2x2 allocation is deferred until the first report.
            end
            queued = cell(1,count);
            for index = 1:count
                packet = packets{index}; packet.Waveform = waves(:,:,index);
                queued{index} = packet;
            end
            obj.syncUsers();
            obj.Outbox = [obj.Outbox queued];
            if count>0, obj.Buffer = complex(zeros(0,2)); end
        end
        function syncUsers(obj)
            if obj.LiveEnabled
                states=cellfun(@(ue)ue.liveState(),obj.Users,'UniformOutput',false);
            else
                states=cellfun(@(ue)ue.snapshot(),obj.Users,'UniformOutput',false);
            end
            obj.Done = all(cellfun(@(s)s.Done,states));
            obj.Cycle = min(cellfun(@(s)s.Cycles,states));
            obj.Error = strjoin(string(cellfun(@(s)s.Error,states,'UniformOutput',false)),"");
            % Remove reports of a timed-out UE already drained into the adapter.
            epochs=cellfun(@(s)s.ProtocolEpoch,states);
            expired = cellfun(@(s)s.Done && strlength(s.Error)>0,states) | epochs~=obj.UserEpochs;
            obj.UserEpochs=epochs; obj.ProtocolEpoch=sum(epochs);
            keep = true(size(obj.Outbox));
            if any(expired)
                for index = 1:numel(obj.Outbox)
                    obj.Outbox{index}.Waveform(:,expired) = 0;
                    keep(index) = any(obj.Outbox{index}.Waveform(:));
                end
                obj.Outbox = obj.Outbox(keep);
            end
            if all(cellfun(@(s)s.Phase=="complete",states))
                obj.Phase = "complete";
            elseif any(cellfun(@(s)s.Phase=="data",states))
                obj.Phase = "data";
            else
                obj.Phase = "sounding";
            end
            if obj.LiveEnabled
                for user=1:2
                    state=states{user};
                    if state.DataCount<=obj.UserDataCounts(user), continue; end
                    obj.UserDataCounts(user)=state.DataCount;
                    packet=state.LastData;
                    index=find(cellfun(@(row)row.Cycle==packet.Cycle,obj.Data),1);
                    if isempty(index)
                        index=numel(obj.Data)+1;
                        obj.Data{index}=struct('Cycle',packet.Cycle,'Sequence',packet.Sequence,'Receivers',{{[],[]}});
                    end
                    obj.Data{index}.Receivers{user}=packet.Receiver;
                end
                obj.Data=obj.Data(max(1,end-obj.HistoryLimit+1):end);
                return;
            end
            % Keep the legacy result view; missing UE data remains explicitly absent.
            count=0;
            for user=1:2
                for index=1:numel(states{user}.Data)
                    count=max(count,states{user}.Data{index}.Cycle);
                end
            end
            obj.Data = cell(1,count);
            for cycle = 1:count
                receivers = cell(1,2);
                for user = 1:2
                    for index=1:numel(states{user}.Data)
                        packet=states{user}.Data{index};
                        if packet.Cycle==cycle && packet.Sequence==obj.Config.Fast.Sequence+2*(cycle-1)
                            receivers{user}=packet.Receiver;
                        end
                    end
                end
                obj.Data{cycle} = struct('Cycle',cycle, ...
                    'Sequence',obj.Config.Fast.Sequence+2*(cycle-1),'Receivers',{receivers});
            end
        end
    end
end

function settings=feedbackAuditSettings(cfg)
% Validate the small opt-in schema independently of full I/O profiling.
settings=struct('Enabled',false,'MaxFeedbackRecords',4096);
if isfield(cfg.Fast,'FeedbackAudit')
    custom=cfg.Fast.FeedbackAudit;
    assert(isstruct(custom) && isscalar(custom), ...
        'sdr:ofdm:MUFastFeedbackAudit','Fast.FeedbackAudit must be a scalar struct.');
    names=fieldnames(custom);
    assert(all(ismember(names,fieldnames(settings))), ...
        'sdr:ofdm:MUFastFeedbackAudit','Unknown Fast.FeedbackAudit setting.');
    for k=1:numel(names), settings.(names{k})=custom.(names{k}); end
end
validateattributes(settings.Enabled,{'logical'},{'scalar'});
validateattributes(settings.MaxFeedbackRecords,{'double'}, ...
    {'scalar','real','finite','integer','>=',0,'<=',16384});
end
