classdef MUFastULMailbox < handle
    %MUFASTULMAILBOX Fixed metadata-only SPSC control messages, never RF CSI.
    % NativeIQMailbox provides commit/counter ownership; no new seqlock exists.
    properties (SetAccess=private)
        User
        Root
        Closed = true
    end
    properties (Access=private)
        Owners
        Token
        Boxes = cell(3,2)
        MaxSamples=4096
    end
    methods (Static)
        function paths=createAll(cfg,root)
            settings=sdr.ofdm.muFastULConfig(cfg); paths=strings(0,0);
            if settings.Transport~="mapped", return; end
            assert(settings.Enabled,'sdr:ofdm:MUULMailboxSchema','Mapped arbitration must be enabled.');
            [~,token]=identity(cfg); layout=wireConfig(token); root=string(root);
            assert(isscalar(root) && isfolder(root),'sdr:ofdm:MUULMailboxSchema','Existing control root required.');
            paths=strings(3,2);
            for type=1:3
                for user=1:2, paths(type,user)=wirePath(root,type,user); end
            end
            assert(~any(isfile(paths),'all'),'sdr:ofdm:IQMailboxExists','Control mailboxes already exist.');
            created=strings(0,1); box=[];
            try
                warmScratch(root,layout);
                for type=1:3
                    for user=1:2
                        created(end+1)=paths(type,user); %#ok<AGROW>
                        box=sdr.ofdm.NativeIQMailbox(paths(type,user),layout,"rx", ...
                            Create=true,FastMapping=true,Role="producer");
                        box.stats(); box.close(); box=[];
                    end
                end
            catch exception
                if ~isempty(box), box.close(); end
                for k=1:numel(created), if isfile(created(k)), delete(created(k)); end, end
                rethrow(exception);
            end
        end
    end
    methods
        function obj=MUFastULMailbox(cfg,root,user)
            validateattributes(user,{'double'},{'scalar','integer','>=',0,'<=',2});
            [obj.Owners,obj.Token]=identity(cfg);
            if sdr.ofdm.rsmaFDMAEnabled(cfg), obj.MaxSamples=8192; end
            obj.Root=string(root); obj.User=user; layout=wireConfig(obj.Token);
            warmCodec(obj.Owners,obj.Token); % Pure values; no live queue counters are touched.
            try
                for type=1:3
                    for target=1:2
                        if user~=0 && target~=user, continue; end
                        role="consumer";
                        if (type==2 && user==0) || (type~=2 && user==target), role="producer"; end
                        path=wirePath(obj.Root,type,target);
                        % Touch the actual tiny file pages without changing its
                        % live produced/consumed counters or publishing messages.
                        touch=memmapfile(char(path),'Format','uint8'); bytes=touch.Data;
                        assert(~isempty(bytes),'sdr:ofdm:MUULMailboxSchema','Empty control file.');
                        touch=[]; %#ok<NASGU>
                        obj.Boxes{type,target}=sdr.ofdm.NativeIQMailbox(path,layout,"rx", ...
                            FastMapping=true,Role=role);
                        obj.Boxes{type,target}.stats();
                    end
                end
                obj.Closed=false;
            catch exception
                obj.close(); rethrow(exception);
            end
        end
        function accepted=write(obj,kind,user,message)
            type=typeID(kind); obj.checkRole(type,user,true);
            body=encode(message,type,user,obj.Owners,obj.Token,obj.MaxSamples);
            accepted=obj.Boxes{type,user}.write(body);
        end
        function message=read(obj,kind,user)
            type=typeID(kind); obj.checkRole(type,user,false);
            [body,~]=obj.Boxes{type,user}.read(); message=[];
            if isempty(body), return; end
            message=decode(body,type,user,obj.Owners,obj.Token,obj.MaxSamples);
        end
        function out=snapshotTransport(obj)
            queues=cell(3,2);
            if ~obj.Closed
                for type=1:3
                    for user=1:2
                        if ~isempty(obj.Boxes{type,user}), queues{type,user}=obj.Boxes{type,user}.stats(); end
                    end
                end
            end
            out=struct('Transport',"mapped",'Closed',obj.Closed,'User',obj.User, ...
                'BlockSamples',32,'Capacity',2,'FastMapping',true,'ObserverRetained',false,'Queues',{queues});
        end
        function close(obj)
            for k=1:numel(obj.Boxes)
                if ~isempty(obj.Boxes{k}), obj.Boxes{k}.close(); obj.Boxes{k}=[]; end
            end
            obj.Closed=true;
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function checkRole(obj,type,user,writing)
            assert(~obj.Closed,'sdr:ofdm:MUULMailboxClosed','Control endpoint is closed.');
            assert(isnumeric(user) && isscalar(user) && isfinite(user) && any(user==[1 2]), ...
                'sdr:ofdm:MUULMailboxRole','Target user must be 1 or 2.');
            producer=(type==2 && obj.User==0) || (type~=2 && obj.User==user);
            attached=obj.User==0 || obj.User==user;
            assert(attached && producer==writing,'sdr:ofdm:MUULMailboxRole','Wrong control endpoint role.');
        end
    end
