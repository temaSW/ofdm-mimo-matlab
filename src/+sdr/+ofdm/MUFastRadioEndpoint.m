classdef MUFastRadioEndpoint < handle
    %MUFASTRADIOENDPOINT Autonomous RF-only MAC around the existing MU PHY.
    properties (SetAccess=private)
        Config
        OwnerID
        Role
        UserID = 0
        Engine = []
        Error = ""
        Done = false
        Sessions = 0
        Polls = 0
        FeedbackQueued = 0
    end
    properties (Access=private)
        Settings
        HeaderConfig
        HeaderSamples
        Buffer = complex(zeros(0,1))
        Queue = {}
        PendingWave = []
        PendingPacket = struct()
        Token = uint32.empty(1,0)
        RetiredTokens = {}
        LastGrantedSequence = -1
        PollUsers
        PollIndex = 0
        GrantUser = 0
        GrantSequence = 0
        GrantAt = NaN
        GuardUntil = -Inf
        NeedPoll = false
        FeedbackTrace = []
        NowFcn = []
    end
    methods
        function obj=MUFastRadioEndpoint(cfg,ownerID)
            obj.Settings=sdr.ofdm.muFastDeploymentConfig(cfg);
            assert(obj.Settings.Transport=="radio",'sdr:ofdm:MURadioEndpoint','Radio deployment required.');
            nodes=sdr.ofdm.muFastNodes(cfg);
            owner=nodes.Devices([nodes.Devices.OwnerID]==string(ownerID));
            assert(isscalar(owner),'sdr:ofdm:MURadioEndpoint','Unknown owner.');
            obj.Config=cfg; obj.OwnerID=string(ownerID); obj.Role=owner.Role;
            obj.PollUsers=find(obj.Settings.ActiveUsers);
            if obj.Role=="bs"
                obj.Token=cfg.Fast.SessionToken;
                if isfield(cfg.Fast,'Diagnostic') && cfg.Fast.Diagnostic.Enabled
                    obj.FeedbackTrace=sdr.ofdm.MUFastTrace('rf-bs');
                end
                obj.Engine=sdr.ofdm.MUFastState(cfg,'bs',[],[],obj.FeedbackTrace);
            else
                obj.UserID=owner.UEIDs;
            end
            obj.HeaderConfig=sdr.ofdm.controlConfig(cfg);
            ref=sdr.ofdm.training(obj.HeaderConfig);
            obj.HeaderConfig.NumDataSymbols=max(obj.HeaderConfig.NumDataSymbols,ceil(253/numel(ref.DataBins)));
            obj.HeaderConfig.MaxFrames=1;
            ref=sdr.ofdm.training(obj.HeaderConfig); obj.HeaderSamples=ref.FrameLength;
        end
        function begin(obj,now)
            if obj.Role=="bs", obj.Engine.begin(now); end
        end
        function setClock(obj,nowFcn)
            validateattributes(nowFcn,{'function_handle'},{'scalar'});
            obj.NowFcn=nowFcn;
        end
        function [wave,packet]=takeTX(obj,now)
            now=obj.currentTime(now);
            wave=[]; packet=struct();
            if obj.Done, return; end
            if obj.Role=="ue"
                if isempty(obj.Queue), return; end
            else
                if obj.GrantUser>0
                    if now-obj.GrantAt>obj.Settings.PollTimeoutSeconds
                        obj.Error="RF poll timeout UE"+obj.GrantUser+"; unresolved grant, local BS stopped.";
                        obj.Done=true;
                    end
                    return;
                end
                if now<obj.GuardUntil, return; end
                if isempty(obj.Queue)
                    if obj.NeedPoll
                        user=obj.PollUsers(obj.PollIndex);
                        message=struct('UserID',user,'Sequence',obj.GrantSequence,'Token',obj.Token);
                        [~,poll]=sdr.ofdm.muFastRadioControl('encode',obj.Config,message);
                        obj.GrantUser=user; obj.GrantAt=obj.currentTime(now); obj.Polls=obj.Polls+1;
                        obj.Queue={struct('Waveform',poll,'Kind',"POLL",'Sequence',obj.GrantSequence)};
                    else
                        obj.Engine.poll(now);
                        [data,meta]=obj.Engine.takeTX();
                        if isempty(data)
                            obj.Done=obj.Engine.Done; obj.Error=obj.Engine.Error; return;
                        end
                        status=obj.Engine.feedbackStatus();
                        obj.GrantSequence=status.Sequence+32768;
                        message=struct('UserID',0,'Sequence',obj.Config.Fast.Sequence,'Token',obj.Token);
                        [~,announce]=sdr.ofdm.muFastRadioControl('encode',obj.Config,message);
                        obj.Queue={struct('Waveform',announce,'Kind',"ANNOUNCE",'Sequence',status.Sequence), ...
                            struct('Waveform',data(1:meta.FrameSamples,:),'Kind',"DATA",'Sequence',status.Sequence)};
                        obj.PollIndex=1; obj.NeedPoll=true;
                    end
                end
            end
            item=obj.Queue{1}; obj.Queue(1)=[];
            wave=item.Waveform; packet=rmfield(item,'Waveform');
        end
        function push(obj,iq,now)
            now=obj.currentTime(now);
            if obj.Done, return; end
            if obj.Role=="bs"
                if obj.GrantUser==0, return; end
                target=obj.GrantUser;
                obj.Engine.push(iq,now); status=obj.Engine.feedbackStatus();
                accepted=status.AcceptedSequence(target)==obj.GrantSequence ...
                    && isequal(status.AcceptedToken{target},obj.Token);
                if accepted
                    obj.GrantUser=0; obj.GuardUntil=obj.currentTime(now)+obj.Settings.GuardSeconds;
                    obj.PollIndex=obj.PollIndex+1;
                    if obj.PollIndex>numel(obj.PollUsers), obj.NeedPoll=false; end
                elseif status.Sequence+32768~=obj.GrantSequence
                    obj.Error="RF grant lost its pending DATA without a matching RF report; local BS stopped.";
                    obj.Done=true;
                end
                return;
            end
            validateattributes(iq,{'double','single'},{'column','finite'});
            obj.Buffer=[obj.Buffer;double(iq)];
            if numel(obj.Buffer)>16384, obj.Buffer=obj.Buffer(end-16383:end); end
            for attempt=1:8
                [present,crop]=sdr.ofdm.muFastPreamblePresent(obj.Buffer,obj.HeaderConfig);
                if ~present, return; end
                found=sdr.ofdm.receive(obj.Buffer(crop:end),obj.HeaderConfig);
                if isempty(found.Frames), return; end
                frame=found.Frames(1); first=frame.StartSample+crop-1;
                if numel(frame.Bits)<253, return; end
                bits=frame.Bits(1:253);
                version=bitsToNumber(bits(78:85));
                last=first+obj.HeaderSamples-1;
                if version==81
                    message=sdr.ofdm.muFastRadioControl('decode',obj.Config,obj.Buffer(first:last));
                    if ~isempty(fieldnames(message)), obj.acceptControl(message,now); end
                elseif version==2 && ~isempty(obj.Engine)
                    symbolLength=obj.Config.Nfft+obj.Config.CyclicPrefix;
                    last=first+obj.HeaderSamples+(obj.Config.NumDataSymbols+8)*symbolLength+obj.Config.GuardSamples-1;
                    if numel(obj.Buffer)<last, return; end
                    obj.Engine.push(obj.Buffer(first:last),now);
                    [reply,meta]=obj.Engine.takeTX();
                    if ~isempty(reply)
                        obj.PendingWave=reply(meta.SlotOffsetSamples+(1:meta.FrameSamples),:);
                        obj.PendingPacket=meta;
                    end
                end
                obj.Buffer(1:last)=[];
            end
        end
        function out=snapshot(obj,now)
            if isempty(obj.Engine)
                user=struct('UserID',obj.UserID,'Sequence',NaN,'HeaderValid',false,'Valid',false, ...
                    'Phase',"waiting-radio",'Symbols',[],'InputPSD',[]);
                out=struct('Role','ue','OwnerID',obj.OwnerID,'Users',user,'ElapsedSeconds',now);
            else
                out=obj.Engine.liveSnapshot(now);
            end
            out.OwnerID=obj.OwnerID; out.Error=obj.Error;
            if ~isempty(obj.FeedbackTrace), out.FeedbackTrace=obj.FeedbackTrace.snapshot(); end
            out.RadioControl=struct('Transport',"rf-poll-v1",'Sessions',obj.Sessions, ...
                'Polls',obj.Polls,'FeedbackQueued',obj.FeedbackQueued, ...
                'SessionToken',obj.Token,'LocalOnly',true,'CommonClockRequired',false);
        end
        function yes=currentTX(obj,packet)
            yes=obj.Role=="bs" || (isfield(packet,'Token') && isequal(packet.Token,obj.Token));
        end
    end
    methods (Access=private)
        function now=currentTime(obj,fallback)
            now=fallback;
            if ~isempty(obj.NowFcn), now=obj.NowFcn(); end
        end
        function acceptControl(obj,message,now)
            if message.UserID==0
                if isequal(obj.Token,message.Token), return; end
                if any(cellfun(@(token)isequal(token,message.Token),obj.RetiredTokens)), return; end
                if ~isempty(obj.Token)
                    obj.RetiredTokens{end+1}=obj.Token;
                    if numel(obj.RetiredTokens)>64
                        obj.Error="RF session budget exceeded; restart the local receiver."; obj.Done=true; return;
                    end
                end
                obj.Token=message.Token;
                local=obj.Config; local.Fast.SessionToken=message.Token; local.Fast.Sequence=message.Sequence;
                local.Fast.MaxCycles=min(10000,floor((32767-message.Sequence)/2)+1);
                local.Fast.MaxTXBlocks=100000;
                obj.Engine=sdr.ofdm.MUFastUE(local,obj.UserID);
                obj.Engine.begin(now); obj.LastGrantedSequence=-1;
                obj.PendingWave=[]; obj.PendingPacket=struct(); obj.Queue={};
                obj.Sessions=obj.Sessions+1;
            elseif message.UserID==obj.UserID && isequal(message.Token,obj.Token) ...
                    && message.Sequence~=obj.LastGrantedSequence && ~isempty(obj.PendingWave) ...
                    && obj.PendingPacket.Sequence==message.Sequence
                obj.Queue={struct('Waveform',obj.PendingWave,'Kind',"ACK", ...
                    'Sequence',message.Sequence,'Token',message.Token)};
                obj.PendingWave=[]; obj.PendingPacket=struct();
                obj.LastGrantedSequence=message.Sequence;
                obj.FeedbackQueued=obj.FeedbackQueued+1;
            end
        end
    end
end
function value=bitsToNumber(bits)
value=0;
for bit=reshape(bits,1,[]), value=2*value+double(bit); end
end
