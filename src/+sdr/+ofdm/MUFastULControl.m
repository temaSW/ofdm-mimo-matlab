classdef MUFastULControl < handle
    %MUFASTULCONTROL Host-only readiness/permit/drain mailboxes for three SDR.
    properties (SetAccess=private)
        Request = struct([])
        Granted = false
        WaitingFence = false
        Generation = 0
        Receipts = 0
        Cancelled = false
        Arbiter = []
        FDMAPermits = [NaN NaN]
        FDMADrained = [NaN NaN]
    end
    properties (Access=private)
        Config
        Settings
        Root
        Owner
        User
        FenceAt = NaN
        LastPoll = -Inf
        Observer = []
        Owners
        MatPaths
        Mailbox = []
        PermitMessage = struct([])
        QPC = []
        LastOffer = [0 0]
        Bands=1
        BurstSamples=0
    end
    methods
        function obj=MUFastULControl(cfg,root,owner,user)
            obj.Config=cfg; obj.Root=string(root); obj.Owner=string(owner); obj.User=user;
            obj.Settings=sdr.ofdm.muFastULConfig(cfg);
            assert(string(obj.Settings.Mode)=="host-permit-v1",'sdr:ofdm:MUULConfig', ...
                'Host mailboxes cannot coordinate a radio-only deployment.');
            nodes=sdr.ofdm.muFastNodes(cfg); obj.Owners=string({nodes.UEs.OwnerID});
            validateattributes(user,{'double'},{'scalar','integer','>=',0,'<=',2});
            expected=nodes.BSOwnerID; if user>0, expected=obj.Owners(user); end
            assert(obj.Owner==expected,'sdr:ofdm:MUULPermit','Owner/user control binding differs.');
            kinds=["ready","permit","drain"]; obj.MatPaths=strings(3,2);
            for type=1:3
                for target=1:2
                    obj.MatPaths(type,target)=fullfile(obj.Root,"ul-"+kinds(type)+"-"+obj.Owners(target)+".mat");
                end
            end
            if obj.Settings.Transport=="mapped"
                obj.Mailbox=sdr.ofdm.MUFastULMailbox(cfg,root,user);
            end
            if sdr.ofdm.rsmaFDMAEnabled(cfg)
                obj.Bands=2; link=sdr.ofdm.rsmaFDMALink(cfg);
                obj.BurstSamples=link.BurstSamples;
            end
            if user==0
                obj.Arbiter=sdr.ofdm.MUFastULArbiter(cfg.Fast.SessionToken, ...
                    obj.Owners,obj.Settings.TimeoutSeconds,cfg);
                if obj.Bands==2
                    obj.Arbiter(2)=sdr.ofdm.MUFastULArbiter(cfg.Fast.SessionToken, ...
                        obj.Owners,obj.Settings.TimeoutSeconds,cfg);
                end
            end
        end
        function setQPC(obj,log)
            obj.QPC=log;
        end
        function setObserver(obj,observer)
            assert(isempty(observer) || isa(observer,'function_handle'), ...
                'sdr:ofdm:MUULPermit','Mailbox observer must be a callback.');
            if obj.Settings.Transport=="mat", obj.Observer=observer;
            else, obj.Observer=[]; end % No mapped writer retains a nested owner callback.
        end
        function ready(obj,packet)
            assert(obj.User>0 && isempty(obj.Request),'sdr:ofdm:MUULPermit','Unresolved owner request.');
            if obj.Bands==2
                assert(packet.FrameSamples==obj.BurstSamples && packet.UserID==obj.User ...
                    && packet.Kind=="ACK" && packet.Sequence>=32768, ...
                    'sdr:ofdm:FDMAWave','Unexpected FDMA control request.');
            end
            obj.Generation=obj.Generation+1;
            obj.Cancelled=false;
            obj.PermitMessage=struct([]);
            obj.Request=struct('SessionToken',obj.Config.Fast.SessionToken, ...
                'OwnerID',obj.Owner,'UEID',obj.User,'Sequence',packet.Sequence, ...
                'Kind',string(packet.Kind),'Generation',obj.Generation,'FrameSamples',packet.FrameSamples);
            if ~isempty(obj.QPC), obj.QPC.ul('Ready',obj.Request); end
            obj.write("ready",obj.User,obj.Request);
        end
        function step(obj,now)
            if now-obj.LastPoll<.002, return; end
            obj.LastPoll=now;
            if obj.User==0
                for lane=1:obj.Bands
                    arb=obj.Arbiter(lane);
                    if isempty(arb.Active), continue; end
                    p=arb.Active;
                    r=obj.read("drain",p.UEID);
                    if ~isempty(r) && r.Generation==p.Generation
                        arb.finish(r);
                        if obj.Bands==2, obj.FDMADrained(p.UEID)=p.Sequence-32768; end
                        if ~isempty(obj.QPC), obj.QPC.ul('DrainSeen',r); end
                    end
                end
                for user=1:2
                    r=obj.read("ready",user);
                    if ~isempty(r)
                        if obj.Bands==2
                            assert(r.UEID==user && r.FrameSamples==obj.BurstSamples && r.Kind=="ACK" ...
                                && r.Sequence>=32768,'sdr:ofdm:FDMAWave','Wrong subband request.');
                        end
                        obj.Arbiter(min(user,obj.Bands)).offer(r);
                        if ~isempty(obj.QPC) && r.Generation>obj.LastOffer(user)
                            obj.LastOffer(user)=r.Generation;
                            obj.QPC.ul('ReadySeen',r);
                        end
                    end
                end
                for lane=1:obj.Bands
                    p=obj.Arbiter(lane).next(now);
                    if isempty(p), continue; end
                    if ~isempty(obj.QPC), obj.QPC.ul('Permit',p); end
                    obj.write("permit",p.UEID,p);
                    if obj.Bands==2, obj.FDMAPermits(p.UEID)=p.Sequence-32768; end
                end
            elseif ~isempty(obj.Request)
                if obj.WaitingFence
                    f=sdr.nativeTransport('txfence',obj.Generation);
                    assert(f.Running,'sdr:ofdm:MUULPermit','Native stopped before drain.');
                    if f.Drained
                        if ~isfinite(obj.FenceAt)
                            obj.FenceAt=now;
                            if ~isempty(obj.QPC), obj.QPC.ul('Fence',obj.Request,f.ZeroPushesCompleted); end
                        end
                        if now-obj.FenceAt>=obj.Settings.TailGuardSamples/obj.Config.SampleRateHz
                            r=obj.Request; r.Fence=f;
                            if ~isempty(obj.QPC), obj.QPC.ul('Drain',r,f.ZeroPushesCompleted); end
                            obj.write("drain",obj.User,r);
                            obj.Request=struct([]); obj.WaitingFence=false; obj.Granted=false;
                            obj.PermitMessage=struct([]);
                            obj.FenceAt=NaN; obj.Receipts=obj.Receipts+1;
                        end
                    end
                elseif ~obj.Granted
                    if isempty(obj.PermitMessage)
                        p=obj.read("permit",obj.User);
                        if ~isempty(p) && p.Generation==obj.Generation ...
                            && isequal(p.SessionToken,obj.Request.SessionToken) ...
                            && p.Sequence==obj.Request.Sequence && string(p.OwnerID)==obj.Owner ...
                            && p.UEID==obj.User && p.Kind==obj.Request.Kind && p.FrameSamples==obj.Request.FrameSamples
                            obj.PermitMessage=p;
                            if ~isempty(obj.QPC), obj.QPC.ul('PermitSeen',p); end
                        end
                    end
                    if ~isempty(obj.PermitMessage)
                        % A FIFO permit is consumed once. Retain its identity
                        % while initial native idle drain is still completing.
                        obj.Granted=sdr.nativeTransport('txpermit',obj.Generation);
                        if obj.Granted && ~isempty(obj.QPC), obj.QPC.ul('Granted',obj.Request); end
                        if obj.Granted && obj.Cancelled, obj.closeCancelled(); end
                    end
                end
            end
        end
        function accepted=enqueue(obj,block)
            assert(obj.Granted && ~obj.WaitingFence && ~obj.Cancelled,'sdr:ofdm:MUULPermit','No active native permit.');
            command='enqueuePermit';
            if obj.Bands==2
                assert(isequal(size(block),[8192 1]),'sdr:ofdm:FDMAWave','Expected an entire FDMA burst.');
                command='enqueuePermitPair';
            end
            accepted=sdr.nativeTransport(command,block,obj.Generation);
            if accepted
                if ~isempty(obj.QPC), obj.QPC.ul('ULEnqueue',obj.Request,obj.Bands); end
                assert(sdr.nativeTransport('txclose',obj.Generation),'sdr:ofdm:MUULPermit','Cannot close native permit.');
                if ~isempty(obj.QPC), obj.QPC.ul('Closed',obj.Request); end
                obj.WaitingFence=true;
            end
        end
        function yes=busy(obj)
            yes=~isempty(obj.Request);
        end
        function cancel(obj)
            if isempty(obj.Request), return; end
            obj.Cancelled=true;
            % An ungranted request remains visible until its matching permit
            % is closed. Removing the MATLAB waveform alone is not a fence.
            if obj.Granted && ~obj.WaitingFence, obj.closeCancelled(); end
        end
        function out=snapshot(obj)
            out=struct('Generation',obj.Generation,'Receipts',obj.Receipts,'Pending',obj.Request);
            for lane=1:numel(obj.Arbiter)
                out.Arbitration(lane)=obj.Arbiter(lane).snapshot();
            end
            out.Transport=obj.snapshotTransport();
        end
        function write(obj,kind,user,message)
            type=obj.typeID(kind,user);
            if obj.Settings.Transport=="mapped"
                assert(obj.Mailbox.write(kind,user,message),'sdr:ofdm:MUULMailboxFull', ...
                    'Control queue full; common stop is required.');
            else
                sdr.ofdm.viewerMailbox("write",obj.MatPaths(type,user),message,obj.Observer);
            end
        end
        function message=read(obj,kind,user)
            type=obj.typeID(kind,user);
            if obj.Settings.Transport=="mapped", message=obj.Mailbox.read(kind,user);
            else, message=sdr.ofdm.viewerMailbox("read",obj.MatPaths(type,user)); end
        end
        function out=snapshotTransport(obj)
            if obj.Settings.Transport=="mapped", out=obj.Mailbox.snapshotTransport();
            else, out=struct('Transport',"mat",'ObserverRetained',~isempty(obj.Observer)); end
        end
        function close(obj)
            obj.Observer=[];
            obj.PermitMessage=struct([]);
            if ~isempty(obj.Mailbox), obj.Mailbox.close(); end
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function closeCancelled(obj)
            assert(sdr.nativeTransport('txclose',obj.Generation),'sdr:ofdm:MUULPermit','Cannot close cancelled permit.');
            obj.WaitingFence=true;
        end
        function type=typeID(~,kind,user)
            names=["ready","permit","drain"]; kind=string(kind);
            assert(isscalar(kind) && any(kind==names) && isnumeric(user) ...
                && isscalar(user) && isfinite(user) && any(user==[1 2]), ...
                'sdr:ofdm:MUULPermit','Invalid control type or target user.');
            type=find(kind==names,1);
        end
    end
end
