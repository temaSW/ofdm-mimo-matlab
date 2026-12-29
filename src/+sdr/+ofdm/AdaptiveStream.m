classdef AdaptiveStream < handle
    %ADAPTIVESTREAM New DATA and decoded BPSK feedback on bounded continuous IQ.
    % Self-reception or independent DATA sender / feedback receiver endpoints.
    properties (SetAccess=private)
        Config
        Role = "self"
        Profile
        Sequence = 0
        CurrentMCS = 0
        Stage = "data"
        AttemptedFrames = 0
        DeliveredFrames = 0
        DecodedFrames = 0
        DeliveredBits = 0
        CRCFailures = 0
        MissingDataFrames = 0
        SequenceRejects = 0
        FeedbackAccepted = 0
        FeedbackSent = 0
        Timeouts = 0
        Discontinuities = 0
        StaleControls = 0
        DuplicateFrames = 0
        MaxRxQueuedSamples = 0
        CalibrationFrames = 0
        CalibrationBits = 0
        CalibrationCycles = 0
        History = struct('Sequence',{},'TxMCS',{},'NextMCS',{}, ...
            'HeaderValid',{},'PayloadCRCValid',{},'FeedbackAccepted',{},'ReportedSNRdB',{},'Timeout',{},'Calibrating',{})
        Diagnostics = struct('Sequence',{},'MCS',{},'EVMPercent',{},'Frame',{},'Calibrating',{},'PayloadCRCValid',{})
        Finished = false
        LastTxLevel = struct()
        PeakLimitedPackets = 0
        MCSFrameCounts = zeros(1,6)
        PipelinedFeedback = false
    end
    properties (Access=private)
        SNRSmoother
        BlockSamples
        Factor
        ControlConfig
        ControlLength
        DataLength
        RxFIFO = complex(zeros(0,1))
        Coefficients = 1
        FilterState
        PendingHeader = struct([])
        DataStart = 0
        Outgoing = complex(zeros(0,1))
        TxState = struct('MCS',0,'MissedFeedback',0)
        Deadline = Inf
        TimeoutSeconds
        LastHeaderSequence = -1
        Seen = false(65536,1)
        AutoLevel = []
        AutoPlan = struct()
        HeaderValid = false
        PayloadValid = false
        CalibratingCycle = false
        PendingDataSentSeconds = NaN
        FirstEventSeconds = nan(1,4)
        LastEventSeconds = nan(1,4)
        EventCounts = zeros(1,4)
        TimedEventCounts = zeros(1,4)
        GapCounts = zeros(1,4)
        MaxGapSeconds = nan(1,4)
        FeedbackRTTCount = 0
        MaxFeedbackRTTSeconds = NaN
        LastFeedbackRTTSeconds = NaN
        DataIntervalSeconds = 0.04
        NextDataSeconds = 0
        FeedbackWindow = 16
        FeedbackQueueBlocks = 32
        Outstanding = struct('Sequence',{},'TxMCS',{},'SentSeconds',{},'Deadline',{},'PayloadBits',{})
        MaxOutstandingFeedback = 0
        FeedbackTrackingEvictions = 0
        FeedbackQueue = {}
        MaxFeedbackQueueDepth = 0
        FeedbackQueueDrops = 0
        LastAppliedFeedbackSequence = -1
        RecordTimeline = false
        DataTimeline = zeros(0,7)
        FeedbackTimeline = zeros(0,7)
        DataTimelineCount = 0
        FeedbackTimelineCount = 0
        DataTimelineTruncatedCount = 0
        FeedbackTimelineTruncatedCount = 0
    end
    methods
        function obj = AdaptiveStream(cfg,blockSamples,profile)
            if nargin<3, profile = sdr.PerformanceProfile(); end
            obj.Config = cfg; obj.Profile = profile;
            obj.SNRSmoother = sdr.ofdm.SNRSmoother(cfg.Adaptive);
            if isfield(cfg,'StreamRole'), obj.Role = string(cfg.StreamRole); end
            assert(isscalar(obj.Role) && any(obj.Role==["self","sender","receiver"]), ...
                'sdr:ofdm:StreamRole','Select self, sender or receiver stream role.');
            assert(obj.Role=="self" || ~isfield(cfg.Radio,'Normalization') || ...
                string(cfg.Radio.Normalization)~="auto",'sdr:ofdm:DistributedAutoLevel', ...
                'Distributed roles require explicit rms or peak normalization; feedback does not report remote RX peak/EVM.');
            if isfield(cfg.Radio,'Normalization') && string(cfg.Radio.Normalization)=="auto"
                plan = sdr.ofdm.autoTXPlan(cfg);
                plan.RxGainDb = cfg.Radio.RxGainDb;
                plan.TxGainDb = cfg.Radio.TxGainDb;
                plan.RxGainSource = string(cfg.Radio.RxGainSource);
                manual = ~isfield(cfg.Radio,'RxGainSource') || string(cfg.Radio.RxGainSource)=="Manual";
                plan.RxGainDbIsFixed = manual;
                plan.CenterFrequencyHz = cfg.Radio.CenterFrequencyHz;
                plan.SampleRateHz = cfg.SampleRateHz;
                plan.OversamplingFactor = cfg.Radio.OversamplingFactor;
                plan.Nfft = cfg.Nfft;
                plan.RateConversion = "host";
                if isfield(cfg.Radio,'RateConversion'), plan.RateConversion = string(cfg.Radio.RateConversion); end
                obj.AutoPlan = plan;
                obj.AutoLevel = sdr.ofdm.AutoTXLevel(plan,~manual);
            end
            obj.BlockSamples = blockSamples; obj.Factor = sdr.plutoHostFactor(cfg.Radio);
            obj.TimeoutSeconds = 1;
            if isfield(cfg,'StreamFeedbackTimeoutSeconds')
                obj.TimeoutSeconds = cfg.StreamFeedbackTimeoutSeconds;
            end
            validateattributes(obj.TimeoutSeconds,{'numeric'},{'scalar','finite','>=',0.1,'<=',10});
            if isfield(cfg,'StreamPipelinedFeedback'), obj.PipelinedFeedback = cfg.StreamPipelinedFeedback; end
            validateattributes(obj.PipelinedFeedback,{'logical'},{'scalar'});
            if obj.PipelinedFeedback
                assert(obj.Role~="self",'sdr:ofdm:PipelineRole','Pipelined feedback requires independent endpoints.');
                if isfield(cfg,'StreamDataIntervalSeconds'), obj.DataIntervalSeconds = cfg.StreamDataIntervalSeconds; end
                if isfield(cfg,'StreamFeedbackWindow'), obj.FeedbackWindow = cfg.StreamFeedbackWindow; end
                if isfield(cfg,'StreamFeedbackQueueBlocks'), obj.FeedbackQueueBlocks = cfg.StreamFeedbackQueueBlocks; end
                validateattributes(obj.DataIntervalSeconds,{'numeric'},{'scalar','finite','positive'});
                validateattributes(obj.FeedbackWindow,{'numeric'},{'scalar','integer','>=',1,'<=',256});
                validateattributes(obj.FeedbackQueueBlocks,{'numeric'},{'scalar','integer','>=',1,'<=',256});
                assert(obj.DataIntervalSeconds>=blockSamples/(cfg.SampleRateHz*obj.Factor), ...
                    'sdr:ofdm:PipelineRate','DATA interval must cover one transport block.');
                assert(obj.FeedbackWindow>=ceil(obj.TimeoutSeconds/obj.DataIntervalSeconds)+2, ...
                    'sdr:ofdm:PipelineWindow','Feedback window must cover timeout plus two DATA intervals.');
                if isfield(cfg,'StreamSeconds')
                    assert(ceil(cfg.StreamSeconds/obj.DataIntervalSeconds)+obj.FeedbackWindow<=65536, ...
                        'sdr:ofdm:PipelineSequence','Duration and DATA interval exhaust the 16-bit sequence space.');
                end
            end
            if isfield(cfg,'StreamRecordTimeline'), obj.RecordTimeline = cfg.StreamRecordTimeline; end
            validateattributes(obj.RecordTimeline,{'logical'},{'scalar'});
            if obj.RecordTimeline
                capacity = 65536;
                if obj.PipelinedFeedback && isfield(cfg,'StreamSeconds')
                    capacity = min(capacity,max(16,ceil(cfg.StreamSeconds/obj.DataIntervalSeconds)+16));
                end
                obj.DataTimeline = nan(capacity,7);
                obj.FeedbackTimeline = nan(capacity,7);
            end
            obj.ControlConfig = sdr.ofdm.controlConfig(cfg);
            obj.ControlConfig.MaxFrames = ceil(blockSamples/obj.Factor/512)+4;
            ref = sdr.ofdm.training(obj.ControlConfig); obj.ControlLength = ref.FrameLength;
            ref = sdr.ofdm.training(cfg); obj.DataLength = ref.FrameLength;
            assert(blockSamples>=obj.Factor*(obj.ControlLength+obj.DataLength+ ...
                2*cfg.GuardSamples+64),'sdr:ofdm:AdaptiveBlock', ...
                'A hardware block must fit one complete header and DATA packet.');
            sdr.ofdm.recommendMCS(0,0,cfg.Adaptive);
            if obj.Factor>1
                [~,obj.Coefficients] = sdr.resampleIQ(zeros(64*obj.Factor,1),1,obj.Factor);
            end
            obj.resetReceiver();
            if obj.Role=="receiver"
                obj.Stage = "listening";
            else
                obj.prepareCycle();
            end
        end
        function block = nextBlock(obj,elapsedSeconds)
            % The caller must enqueue each nonempty block exactly once.
            if obj.PipelinedFeedback
                block = obj.nextPipelinedBlock(elapsedSeconds);
                return;
            end
            block = obj.Outgoing; obj.Outgoing = complex(zeros(0,1));
            if ~isempty(block)
                obj.Deadline = elapsedSeconds+obj.TimeoutSeconds;
                if obj.Stage=="data"
                    obj.AttemptedFrames = obj.AttemptedFrames+1;
                    obj.PendingDataSentSeconds = elapsedSeconds;
                    obj.recordEvent(4,elapsedSeconds);
                end
                if obj.Role=="sender", obj.Stage = "feedback"; end
                if obj.Role=="receiver"
                    obj.FeedbackSent = obj.FeedbackSent+1;
                    obj.Stage = "listening"; obj.Deadline = Inf;
                end
            end
        end
        function advance(obj,elapsedSeconds)
            if obj.PipelinedFeedback
                expired = find([obj.Outstanding.Deadline]<=elapsedSeconds);
                for k = expired
                    obj.expirePipelined(obj.Outstanding(k));
                end
                obj.Outstanding(expired) = [];
                return;
            end
            if obj.Role~="receiver" && ~obj.Finished && elapsedSeconds>=obj.Deadline
                obj.Timeouts = obj.Timeouts+1;
                obj.finishCycle(false(0,1),true,elapsedSeconds);
            end
        end
        function accept(obj,block,discontinuity,elapsedSeconds)
            % Timestamps use the caller's session clock, never a local wall clock.
            if nargin<4, elapsedSeconds = NaN; end
            assert(isnumeric(elapsedSeconds) && isscalar(elapsedSeconds) && isreal(elapsedSeconds) && ...
                (isnan(elapsedSeconds) || (isfinite(elapsedSeconds) && elapsedSeconds>=0)), ...
                'sdr:ofdm:StreamTime','Elapsed seconds must be nonnegative finite or NaN.');
            timer = tic;
            if discontinuity
                obj.Discontinuities = obj.Discontinuities+1; obj.resetReceiver();
            end
            validateattributes(block,{'double'},{'column','finite'});
            if ~isempty(obj.AutoLevel) && ~isempty(block)
                obj.AutoLevel.observePeak(max([abs(real(block));abs(imag(block))]));
            end
            [filtered,obj.FilterState] = filter(obj.Coefficients,1,block,obj.FilterState);
            obj.RxFIFO = [obj.RxFIFO;filtered(1:obj.Factor:end)];
            obj.MaxRxQueuedSamples = max(obj.MaxRxQueuedSamples,numel(obj.RxFIFO));
            for attempt = 1:64
                if ~isempty(obj.PendingHeader)
                    last = obj.DataStart+obj.DataLength-1;
                    if last>numel(obj.RxFIFO), break; end
                    dataCfg = obj.Config; orders = [2 4 16 64 256 1024];
                    dataCfg.ModulationOrder = orders(obj.PendingHeader.MCS+1); dataCfg.MaxFrames = 1;
                    decoded = sdr.ofdm.receive(obj.RxFIFO(obj.DataStart:last),dataCfg,obj.Profile);
                    obj.handleData(decoded,dataCfg,elapsedSeconds);
                    obj.RxFIFO = obj.RxFIFO(last+1:end); obj.PendingHeader = struct([]);
                    continue;
                end
                decoded = sdr.ofdm.receive(obj.RxFIFO,obj.ControlConfig,obj.Profile);
                found = false;
                for k = 1:numel(decoded.Frames)
                    frame = decoded.Frames(k);
                    [packet,valid] = sdr.ofdm.decodeControl(frame.Bits);
                    if ~valid || ~sdr.ofdm.matchesControlAddress(packet,obj.Config), continue; end
                    found = true;
                    if packet.Type==1 && obj.Role~="sender" && packet.Sequence>obj.LastHeaderSequence
                        obj.LastHeaderSequence = packet.Sequence;
                        if obj.Role=="receiver"
                            obj.Sequence = packet.Sequence; obj.CurrentMCS = packet.MCS;
                            obj.HeaderValid = true; obj.Stage = "data";
                        end
                        obj.PendingHeader = packet;
                        obj.DataStart = frame.StartSample+obj.ControlLength+obj.Config.GuardSamples;
                        if obj.DataStart<1, obj.resetReceiver(); end
                        if packet.Sequence==obj.Sequence, obj.HeaderValid = true; end
                    else
                        if packet.Type==2 && obj.Role=="sender" && obj.PipelinedFeedback
                            obj.acceptPipelinedFeedback(packet,elapsedSeconds);
                        elseif packet.Type==2 && obj.Role~="receiver" && ...
                                packet.Sequence==obj.Sequence && obj.Stage=="feedback"
                            obj.finishCycle(sdr.ofdm.encodeControl(packet),false,elapsedSeconds);
                        else
                            obj.StaleControls = obj.StaleControls+1;
                        end
                        last = min(numel(obj.RxFIFO),frame.StartSample+obj.ControlLength-1);
                        obj.RxFIFO = obj.RxFIFO(last+1:end);
                    end
                    break;
                end
                if ~found
                    keep = 2*(obj.DataLength+obj.ControlLength);
                    if numel(obj.RxFIFO)>keep, obj.RxFIFO = obj.RxFIFO(end-keep+1:end); end
                    break;
                end
            end
            obj.Profile.stop('AdaptiveRxProcessing',timer);
        end
        function result = metrics(obj,seconds)
            evm = [obj.Diagnostics([obj.Diagnostics.PayloadCRCValid]).EVMPercent];
            result = struct('AttemptedFrames',obj.AttemptedFrames, ...
                'LastTxLevel',obj.LastTxLevel,'PeakLimitedPackets',obj.PeakLimitedPackets, ...
                'DeliveredFrames',obj.DeliveredFrames,'DecodedFrames',obj.DecodedFrames, ...
                'DeliveredPayloadBits',obj.DeliveredBits, ...
                'GoodputBitsPerSecond',obj.DeliveredBits/max(seconds,eps), ...
                'FeedbackAccepted',obj.FeedbackAccepted,'FeedbackSent',obj.FeedbackSent, ...
                'Timeouts',obj.Timeouts, ...
                'CRCFailures',obj.CRCFailures,'MissingDataFrames',obj.MissingDataFrames, ...
                'SequenceRejects',obj.SequenceRejects,'DuplicateFrames',obj.DuplicateFrames, ...
                'StaleControls',obj.StaleControls,'Discontinuities',obj.Discontinuities, ...
                'MCSFrameCounts',obj.MCSFrameCounts,'MaxRxQueuedLogicalSamples',obj.MaxRxQueuedSamples, ...
                'BER',NaN,'BERAvailable',false,'PER',NaN,'PERAvailable',false, ...
                'EVMMeanPercent',mean(evm),'EVMMaxPercent',max([NaN,evm]), ...
                'EVMRetainedFrames',numel(evm),'UnfinishedCycles',double(~obj.Finished));
            result.Role = obj.Role;
            result.DeliveryIsRemoteAcknowledgement = obj.Role=="sender";
            result.FeedbackRTTCount = obj.FeedbackRTTCount;
            result.MaxFeedbackRTTSeconds = obj.MaxFeedbackRTTSeconds;
            result.LastFeedbackRTTSeconds = obj.LastFeedbackRTTSeconds;
            eventNames = {'DecodedData','DeliveredData','Feedback','DataSent'};
            for k = 1:numel(eventNames)
                name = eventNames{k};
                result.(['First' name 'Seconds']) = obj.FirstEventSeconds(k);
                result.(['Last' name 'Seconds']) = obj.LastEventSeconds(k);
                result.([name 'TimingCount']) = obj.TimedEventCounts(k);
                result.([name 'GapCount']) = obj.GapCounts(k);
                result.(['Max' name 'GapSeconds']) = obj.MaxGapSeconds(k);
                age = NaN;
                if isfinite(obj.LastEventSeconds(k)) && seconds>=obj.LastEventSeconds(k)
                    age = seconds-obj.LastEventSeconds(k);
                end
                result.(['Last' name 'AgeSeconds']) = age;
            end
            result.FeedbackPending = obj.Role~="receiver" && obj.Stage=="feedback" && isfinite(obj.Deadline);
            result.FeedbackPendingSeconds = NaN;
            if result.FeedbackPending && isfinite(obj.PendingDataSentSeconds) && seconds>=obj.PendingDataSentSeconds
                result.FeedbackPendingSeconds = seconds-obj.PendingDataSentSeconds;
            end
            result.FeedbackTimeoutSeconds = obj.TimeoutSeconds;
            result.PipelinedFeedback = obj.PipelinedFeedback;
            result.DataIntervalSeconds = obj.DataIntervalSeconds;
            result.OutstandingFeedback = numel(obj.Outstanding);
            result.MaxOutstandingFeedback = obj.MaxOutstandingFeedback;
            result.FeedbackTrackingEvictions = obj.FeedbackTrackingEvictions;
            result.FeedbackQueueDepth = numel(obj.FeedbackQueue);
            result.MaxFeedbackQueueDepth = obj.MaxFeedbackQueueDepth;
            result.FeedbackQueueDrops = obj.FeedbackQueueDrops;
            if obj.PipelinedFeedback
                result.FeedbackPending = ~isempty(obj.Outstanding);
                result.FeedbackPendingSeconds = NaN;
                if result.FeedbackPending, result.FeedbackPendingSeconds = max(0,seconds-obj.Outstanding(1).SentSeconds); end
                result.UnfinishedCycles = numel(obj.Outstanding);
            end
            result.AutoTXLevel = struct('Enabled',false);
            result.CalibrationFrames = obj.CalibrationFrames;
            result.CalibrationBits = obj.CalibrationBits;
            result.CalibrationCycles = obj.CalibrationCycles;
            result.PayloadDeliveredFrames = obj.DeliveredFrames-obj.CalibrationFrames;
            result.PayloadDeliveredBits = obj.DeliveredBits-obj.CalibrationBits;
            result.PayloadGoodputBitsPerSecond = result.PayloadDeliveredBits/seconds;
            if ~isempty(obj.AutoLevel)
                result.AutoTXLevel = obj.AutoLevel.snapshot();
                result.AutoTXLevel.Enabled = true;
                result.AutoTXLevel.Plan = obj.AutoPlan;
            end
            if ~isempty(evm), result.EVMMaxPercent = max(evm); end
        end
        function result = timingLog(obj)
            % Return compact measured histories only after a bounded session.
            result = struct('Enabled',obj.RecordTimeline, ...
                'DataColumns',{{'ElapsedSeconds','Sequence','TxMCS','TrainingSNRdB', ...
                    'TrainingRMSAmplitude','EVMPercent','CRCValid'}}, ...
                'DataTimeline',obj.DataTimeline(1:obj.DataTimelineCount,:), ...
                'FeedbackColumns',{{'ElapsedSeconds','Sequence','OriginalTxMCS', ...
                    'ReportedSNRdB','RecommendedMCS','ACK','RTTSeconds'}}, ...
                'FeedbackTimeline',obj.FeedbackTimeline(1:obj.FeedbackTimelineCount,:), ...
                'DataTruncatedCount',obj.DataTimelineTruncatedCount, ...
                'FeedbackTruncatedCount',obj.FeedbackTimelineTruncatedCount, ...
                'TruncatedCount',obj.DataTimelineTruncatedCount+obj.FeedbackTimelineTruncatedCount);
        end
    end
    methods (Access=private)
        function resetReceiver(obj)
            obj.RxFIFO = complex(zeros(0,1)); obj.PendingHeader = struct([]);
            obj.FilterState = complex(zeros(numel(obj.Coefficients)-1,1));
        end
        function prepareCycle(obj)
            previousCalibration = obj.CalibratingCycle;
            if ~isempty(obj.AutoLevel)
                assert(~obj.AutoLevel.Failed,'sdr:ofdm:AutoCalibrationFailed', ...
                    'No valid level-calibration point was received. Check the channel or select manual rms.');
                level = obj.AutoLevel.beginCycle();
                obj.Config.Radio.AutoRMSAmplitude = level;
                obj.ControlConfig.Radio.AutoRMSAmplitude = level;
                obj.CalibratingCycle = obj.AutoLevel.Calibrating;
                if previousCalibration && ~obj.CalibratingCycle, obj.TxState.MCS = 0; end
            end
            obj.Stage = "data"; obj.CurrentMCS = obj.TxState.MCS;
            if obj.CalibratingCycle, obj.CurrentMCS = 0; end
            obj.HeaderValid = false; obj.PayloadValid = false; obj.Deadline = Inf;
            obj.PendingDataSentSeconds = NaN;
            cfg = obj.Config; orders = [2 4 16 64 256 1024]; cfg.ModulationOrder = orders(obj.CurrentMCS+1);
            count = (numel(cfg.ActiveCarriers)-numel(cfg.PilotCarriers)) ...
                *cfg.NumDataSymbols*log2(cfg.ModulationOrder);
            assert(count>32,'sdr:ofdm:StreamPayload','DATA must hold sequence, CRC and payload.');
            random = RandStream('mt19937ar','Seed',mod(cfg.Seed+obj.Sequence,2^32));
            body = logical(randi(random,[0 1],count-16,1));
            body = sdr.ofdm.stampDataIdentity(body,obj.Sequence,cfg);
            timer = tic;
            data = sdr.ofdm.transmit(cfg,[body;sdr.ofdm.crc16(body)],obj.Profile);
            header = obj.makeControl(struct('Type',1,'Sequence',obj.Sequence, ...
                'MCS',obj.CurrentMCS,'SNRdB',0,'ACK',false));
            obj.queue([zeros(cfg.GuardSamples,1);header;zeros(cfg.GuardSamples,1);data]);
            obj.Profile.stop('AdaptiveTxGeneration',timer);
        end
        function waveform = makeControl(obj,packet)
            packet = sdr.ofdm.addressControl(packet,obj.Config);
            bits = sdr.ofdm.encodeControl(packet);
            count = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                *obj.ControlConfig.NumDataSymbols;
            bits = [bits;false(count-numel(bits),1)];
            waveform = sdr.ofdm.transmit(obj.ControlConfig,bits,obj.Profile);
        end
        function queue(obj,waveform)
            feedbackQueue = obj.PipelinedFeedback && obj.Role=="receiver";
            assert(feedbackQueue || isempty(obj.Outgoing),'sdr:ofdm:AdaptiveQueue','Only one outgoing packet may wait.');
            if obj.Factor>1, waveform = sdr.resampleIQ(waveform,obj.Factor,1); end
            [waveform,obj.LastTxLevel] = sdr.ofdm.normalizeTX(waveform,obj.Config);
            obj.PeakLimitedPackets = obj.PeakLimitedPackets+double(obj.LastTxLevel.PeakLimited);
            if ~isempty(obj.AutoLevel) && obj.LastTxLevel.PeakLimited
                obj.AutoLevel.digitalLimit(obj.LastTxLevel.NominalRMSAmplitude);
            end
            assert(numel(waveform)<=obj.BlockSamples,'sdr:ofdm:AdaptiveBlock','Packet exceeds block.');
            block = complex(zeros(obj.BlockSamples,1));
            block(1:numel(waveform)) = waveform;
            if feedbackQueue
                if numel(obj.FeedbackQueue)>=obj.FeedbackQueueBlocks
                    obj.FeedbackQueue(1) = [];
                    obj.FeedbackQueueDrops = obj.FeedbackQueueDrops+1;
                end
                obj.FeedbackQueue{end+1} = block;
                obj.MaxFeedbackQueueDepth = max(obj.MaxFeedbackQueueDepth,numel(obj.FeedbackQueue));
            else
                obj.Outgoing = block;
            end
        end
        function handleData(obj,decoded,cfg,elapsedSeconds)
            packet = obj.PendingHeader; valid = false; snrDb = NaN;
            if ~isempty(decoded.Frames)
                frame = decoded.Frames(1);
                frame.SmoothedSNRdB = obj.SNRSmoother.update(frame.TrainingSNRdB,elapsedSeconds);
                [identityValid,sequence] = sdr.ofdm.matchesDataIdentity(frame.Bits,packet,cfg);
                crcValid = sdr.ofdm.checkCRC16(frame.Bits);
                valid = crcValid && identityValid;
                current = valid && packet.Sequence==obj.Sequence && obj.Stage=="data" ...
                    && ~obj.Seen(sequence+1);
                evm = NaN;
                ideal = reshape(sdr.ofdm.modulatePayload(frame.Bits,cfg.ModulationOrder,cfg),size(frame.Symbols));
                decisionEVM = 100*sqrt(mean(abs(frame.Symbols-ideal).^2,'all'));
                obj.recordTimeline(1,[elapsedSeconds,packet.Sequence,packet.MCS, ...
                    frame.TrainingSNRdB,frame.TrainingRMSAmplitude,decisionEVM,double(crcValid)]);
                if ~crcValid, obj.CRCFailures = obj.CRCFailures+1; end
                if crcValid && ~identityValid, obj.SequenceRejects = obj.SequenceRejects+1; end
                if isfinite(frame.SmoothedSNRdB), snrDb = frame.SmoothedSNRdB; end
                if valid && ~obj.Seen(sequence+1)
                    obj.Seen(sequence+1) = true;
                    obj.DeliveredFrames = obj.DeliveredFrames+1;
                    obj.recordEvent(2,elapsedSeconds);
                    addressBits = 8*double(isfield(cfg,'DataAddressing') && cfg.DataAddressing);
                    obj.DeliveredBits = obj.DeliveredBits+numel(frame.Bits)-32-addressBits;
                    if obj.CalibratingCycle && current
                        obj.CalibrationFrames = obj.CalibrationFrames+1;
                        obj.CalibrationBits = obj.CalibrationBits+numel(frame.Bits)-32-addressBits;
                    end
                    obj.MCSFrameCounts(packet.MCS+1) = obj.MCSFrameCounts(packet.MCS+1)+1;
                    evm = decisionEVM;
                elseif valid
                    obj.DuplicateFrames = obj.DuplicateFrames+1;
                end
                % Use the validated HEADER sequence even when DATA identity bits are corrupt.
                obj.DecodedFrames = obj.DecodedFrames+1;
                obj.recordEvent(1,elapsedSeconds);
                obj.Diagnostics(end+1) = struct('Sequence',packet.Sequence,'MCS',packet.MCS, ...
                    'EVMPercent',decisionEVM,'Frame',frame, ...
                    'Calibrating',obj.CalibratingCycle && packet.Sequence==obj.Sequence, ...
                    'PayloadCRCValid',valid);
                if numel(obj.Diagnostics)>12, obj.Diagnostics = obj.Diagnostics(end-11:end); end
                if ~isempty(obj.AutoLevel)
                    obj.AutoLevel.observe(frame.TrainingRMSAmplitude,0,current,snrDb,evm);
                end
            else
                obj.MissingDataFrames = obj.MissingDataFrames+1;
            end
            recommendation = packet.MCS;
            if isfinite(snrDb)
                recommendation = sdr.ofdm.recommendMCS(snrDb,packet.MCS,obj.Config.Adaptive);
            else
                snrDb = -32; % Report unavailable SNR without forcing a different MCS.
            end
            % This logical receiver sends a real BPSK IQ feedback frame.
            if (obj.PipelinedFeedback && obj.Role=="receiver") || ...
                    (packet.Sequence==obj.Sequence && obj.Stage=="data" && obj.Role~="sender")
                obj.PayloadValid = valid;
                response = struct('Type',2,'Sequence',packet.Sequence, ...
                    'MCS',recommendation,'SNRdB',snrDb,'ACK',valid);
                obj.queue([zeros(obj.Config.GuardSamples,1);obj.makeControl(response)]);
                obj.Stage = "feedback";
                % Deadline starts when this feedback block is handed to transport.
                obj.Deadline = Inf;
                if obj.Role=="receiver"
                    obj.History(end+1) = struct('Sequence',packet.Sequence,'TxMCS',packet.MCS, ...
                        'NextMCS',recommendation,'HeaderValid',true,'PayloadCRCValid',valid, ...
                        'FeedbackAccepted',false,'ReportedSNRdB',snrDb,'Timeout',false,'Calibrating',false);
                    if numel(obj.History)>1000, obj.History = obj.History(end-999:end); end
                end
            end
        end
        function finishCycle(obj,bits,timeout,elapsedSeconds)
            if obj.CalibratingCycle, obj.CalibrationCycles = obj.CalibrationCycles+1; end
            if ~isempty(obj.AutoLevel), obj.AutoLevel.endCycle(); end
            obj.TxState = sdr.ofdm.updateFeedback(obj.TxState,bits,obj.Sequence,obj.Config.Adaptive,obj.Config);
            if obj.CalibratingCycle, obj.TxState.MCS = 0; end
            obj.FeedbackAccepted = obj.FeedbackAccepted+double(obj.TxState.FeedbackAccepted);
            if obj.TxState.FeedbackAccepted
                obj.recordEvent(3,elapsedSeconds);
                [reply,~] = sdr.ofdm.decodeControl(bits);
                rtt = NaN;
                if isfinite(elapsedSeconds) && isfinite(obj.PendingDataSentSeconds) && elapsedSeconds>=obj.PendingDataSentSeconds
                    rtt = elapsedSeconds-obj.PendingDataSentSeconds;
                    obj.FeedbackRTTCount = obj.FeedbackRTTCount+1;
                    obj.LastFeedbackRTTSeconds = rtt;
                    if obj.FeedbackRTTCount==1, obj.MaxFeedbackRTTSeconds = rtt;
                    else, obj.MaxFeedbackRTTSeconds = max(obj.MaxFeedbackRTTSeconds,rtt); end
                end
                obj.recordTimeline(2,[elapsedSeconds,obj.Sequence,obj.CurrentMCS, ...
                    reply.SNRdB,reply.MCS,double(reply.ACK),rtt]);
            end
            if obj.Role=="sender" && obj.TxState.FeedbackAccepted
                [reply,~] = sdr.ofdm.decodeControl(bits);
                obj.HeaderValid = true; obj.PayloadValid = reply.ACK;
                if reply.ACK
                    obj.DeliveredFrames = obj.DeliveredFrames+1;
                    obj.recordEvent(2,elapsedSeconds);
                    orders = [2 4 16 64 256 1024];
                    count = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                        *obj.Config.NumDataSymbols*log2(orders(obj.CurrentMCS+1));
                    addressBits = 8*double(isfield(obj.Config,'DataAddressing') && obj.Config.DataAddressing);
                    obj.DeliveredBits = obj.DeliveredBits+count-32-addressBits;
                    obj.MCSFrameCounts(obj.CurrentMCS+1) = obj.MCSFrameCounts(obj.CurrentMCS+1)+1;
                end
            end
            obj.History(end+1) = struct('Sequence',obj.Sequence,'TxMCS',obj.CurrentMCS, ...
                'NextMCS',obj.TxState.MCS,'HeaderValid',obj.HeaderValid, ...
                'PayloadCRCValid',obj.PayloadValid,'FeedbackAccepted',obj.TxState.FeedbackAccepted, ...
                'ReportedSNRdB',obj.TxState.LastReportedSNRdB,'Timeout',timeout, ...
                'Calibrating',obj.CalibratingCycle);
            if numel(obj.History)>1000, obj.History = obj.History(end-999:end); end
            obj.Sequence = obj.Sequence+1;
            if obj.Sequence>65535, obj.Finished = true; obj.Outgoing = complex(zeros(0,1)); return; end
            obj.prepareCycle();
        end
        function block = nextPipelinedBlock(obj,elapsedSeconds)
            block = complex(zeros(0,1));
            if obj.Role=="receiver"
                if isempty(obj.FeedbackQueue), return; end
                block = obj.FeedbackQueue{1}; obj.FeedbackQueue(1) = [];
                obj.FeedbackSent = obj.FeedbackSent+1;
                if isempty(obj.PendingHeader), obj.Stage = "listening"; end
                return;
            end
            obj.advance(elapsedSeconds);
            if obj.Finished || elapsedSeconds<obj.NextDataSeconds, return; end
            if isempty(obj.Outgoing), obj.prepareCycle(); end
            block = obj.Outgoing; obj.Outgoing = complex(zeros(0,1));
            orders = [2 4 16 64 256 1024];
            bits = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                *obj.Config.NumDataSymbols*log2(orders(obj.CurrentMCS+1))-32 ...
                -8*double(isfield(obj.Config,'DataAddressing') && obj.Config.DataAddressing);
            if numel(obj.Outstanding)>=obj.FeedbackWindow
                % Tracking pressure must never turn into an ACK gate for DATA.
                obj.Outstanding(1) = [];
                obj.FeedbackTrackingEvictions = obj.FeedbackTrackingEvictions+1;
            end
            obj.Outstanding(end+1) = struct('Sequence',obj.Sequence,'TxMCS',obj.CurrentMCS, ...
                'SentSeconds',elapsedSeconds,'Deadline',elapsedSeconds+obj.TimeoutSeconds,'PayloadBits',bits);
            obj.MaxOutstandingFeedback = max(obj.MaxOutstandingFeedback,numel(obj.Outstanding));
            obj.AttemptedFrames = obj.AttemptedFrames+1;
            obj.recordEvent(4,elapsedSeconds);
            obj.NextDataSeconds = elapsedSeconds+obj.DataIntervalSeconds;
            obj.Sequence = obj.Sequence+1;
            obj.Stage = "streaming"; obj.Deadline = Inf;
            if obj.Sequence>65535, obj.Finished = true; end
        end
        function acceptPipelinedFeedback(obj,packet,elapsedSeconds)
            index = find([obj.Outstanding.Sequence]==packet.Sequence,1);
            if isempty(index)
                obj.StaleControls = obj.StaleControls+1;
                return;
            end
            sent = obj.Outstanding(index); obj.Outstanding(index) = [];
            obj.FeedbackAccepted = obj.FeedbackAccepted+1;
            obj.recordEvent(3,elapsedSeconds);
            rtt = NaN;
            if isfinite(elapsedSeconds) && elapsedSeconds>=sent.SentSeconds
                rtt = elapsedSeconds-sent.SentSeconds;
                obj.FeedbackRTTCount = obj.FeedbackRTTCount+1;
                obj.LastFeedbackRTTSeconds = rtt;
                if obj.FeedbackRTTCount==1, obj.MaxFeedbackRTTSeconds = rtt;
                else, obj.MaxFeedbackRTTSeconds = max(obj.MaxFeedbackRTTSeconds,rtt); end
            end
            obj.recordTimeline(2,[elapsedSeconds,packet.Sequence,sent.TxMCS, ...
                packet.SNRdB,packet.MCS,double(packet.ACK),rtt]);
            if packet.Sequence>obj.LastAppliedFeedbackSequence
                % -32 is the receiver's unavailable-SNR wire value. Its MCS is
                % the old transmitted setting, not a new channel measurement.
                obj.LastAppliedFeedbackSequence = packet.Sequence;
                if packet.SNRdB>-32
                    obj.TxState = sdr.ofdm.updateFeedback(obj.TxState, ...
                        sdr.ofdm.encodeControl(packet),packet.Sequence,obj.Config.Adaptive,obj.Config);
                    obj.CurrentMCS = obj.TxState.MCS;
                end
            end
            if packet.ACK
                obj.DeliveredFrames = obj.DeliveredFrames+1;
                obj.DeliveredBits = obj.DeliveredBits+sent.PayloadBits;
                obj.MCSFrameCounts(sent.TxMCS+1) = obj.MCSFrameCounts(sent.TxMCS+1)+1;
                obj.recordEvent(2,elapsedSeconds);
            end
            obj.appendPipelinedHistory(sent,true,packet.ACK,packet.SNRdB,false);
        end
        function expirePipelined(obj,sent)
            % Missing feedback is not a new SNR measurement: retain selected MCS.
            obj.Timeouts = obj.Timeouts+1;
            obj.appendPipelinedHistory(sent,false,false,NaN,true);
        end
        function appendPipelinedHistory(obj,sent,accepted,ack,snrDb,timeout)
            obj.History(end+1) = struct('Sequence',sent.Sequence,'TxMCS',sent.TxMCS, ...
                'NextMCS',obj.TxState.MCS,'HeaderValid',accepted,'PayloadCRCValid',ack, ...
                'FeedbackAccepted',accepted,'ReportedSNRdB',snrDb,'Timeout',timeout,'Calibrating',false);
            if numel(obj.History)>1000, obj.History = obj.History(end-999:end); end
        end
        function recordTimeline(obj,kind,row)
            if ~obj.RecordTimeline, return; end
            if kind==1
                if obj.DataTimelineCount>=size(obj.DataTimeline,1)
                    obj.DataTimelineTruncatedCount = obj.DataTimelineTruncatedCount+1;
                    return;
                end
                obj.DataTimelineCount = obj.DataTimelineCount+1;
                obj.DataTimeline(obj.DataTimelineCount,:) = row;
            else
                if obj.FeedbackTimelineCount>=size(obj.FeedbackTimeline,1)
                    obj.FeedbackTimelineTruncatedCount = obj.FeedbackTimelineTruncatedCount+1;
                    return;
                end
                obj.FeedbackTimelineCount = obj.FeedbackTimelineCount+1;
                obj.FeedbackTimeline(obj.FeedbackTimelineCount,:) = row;
            end
        end
        function recordEvent(obj,index,elapsedSeconds)
            % DATA decoded/delivered/issued and accepted feedback are independent.
            obj.EventCounts(index) = obj.EventCounts(index)+1;
            if obj.EventCounts(index)==1, obj.FirstEventSeconds(index) = elapsedSeconds; end
            previous = obj.LastEventSeconds(index);
            obj.LastEventSeconds(index) = elapsedSeconds;
            if ~isfinite(elapsedSeconds), return; end
            obj.TimedEventCounts(index) = obj.TimedEventCounts(index)+1;
            if isfinite(previous) && elapsedSeconds>=previous
                gap = elapsedSeconds-previous;
                obj.GapCounts(index) = obj.GapCounts(index)+1;
                if obj.GapCounts(index)==1, obj.MaxGapSeconds(index) = gap;
                else, obj.MaxGapSeconds(index) = max(obj.MaxGapSeconds(index),gap); end
            end
        end
    end
end