end

function [owners,token]=identity(cfg)
nodes=sdr.ofdm.muFastNodes(cfg);
assert(nodes.Topology=="independent",'sdr:ofdm:MUULMailboxSchema','Independent owner mapping required.');
owners=string({nodes.UEs.OwnerID}); token=cfg.Fast.SessionToken;
validateattributes(token,{'uint32'},{'row','numel',4});
end
function cfg=wireConfig(token)
% The reduced header key is an IPC filter; the body checks all 128 bits.
key=bitshift(uint64(token(1)),20)+bitand(uint64(token(2)),uint64(2^20-1));
cfg=struct('ChannelSchemaVersion',2,'RxChannels',1,'RxCapacity',2, ...
    'BlockSamples',32,'SampleRateHz',1,'IPCSessionID',double(key)+1);
end
function value=typeID(kind)
kind=string(kind); names=["ready","permit","drain"];
assert(isscalar(kind) && any(kind==names),'sdr:ofdm:MUULMailboxSchema','Unknown control message type.');
value=find(kind==names,1);
end
function path=wirePath(root,type,user)
names=["ready","permit","drain"];
path=fullfile(root,"ul-"+names(type)+"-"+user+".bin");
end
function body=encode(message,type,user,owners,token,maxSamples)
if nargin<6, maxSamples=4096; end
id='sdr:ofdm:MUULMailboxSchema';
fields={'SessionToken','OwnerID','UEID','Sequence','Kind','Generation','FrameSamples'};
if type==2, fields{end+1}='GrantedAtSeconds'; elseif type==3, fields{end+1}='Fence'; end
exactFields(message,fields,id);
assert(isequal(message.SessionToken,token),'sdr:ofdm:MUULMailboxSession','Wrong full control session token.');
assert(isscalar(string(message.OwnerID)) && string(message.OwnerID)==owners(user) ...
    && scalarInteger(message.UEID,1,2) && message.UEID==user,id,'Wrong owner/user binding.');
assert(scalarInteger(message.Sequence,0,65535) && scalarInteger(message.Generation,1,flintmax/2-1) ...
    && scalarInteger(message.FrameSamples,1,maxSamples),id,'Invalid control identity or frame length.');
kind=string(message.Kind); assert(isscalar(kind) && any(kind==["CSI","ACK"]),id,'Unknown RF frame kind.');
body=zeros(32,1); body(1:12)=[hex2dec('53445255');1;type;user;double(token(:)); ...
    double(message.Sequence);find(kind==["CSI","ACK"],1);double(message.Generation);double(message.FrameSamples)];
if type==2
    assert(scalarFinite(message.GrantedAtSeconds) && message.GrantedAtSeconds>=0,id,'Invalid permit time.');
    body(13)=message.GrantedAtSeconds;
elseif type==3
    fence=message.Fence;
    fenceFields={'Generation','Match','Closed','Drained','Target','Completed', ...
        'ZeroPushesRequired','ZeroPushesCompleted','Running','RFQualified'};
    exactFields(fence,fenceFields,id);
    assert(scalarInteger(fence.Generation,1,flintmax/2-1) && fence.Generation==message.Generation, ...
        id,'Fence generation differs from the request.');
    for name=["Match","Closed","Drained","Running","RFQualified"]
        assert(scalarFlag(fence.(name)),id,'Fence flags must be finite scalar booleans.');
    end
    assert(~fence.RFQualified,id,'Native digital drain is not RF qualification.');
    for name=["Target","Completed","ZeroPushesCompleted"]
        assert(scalarInteger(fence.(name),0,flintmax/2-1),id,'Invalid native fence counter.');
    end
    assert(scalarInteger(fence.ZeroPushesRequired,1,64),id,'Invalid zero-push requirement.');
    body(14:23)=[double(fence.Generation);double(fence.Match);double(fence.Closed); ...
        double(fence.Drained);double(fence.Running);double(fence.Target);double(fence.Completed); ...
        double(fence.ZeroPushesRequired);double(fence.ZeroPushesCompleted);double(fence.RFQualified)];
