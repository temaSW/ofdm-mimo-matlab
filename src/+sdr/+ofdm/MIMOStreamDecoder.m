classdef MIMOStreamDecoder < handle
    %MIMOSTREAMDECODER Bounded incremental IQ framing; no radio side effects.
    % Index is a consecutive block counter. FirstSample, when supplied, is
    % the one-based absolute sample position of the block. Otherwise positions
    % accumulate; a missing block is accounted at the preceding block size.
    properties (SetAccess=private)
        Kind
        FrameLength
        MaxBufferSamples
        Statistics
    end
    properties (Access=private)
        Config
        ControlConfig
        Channels
        Lag
        Window
        Buffer
        BufferStart = 1
        NextSample = 1
        ScanSample = 1
        PreviousPresent = false
        Candidate = NaN
        LastIndex = NaN
        LastBlockSamples = 0
    end
    methods
        function obj = MIMOStreamDecoder(phy,options)
            arguments
                phy (1,1) struct
                options.Kind (1,1) string {mustBeMember(options.Kind,["data","feedback"])} = "data"
            end
            obj.Kind = options.Kind;
            obj.Config = phy;
            obj.ControlConfig = sdr.ofdm.controlConfig(phy);
            ref = sdr.ofdm.training(phy);
            obj.Channels = 1;
            if obj.Kind=="data"
                sdr.ofdm.validateMIMOConfig(phy);
                obj.Channels = 2;
                obj.ControlConfig.NumDataSymbols = max(4,ceil(95/numel(ref.DataBins)));
            end
            obj.ControlConfig.MaxFrames = 1;
            header = sdr.ofdm.training(obj.ControlConfig);
            obj.FrameLength = header.FrameLength;
            if obj.Kind=="data"
                obj.FrameLength = header.FrameLength+2*(phy.LongPrefix+2*phy.Nfft) ...
                    +phy.NumDataSymbols*ref.SymbolLength+phy.GuardSamples;
            end
            obj.Lag = phy.ShortPeriod;
            obj.Window = 6*obj.Lag;
            obj.MaxBufferSamples = 2*obj.FrameLength+4*(obj.Window+obj.Lag);
            obj.Buffer = complex(zeros(0,obj.Channels));
            obj.Statistics = struct('ProcessedSamples',0,'ScannedSamples',0, ...
                'Scans',0,'Frames',0,'CandidateRejects',0,'GapResets',0, ...
                'BufferPeakSamples',0,'BufferSamples',0,'DecodeCalls',0, ...
                'DecodeSeconds',0,'AcceptSeconds',0);
        end

        function frames = accept(obj,iq,meta)
            arguments
                obj
                iq {mustBeNumeric,mustBeFinite}
                meta (1,1) struct = struct()
            end
            assert(ismatrix(iq) && size(iq,2)==obj.Channels, ...
                'sdr:ofdm:StreamChannels','Unexpected stream channel count.');
            timer = tic;
            frames = emptyFrames();
            count = size(iq,1);
            index = NaN;
            if isfield(meta,'Index')
                index = double(meta.Index);
                validateattributes(index,{'double'},{'scalar','integer','nonnegative','finite'});
            end
            gap = ~isnan(index) && ~isnan(obj.LastIndex) && index~=obj.LastIndex+1;
            first = obj.NextSample;
            if gap && index>obj.LastIndex
                first = first+(index-obj.LastIndex-1)*obj.LastBlockSamples;
            end
            if isfield(meta,'FirstSample')
                first = double(meta.FirstSample);
                validateattributes(first,{'double'},{'scalar','integer','positive','finite'});
                gap = gap || first~=obj.NextSample;
            end
            discontinuity = isfield(meta,'Discontinuity') && logical(meta.Discontinuity);
            if gap || discontinuity
                obj.reset(first);
                obj.Statistics.GapResets = obj.Statistics.GapResets+1;
            elseif isempty(obj.Buffer)
                obj.BufferStart = first;
                obj.ScanSample = max(obj.ScanSample,first);
            end
            % Split large caller blocks so memory is bounded independently
            % of native block size. No part of the input is silently dropped.
            for offset = 1:obj.FrameLength:count
                last = min(count,offset+obj.FrameLength-1);
                obj.Buffer = [obj.Buffer;double(iq(offset:last,:))];
                obj.Statistics.BufferPeakSamples = max(obj.Statistics.BufferPeakSamples,size(obj.Buffer,1));
                assert(size(obj.Buffer,1)<=obj.MaxBufferSamples, ...
                    'sdr:ofdm:StreamBuffer','Incremental buffer exceeded its bound.');
                frames = [frames,obj.drain()]; %#ok<AGROW>
            end
            obj.NextSample = first+count;
            obj.LastIndex = index;
            obj.LastBlockSamples = count;
            obj.Statistics.ProcessedSamples = obj.Statistics.ProcessedSamples+count;
            obj.Statistics.BufferSamples = size(obj.Buffer,1);
            obj.Statistics.AcceptSeconds = obj.Statistics.AcceptSeconds+toc(timer);
        end

        function reset(obj,firstSample)
            %RESET Discard partial frames, preserving counters and sample time.
            arguments
                obj
                firstSample (1,1) double {mustBeInteger,mustBePositive} = obj.NextSample
            end
            obj.Buffer = complex(zeros(0,obj.Channels));
            obj.BufferStart = firstSample;
            obj.NextSample = firstSample;
            obj.ScanSample = firstSample;
            obj.Candidate = NaN;
            obj.PreviousPresent = false;
            obj.LastIndex = NaN;
            obj.LastBlockSamples = 0;
            obj.Statistics.BufferSamples = 0;
        end
    end
    methods (Access=private)
        function frames = drain(obj)
            frames = emptyFrames();
            while true
                bufferEnd = obj.BufferStart+size(obj.Buffer,1)-1;
                if isnan(obj.Candidate)
                    lastMetric = bufferEnd-obj.Window-obj.Lag+1;
                    if obj.ScanSample>lastMetric, break; end
                    first = obj.ScanSample-obj.BufferStart+1;
                    x = obj.Buffer(first:end,:);
                    product = conj(x(1:end-obj.Lag,:)).*x(obj.Lag+1:end,:);
                    correlation = windowSum(product,obj.Window);
                    e1 = windowSum(abs(x(1:end-obj.Lag,:)).^2,obj.Window);
                    e2 = windowSum(abs(x(obj.Lag+1:end,:)).^2,obj.Window);
                    metric = max(abs(correlation).^2./max(e1.*e2,eps),[],2);
                    present = metric>obj.Config.DetectionThreshold;
                    transition = find(diff([obj.PreviousPresent;present])==1,1);
                    obj.Statistics.Scans = obj.Statistics.Scans+1;
                    if isempty(transition)
                        obj.Statistics.ScannedSamples = obj.Statistics.ScannedSamples+numel(present);
                        obj.ScanSample = lastMetric+1;
                        obj.PreviousPresent = present(end);
                        obj.trim(obj.ScanSample);
                        break;
                    end
                    obj.Statistics.ScannedSamples = obj.Statistics.ScannedSamples+transition;
                    obj.Candidate = obj.ScanSample+transition-1;
                    obj.ScanSample = obj.Candidate+1;
                    obj.PreviousPresent = true;
                end
                % The metric may rise one window before the actual STF.
                % The trailing guard is not needed to demodulate the payload.
                needed = obj.Candidate+obj.FrameLength-obj.Config.GuardSamples ...
                    +obj.Window+obj.Lag-1;
                if bufferEnd<needed
                    obj.trim(max(obj.BufferStart,obj.Candidate-obj.Window));
                    break;
                end
                sliceStart = max(obj.BufferStart,obj.Candidate-obj.Window);
                sliceEnd = min(bufferEnd,obj.Candidate+obj.FrameLength+obj.Window+obj.Lag-1);
                slice = obj.Buffer(sliceStart-obj.BufferStart+1:sliceEnd-obj.BufferStart+1,:);
                timer = tic;
                accepted = false;
                packet = struct(); bits = false(0,1); valid = false; start = 0;
                if obj.Kind=="data"
                    decoded = sdr.ofdm.mimoReceive(slice,obj.Config);
                    if decoded.HeaderValid
                        packet = decoded.Header;
                        accepted = packet.NumDataSymbols==obj.Config.NumDataSymbols;
                        bits = decoded.Bits;
                        valid = decoded.PayloadCRCValid;
                        start = sliceStart+decoded.StartSample-1;
                    end
                else
                    decoded = sdr.ofdm.receive(slice,obj.ControlConfig);
                    if ~isempty(decoded.Frames)
                        frame = decoded.Frames(1);
                        [packet,valid] = sdr.ofdm.decodeControl(frame.Bits);
                        accepted = valid && packet.Type==2 ...
                            && sdr.ofdm.matchesControlAddress(packet,obj.Config);
                        bits = frame.Bits;
                        start = sliceStart+frame.StartSample-1;
                    end
                end
                elapsed = toc(timer);
                obj.Statistics.DecodeCalls = obj.Statistics.DecodeCalls+1;
                obj.Statistics.DecodeSeconds = obj.Statistics.DecodeSeconds+elapsed;
                accepted = accepted && start>=obj.Candidate-obj.Window ...
                    && start<=obj.Candidate+obj.Window+obj.Lag ...
                    && start+obj.FrameLength-obj.Config.GuardSamples-1<=bufferEnd;
                if accepted
                    frames(end+1) = struct('Packet',packet,'PayloadCRCValid',logical(valid), ...
                        'Bits',bits,'Decoded',decoded,'StartSample',start, ...
                        'EndSample',start+obj.FrameLength-1,'DecodeSeconds',elapsed); %#ok<AGROW>
                    obj.Statistics.Frames = obj.Statistics.Frames+1;
                    obj.ScanSample = start+obj.FrameLength;
                    obj.PreviousPresent = false;
                    obj.trim(obj.ScanSample);
                else
                    obj.Statistics.CandidateRejects = obj.Statistics.CandidateRejects+1;
                    % Resume the cheap search immediately after the failed
                    % edge; never skip a whole frame on a false detection.
                    obj.trim(max(obj.BufferStart,obj.ScanSample-obj.Window));
                end
                obj.Candidate = NaN;
            end
        end

        function trim(obj,first)
            count = min(size(obj.Buffer,1),max(0,first-obj.BufferStart));
            obj.Buffer(1:count,:) = [];
            obj.BufferStart = obj.BufferStart+count;
        end
    end
end

function frames = emptyFrames()
frames = struct('Packet',{},'PayloadCRCValid',{},'Bits',{},'Decoded',{}, ...
    'StartSample',{},'EndSample',{},'DecodeSeconds',{});
end

function y = windowSum(x,count)
% Each sample contributes once; avoid a window-sized convolution per block.
total = [zeros(1,size(x,2));cumsum(x,1)];
y = total(count+1:end,:)-total(1:end-count,:);
end
