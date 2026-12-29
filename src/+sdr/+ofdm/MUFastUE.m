classdef MUFastUE < handle
    %MUFASTUE Independent scalar-IQ UE; device/channel routing is external.
    properties (SetAccess=private)
        Config
        UserID
        Phase = "sounding"
        Cycle = 1
        Done = false
        Error = ""
        Buffer = complex(zeros(0,1))
        Channel
        Data = {}
        RXBlocks = 0
        TXBlocks = 0
        ProtocolEpoch = 0
        RecoveryCount = 0
        Recoveries = {}
        ExchangeCapture = struct()
        ExchangeCaptureArchive = {}
    end
    properties (Access=private)
        Outbox = {}
        StageAt = 0
        NowFcn = []
        StageProfiler = []
        Trace = []
        FeedbackPlan
        SoundingScales
        SoundingState = []
        PreambleState = []
        RecoveryEnabled = false
        MinimumGrantCycle = 1
        LiveEnabled = false
        HistoryLimit = 200
        ScaleCycles = []
        LastReceiver = struct()
        LastDataSequence = NaN
        AccountedCycle = 0
        LiveCounters = struct('Data',[0 0],'ACK',[0 0],'NACK',[0 0],'Lost',[0 0],'Received',[0 0])
        Smoother = []
        RecommendedMCS = 1
        SmoothedSINRdB = NaN
        MCSRecoveryACKsRemaining = 0
        ACMPolicy
        MCSMarginDb = 0
        EffectiveSINRdB = NaN
        EmbeddedCSI = false
        CaptureSettings
        CapturePushedSamples = 0
        CaptureRows = cell(1,8)
        CaptureRowCount = 0
        CaptureArchiveCount = 0
        CaptureArchiveOverflow = false
    end
    methods
        function obj = MUFastUE(cfg,user,nowFcn,stageProfile,trace)
            validateattributes(user,{'double'},{'scalar','integer','>=',1,'<=',2});
            limits=sdr.ofdm.muFastLimits(cfg);
            validateattributes(cfg.Fast.MaxCycles,{'double'},{'scalar','integer','>=',1,'<=',limits.MaxCycles});
            validateattributes(cfg.Fast.Sequence,{'double'},{'scalar','integer','>=',0,'<=',32760});
            assert(cfg.MU.CSIQuantizationBits==8 && cfg.Nfft==64 && cfg.SampleRateHz==1e6, ...
                'sdr:ofdm:MUFastConfig','Use FFT64/Fs1MHz and 8-bit CSI.');
            obj.Config = cfg; obj.UserID = user;
            obj.CaptureSettings=sdr.ofdm.muFastExchangeCaptureConfig(cfg);
            if obj.CaptureSettings.Enabled
                obj.ExchangeCapture=struct('Enabled',true,'TargetCycle',obj.CaptureSettings.Cycle, ...
                    'UserID',user,'SessionToken',cfg.Fast.SessionToken,'Sounding',struct(), ...
                    'DATA',struct(),'Complete',false,'HardwareIQTimestampsAvailable',false);
                obj.ExchangeCapture.Mode=obj.CaptureSettings.Mode;
                if obj.CaptureSettings.Mode=="first-error"
                    obj.ExchangeCaptureArchive=cell(1,obj.CaptureSettings.ArchiveCapacity);
                end
            end
            obj.EmbeddedCSI=sdr.ofdm.muFastEmbeddedCSI(cfg);
            if obj.EmbeddedCSI, obj.Phase="data"; end
            obj.RecommendedMCS=cfg.MU.InitialMCS;
            obj.ACMPolicy=outerLoopPolicy(cfg.Adaptive);
            if cfg.MU.AdaptMCS, obj.Smoother=sdr.ofdm.SNRSmoother(cfg.Adaptive); end
            obj.LiveEnabled=limits.Enabled; obj.HistoryLimit=limits.HistoryPackets;
            obj.RecoveryEnabled=sdr.ofdm.muFastRecoveryEnabled(cfg);
            obj.FeedbackPlan = sdr.ofdm.muFastFeedbackPlan(cfg);
            obj.Channel = ones(numel(cfg.ActiveCarriers),2);
            if nargin>=3, obj.NowFcn = nowFcn; end
            if nargin>=4, obj.StageProfiler = stageProfile; end
            if nargin>=5, obj.Trace = trace; end
            % Sequence changes header/CRC, peak and CP energy: prepare each cycle.
            guard = obj.span('UE.PrepareSoundingScale'); %#ok<NASGU>
            cycles=1:cfg.Fast.MaxCycles;
            if obj.LiveEnabled, cycles=1:min(2,cfg.Fast.MaxCycles); end
            obj.ScaleCycles=cycles; obj.SoundingScales=zeros(size(cycles));
            if ~obj.EmbeddedCSI
                for index=1:numel(cycles), obj.SoundingScales(index)=obj.calculateScale(cycles(index)); end
            end
        end
        function begin(obj,now)
            obj.StageAt = now;
        end
        function push(obj,iq,now,metadata)
            if nargin<4, metadata=struct(); end
            obj.poll(obj.now(now));
            if obj.Done, return; end
            validateattributes(iq,{'double','single'},{'column','finite'});
            if obj.CaptureSettings.Enabled && (obj.CaptureSettings.Mode=="first-error" ...
                    || (~obj.ExchangeCapture.Complete && obj.Cycle<=obj.CaptureSettings.Cycle))
                obj.observeCaptureBlock(size(iq,1),now,metadata);
            end
            obj.RXBlocks = obj.RXBlocks+1;
            removed=0;
            obj.Buffer = [obj.Buffer;double(iq)];
            if size(obj.Buffer,1)>16384
                removed = size(obj.Buffer,1)-16384;
                obj.Buffer(1:removed,:) = [];
                if ~isempty(obj.SoundingState) && obj.SoundingState.Frame.StartSample>removed
                    obj.SoundingState.Frame.StartSample = obj.SoundingState.Frame.StartSample-removed;
                    obj.SoundingState.InputSamples = obj.SoundingState.InputSamples-removed;
                else
                    obj.SoundingState = [];
                end
            end
            cfg = obj.Config; sequence = obj.sequence();
            cfg.MURadio.SoundingSequences = sequence+[0 1];
            guard = obj.span('UE.ListenGate'); %#ok<NASGU>
            [present,crop,obj.PreambleState] = sdr.ofdm.muFastPreamblePresent( ...
                obj.Buffer,cfg,obj.PreambleState,removed);
            preamble = [present crop]; clear guard;
            if ~present && isempty(obj.SoundingState)
                % Decoder helpers would reject this same idle/noise window.
                % A cached grant may still need its remaining LTF samples.
                obj.poll(obj.now(now));
                return;
            end
            if obj.Phase=="sounding"
                obj.acquireGrant(cfg,now,obj.Cycle,preamble);
            else
                guard = obj.span('UE.DecodeDATA'); %#ok<NASGU>
                expected=sequence;
                if obj.EmbeddedCSI && obj.RecoveryEnabled, expected=[]; end
                received = sdr.ofdm.muFastDataReceive(obj.Buffer,cfg,obj.UserID,expected,cfg.Fast.SessionToken,preamble);
                clear guard;
                if received.HeaderValid && received.EndSample<=size(obj.Buffer,1)
                    if obj.CaptureSettings.Enabled ...
                            && (obj.CaptureSettings.Mode=="first-error" || obj.Cycle==obj.CaptureSettings.Cycle) ...
                            && isempty(fieldnames(obj.ExchangeCapture.DATA))
                        row=obj.captureWindow(received.StartSample,received.EndSample);
                        row.Sequence=received.Sequence; row.Cycle=obj.Cycle;
                        row.Receiver=received; row.HostSeconds=obj.now(now);
                        obj.ExchangeCapture.DATA=row;
                        obj.ExchangeCapture.Complete=~isempty(fieldnames(obj.ExchangeCapture.Sounding));
                        if obj.CaptureSettings.Mode=="first-error", obj.archiveExchange(); end
                    end
                    if obj.EmbeddedCSI
                        cycle=1+(received.Sequence-cfg.Fast.Sequence)/2;
                        if cycle<max(obj.Cycle,obj.MinimumGrantCycle)
                            obj.Buffer(1:received.EndSample)=[]; obj.PreambleState=[]; return;
                        end
                        if ~received.CSIValid, return; end
                        if cycle>obj.Cycle
                            obj.noteRecovery("Forward DATA header",obj.now(now),cycle);
                            obj.Outbox={}; obj.Cycle=cycle;
                        end
                        sequence=received.Sequence; obj.Channel=received.Channel;
                    end
                    obj.Data{end+1} = struct('Cycle',obj.Cycle,'Sequence',sequence,'Receiver',received);
                    if obj.LiveEnabled
                        obj.Data=obj.Data(max(1,end-obj.HistoryLimit+1):end);
                        obj.LastReceiver=received; obj.LastDataSequence=sequence;
                        user=obj.UserID;
                        obj.LiveCounters.Received(user)=obj.LiveCounters.Received(user)+1;
                        obj.LiveCounters.Data(user)=obj.LiveCounters.Data(user)+double(received.Valid);
                        obj.LiveCounters.ACK(user)=obj.LiveCounters.ACK(user)+double(received.Valid);
                        obj.LiveCounters.NACK(user)=obj.LiveCounters.NACK(user)+double(received.Selected && ~received.Valid);
                        obj.AccountedCycle=max(obj.AccountedCycle,obj.Cycle);
                    end
                    guard = obj.span('UE.BuildACK'); %#ok<NASGU>
                    reportSINR=0;
                    if cfg.MU.AdaptMCS && received.Selected
                        raw=received.SINRdB;
                        if ~isfinite(raw), raw=-120; end
                        obj.SmoothedSINRdB=obj.Smoother.update(raw,obj.now(now));
                        if obj.ACMPolicy.Enabled
                            if received.Valid
                                obj.MCSMarginDb=max(0,obj.MCSMarginDb-obj.ACMPolicy.ACKStepDb);
                            else
                                obj.MCSMarginDb=min(obj.ACMPolicy.MaxMarginDb, ...
                                    obj.MCSMarginDb+obj.ACMPolicy.NACKStepDb);
                            end
                        end
                        obj.EffectiveSINRdB=obj.SmoothedSINRdB-obj.MCSMarginDb;
                        obj.RecommendedMCS=sdr.ofdm.recommendMCS(obj.EffectiveSINRdB,received.MCS,cfg.Adaptive);
                        if ~received.Valid
                            % Training SINR cannot explain every payload error.
                            obj.RecommendedMCS=min(obj.RecommendedMCS,max(0,received.MCS-1));
                            obj.MCSRecoveryACKsRemaining=cfg.Adaptive.FeedbackTimeoutCycles;
                        elseif obj.MCSRecoveryACKsRemaining>0
                            % Require consecutive successful deliveries before probing up again.
                            obj.RecommendedMCS=min(obj.RecommendedMCS,received.MCS);
                            obj.MCSRecoveryACKsRemaining=obj.MCSRecoveryACKsRemaining-1;
                        end
                        reportSINR=obj.SmoothedSINRdB;
                    end
                    obj.feedback(sequence+32768,logical(received.Valid),'ACK',obj.RecommendedMCS,reportSINR); clear guard;
                    obj.mark('ACKReady'); obj.Cycle = obj.Cycle+1;
                    if obj.Cycle>cfg.Fast.MaxCycles, obj.Done = true; obj.Phase = "complete";
                    else
                        obj.Phase = "sounding";
                        if obj.EmbeddedCSI, obj.Phase="data"; end
                        obj.StageAt = obj.now(now);
                    end
                    obj.Buffer = complex(zeros(0,1));
                    obj.SoundingState = [];
                    obj.PreambleState = [];
                elseif ~obj.EmbeddedCSI && obj.RecoveryEnabled && obj.Cycle<cfg.Fast.MaxCycles
                    % A retry after lost CSI can arrive before this UE's timeout.
                    obj.acquireGrant(cfg,now,obj.Cycle+1,preamble);
                end
            end
            obj.poll(obj.now(now));
        end
        function [wave,packet] = takeTX(obj)
            wave = []; packet = struct([]);
            if ~isempty(obj.NowFcn), obj.poll(obj.NowFcn()); end
            if isempty(obj.Outbox), return; end
            assert(obj.TXBlocks<obj.Config.Fast.MaxTXBlocks, ...
                'sdr:ofdm:MUFastBudget','TX block budget exceeded.');
            packet = obj.Outbox{1}; obj.Outbox(1) = [];
            wave = packet.Waveform; packet = rmfield(packet,'Waveform');
            obj.TXBlocks = obj.TXBlocks+1;
        end
        function changed = poll(obj,now)
            changed=false;
            if obj.Done || (obj.Cycle==1 && obj.TXBlocks==0 ...
                    && (obj.Phase=="sounding" || obj.EmbeddedCSI)), return; end
            if obj.EmbeddedCSI && obj.RecoveryEnabled, return; end
            if obj.RecoveryEnabled && obj.Phase=="sounding", return; end
            if now-obj.StageAt>obj.Config.Fast.PacketTimeoutSeconds
                changed=true;
                if obj.RecoveryEnabled
                    obj.noteRecovery("Packet stage timeout: "+obj.Phase,now,obj.Cycle);
                    obj.Outbox={}; obj.Buffer=complex(zeros(0,1)); obj.SoundingState=[];
                    obj.PreambleState=[];
                    obj.Phase="sounding"; obj.StageAt=now; return;
                end
                obj.Error = "Packet stage timeout: "+obj.Phase; obj.Done = true;
                obj.Outbox = {};
            end
        end
        function yes = canDiscardRX(obj)
            yes=obj.RecoveryEnabled && ~obj.Done && isempty(obj.Outbox);
        end
        function resyncRX(obj)
            % Lose only unfinished IQ; keep validated packets and queued TX.
            obj.Buffer=complex(zeros(0,1)); obj.SoundingState=[]; obj.PreambleState=[];
        end
        function yes = hasPendingTX(obj)
            yes=~isempty(obj.Outbox);
        end
        function changed = discardRX(obj,now)
            changed=false;
            if ~obj.canDiscardRX(), return; end
            % Old queued IQ is not proof that the expected DATA was lost.
            % Preserve the transaction and its original timeout after resync.
            obj.noteRecovery("RX backlog resync",obj.now(now),obj.Cycle,false);
            obj.resyncRX();
            changed=true;
        end
        function output = snapshot(obj)
            output = struct('UserID',obj.UserID,'Phase',obj.Phase,'Cycles',obj.Cycle, ...
                'Done',obj.Done,'Error',obj.Error,'RXBlocks',obj.RXBlocks, ...
                'TXBlocks',obj.TXBlocks,'Channel',obj.Channel,'Data',{obj.Data});
            output.ProtocolEpoch=obj.ProtocolEpoch; output.RecoveryCount=obj.RecoveryCount;
            output.Recoveries=obj.Recoveries;
            output.MinimumGrantCycle=obj.MinimumGrantCycle;
            output.ACM=obj.acmSnapshot();
            if obj.LiveEnabled, output.Counters=obj.LiveCounters; end
            if obj.CaptureSettings.Enabled, output.ExchangeCapture=obj.ExchangeCapture; end
            if obj.CaptureSettings.Enabled && obj.CaptureSettings.Mode=="first-error"
                output.ExchangeCaptureArchive=obj.ExchangeCaptureArchive(1:obj.CaptureArchiveCount);
                output.ExchangeCaptureArchiveOverflow=obj.CaptureArchiveOverflow;
            end
        end
        function output = liveSnapshot(obj,now)
            user=struct('UserID',obj.UserID,'Sequence',obj.LastDataSequence,'Valid',false, ...
                'HeaderValid',false,'Selected',false,'Failure',"", ...
                'SINRdB',NaN,'EVMPct',NaN,'Symbols',[], ...
                'InputPSD',[],'FrequencyHz',(-obj.Config.Nfft/2:obj.Config.Nfft/2-1).'*obj.Config.SampleRateHz/obj.Config.Nfft, ...
                'Phase',obj.Phase,'Cycle',obj.Cycle,'MCS',NaN, ...
                'RecommendedMCS',obj.RecommendedMCS,'SmoothedSINRdB',obj.SmoothedSINRdB);
            if ~isempty(fieldnames(obj.LastReceiver))
                names={'Valid','HeaderValid','Selected','Failure','SINRdB','EVMPct','Symbols','InputPSD','MCS'};
                for k=1:numel(names), user.(names{k})=obj.LastReceiver.(names{k}); end
            end
            counters=obj.LiveCounters; counters.TX=obj.TXBlocks; counters.RX=obj.RXBlocks;
            output=struct('Role',"ue",'ElapsedSeconds',now,'Phase',obj.Phase,'Cycle',obj.Cycle, ...
                'Sequence',obj.LastDataSequence,'ExpectedSequence',obj.sequence(),'Counters',counters, ...
                'Users',user,'FeedbackSymbols',{{[],[]}},'FeedbackSequences',[NaN NaN], ...
                'ConditionNumbers',[],'ConditionSequence',NaN,'CSIage',NaN,'CSIageSequence',NaN, ...
                'Done',obj.Done,'Error',obj.Error);
            output.ACM=obj.acmSnapshot();
        end
        function state = liveState(obj)
            % Cheap adapter status: do not copy retained packet histories per push.
            state=struct('Done',obj.Done,'Phase',obj.Phase,'Cycles',obj.Cycle,'Error',obj.Error, ...
                'ProtocolEpoch',obj.ProtocolEpoch,'DataCount',sum(obj.LiveCounters.Received), ...
                'LastData',struct());
            if ~isempty(obj.Data), state.LastData=obj.Data{end}; end
        end
    end
    methods (Access=private)
        function state=acmSnapshot(obj)
            state=struct('Policy',obj.ACMPolicy,'MarginDb',obj.MCSMarginDb, ...
                'SmoothedSINRdB',obj.SmoothedSINRdB,'EffectiveSINRdB',obj.EffectiveSINRdB, ...
                'RecoveryACKsRemaining',obj.MCSRecoveryACKsRemaining, ...
                'RecommendedMCS',obj.RecommendedMCS);
        end
        function archiveExchange(obj)
            c=obj.ExchangeCapture;
            if isempty(fieldnames(c.Sounding)) && isempty(fieldnames(c.DATA)), return; end
            if obj.CaptureArchiveCount>0 ...
                    && obj.ExchangeCaptureArchive{obj.CaptureArchiveCount}.TargetCycle==c.TargetCycle
                obj.ExchangeCaptureArchive{obj.CaptureArchiveCount}=c;
            elseif obj.CaptureArchiveCount<obj.CaptureSettings.ArchiveCapacity
                obj.CaptureArchiveCount=obj.CaptureArchiveCount+1;
                obj.ExchangeCaptureArchive{obj.CaptureArchiveCount}=c;
            else
                obj.CaptureArchiveOverflow=true; % Observation failure never changes PHY.
            end
        end
        function observeCaptureBlock(obj,count,now,metadata)
            first=obj.CapturePushedSamples;
            obj.CapturePushedSamples=first+count; obj.CaptureRowCount=obj.CaptureRowCount+1;
            nativeIndex=NaN; elapsed=NaN; discontinuity=false;
            if isstruct(metadata) && isscalar(metadata)
                if isfield(metadata,'Index'), nativeIndex=metadata.Index; end
                if isfield(metadata,'ElapsedSeconds'), elapsed=metadata.ElapsedSeconds; end
                if isfield(metadata,'Discontinuity'), discontinuity=logical(metadata.Discontinuity); end
            end
            nativeValid=isnumeric(nativeIndex) && isscalar(nativeIndex) && isfinite(nativeIndex) ...
                && nativeIndex>=1 && nativeIndex==fix(nativeIndex) && count==obj.Config.Fast.BlockSamples;
            nativeFirst=NaN;
            if nativeValid, nativeFirst=(nativeIndex-1)*obj.Config.Fast.BlockSamples; end
            row=struct('PushFirstSample0',first,'Samples',count,'NativeIndex',nativeIndex, ...
                'NativeFirstSample0',nativeFirst,'NativeMappingAvailable',nativeValid, ...
                'NativeElapsedSeconds',elapsed,'HostPushSeconds',now,'Discontinuity',discontinuity);
            obj.CaptureRows{mod(obj.CaptureRowCount-1,8)+1}=row;
        end
        function row=captureWindow(obj,first,last)
            requested=last-first+1; last=min(last,first+8191);
            bufferFirst0=obj.CapturePushedSamples-size(obj.Buffer,1);
            windowFirst0=bufferFirst0+first-1; windowLast0=bufferFirst0+last-1;
            positions=max(1,obj.CaptureRowCount-7):obj.CaptureRowCount;
            kept=cell(1,8); count=0; covered=0;
            for index=positions
                entry=obj.CaptureRows{mod(index-1,8)+1};
                lo=max(windowFirst0,entry.PushFirstSample0);
                hi=min(windowLast0,entry.PushFirstSample0+entry.Samples-1);
                if hi<lo, continue; end
                count=count+1; kept{count}=entry; covered=covered+hi-lo+1;
            end
            mapping=struct([]); if count>0, mapping=[kept{1:count}]; end
            complete=covered==last-first+1;
            nativeComplete=complete && count>0 && all([mapping.NativeMappingAvailable]) ...
                && all(diff([mapping.NativeIndex])==1) && ~any([mapping.Discontinuity]);
            nativeFirst=NaN; nativeLast=NaN;
            if nativeComplete
                nativeFirst=mapping(1).NativeFirstSample0+windowFirst0-mapping(1).PushFirstSample0;
                nativeLast=mapping(end).NativeFirstSample0+windowLast0-mapping(end).PushFirstSample0;
            end
            row=struct('IQ',obj.Buffer(first:last),'AbsoluteInBufferFirst',first, ...
                'AbsoluteInBufferLast',last,'PushFirstSample0',windowFirst0,'PushLastSample0',windowLast0, ...
                'NativeFirstSample0',nativeFirst,'NativeLastSample0',nativeLast, ...
                'NativeCoverageComplete',nativeComplete,'PushCoverageComplete',complete, ...
                'Truncated',requested>8192,'MetadataRows',mapping);
        end
        function acquireGrant(obj,cfg,now,firstCycle,preamble)
            if nargin<5, preamble=[]; end
            firstCycle=max(firstCycle,obj.MinimumGrantCycle);
            if firstCycle>cfg.Fast.MaxCycles, return; end
            if obj.RecoveryEnabled
                cfg.MURadio.SoundingAcceptSequences=cfg.Fast.Sequence+2*((firstCycle:cfg.Fast.MaxCycles)-1);
            end
            guard=obj.span('UE.Sound.User'); %#ok<NASGU>
            capture=obj.CaptureSettings.Enabled && (obj.CaptureSettings.Mode=="first-error" ...
                || (obj.Cycle<=obj.CaptureSettings.Cycle && isempty(fieldnames(obj.ExchangeCapture.Sounding))));
            [local,obj.SoundingState]=sdr.ofdm.muFastSoundingReceive( ...
                obj.Buffer,cfg,obj.StageProfiler,obj.UserID,obj.SoundingState,preamble,capture);
            clear guard;
            if ~local.Valid, return; end
            cycle=1+(local.GrantSequence-cfg.Fast.Sequence)/2;
            if cycle~=obj.Cycle
                obj.noteRecovery("Forward sounding grant",obj.now(now),cycle);
                obj.Outbox={}; obj.Cycle=cycle;
            end
            obj.mark('PilotValid'); obj.Channel=local.H/obj.soundingScale(obj.Cycle);
            if capture && obj.CaptureSettings.Mode=="first-error"
                if ~obj.ExchangeCapture.Complete, obj.archiveExchange(); end
                obj.ExchangeCapture.TargetCycle=cycle; obj.ExchangeCapture.Sounding=struct();
                obj.ExchangeCapture.DATA=struct(); obj.ExchangeCapture.Complete=false;
            end
            if capture && (obj.CaptureSettings.Mode=="first-error" || cycle==obj.CaptureSettings.Cycle)
                row=obj.captureWindow(local.Observation.AbsoluteInBufferFirst,local.Observation.AbsoluteInBufferLast);
                row.Observation=local.Observation; row.Sequence=local.GrantSequence; row.Cycle=cycle;
                row.UnquantizedHNormalized=obj.Channel; row.SoundingScale=obj.soundingScale(cycle);
                row.HostSeconds=obj.now(now); obj.ExchangeCapture.Sounding=row;
            end
            obj.mark('CSIBuildBegin'); guard=obj.span('UE.BuildCSI'); %#ok<NASGU>
            obj.feedback(obj.sequence(),false,'CSI'); clear guard;
            obj.Phase="data"; obj.StageAt=obj.now(now);
            obj.Buffer=complex(zeros(0,1)); obj.SoundingState=[]; obj.mark('CSIReady');
            obj.PreambleState=[];
        end
        function noteRecovery(obj,reason,now,nextCycle,accountLoss)
            if nargin<5, accountLoss=true; end
            if obj.LiveEnabled && accountLoss
                through=nextCycle-1;
                if obj.Phase=="data", through=max(through,obj.Cycle); end
                missed=max(0,through-obj.AccountedCycle);
                obj.LiveCounters.Lost(obj.UserID)=obj.LiveCounters.Lost(obj.UserID)+missed;
                obj.AccountedCycle=max(obj.AccountedCycle,through);
            end
            obj.ProtocolEpoch=obj.ProtocolEpoch+1; obj.RecoveryCount=obj.RecoveryCount+1;
            if numel(obj.Recoveries)<64 || obj.LiveEnabled
                obj.Recoveries{end+1}=struct('Cycle',obj.Cycle,'NextCycle',nextCycle, ...
                    'Reason',reason,'TimeSeconds',now);
                if obj.LiveEnabled, obj.Recoveries=obj.Recoveries(max(1,end-obj.HistoryLimit+1):end); end
            end
            if accountLoss, obj.mark('PacketAbandoned');
            else, obj.mark('RXBacklogResync'); end
        end
        function feedback(obj,sequence,ack,kind,recommendation,sinrDb)
            cfg = obj.Config;
            if isfield(cfg.Fast,'FeedbackLimits')
                cfg.Radio.RMSAmplitude=cfg.Fast.FeedbackLimits.RMSAmplitude;
                cfg.Radio.PeakAmplitude=cfg.Fast.FeedbackLimits.PeakAmplitude;
            end
            if nargin<6, recommendation=cfg.MU.InitialMCS; sinrDb=0; end
            [period,control] = sdr.ofdm.muFDDFeedbackWaveform(cfg,obj.Channel,obj.UserID, ...
                sequence,cfg.Fast.SessionToken,ack,obj.StageProfiler,recommendation,sinrDb);
            ref = sdr.ofdm.training(control);
            plan = obj.FeedbackPlan;
            % Local offset only; an owner must supply the common timing anchor.
            offset = plan.UserOffsetsSamples(obj.UserID);
            assert(offset+ref.FrameLength<=8192,'sdr:ofdm:MUFastCapacity','Feedback slots exceed capacity.');
            wave = complex(zeros(plan.BurstSamples,1));
            wave(offset+(1:ref.FrameLength)) = period(1:ref.FrameLength,obj.UserID);
            obj.Outbox{end+1} = struct('UserID',obj.UserID,'Cycle',obj.Cycle, ...
                'Sequence',sequence,'Kind',string(kind),'Waveform',wave, ...
                'LayoutVersion',plan.Version,'SlotOffsetSamples',offset, ...
                'FrameSamples',ref.FrameLength,'HardwareTimed',false);
        end
        function value = sequence(obj)
            value = obj.Config.Fast.Sequence+2*(obj.Cycle-1);
        end
        function value = calculateScale(obj,cycle)
            cfg=obj.Config; cfg.MURadio.SoundingSequences=cfg.Fast.Sequence+2*(cycle-1)+[0 1];
            probe=sdr.ofdm.muSounding(cfg);
            value=min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(probe).^2,2))), ...
                cfg.Radio.PeakAmplitude/max(abs(probe(:))))*(1-8*eps);
        end
        function value = soundingScale(obj,cycle)
            index=find(obj.ScaleCycles==cycle,1);
            if isempty(index)
                value=obj.calculateScale(cycle);
                obj.ScaleCycles=[obj.ScaleCycles cycle]; obj.SoundingScales=[obj.SoundingScales value];
                if obj.LiveEnabled
                    obj.ScaleCycles=obj.ScaleCycles(max(1,end-1):end);
                    obj.SoundingScales=obj.SoundingScales(max(1,end-1):end);
                end
            else
                value=obj.SoundingScales(index);
            end
        end
        function value = now(obj,fallback)
            value = fallback;
            if ~isempty(obj.NowFcn), value = obj.NowFcn(); end
        end
        function guard = span(obj,name)
            guard = [];
            if ~isempty(obj.StageProfiler), guard = obj.StageProfiler.span(name,obj.UserID); end
        end
        function mark(obj,name)
            if ~isempty(obj.Trace)
                obj.Trace.record(name,char(obj.Phase),obj.Cycle,obj.sequence(),obj.RXBlocks,obj.UserID);
            end
        end
    end
end

function policy=outerLoopPolicy(parameters)
% Optional settings preserve a complete effective policy in every UE result.
policy=struct('Enabled',true,'TargetPER',.01,'NACKStepDb',3,'MaxMarginDb',12, ...
    'ACKStepDb',NaN);
names={'Enabled','TargetPER','NACKStepDb','MaxMarginDb'};
for index=1:numel(names)
    name=names{index}; fieldName=['CRCOuterLoop' name];
    if isfield(parameters,fieldName), policy.(name)=parameters.(fieldName); end
end
validateattributes(policy.Enabled,{'logical'},{'scalar'});
validateattributes(policy.TargetPER,{'double'},{'scalar','real','finite','>',0,'<',1});
validateattributes(policy.NACKStepDb,{'double'},{'scalar','real','finite','positive'});
validateattributes(policy.MaxMarginDb,{'double'},{'scalar','real','finite','nonnegative'});
policy.ACKStepDb=policy.NACKStepDb*policy.TargetPER/(1-policy.TargetPER);
end
