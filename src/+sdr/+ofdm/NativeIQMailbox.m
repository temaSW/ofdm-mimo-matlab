classdef NativeIQMailbox < handle
    %NATIVEIQMAILBOX Bounded SPSC IQ ring with versioned channel/session identity.
    % Producer and consumer write distinct aligned counters. A committed slot
    % cannot be reused until the consumer acknowledges its independent copy.
    properties (SetAccess=private)
        Path
        Channels
        BlockSamples
        Capacity
        SessionID
        Role
        FastMapping = false
        Closed = true
    end
    properties (Access=private)
        Mapping = []
        HeaderMapping = []
        SlotMapping = []
        SlotWords
        LastReadIndex = 0
    end
    methods
        function obj = NativeIQMailbox(path,cfg,direction,options)
            arguments
                path (1,1) string
                cfg (1,1) struct
                direction (1,1) string {mustBeMember(direction,["tx","rx"])}
                options.Create (1,1) logical = false
                options.FastMapping (1,1) logical = false
                options.Role (1,1) string {mustBeMember(options.Role,["producer","consumer"])} = "producer"
            end
            id = 'sdr:ofdm:IQMailboxSchema';
            assert(strlength(path)>0,id,'Mailbox path is empty.');
            channels = 1; sessionID = 1;
            if direction=="tx", channelField = 'TxChannels'; capacityField = 'TxCapacity';
            else, channelField = 'RxChannels'; capacityField = 'RxCapacity'; end
            if isfield(cfg,channelField), channels = cfg.(channelField); end
            if isfield(cfg,'IPCSessionID'), sessionID = cfg.IPCSessionID; end
            if isfield(cfg,'ChannelSchemaVersion')
                assert(isequal(cfg.ChannelSchemaVersion,2),id,'Unsupported channel schema version.');
            end
            assert(isa(channels,'double') && isvector(channels) && ~isempty(channels) ...
                && numel(channels)<=2 && all(ismember(channels,[1 2])) ...
                && numel(unique(channels))==numel(channels),id,'Invalid channel IDs/order.');
            validateattributes(cfg.BlockSamples,{'double'}, ...
                {'scalar','real','integer','finite','>=',2,'<=',1048576});
            validateattributes(cfg.(capacityField),{'double'}, ...
                {'scalar','real','integer','finite','>=',1,'<=',64});
            validateattributes(cfg.SampleRateHz,{'double'},{'scalar','real','finite','positive'});
            validateattributes(sessionID,{'double'}, ...
                {'scalar','real','integer','finite','positive','<=',flintmax/2});
            obj.Path = path; obj.Role = options.Role; obj.Channels = channels(:).';
            obj.BlockSamples = cfg.BlockSamples; obj.Capacity = cfg.(capacityField);
            obj.SessionID = sessionID;
            obj.FastMapping = options.FastMapping;
            obj.SlotWords = 8+2*obj.BlockSamples*numel(obj.Channels);
            bytes = 16*8+8*obj.SlotWords*obj.Capacity;
            assert(bytes<=256*1024^2,id,'IQ mailbox exceeds 256 MiB.');
            expected = zeros(16,1,'uint64');
            expected(1:6) = [uint64(hex2dec('53445249'));uint64(2); ...
                uint64(obj.BlockSamples);uint64(numel(obj.Channels));uint64(obj.Capacity); ...
                typecast(cfg.SampleRateHz,'uint64')];
            expected(7:6+numel(obj.Channels)) = uint64(obj.Channels);
            expected(9) = uint64(sessionID);
            if options.Create
                assert(~isfile(path),'sdr:ofdm:IQMailboxExists','IQ mailbox already exists.');
                createFile(path,expected,bytes);
            end
            file = dir(path);
            assert(isscalar(file) && file.bytes==bytes,id,'Mailbox file size differs from expected layout.');
            if obj.FastMapping
                obj.HeaderMapping = memmapfile(char(path),'Format','uint64', ...
                    'Writable',true,'Repeat',16);
                obj.SlotMapping = memmapfile(char(path),'Offset',128,'Format','double', ...
                    'Writable',true,'Repeat',obj.SlotWords*obj.Capacity);
            else
                obj.Mapping = memmapfile(char(path),'Format', ...
                {'uint64',[16 1],'Header';'double',[obj.SlotWords obj.Capacity],'Slots'}, ...
                'Writable',true,'Repeat',1);
            end
            actual = obj.header();
            assert(isequal(actual(1:9),expected(1:9)),id, ...
                'Mailbox version, rate, channel order or session differs.');
            assert(actual(10)>=actual(11) && actual(10)-actual(11)<=uint64(obj.Capacity), ...
                id,'Mailbox counters are inconsistent.');
            obj.Closed = false;
        end
        function accepted = write(obj,iq,meta)
            if nargin<3, meta = struct(); end
            obj.checkRole("producer");
            validateattributes(iq,{'double'}, ...
                {'size',[obj.BlockSamples numel(obj.Channels)],'finite'});
            h = obj.header();
            produced = double(h(10)); consumed = double(h(11));
            assert(produced<flintmax/2-1,'sdr:ofdm:IQMailboxSequence','Sequence exhausted.');
            if produced-consumed>=obj.Capacity
                obj.setHeader(12,h(12)+uint64(1));
                accepted = false; return;
            end
            index = produced+1; elapsed = 0; seconds = 0; discontinuity = false;
            packetSequence = 0; packetKind = 0; protocolEpoch = 0;
            if isfield(meta,'Index'), index = meta.Index; end
            if isfield(meta,'ElapsedSeconds'), elapsed = meta.ElapsedSeconds; end
            if isfield(meta,'ReadSeconds'), seconds = meta.ReadSeconds; end
            if isfield(meta,'Discontinuity'), discontinuity = meta.Discontinuity; end
            if isfield(meta,'PacketSequence'), packetSequence = meta.PacketSequence; end
            if isfield(meta,'PacketKind'), packetKind = meta.PacketKind; end
            if isfield(meta,'ProtocolEpoch'), protocolEpoch = meta.ProtocolEpoch; end
            if isfield(meta,'Channels')
                assert(isequal(double(meta.Channels(:).'),obj.Channels), ...
                    'sdr:ofdm:IQMailboxSchema','Metadata channel order differs.');
            end
            if isfield(meta,'SamplesPerChannel')
                assert(meta.SamplesPerChannel==obj.BlockSamples, ...
                    'sdr:ofdm:IQMailboxSchema','Metadata sample count differs.');
            end
            if isfield(meta,'ChannelSchemaVersion')
                assert(meta.ChannelSchemaVersion==2,'sdr:ofdm:IQMailboxSchema','Metadata version differs.');
            end
            validateattributes(index,{'double'},{'scalar','integer','finite','positive','<=',flintmax/2});
            validateattributes(elapsed,{'double'},{'scalar','real','finite','nonnegative'});
            validateattributes(seconds,{'double'},{'scalar','real','finite','nonnegative'});
            assert(isscalar(discontinuity) && any(discontinuity==[0 1]), ...
                'sdr:ofdm:IQMailboxMetadata','Discontinuity must be scalar logical.');
            validateattributes(packetSequence,{'double'},{'scalar','real','integer','finite','>=',0,'<=',65535});
            validateattributes(packetKind,{'double'},{'scalar','real','integer','finite','>=',0,'<=',2});
            validateattributes(protocolEpoch,{'double'},{'scalar','real','integer','finite','>=',0,'<=',flintmax/2});
            sequence = produced+1; slot = mod(produced,obj.Capacity)+1;
            count = numel(iq);
            if obj.FastMapping
                offset = (slot-1)*obj.SlotWords;
                obj.SlotMapping.Data(offset+1) = 2*sequence-1;
                obj.SlotMapping.Data(offset+2:offset+8) = ...
                    [index;elapsed;seconds;double(discontinuity);packetSequence;packetKind;protocolEpoch];
                obj.SlotMapping.Data(offset+9:offset+8+count) = real(iq(:));
                obj.SlotMapping.Data(offset+9+count:offset+8+2*count) = imag(iq(:));
                obj.SlotMapping.Data(offset+1) = 2*sequence;
            else
                values = zeros(obj.SlotWords-1,1);
                values(1:4) = [index;elapsed;seconds;double(discontinuity)];
                % Reserved schema-v2 words carry optional logical-PHY metadata.
                values(5:7) = [packetSequence;packetKind;protocolEpoch];
                values(8:7+count) = real(iq(:));
                values(8+count:7+2*count) = imag(iq(:));
                obj.Mapping.Data.Slots(1,slot) = 2*sequence-1;
                obj.Mapping.Data.Slots(2:end,slot) = values;
                obj.Mapping.Data.Slots(1,slot) = 2*sequence;
            end
            obj.setHeader(10,uint64(sequence));
            obj.setHeader(14,max(h(14),uint64(sequence-consumed)));
            accepted = true;
        end
        function accepted = writeBlock(obj,iq,index,elapsedSeconds,discontinuity)
            %WRITEBLOCK Publish one RX block without allocating metadata structs.
            obj.checkRole("producer");
            validateattributes(iq,{'double'}, ...
                {'size',[obj.BlockSamples numel(obj.Channels)],'finite'});
            validateattributes(index,{'double'}, ...
                {'scalar','real','integer','finite','positive','<=',flintmax/2});
            validateattributes(elapsedSeconds,{'double'},{'scalar','real','finite','nonnegative'});
            assert(isscalar(discontinuity) && isreal(discontinuity) ...
                && (discontinuity==0 || discontinuity==1), ...
                'sdr:ofdm:IQMailboxMetadata','Discontinuity must be scalar logical.');
            h = obj.header();
            produced = double(h(10)); consumed = double(h(11));
            assert(produced<flintmax/2-1,'sdr:ofdm:IQMailboxSequence','Sequence exhausted.');
            if produced-consumed>=obj.Capacity
                obj.setHeader(12,h(12)+uint64(1));
                accepted = false; return;
            end
            sequence = produced+1; slot = mod(produced,obj.Capacity)+1;
            count = numel(iq);
            if obj.FastMapping
                offset = (slot-1)*obj.SlotWords;
                obj.SlotMapping.Data(offset+1) = 2*sequence-1;
                obj.SlotMapping.Data(offset+2:offset+8) = ...
                    [index;elapsedSeconds;0;double(discontinuity);0;0;0];
                obj.SlotMapping.Data(offset+9:offset+8+count) = real(iq(:));
                obj.SlotMapping.Data(offset+9+count:offset+8+2*count) = imag(iq(:));
                obj.SlotMapping.Data(offset+1) = 2*sequence;
            else
                obj.Mapping.Data.Slots(1,slot) = 2*sequence-1;
                obj.Mapping.Data.Slots(2:8,slot) = ...
                    [index;elapsedSeconds;0;double(discontinuity);0;0;0];
                obj.Mapping.Data.Slots(9:8+count,slot) = real(iq(:));
                obj.Mapping.Data.Slots(9+count:8+2*count,slot) = imag(iq(:));
                obj.Mapping.Data.Slots(1,slot) = 2*sequence;
            end
            obj.setHeader(10,uint64(sequence));
            obj.setHeader(14,max(h(14),uint64(sequence-consumed)));
            accepted = true;
        end
        function [iq,meta] = read(obj)
            obj.checkRole("consumer");
            iq = complex(zeros(0,numel(obj.Channels)));
            meta = struct('PacketSequence',0,'PacketKind',0,'ProtocolEpoch',0);
            h = obj.header();
            consumed = double(h(11));
            if h(10)<=h(11), return; end
            sequence = consumed+1; slot = mod(consumed,obj.Capacity)+1;
            if obj.FastMapping
                offset = (slot-1)*obj.SlotWords;
                stamp = obj.SlotMapping.Data(offset+1);
                if stamp~=2*sequence, return; end
                values = obj.SlotMapping.Data(offset+2:offset+obj.SlotWords);
                if obj.SlotMapping.Data(offset+1)~=stamp, return; end
            else
                stamp = obj.Mapping.Data.Slots(1,slot);
                if stamp~=2*sequence, return; end
                values = zeros(obj.SlotWords-1,1);
                values(:) = obj.Mapping.Data.Slots(2:end,slot);
                if obj.Mapping.Data.Slots(1,slot)~=stamp, return; end
            end
            count = obj.BlockSamples*numel(obj.Channels);
            iq = reshape(complex(values(8:7+count),values(8+count:7+2*count)), ...
                obj.BlockSamples,numel(obj.Channels));
            index = values(1);
            gap = values(4)~=0 || index~=obj.LastReadIndex+1;
            meta = struct('Index',index,'ElapsedSeconds',values(2),'ReadSeconds',values(3), ...
                'Discontinuity',gap,'IPCSequence',sequence,'Channels',obj.Channels, ...
                'SamplesPerChannel',obj.BlockSamples,'ChannelSchemaVersion',2, ...
                'PacketSequence',values(5),'PacketKind',values(6),'ProtocolEpoch',values(7));
            obj.LastReadIndex = index;
            obj.setHeader(11,uint64(sequence));
        end
        function value = stats(obj)
            obj.checkOpen(); h = obj.header();
            value = struct('ProducedBlocks',double(h(10)),'ConsumedBlocks',double(h(11)), ...
                'RejectedBlocks',double(h(12)),'Depth',double(h(10)-h(11)), ...
                'MaxDepth',double(h(14)),'Capacity',obj.Capacity,'BlockSamples',obj.BlockSamples, ...
                'Channels',obj.Channels,'SessionID',obj.SessionID,'ChannelSchemaVersion',2);
        end
        function close(obj)
            obj.Mapping = []; obj.HeaderMapping = []; obj.SlotMapping = []; obj.Closed = true;
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function h = header(obj)
            if obj.FastMapping, h = obj.HeaderMapping.Data;
            else, h = obj.Mapping.Data.Header; end
        end
        function setHeader(obj,index,value)
            if obj.FastMapping, obj.HeaderMapping.Data(index) = value;
            else, obj.Mapping.Data.Header(index) = value; end
        end
        function checkOpen(obj)
            assert(~obj.Closed,'sdr:ofdm:IQMailboxClosed','IQ mailbox is closed.');
        end
        function checkRole(obj,role)
            obj.checkOpen();
            assert(obj.Role==role,'sdr:ofdm:IQMailboxRole','Wrong SPSC endpoint role.');
        end
    end
end

function createFile(path,header,bytes)
% MATLAB fseek cannot extend a file; allocate in bounded one-MiB writes.
fid = fopen(path,'w');
assert(fid>=0,'sdr:ofdm:IQMailboxFile','Cannot create IQ mailbox.');
cleanup = onCleanup(@()fclose(fid));
try
    assert(fwrite(fid,header,'uint64')==numel(header), ...
        'sdr:ofdm:IQMailboxFile','Cannot write IQ header.');
    remaining = bytes-8*numel(header);
    chunk = zeros(min(remaining,1024*1024),1,'uint8');
    while remaining>0
        count = min(remaining,numel(chunk));
        assert(fwrite(fid,chunk(1:count),'uint8')==count, ...
            'sdr:ofdm:IQMailboxFile','Cannot allocate IQ mailbox.');
        remaining = remaining-count;
    end
    clear cleanup;
catch exception
    clear cleanup;
    % This exact file was created above, after rejecting pre-existing paths.
    if isfile(path), delete(path); end
    rethrow(exception);
end
end
