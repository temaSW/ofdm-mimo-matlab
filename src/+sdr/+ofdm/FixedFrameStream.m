classdef FixedFrameStream < handle
    %FIXEDFRAMESTREAM Experimental fixed-MCS source and bounded IQ receiver.
    % No hardware access; RF transport consumes/produces hardware-rate blocks.
    properties (SetAccess=private)
        Config
        Factor
        BlockSamples
        GeneratedFrames = 0
        SubmittedSamples = 0
        ReceivedFrames = 0
        ValidFrameOccurrences = 0
        DuplicateFrames = 0
        CRCFailures = 0
        Discontinuities = 0
        DeliveredPayloadBits = 0
        MaxTxQueuedSamples = 0
        MaxRxQueuedSamples = 0
        Records = struct('Sequence',{},'EVMPercent',{})
        Profile
        WaveformFileInfo = struct()
        LastTxLevel = struct()
        PeakLimitedPackets = 0
    end
    properties (Access=private)
        TxFIFO
        TxCount = 0
        RxFIFO = complex(zeros(0,1))
        RxCoefficients
        RxFilterState
        FrameLength
        TxFrameEnds = zeros(65536,1)
        Seen = false(65536,1)
        ProducedSamples = 0
        GenerationLimit = 65536
        FileBlocks = []
        FileBlockIndex = 1
        FilePeriodSamples = 0
    end
    methods
        function obj = FixedFrameStream(cfg,blockSamples,options)
            arguments
                cfg (1,1) struct
                blockSamples (1,1) double
                options.MaxFrames (1,1) double {mustBeInteger,mustBePositive,mustBeLessThanOrEqual(options.MaxFrames,65536)} = 65536
                options.SourceFile (1,1) string = ""
            end
            validateattributes(blockSamples,{'numeric'},{'scalar','integer','positive','even'});
            obj.Config = cfg;
            obj.GenerationLimit = options.MaxFrames;
            obj.Factor = sdr.plutoHostFactor(cfg.Radio);
            assert(any(obj.Factor==[1 2 4]) && mod(blockSamples,obj.Factor)==0, ...
                'sdr:ofdm:StreamBlock','Hardware blocks must align with the rate converter.');
            obj.BlockSamples = blockSamples;
            training = sdr.ofdm.training(cfg);
            obj.FrameLength = training.FrameLength;
            obj.TxFIFO = complex(zeros(0,1));
            if strlength(options.SourceFile)==0
                obj.TxFIFO = complex(zeros(blockSamples+(training.FrameLength+cfg.GuardSamples)*obj.Factor,1));
            end
            obj.Config.MaxFrames = ceil(blockSamples/obj.Factor/obj.FrameLength)+4;
            obj.RxCoefficients = 1;
            if obj.Factor>1
                [~,obj.RxCoefficients] = sdr.resampleIQ( ...
                    zeros(64*obj.Factor,1),1,obj.Factor);
            end
            obj.resetReceiver();
            obj.Profile = sdr.PerformanceProfile();
            if strlength(options.SourceFile)>0
                loadTimer = tic;
                saved = load(options.SourceFile,'result');
                assert(isfield(saved,'result') && isfield(saved.result,'output') && ...
                    isfield(saved.result.output,'TxBlocks') && ...
                    isfield(saved.result.output,'FramePayloadEndSamples'), ...
                    'sdr:ofdm:StreamFile','Not a prepared OFDM stream file.');
                result = saved.result;
                blocks = result.output.TxBlocks;
                validateattributes(blocks,{'double'},{'2d','finite','nonempty'});
                assert(numel(blocks)<=2^24 && ...
                    max(abs(blocks(:)))<=cfg.Radio.PeakAmplitude+eps, ...
                    'sdr:ofdm:StreamFile','File block size or peak is incompatible.');
                sourceCfg = result.config;
                sourceConversion = "host"; targetConversion = "host";
                sourceOS = 1; targetOS = 1;
                if isfield(sourceCfg.Radio,'RateConversion'), sourceConversion = string(sourceCfg.Radio.RateConversion); end
                if isfield(cfg.Radio,'RateConversion'), targetConversion = string(cfg.Radio.RateConversion); end
                if isfield(sourceCfg.Radio,'OversamplingFactor'), sourceOS = sourceCfg.Radio.OversamplingFactor; end
                if isfield(cfg.Radio,'OversamplingFactor'), targetOS = cfg.Radio.OversamplingFactor; end
                assert(isequal(sdr.ofdm.training(sourceCfg),training) && ...
                    sourceCfg.ModulationOrder==cfg.ModulationOrder && ...
                    (isfield(sourceCfg,'PayloadScrambling') && sourceCfg.PayloadScrambling)== ...
                    (isfield(cfg,'PayloadScrambling') && cfg.PayloadScrambling) && ...
                    (isfield(sourceCfg,'DataAddressing') && sourceCfg.DataAddressing)== ...
                    (isfield(cfg,'DataAddressing') && cfg.DataAddressing) && ...
                    isequal(sdr.ofdm.addressControl(struct('Type',1),sourceCfg), ...
                    sdr.ofdm.addressControl(struct('Type',1),cfg)) && ...
                    isequaln(sdr.txLevelPlan(sourceCfg.Radio),sdr.txLevelPlan(cfg.Radio)) && ...
                    sourceConversion==targetConversion && sourceOS==targetOS && ...
                    sourceCfg.SampleRateHz==cfg.SampleRateHz && ...
                    sdr.plutoHostFactor(sourceCfg.Radio)==obj.Factor, ...
                    'sdr:ofdm:StreamFileConfig','File and receiver PHY/rates differ.');
                ends = result.output.FramePayloadEndSamples(:);
                validateattributes(ends,{'double'},{'column','integer','positive','nonempty', ...
                    'increasing','<=',numel(blocks)});
                assert(numel(ends)<=65536,'sdr:ofdm:StreamFile','Too many file frames.');
                obj.GeneratedFrames = numel(ends);
                obj.TxFrameEnds(1:numel(ends)) = ends;
                obj.FilePeriodSamples = numel(blocks);
                bufferSamples = lcm(obj.FilePeriodSamples,blockSamples);
                assert(bufferSamples<=2^24,'sdr:ofdm:StreamFileReblock', ...
                    'Reblocking the file would exceed 2^24 cached hardware samples.');
                periods = bufferSamples/obj.FilePeriodSamples;
                obj.FileBlocks = reshape(repmat(blocks(:),periods,1),blockSamples,[]);
                % These statistics describe the original file, not its repeats.
                obj.LastTxLevel = struct();
                obj.PeakLimitedPackets = NaN;
                if isfield(result.output,'FileTxLevel')
                    assert(isstruct(result.output.FileTxLevel) && isscalar(result.output.FileTxLevel), ...
                        'sdr:ofdm:StreamFile','Saved TX level metadata must be a scalar structure.');
                    obj.LastTxLevel = result.output.FileTxLevel;
                end
                if isfield(result.output,'FilePeakLimitedPackets')
                    validateattributes(result.output.FilePeakLimitedPackets,{'numeric'}, ...
                        {'scalar','integer','finite','>=',0,'<=',numel(ends)});
                    obj.PeakLimitedPackets = result.output.FilePeakLimitedPackets;
                end
                obj.WaveformFileInfo = struct('Path',options.SourceFile, ...
                    'FrameCount',numel(ends),'HardwareSamples',numel(blocks), ...
                    'PeriodSeconds',numel(blocks)/(cfg.SampleRateHz*obj.Factor), ...
                    'SourceBlockSamples',size(blocks,1),'BufferBlockSamples',blockSamples, ...
                    'BufferedPeriods',periods,'BufferHardwareSamples',bufferSamples, ...
                    'SourceConfig',sourceCfg,'CreatedUTC',result.metadata.startedUTC, ...
                    'SourceSnapshot',result.metadata.sourceSnapshot, ...
                    'TxLevel',obj.LastTxLevel,'PeakLimitedPackets',obj.PeakLimitedPackets, ...
                    'TxLevelStatisticsAvailable',isfield(result.output,'FileTxLevel') && ...
                    isfield(result.output,'FilePeakLimitedPackets'), ...
                    'TxLevelStatisticsScope',"original-file-period");
                obj.Profile.stop('WaveformFileLoad',loadTimer);
            end
        end

        function waveform = cyclicWaveform(obj)
            % Return exactly one original hardware-rate period, unchanged.
            timer = tic;
            assert(~isempty(obj.FileBlocks),'sdr:ofdm:CyclicNeedsFile', ...
                'Hardware cyclic TX requires a prepared waveform file.');
            waveform = obj.FileBlocks(1:obj.FilePeriodSamples).';
            waveform = waveform(:);
            obj.Profile.stop('TxBlockGeneration',timer);
        end

        function block = nextBlock(obj)
            timer = tic;
            if ~isempty(obj.FileBlocks)
                block = obj.FileBlocks(:,obj.FileBlockIndex);
                obj.FileBlockIndex = mod(obj.FileBlockIndex,size(obj.FileBlocks,2))+1;
                obj.Profile.stop('TxFileBlockSelection',timer);
                obj.Profile.stop('TxBlockGeneration',timer);
                return;
            end
            while obj.TxCount<obj.BlockSamples && obj.GeneratedFrames<obj.GenerationLimit
                waveform = obj.makeFrame(obj.GeneratedFrames);
                stageTimer = tic;
                % Quiet boundaries include the complete finite resampler response.
                padded = [zeros(obj.Config.GuardSamples,1);waveform];
                waveform = padded;
                if obj.Factor>1
                    waveform = sdr.resampleIQ(padded,obj.Factor,1);
                end
                obj.Profile.stop('TxPaddingAndResampling',stageTimer);
                stageTimer = tic;
                [waveform,obj.LastTxLevel] = sdr.ofdm.normalizeTX(waveform,obj.Config);
                obj.PeakLimitedPackets = obj.PeakLimitedPackets+double(obj.LastTxLevel.PeakLimited);
                obj.TxFIFO(obj.TxCount+(1:numel(waveform))) = waveform;
                obj.TxCount = obj.TxCount+numel(waveform);
                obj.GeneratedFrames = obj.GeneratedFrames+1;
                obj.ProducedSamples = obj.ProducedSamples+numel(waveform);
                obj.TxFrameEnds(obj.GeneratedFrames) = obj.ProducedSamples-obj.Config.GuardSamples*obj.Factor;
                obj.Profile.stop('TxNormalizeAndEnqueue',stageTimer);
            end
            obj.MaxTxQueuedSamples = max(obj.MaxTxQueuedSamples,obj.TxCount);
            if obj.TxCount==0
                block = [];
                return;
            end
            count = min(obj.BlockSamples,obj.TxCount);
            stageTimer = tic;
            block = complex(zeros(obj.BlockSamples,1));
            block(1:count) = obj.TxFIFO(1:count);
            remaining = obj.TxCount-count;
            obj.TxFIFO(1:remaining) = obj.TxFIFO(count+1:obj.TxCount);
            obj.TxCount = remaining;
            obj.Profile.stop('TxBlockPacking',stageTimer);
            obj.Profile.stop('TxBlockGeneration',timer);
        end

        function accept(obj,block,meta)
            timer = tic;
            obj.SubmittedSamples = meta.SubmittedSamples;
            if meta.Discontinuity
                obj.Discontinuities = obj.Discontinuities+1;
                obj.resetReceiver();
            end
            if isempty(block), return; end
            validateattributes(block,{'double','single'},{'column','finite'});
            assert(numel(block)==obj.BlockSamples,'sdr:ofdm:StreamBlock', ...
                'RX block size must equal the configured hardware block size.');
            stageTimer = tic;
            [filtered,obj.RxFilterState] = filter(obj.RxCoefficients,1, ...
                double(block),obj.RxFilterState);
            logicalIQ = filtered(1:obj.Factor:end);
            obj.RxFIFO = [obj.RxFIFO;logicalIQ];
            obj.MaxRxQueuedSamples = max(obj.MaxRxQueuedSamples,numel(obj.RxFIFO));
            obj.Profile.stop('RxFilterAndAppend',stageTimer);
            decoded = sdr.ofdm.receive(obj.RxFIFO,obj.Config,obj.Profile);
            for k = 1:numel(decoded.Frames)
                frame = decoded.Frames(k);
                stageTimer = tic;
                crcValid = sdr.ofdm.checkCRC16(frame.Bits);
                obj.Profile.stop('RxCRC',stageTimer);
                if ~crcValid
                    obj.CRCFailures = obj.CRCFailures+1;
                    continue;
                end
                stageTimer = tic;
                sequence = (2.^(15:-1:0))*double(frame.Bits(1:16));
                expected = sdr.ofdm.addressControl(struct('Type',1,'Sequence',sequence),obj.Config);
                if ~sdr.ofdm.matchesDataIdentity(frame.Bits,expected,obj.Config), continue; end
                obj.ValidFrameOccurrences = obj.ValidFrameOccurrences+1;
                duplicate = obj.Seen(sequence+1);
                obj.Profile.stop('RxSequenceCheck',stageTimer);
                if duplicate
                    obj.DuplicateFrames = obj.DuplicateFrames+1;
                    continue;
                end
                obj.Seen(sequence+1) = true;
                stageTimer = tic;
                % Decision-directed EVM uses only received hard decisions.
                decisions = reshape(sdr.ofdm.modulatePayload(frame.Bits, ...
                    obj.Config.ModulationOrder,obj.Config),size(frame.Symbols));
                obj.ReceivedFrames = obj.ReceivedFrames+1;
                addressBits = 8*double(isfield(obj.Config,'DataAddressing') && obj.Config.DataAddressing);
                obj.DeliveredPayloadBits = obj.DeliveredPayloadBits+numel(frame.Bits)-32-addressBits;
                obj.Records(end+1) = struct('Sequence',sequence, ...
                    'EVMPercent',100*sqrt(mean(abs(frame.Symbols-decisions).^2,'all')));
                obj.Profile.stop('RxEVMAndRecord',stageTimer);
            end
            stageTimer = tic;
            if ~isempty(decoded.Frames)
                % Consume all decoded payloads, keeping the trailing guard.
                last = decoded.Frames(end).StartSample+obj.FrameLength-obj.Config.GuardSamples-1;
                obj.RxFIFO = obj.RxFIFO(min(numel(obj.RxFIFO),max(0,last))+1:end);
            end
            % Preserve enough look-behind for an incomplete frame and STF search.
            keep = obj.FrameLength+12*obj.Config.ShortPeriod+2*obj.Config.GuardSamples;
            if numel(obj.RxFIFO)>keep, obj.RxFIFO = obj.RxFIFO(end-keep+1:end); end
            obj.Profile.stop('RxTailManagement',stageTimer);
            obj.Profile.stop('RxBlockProcessing',timer);
        end

        function result = metrics(obj,seconds)
            submitted = nnz(obj.TxFrameEnds(1:obj.GeneratedFrames)<=obj.SubmittedSamples);
            delivered = nnz(obj.Seen(1:submitted));
            result = struct('SubmittedFrames',submitted,'DeliveredFrames',delivered, ...
                'LostOrPendingFrames',submitted-delivered, ...
                'PER',(submitted-delivered)/max(1,submitted), ...
                'DeliveredPayloadBits',delivered*obj.payloadBits(), ...
                'GoodputBitsPerSecond',delivered*obj.payloadBits()/seconds, ...
                'BER',NaN,'BERAvailable',false,'ComparedBits',0,'BitErrors',NaN, ...
                'CRCFailures',obj.CRCFailures,'DuplicateFrames',obj.DuplicateFrames, ...
                'Discontinuities',obj.Discontinuities,'ElapsedSeconds',seconds, ...
                'MaxTxQueuedHardwareSamples',obj.MaxTxQueuedSamples, ...
                'MaxRxQueuedLogicalSamples',obj.MaxRxQueuedSamples, ...
                'DeviceQueueDepthSamples',NaN);
            if submitted==0, result.PER = NaN; end
            result.PERAvailable = true;
            result.WaveformRepetition = ~isempty(obj.FileBlocks);
            result.ValidFrameOccurrences = obj.ValidFrameOccurrences;
            result.LastTxLevel = obj.LastTxLevel;
            result.PeakLimitedPackets = obj.PeakLimitedPackets;
            payloadBits = obj.payloadBits();
            result.DecodedPayloadBitsPerSecond = obj.ValidFrameOccurrences*payloadBits/seconds;
            if ~isempty(obj.FileBlocks)
                periods = floor(obj.SubmittedSamples/obj.FilePeriodSamples);
                partial = mod(obj.SubmittedSamples,obj.FilePeriodSamples);
                result.SubmittedFrames = periods*obj.GeneratedFrames+ ...
                    nnz(obj.TxFrameEnds(1:obj.GeneratedFrames)<=partial);
                result.SubmittedUniqueFrames = submitted;
                result.UniqueFramesMissing = submitted-delivered;
                result.LostOrPendingFrames = NaN;
                result.PER = NaN;
                result.PERAvailable = false;
            end
        end
    end
    methods (Access=private)
        function count = payloadBits(obj)
            addressBits = 8*double(isfield(obj.Config,'DataAddressing') && obj.Config.DataAddressing);
            count = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                *obj.Config.NumDataSymbols*log2(obj.Config.ModulationOrder)-32-addressBits;
        end

        function resetReceiver(obj)
            obj.RxFIFO = complex(zeros(0,1));
            obj.RxFilterState = complex(zeros(numel(obj.RxCoefficients)-1,1));
        end
        function waveform = makeFrame(obj,sequence)
            stageTimer = tic;
            cfg = obj.Config;
            cfg.Seed = mod(cfg.Seed+sequence,2^32);
            count = (numel(cfg.ActiveCarriers)-numel(cfg.PilotCarriers)) ...
                *cfg.NumDataSymbols*log2(cfg.ModulationOrder);
            assert(count>32,'sdr:ofdm:StreamPayload','DATA must hold sequence and CRC.');
            stream = RandStream('mt19937ar','Seed',cfg.Seed);
            body = logical(randi(stream,[0 1],count-16,1));
            body = sdr.ofdm.stampDataIdentity(body,sequence,obj.Config);
            obj.Profile.stop('TxPayloadGeneration',stageTimer);
            stageTimer = tic;
            crc = sdr.ofdm.crc16(body);
            obj.Profile.stop('TxCRC',stageTimer);
            waveform = sdr.ofdm.transmit(cfg,[body;crc],obj.Profile);
        end
    end
end
