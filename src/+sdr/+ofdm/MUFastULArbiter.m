classdef MUFastULArbiter < handle
    %MUFASTULARBITER Exclusive host permits; no CSI or ACK payload crosses host.
    properties (SetAccess=private)
        Active = struct([])
        Granted = 0
        Drained = 0
        History = {}
    end
    properties (Access=private)
        Token
        Owners
        Requests
        LastGeneration
        NextOwner = 1
        TimeoutSeconds
        MaxSamples=4096
    end
    methods
        function obj=MUFastULArbiter(token,owners,timeoutSeconds,cfg)
            if nargin==4 && sdr.ofdm.rsmaFDMAEnabled(cfg), obj.MaxSamples=8192; end
            validateattributes(token,{'uint32'},{'row','numel',4});
            owners=string(owners);
            assert(numel(owners)==2 && numel(unique(owners))==2,'sdr:ofdm:MUULPermit','Two distinct owners required.');
            validateattributes(timeoutSeconds,{'double'},{'scalar','finite','positive','<=',2});
            obj.Token=token; obj.Owners=owners; obj.TimeoutSeconds=timeoutSeconds;
            obj.Requests=cell(1,2); obj.LastGeneration=zeros(1,2);
        end
        function offer(obj,request)
            assert(isstruct(request) && isscalar(request) && all(isfield(request, ...
                {'SessionToken','OwnerID','UEID','Sequence','Kind','Generation','FrameSamples'})), ...
                'sdr:ofdm:MUULPermit','Malformed readiness message.');
            assert(numel(fieldnames(request))==7,'sdr:ofdm:MUULPermit','Readiness must carry control metadata only.');
            assert(isequal(request.SessionToken,obj.Token),'sdr:ofdm:MUULPermit','Wrong session token.');
            index=find(obj.Owners==string(request.OwnerID));
            assert(isscalar(index) && request.UEID==index,'sdr:ofdm:MUULPermit','Wrong owner/user binding.');
            validateattributes(request.Generation,{'double'},{'scalar','integer','positive','finite','<=',flintmax});
            validateattributes(request.Sequence,{'double'},{'scalar','integer','>=',0,'<=',65535});
            validateattributes(request.FrameSamples,{'double'},{'scalar','integer','positive','<=',obj.MaxSamples});
            assert(any(string(request.Kind)==["CSI","ACK"]),'sdr:ofdm:MUULPermit','Unknown feedback kind.');
            if request.Generation<=obj.LastGeneration(index), return; end
            if ~isempty(obj.Requests{index})
                assert(isequaln(obj.Requests{index},request),'sdr:ofdm:MUULPermit','Owner replaced an unresolved request.');
            else
                obj.Requests{index}=request;
            end
        end
        function permit=next(obj,now)
            permit=struct([]);
            if ~isempty(obj.Active)
                assert(now-obj.Active.GrantedAtSeconds<=obj.TimeoutSeconds, ...
                    'sdr:ofdm:MUULFenceTimeout','UL permit timed out; common stop is required.');
                return;
            end
            % Start after the last grant: a repeated copy must not bypass
            % another owner's already-ready first report.
            for offset=0:1
                index=1+mod(obj.NextOwner-1+offset,2);
                if isempty(obj.Requests{index}), continue; end
                permit=obj.Requests{index}; permit.GrantedAtSeconds=now;
                obj.Active=permit; obj.Granted=obj.Granted+1;
                obj.LastGeneration(index)=permit.Generation;
                obj.Requests{index}=[];
                obj.NextOwner=3-index;
                return;
            end
        end
        function finish(obj,receipt)
            assert(~isempty(obj.Active),'sdr:ofdm:MUULPermit','No active permit.');
            p=obj.Active;
            assert(isequal(receipt.SessionToken,p.SessionToken) ...
                && string(receipt.OwnerID)==string(p.OwnerID) ...
                && receipt.Generation==p.Generation && receipt.Sequence==p.Sequence, ...
                'sdr:ofdm:MUULPermit','Fence receipt does not match active permit.');
            f=receipt.Fence;
            assert(f.Match && f.Closed && f.Drained && f.Running ...
                && f.Generation==p.Generation && f.Target==f.Completed ...
                && f.ZeroPushesCompleted>=f.ZeroPushesRequired, ...
                'sdr:ofdm:MUULPermit','Previous TX has no confirmed digital drain.');
            obj.Drained=obj.Drained+1;
            obj.History{end+1}=struct('Permit',p,'Receipt',receipt);
            obj.History=obj.History(max(1,end-199):end);
            obj.Active=struct([]);
        end
        function out=snapshot(obj)
            out=struct('Granted',obj.Granted,'Drained',obj.Drained,'Active',obj.Active, ...
                'History',{obj.History},'ControlPlaneOnly',true,'RFQualified',false);
        end
    end
end
