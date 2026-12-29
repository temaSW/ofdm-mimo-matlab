classdef AdaptiveLink < handle
    %ADAPTIVELINK Slot state machine for one-radio RF loopback or live IQ model.
    % Both logical endpoints communicate through decoded IQ control packets.
    properties (SetAccess=private)
        Profile
        DeliveredBits = 0
        DeliveredFrames = 0
        AttemptedFrames = 0
        Config
        Stage = "header"
        Sequence = 0
        CompletedCycles = 0
        CurrentMCS = 0
        Finished = false
        LastCycle
        Reference
    end
    properties (Access=private)
        SNRSmoother
        SNRClock
        CycleTimer
        DataTimer
        ControlConfig
        Waveform
        TxState = struct('MCS',0,'MissedFeedback',0)
        RxHeader
        HeaderValid = false
        PayloadValid = false
        ReceiverSNRdB = NaN
        DataConfig
        DataWaveform
        DataReference
    end
    methods
        function obj = AdaptiveLink(cfg,profile)
            if nargin<2, profile = sdr.PerformanceProfile(); end
            obj.Profile = profile;
            sdr.ofdm.recommendMCS(0,0,cfg.Adaptive);
            validateattributes(cfg.Adaptive.FeedbackTimeoutCycles,{'numeric'}, ...
                {'scalar','integer','positive'});
            obj.Config = cfg;
            obj.SNRSmoother = sdr.ofdm.SNRSmoother(cfg.Adaptive);
            obj.SNRClock = tic;
            obj.ControlConfig = sdr.ofdm.controlConfig(cfg);
            obj.ControlConfig.MaxFrames = 32;
            obj.LastCycle = struct('Sequence',0,'TxMCS',0,'NextMCS',0, ...
                'HeaderValid',false,'PayloadCRCValid',false, ...
                'FeedbackAccepted',false,'ReportedSNRdB',NaN);
            obj.prepareHeader();
        end

        function waveform = getWaveform(obj)
            waveform = obj.Waveform;
            if obj.Finished
                waveform = [];
            end
        end

        function order = slotModulationOrder(obj)
            order = 2;
            if obj.Stage=="data"
                order = obj.DataConfig.ModulationOrder;
            end
        end

        function [frames, reference] = accept(obj, iq)
            frames = struct([]);
            reference = obj.Reference;
            if obj.Finished
                return;
            end
            slotTimer = tic;
            slotStage = obj.Stage;
            if obj.Stage=="header"
                [obj.RxHeader,obj.HeaderValid] = obj.readControl(iq,1);
                obj.Stage = "data";
                obj.Waveform = obj.DataWaveform;
                obj.Reference = obj.DataReference;
                obj.DataTimer = tic;
            elseif obj.Stage=="data"
                obj.AttemptedFrames = obj.AttemptedFrames+1;
                obj.PayloadValid = false;
                obj.ReceiverSNRdB = NaN;
                if obj.HeaderValid
                    rxCfg = obj.Config;
                    orders = [2 4 16 64 256 1024];
                    rxCfg.ModulationOrder = orders(obj.RxHeader.MCS+1);
                    rxCfg.MaxFrames = 1;
                    decoded = sdr.ofdm.receive(iq,rxCfg,obj.Profile);
                    if ~isempty(decoded.Frames)
                        frames = decoded.Frames(1);
                        frames.SmoothedSNRdB = obj.SNRSmoother.update(frames.TrainingSNRdB,toc(obj.SNRClock));
                        obj.ReceiverSNRdB = frames.SmoothedSNRdB;
                        obj.PayloadValid = sdr.ofdm.checkCRC16(frames.Bits);
                        % Reject a buffered data frame from a previous cycle.
                        identityValid = sdr.ofdm.matchesDataIdentity(frames.Bits,obj.RxHeader,rxCfg);
                        obj.PayloadValid = obj.PayloadValid && identityValid;
                    end
                end
                obj.Profile.stop('DataHostLatency',obj.DataTimer);
                if obj.PayloadValid
                    obj.DeliveredFrames = obj.DeliveredFrames+1;
                    addressBits = 8*double(isfield(obj.Config,'DataAddressing') && obj.Config.DataAddressing);
                    obj.DeliveredBits = obj.DeliveredBits+numel(obj.DataReference.Bits)-32-addressBits;
                end
                reference = obj.DataReference;
                recommendation = obj.RxHeader.MCS;
                if isfinite(obj.ReceiverSNRdB)
                    recommendation = sdr.ofdm.recommendMCS(obj.ReceiverSNRdB, ...
                        obj.RxHeader.MCS,obj.Config.Adaptive);
                end
                snrDb = obj.ReceiverSNRdB;
                if ~isfinite(snrDb)
                    snrDb = -32;
                end
                if obj.HeaderValid
                    packet = struct('Type',2,'Sequence',obj.RxHeader.Sequence, ...
                        'MCS',recommendation,'SNRdB',snrDb,'ACK',obj.PayloadValid);
                    obj.prepareControl(sdr.ofdm.encodeControl(sdr.ofdm.addressControl(packet,obj.Config)));
                else
                    % An idle BPSK frame carries no valid control message.
                    obj.prepareControl(false(77,1));
                end
                obj.Stage = "feedback";
            else
                [packet,valid] = obj.readControl(iq,2);
                bits = false(0,1);
                if valid
                    bits = sdr.ofdm.encodeControl(packet);
                end
                feedbackTimer = tic;
                obj.TxState = sdr.ofdm.updateFeedback(obj.TxState,bits, ...
                    obj.Sequence,obj.Config.Adaptive,obj.Config);
                obj.Profile.stop('FeedbackController',feedbackTimer);
                obj.LastCycle = struct('Sequence',obj.Sequence, ...
                    'TxMCS',obj.CurrentMCS,'NextMCS',obj.TxState.MCS, ...
                    'HeaderValid',obj.HeaderValid,'PayloadCRCValid',obj.PayloadValid, ...
                    'FeedbackAccepted',obj.TxState.FeedbackAccepted, ...
                    'ReportedSNRdB',obj.TxState.LastReportedSNRdB);
                obj.Profile.stop('AdaptationHostLatency',obj.CycleTimer);
                obj.CompletedCycles = obj.CompletedCycles+1;
                obj.Sequence = obj.Sequence+1;
                if obj.Sequence>65535
                    obj.Finished = true;
                else
                    obj.prepareHeader();
                end
            end
            obj.Profile.stop(char(slotStage+"SlotProcessing"),slotTimer);
        end
    end
    methods (Access=private)
        function prepareHeader(obj)
            obj.CycleTimer = tic;
            generationTimer = tic;
            obj.Stage = "header";
            obj.CurrentMCS = obj.TxState.MCS;
            obj.HeaderValid = false;
            obj.PayloadValid = false;
            obj.DataConfig = obj.Config;
            orders = [2 4 16 64 256 1024];
            obj.DataConfig.ModulationOrder = orders(obj.CurrentMCS+1);
            obj.DataConfig.Seed = mod(obj.Config.Seed+obj.Sequence,2^32);
            count = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                *obj.Config.NumDataSymbols*log2(obj.DataConfig.ModulationOrder);
            assert(count>32,'sdr:ofdm:StreamPayload','DATA must hold sequence, CRC and payload.');
            stream = RandStream('mt19937ar','Seed',obj.DataConfig.Seed);
            body = logical(randi(stream,[0 1],count-16,1));
            body = sdr.ofdm.stampDataIdentity(body,obj.Sequence,obj.Config);
            [obj.DataWaveform,obj.DataReference] = sdr.ofdm.transmit( ...
                obj.DataConfig,[body;sdr.ofdm.crc16(body)]);
            obj.Profile.stop('DataWaveformGeneration',generationTimer);
            obj.DataReference.MCS = obj.CurrentMCS;
            obj.DataReference.Sequence = obj.Sequence;
            packet = struct('Type',1,'Sequence',obj.Sequence,'MCS',obj.CurrentMCS, ...
                'SNRdB',0,'ACK',false);
            obj.prepareControl(sdr.ofdm.encodeControl(sdr.ofdm.addressControl(packet,obj.Config)));
        end

        function prepareControl(obj, bits)
            generationTimer = tic;
            count = (numel(obj.Config.ActiveCarriers)-numel(obj.Config.PilotCarriers)) ...
                *obj.ControlConfig.NumDataSymbols;
            bits = [bits;false(count-numel(bits),1)];
            [obj.Waveform,obj.Reference] = sdr.ofdm.transmit(obj.ControlConfig,bits);
            obj.Profile.stop('ControlWaveformGeneration',generationTimer);
        end

        function [packet,valid] = readControl(obj, iq, type)
            decoded = sdr.ofdm.receive(iq,obj.ControlConfig,obj.Profile);
            [packet,valid] = sdr.ofdm.decodeControl(false(0,1));
            for k = 1:numel(decoded.Frames)
                [candidate,ok] = sdr.ofdm.decodeControl(decoded.Frames(k).Bits);
                if ok && candidate.Type==type && candidate.Sequence==obj.Sequence ...
                        && sdr.ofdm.matchesControlAddress(candidate,obj.Config)
                    packet = candidate;
                    valid = true;
                    return;
                end
            end
        end
    end
end
