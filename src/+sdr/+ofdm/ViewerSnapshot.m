classdef ViewerSnapshot < handle
    %VIEWERSNAPSHOT Fixed numerical GUI snapshot with a single-writer seqlock.
    % Carries display data within one endpoint, never inter-radio feedback.
    properties (SetAccess=private)
        Path
        Writable = false
        Closed = true
        PayloadDoubles
    end
    properties (Access=private)
        Mapping = []
        MetricTemplate
        MetricNames
        MetricRanges
        HardwareNames
        HardwareRange
        ModelRange
        FrameStart
        FrameWidth
        SymbolShape
        PSDShape
        EQShape
        Copies
        MaxBits
        Stages = ["data","feedback","listening","streaming","finished"]
        IQStates = ["off","accepted","single","unchecked","fallback-inconsistent","fallback-singular"]
    end
    methods
        function obj = ViewerSnapshot(path,cfg,options)
            arguments
                path (1,1) string
                cfg (1,1) struct
                options.Create (1,1) logical = false
                options.Writable (1,1) logical = false
            end
            assert(~isfield(cfg,'MIMO') || ~isfield(cfg.MIMO,'NumStreams') || cfg.MIMO.NumStreams==1, ...
                'sdr:ofdm:ViewerSnapshotMIMO', ...
                'MIMO display snapshots are not integrated; raw IQ uses NativeIQMailbox.');
            assert(isfield(cfg,'StreamRole') && any(string(cfg.StreamRole)==["sender","receiver"]) && ...
                isfield(cfg,'StreamPipelinedFeedback') && cfg.StreamPipelinedFeedback && ...
                string(cfg.Radio.Normalization)~="auto",'sdr:ofdm:ViewerSnapshotMode', ...
                'Mapped snapshots require an explicit manual FDD pipeline endpoint.');
            obj.Path = path; obj.Writable = options.Writable;
            if ~isfield(cfg,'Adaptive')
                defaults = sdr.ofdm.adaptiveConfig(); cfg.Adaptive = defaults.Adaptive;
            end
            stream = sdr.ofdm.AdaptiveStream(cfg,8192);
            obj.MetricTemplate = stream.metrics(1);
            % This structure is not part of the fixed numeric GUI protocol.
            % Never substitute a freshly generated model level for live data.
            obj.MetricTemplate = rmfield(obj.MetricTemplate,'LastTxLevel');
            names = fieldnames(obj.MetricTemplate); obj.MetricNames = {};
            cursor = 7;
            obj.MetricRanges = {};
            for k = 1:numel(names)
                value = obj.MetricTemplate.(names{k});
                if isnumeric(value) || islogical(value)
                    assert(isreal(value),'sdr:ofdm:ViewerSnapshotSchema','Metrics must be real.');
                    obj.MetricNames{end+1} = names{k};
                    obj.MetricRanges{end+1} = cursor+(1:numel(value));
                    cursor = cursor+numel(value);
                end
            end
            obj.HardwareNames = {'HardwareOverflowAvailable','HardwareUnderflowAvailable', ...
                'RxOverflowIntervals','TxUnderflowIntervals','RxDroppedBlocks','ElapsedSeconds', ...
                'Running','ReadBlocks','RxQueueDepth','MaxRxQueueDepth','MaxClippedFraction', ...
                'MaxRailFraction','AppliedRxGainDb','AppliedTxGainDb','AppliedRxFrequencyHz', ...
                'AppliedTxFrequencyHz','AppliedRxSampleRateHz','AppliedTxSampleRateHz'};
            obj.HardwareRange = cursor+(1:numel(obj.HardwareNames)); cursor = cursor+numel(obj.HardwareNames);
            obj.ModelRange = cursor+(1:128); cursor = cursor+128;
            info = sdr.ofdm.validateNumerology(cfg); ref = sdr.ofdm.training(cfg);
            obj.SymbolShape = [info.NumDataCarriers cfg.NumDataSymbols];
            obj.PSDShape = [cfg.Nfft cfg.NumDataSymbols];
            obj.EQShape = [info.NumActiveCarriers cfg.NumDataSymbols];
            obj.Copies = ref.IQTrainingCopies;
            obj.MaxBits = prod(obj.SymbolShape)*10;
            obj.FrameWidth = 10+obj.Copies+obj.MaxBits+2*prod(obj.SymbolShape)+ ...
                prod(obj.PSDShape)+2*prod(obj.EQShape);
            obj.FrameStart = cursor;
            obj.PayloadDoubles = cursor+12*obj.FrameWidth;
            bytes = 8+8*obj.PayloadDoubles;
            assert(bytes<=64*1024^2,'sdr:ofdm:ViewerSnapshotSize','Snapshot exceeds 64 MiB.');
            if options.Create
                assert(~isfile(path),'sdr:ofdm:ViewerSnapshotExists','Snapshot file already exists.');
                fid = fopen(path,'w');
                assert(fid>=0,'sdr:ofdm:ViewerSnapshotCreate','Cannot create snapshot file.');
                cleanup = onCleanup(@()fclose(fid));
                count = fwrite(fid,zeros(1+obj.PayloadDoubles,1),'double');
                assert(count==1+obj.PayloadDoubles,'sdr:ofdm:ViewerSnapshotCreate','Cannot initialize snapshot.');
                clear cleanup;
            end
            assert(isfile(path),'sdr:ofdm:ViewerSnapshotMissing','Snapshot file is missing.');
            file = dir(path);
            assert(isscalar(file) && file.bytes==bytes,'sdr:ofdm:ViewerSnapshotSize','Snapshot size does not match configuration.');
            obj.Mapping = memmapfile(char(path),'Format', ...
                {'uint64',[1 1],'Commit';'double',[obj.PayloadDoubles 1],'Payload'}, ...
                'Writable',options.Writable,'Repeat',1);
            obj.Closed = false;
            % Touch mapping pages before RF, including the read-only GUI view.
            touched = zeros(obj.PayloadDoubles,1); touched(:) = obj.Mapping.Data.Payload;
            assert(isreal(touched),'sdr:ofdm:ViewerSnapshotSchema','Mapped payload must be real.');
            obj.read();
        end
        function prime(obj,diagnostics)
            % Exercise codec without publishing model frames to the GUI.
            obj.checkOpen();
            m = obj.MetricTemplate;
            message = struct('ID',1,'Snapshot',struct('ElapsedSeconds',0,'ReadCount',0, ...
                'Metrics',m,'Hardware',struct(),'Link',struct('MCS',0,'Stage',"data",'Sequence',0), ...
                'Diagnostics',diagnostics));
            values = obj.encode(message);
            obj.decode(values,1);
        end
        function write(obj,message)
            obj.checkOpen();
            assert(obj.Writable,'sdr:ofdm:ViewerSnapshotReadOnly','Snapshot mapping is read-only.');
            validateattributes(message.ID,{'numeric'},{'scalar','integer','positive','finite','<=',flintmax/2});
            stamp = obj.Mapping.Data.Commit;
            id = uint64(message.ID);
            assert(id>idivide(stamp,uint64(2)),'sdr:ofdm:ViewerSnapshotSequence','Snapshot ID must increase.');
            values = obj.encode(message);
            obj.Mapping.Data.Commit = id*uint64(2)-uint64(1);
            obj.Mapping.Data.Payload = values;
            obj.Mapping.Data.Commit = id*uint64(2);
        end
        function message = read(obj,afterID)
            if nargin<2, afterID = 0; end
            obj.checkOpen(); message = [];
            stamp = obj.Mapping.Data.Commit;
            if stamp==0 || bitand(stamp,uint64(1))~=0 || idivide(stamp,uint64(2))<=uint64(afterID), return; end
            % An assignment into independent allocated storage forces the copy
            % before the second commit read; no mapped aliases escape read().
            values = zeros(obj.PayloadDoubles,1);
            values(:) = obj.Mapping.Data.Payload;
            if obj.Mapping.Data.Commit~=stamp, return; end
            message = obj.decode(values,double(idivide(stamp,uint64(2))));
        end
        function close(obj)
            obj.Mapping = []; obj.Closed = true;
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function checkOpen(obj)
            assert(~obj.Closed,'sdr:ofdm:ViewerSnapshotClosed','Snapshot mapping is closed.');
        end
        function values = encode(obj,message)
            s = message.Snapshot; items = s.Diagnostics;
            assert(numel(items)<=12,'sdr:ofdm:ViewerSnapshotCapacity','At most twelve diagnostic frames may be published.');
            stage = find(obj.Stages==string(s.Link.Stage));
            assert(isscalar(stage),'sdr:ofdm:ViewerSnapshotStage','Unknown link stage.');
            values = zeros(obj.PayloadDoubles,1);
            values(1:7) = [2;s.ElapsedSeconds;s.ReadCount;s.Link.MCS;stage;s.Link.Sequence;numel(items)];
            assert(~s.Metrics.AutoTXLevel.Enabled,'sdr:ofdm:ViewerSnapshotMode','AUTO metrics cannot use mapped snapshots.');
            for k = 1:numel(obj.MetricNames)
                name = obj.MetricNames{k}; value = s.Metrics.(name);
                assert((isnumeric(value) || islogical(value)) && isreal(value) && ...
                    isequal(size(value),size(obj.MetricTemplate.(name))), ...
                    'sdr:ofdm:ViewerSnapshotSchema','Metric shape changed: %s.',name);
                values(obj.MetricRanges{k}) = double(value(:));
            end
            h = s.Hardware;
            for k = 1:numel(obj.HardwareNames)
                name = obj.HardwareNames{k};
                if isfield(h,name)
                    value = h.(name);
                    assert((isnumeric(value) || islogical(value)) && isreal(value) && isscalar(value), ...
                        'sdr:ofdm:ViewerSnapshotSchema','Hardware field must be a real scalar: %s.',name);
                    values(obj.HardwareRange(k)) = double(value);
                end
            end
            if isfield(h,'Model')
                model = char(string(h.Model));
                assert((isrow(model) || isempty(model)) && numel(model)<=128 && all(model~=char(0)), ...
                    'sdr:ofdm:ViewerSnapshotCapacity','Model text exceeds 128 characters or contains NUL.');
                values(obj.ModelRange(1:numel(model))) = double(model);
            end
            for k = 1:numel(items)
                item = items(k); f = item.Frame;
                validateattributes(item.MCS,{'numeric'},{'scalar','integer','>=',0,'<=',5});
                orders = [1 2 4 6 8 10]; bits = prod(obj.SymbolShape)*orders(item.MCS+1);
                assert(islogical(f.Bits) && isequal(size(f.Bits),[bits 1]), ...
                    'sdr:ofdm:ViewerSnapshotShape','Decoded bits do not match the MCS.');
                assert(isequal(size(f.Symbols),obj.SymbolShape) && isequal(size(f.InputPSD),obj.PSDShape) && ...
                    isequal(size(f.EqualizedCarriers),obj.EQShape) && ...
                    isequal(size(f.IQTrainingCopiesUsed),[1 obj.Copies]) && ...
                    isa(f.Symbols,'double') && isa(f.InputPSD,'double') && isreal(f.InputPSD) && ...
                    isa(f.EqualizedCarriers,'double') && islogical(f.IQTrainingCopiesUsed), ...
                    'sdr:ofdm:ViewerSnapshotShape','Diagnostic array shape does not match the configuration.');
                state = find(obj.IQStates==string(f.IQTrainingState));
                assert(isscalar(state),'sdr:ofdm:ViewerSnapshotStage','Unknown IQ training state.');
                base = obj.FrameStart+(k-1)*obj.FrameWidth;
                cursor = base+10;
                smoothed = NaN;
                if isfield(f,'SmoothedSNRdB'), smoothed = f.SmoothedSNRdB; end
                values(base+(1:10)) = [item.Sequence;item.MCS;item.EVMPercent;item.Calibrating; ...
                    item.PayloadCRCValid;f.CFOHz;f.TrainingSNRdB;state;bits;smoothed];
                values(cursor+(1:obj.Copies)) = double(f.IQTrainingCopiesUsed); cursor = cursor+obj.Copies;
                values(cursor+(1:bits)) = double(f.Bits); cursor = cursor+obj.MaxBits;
                arrays = {real(f.Symbols),imag(f.Symbols),f.InputPSD,real(f.EqualizedCarriers),imag(f.EqualizedCarriers)};
                for j = 1:numel(arrays)
                    count = numel(arrays{j}); values(cursor+(1:count)) = arrays{j}(:); cursor = cursor+count;
                end
            end
        end
        function message = decode(obj,values,id)
            assert(values(1)==2,'sdr:ofdm:ViewerSnapshotVersion','Unsupported snapshot protocol.');
            metrics = obj.MetricTemplate;
            for k = 1:numel(obj.MetricNames)
                name = obj.MetricNames{k}; template = metrics.(name);
                metrics.(name) = reshape(cast(values(obj.MetricRanges{k}),'like',template),size(template));
            end
            hardware = struct();
            for k = 1:numel(obj.HardwareNames), hardware.(obj.HardwareNames{k}) = values(obj.HardwareRange(k)); end
            text = values(obj.ModelRange); hardware.Model = char(text(text~=0).');
            count = values(7);
            assert(isfinite(count) && count==fix(count) && count>=0 && count<=12, ...
                'sdr:ofdm:ViewerSnapshotCapacity','Invalid diagnostic frame count.');
            items = struct('Sequence',{},'MCS',{},'EVMPercent',{},'Frame',{},'Calibrating',{},'PayloadCRCValid',{});
            for k = 1:count
                base = obj.FrameStart+(k-1)*obj.FrameWidth; header = values(base+(1:10)); cursor = base+10;
                copies = logical(values(cursor+(1:obj.Copies))).'; cursor = cursor+obj.Copies;
                bits = logical(values(cursor+(1:header(9)))); cursor = cursor+obj.MaxBits;
                shapes = {obj.SymbolShape,obj.SymbolShape,obj.PSDShape,obj.EQShape,obj.EQShape}; arrays = cell(1,5);
                for j = 1:5
                    n = prod(shapes{j}); arrays{j} = reshape(values(cursor+(1:n)),shapes{j}); cursor = cursor+n;
                end
                frame = struct('Bits',bits,'Symbols',complex(arrays{1},arrays{2}), ...
                    'CFOHz',header(6),'TrainingSNRdB',header(7),'SmoothedSNRdB',header(10), ...
                    'IQTrainingState',obj.IQStates(header(8)),'IQTrainingCopiesUsed',copies, ...
                    'InputPSD',arrays{3},'EqualizedCarriers',complex(arrays{4},arrays{5}));
                items(k) = struct('Sequence',header(1),'MCS',header(2),'EVMPercent',header(3), ...
                    'Frame',frame,'Calibrating',logical(header(4)),'PayloadCRCValid',logical(header(5)));
            end
            snapshot = struct('ElapsedSeconds',values(2),'ReadCount',values(3),'Metrics',metrics, ...
                'Hardware',hardware,'Link',struct('MCS',values(4),'Stage',obj.Stages(values(5)),'Sequence',values(6)), ...
                'Diagnostics',items);
            message = struct('ID',id,'Snapshot',snapshot);
        end
    end
end