end
end
function message=decode(body,type,user,owners,token,maxSamples)
if nargin<6, maxSamples=4096; end
id='sdr:ofdm:MUULMailboxSchema';
assert(isa(body,'double') && isequal(size(body),[32 1]) && all(isfinite(body)) ...
    && all(imag(body)==0),id,'Invalid real metadata body.');
body=real(body);
assert(body(1)==hex2dec('53445255') && body(2)==1 && body(3)==type && body(4)==user, ...
    id,'Control version/type/user differs.');
assert(isequal(body(5:8).',double(token)),'sdr:ofdm:MUULMailboxSession','Wrong full body token.');
assert(all(body(24:32)==0) && scalarInteger(body(10),1,2),id,'Unknown control payload.');
kinds=["CSI","ACK"];
message=struct('SessionToken',token,'OwnerID',owners(user),'UEID',user,'Sequence',body(9), ...
    'Kind',kinds(body(10)),'Generation',body(11),'FrameSamples',body(12));
if type==2
    assert(all(body(14:23)==0),id,'Unexpected native progress in permit.');
    message.GrantedAtSeconds=body(13);
elseif type==3
    assert(body(13)==0,id,'Unexpected permit clock in drain.');
    message.Fence=struct('Generation',body(14),'Match',logicalFlag(body(15),id), ...
        'Closed',logicalFlag(body(16),id),'Drained',logicalFlag(body(17),id), ...
        'Target',body(19),'Completed',body(20),'ZeroPushesRequired',body(21), ...
        'ZeroPushesCompleted',body(22),'Running',logicalFlag(body(18),id),'RFQualified',logicalFlag(body(23),id));
else
    assert(all(body(13:23)==0),id,'Unexpected native progress in readiness.');
end
encode(message,type,user,owners,token,maxSamples); % Validate every decoded scalar/schema.
end
function exactFields(value,fields,id)
assert(isstruct(value) && isscalar(value) && isequal(sort(fieldnames(value)),sort(fields(:))), ...
    id,'Only the fixed control metadata schema is allowed.');
end
function yes=scalarFinite(value)
yes=isnumeric(value) && isreal(value) && isscalar(value) && isfinite(value);
end
function yes=scalarInteger(value,low,high)
yes=scalarFinite(value) && value>=low && value<=high && value==fix(value);
end
function yes=scalarFlag(value)
yes=(islogical(value) || isnumeric(value)) && isreal(value) && isscalar(value) ...
    && isfinite(value) && any(value==[0 1]);
end
function value=logicalFlag(value,id)
assert(scalarFlag(value),id,'Invalid native boolean value.'); value=logical(value);
end
function warmScratch(root,cfg)
path=fullfile(root,"ul-warm-"+string(char(java.util.UUID.randomUUID()))+".bin");
writer=[]; reader=[];
try
    writer=sdr.ofdm.NativeIQMailbox(path,cfg,"rx",Create=true,FastMapping=true,Role="producer");
    reader=sdr.ofdm.NativeIQMailbox(path,cfg,"rx",FastMapping=true,Role="consumer");
    for k=1:2
        assert(writer.write(zeros(32,1)),'sdr:ofdm:MUULMailboxSchema','Scratch write failed.');
        [body,~]=reader.read(); assert(isequal(size(body),[32 1]) && all(body==0), ...
            'sdr:ofdm:MUULMailboxSchema','Scratch read failed.');
    end
    [body,~]=reader.read(); assert(isempty(body),'sdr:ofdm:MUULMailboxSchema','Scratch queue did not empty.');
    writer.close(); reader.close(); delete(path);
catch exception
    if ~isempty(writer), writer.close(); end
    if ~isempty(reader), reader.close(); end
    if isfile(path), delete(path); end
    rethrow(exception);
end
end
function warmCodec(owners,token)
for user=1:2
    r=struct('SessionToken',token,'OwnerID',owners(user),'UEID',user,'Sequence',0, ...
        'Kind',"CSI",'Generation',1,'FrameSamples',3728);
    decode(encode(r,1,user,owners,token),1,user,owners,token);
    p=r; p.GrantedAtSeconds=0;
    decode(encode(p,2,user,owners,token),2,user,owners,token);
    d=r; d.Fence=struct('Generation',1,'Match',true,'Closed',true,'Drained',true, ...
        'Running',true,'Target',0,'Completed',0,'ZeroPushesRequired',6, ...
        'ZeroPushesCompleted',6,'RFQualified',false);
    decode(encode(d,3,user,owners,token),3,user,owners,token);
end
end
