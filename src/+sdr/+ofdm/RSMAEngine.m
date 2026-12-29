classdef RSMAEngine < handle
    %RSMAENGINE Single owner PHY. Only IQ crosses the BS/UE boundary.
    properties (SetAccess=private)
        Config
        User
        Plan
        Phase="idle"
        Cycle=1
        Done=false
        Error=""
        ProtocolEpoch=0
        SentAt=NaN
        LastAgeSeconds=NaN
        Buffer=[]
        Current=[]
        History={}
        CycleLog={}
        EmbeddedCSI=false
        QPC=[]
        Totals=struct('CSI',[0 0],'Status',[0 0],'ACK',[0 0 0], ...
            'NACK',[0 0 0],'Unknown',[0 0 0],'Bits',0,'UserBits',[0 0], ...
            'Cycles',0,'LostCSI',[0 0],'LostStatus',[0 0])
    end
    properties (Access=private)
        StartedAt
        EarliestNextCycle=-Inf
        StageAt
        Wave=[]
        Packet=[]
        RecordChannels=false
        Link=[]
        BandState=[]
        PendingBand=[]
        PreviousStatus=[]
        Pipeline=false
        InFlight={}
        LatestPair=[]
        CSIState=[]
        AcceptedPairs=0
        Drained=[NaN NaN]
        Granted=[NaN NaN]
        AwaitingEnqueue=false
        Acquisition=[]
        Prefix=[]
        Submitted=false
        Decoder=[]
        DecodeIQ=[]
        StagedIQ={}
        ReadCount=0
        Consumed=0
        PeakStaged=0
        InFlightReads=0
        Jobs=0
        Completed=0
        Grouped=false
        Lanes={}
        PendingJobs={}
        LaneJobs=[]
        Overlapping=0
        States=[]
        Held=[]
        Workers=[]
        EarlyCSIOrder=false
        Produced=0
        Plans={[],[]}
        Slot=0
        SlotLog=[]
        EndTX=Inf
        LastCheck=-Inf
        StaleJobs=0
        DATAInterval=0
        AdmissionLog=zeros(0,3)
        Continuous=false
        ReadyUL={}
        UETrace=[]
        PrefixTrace=[]
        PrefixBlockTick=NaN
        ULJobs=zeros(0,4)
        ULResults=zeros(0,4)
        CollectedDuringRX=0
        Orders=zeros(0,10)
    end
    methods
        function o=RSMAEngine(c,u)
            o.Config=c; o.User=u; o.Plan=sdr.ofdm.muFastFeedbackPlan(c);
            o.EmbeddedCSI=sdr.ofdm.muFastEmbeddedCSI(c);
            if sdr.ofdm.rsmaFDMAEnabled(c), o.Link=sdr.ofdm.rsmaFDMALink(c); end
            o.Pipeline=u==0 && isfield(c.Fast,'PipelineDepth');
            o.Grouped=isfield(c.Fast,'DecodersPerUE');
            if o.Grouped
                assert(c.RSMA.GroupPeriod==3 && c.Fast.DecodersPerUE==2);
                o.States=zeros(c.Fast.MaxCycles,2);
            end
            if o.EmbeddedCSI && isfield(c.Fast,'ProfileRSMAQPC') && c.Fast.ProfileRSMAQPC
                traceLDPC=u==1 && isfield(c.Fast,'ProfileUE1LDPC') && c.Fast.ProfileUE1LDPC;
                o.QPC=sdr.ofdm.RSMAQPC(c,u,traceLDPC);
                if u==1 && isfield(c.Fast,'ProfileUE1Prefix') && c.Fast.ProfileUE1Prefix
                    o.PrefixTrace=sdr.ofdm.RSMAPrefixTrace(c);
                end
            end
            o.RecordChannels=o.EmbeddedCSI && isfield(c.Fast,'RecordRSMAChannels') && c.Fast.RecordRSMAChannels;
            t=sdr.ofdm.training(o.Plan.Control);
            assert(o.Plan.FrameSamples<=4096 && 301+68*o.EmbeddedCSI+4*numel(c.ActiveCarriers)*c.MU.CSIQuantizationBits ...
                <=numel(t.DataBins)*o.Plan.Control.NumDataSymbols,'sdr:ofdm:RSMAUL','Insufficient UL capacity.');
        end
        function attachWorkers(o,workers)
            assert(o.User==0 && o.Grouped && isfield(o.Config.Fast,'IndependentBS') && o.Phase=="idle");
            o.Workers=workers; o.Cycle=0;
            f=o.Config.Fast;
            o.EarlyCSIOrder=isfield(f,'EarlyCSIOrder') && f.EarlyCSIOrder;
            o.fillDATA(0);
        end
        function begin(o,now,previous,modelLag)
            if nargin<4
                modelLag=1;
            else
                assert(o.Config.Mode=="simulation" && o.User==0 && o.EmbeddedCSI, ...
                    'sdr:ofdm:PipelineModel','Delayed CSI is restricted to the offline BS.');
                validateattributes(modelLag,{'double'},{'scalar','positive','integer','finite'});
            end
            o.StartedAt=now;
            if ~isempty(o.Workers)
                o.Workers.activate();
                o.Phase="ack"; o.reset(o.Config.Fast.Sequence,now);
                o.EndTX=now+o.Config.Fast.MaxSeconds-.12;
                o.poll(now); return
            end
            if o.User==0
                if nargin>=3 && o.EmbeddedCSI, o.Current=previous; end
                o.startCycle(now,modelLag);
            elseif o.EmbeddedCSI
                o.Phase="listen";
            else
                o.Phase="sounding";
            end
        end
        function stageRX(o,iq,meta)
            % Complete the native read batch before running any PHY work.
            assert(o.canStageRX(),'sdr:ofdm:UEDataOverflow', ...
                'UE DATA staging FIFO full. RX continuity cannot be guaranteed.');
            item=struct('IQ',iq,'Tag',[],'Tick',[]);
            if ~isempty(o.QPC) && nargin>=3
                item.Tag=meta; item.Tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
            end
            o.StagedIQ{1+mod(o.ReadCount,numel(o.StagedIQ))}=item;
            o.ReadCount=o.ReadCount+1;
            o.PeakStaged=max(o.PeakStaged,o.ReadCount-o.Consumed);
            o.InFlightReads=o.InFlightReads+~isempty(o.DecodeIQ);
        end
        function push(o,iq,now,varargin)
            if ~isempty(o.Decoder)
                if o.Done || o.Phase=="idle", return; end
                if ~o.canStageRX(), o.serviceUE(now); end
                o.stageRX(iq,varargin{:});
                o.serviceUE(now);
                return
            end
            if o.Pipeline && ~isempty(varargin) && ~o.Done && o.Phase=="ack"
                % Service staged native IQ before scheduling another DATA.
                o.pollPipeline(now,false);
                o.receivePipeline(double(iq),now,varargin{1}.Index);
                return
            end
            o.poll(now);
            if o.Done || any(o.Phase==["idle","wait"]), return; end
            if o.Pipeline, o.receivePipeline(double(iq),now,Inf); return; end
            if ~isempty(o.Link) && o.User==0
                o.receiveBands(double(iq),now); return
            end
            o.ingest(iq,now);
        end
        function attachDecoder(o,slot,varargin)
            assert(o.User>0 && ~isempty(o.Link) && o.Config.Fast.AsyncUEData && ...
                o.Phase=="idle" && isempty(o.Decoder) && slot.ready()>0, ...
                'sdr:ofdm:UEData','Expected a prepared UE decoder before start.');
            o.Decoder=slot;
            o.Continuous=isfield(o.Config.Fast,'ContinuousUE');
            if o.Continuous, o.UETrace=nan(o.Config.Fast.MaxCycles,5); end
            if o.Grouped
                o.Lanes=[{slot} varargin];
                ids=cellfun(@(x)x.ready(),o.Lanes);
                assert(all(ids>0) && numel(unique(ids))==numel(ids));
                o.PendingJobs=cell(size(o.Lanes)); o.LaneJobs=zeros(size(o.Lanes));
            end
            o.StagedIQ=cell(1,64);
        end
        function n=queuedRX(o)
            n=o.ReadCount-o.Consumed;
        end
        function paceDATA(o,intervalSeconds)
            % Infinity is reserved for the owner's safety interlock.
            o.DATAInterval=intervalSeconds;
        end
        function deadline=nextDATASeconds(o)
            % Respect both the slot grid and the finite supply of DATA numbers.
            f=o.Config.Fast;
            deadline=o.StartedAt+max(o.Slot*f.CycleStartIntervalSeconds, ...
                o.Cycle*f.MaxSeconds/f.MaxCycles);
        end
        function yes=canStageRX(o)
            % Do not dequeue a native block until the owner can retain it.
            yes=o.ReadCount-o.Consumed<numel(o.StagedIQ);
        end
        function finishDecoder(o,now)
            % Called only after native stop. Do not start another report.
            while ~isempty(o.DecodeIQ)
                o.collectUE(now);
                if ~isempty(o.DecodeIQ), pause(.001); end
            end
        end
    end
    methods (Access=private)
        function serviceUE(o,now)
            if o.Continuous, slice=tic; end
            waiting=~isempty(o.DecodeIQ);
            o.collectUE(now);
            if o.Grouped
                if ~isempty(o.Prefix), o.decodeBuffered(now); end
            elseif waiting && isempty(o.DecodeIQ) && ~isempty(o.Prefix)
                o.prepareReport(now);
            end
            for k=1:8
                if o.Continuous && toc(slice)>.003, return; end
                if o.Consumed==o.ReadCount || ~isempty(o.Wave) ...
                        || (~isempty(o.Prefix) && numel(o.Buffer)>=o.Link.DataSamples)
                    return
                end
                idx=1+mod(o.Consumed,numel(o.StagedIQ));
                item=o.StagedIQ{idx}; o.StagedIQ{idx}=[]; o.Consumed=o.Consumed+1;
                if ~isempty(item.Tag)
                    o.QPC.block(item.Tag,item.Tick);
                    if ~isempty(o.PrefixTrace), o.PrefixBlockTick=item.Tick; end
                end
                o.ingest(item.IQ,now);
            end
        end
        function collectUE(o,now)
            if isempty(o.DecodeIQ), return; end
            if o.Grouped
                for lane=find(~cellfun(@isempty,o.PendingJobs))
                    if o.Continuous, takeClock=tic; end
                    r=o.Lanes{lane}.take();
                    if isempty(r), continue; end
                    job=o.PendingJobs{lane};
                    if o.Continuous
                        j=1+(r.Sequence-o.Config.Fast.Sequence)/2;
                        o.UETrace(j,4:5)=[toc(takeClock) r.DecodeSeconds];
                    end
                    assert(r.Sequence==job.Frame.Sequence,'sdr:ofdm:UEData','Wrong decoder response.');
                    if ~isempty(o.QPC)
                        o.QPC.mergeDecode(r.Trace);
                        o.QPC.mark('DecodeCollected',r.Sequence,o.User);
                    end
                    latest=o.Current; o.Current=job.Frame;
                    o.applyData(r.Data,job.IQ,now);
                    o.Current=latest;
                    o.PendingJobs{lane}=[]; o.Completed=o.Completed+1;
                end
                if all(cellfun(@isempty,o.PendingJobs)), o.DecodeIQ=[]; end
                return
            end
            r=o.Decoder.take();
            if isempty(r), return; end
            assert(r.Sequence==o.Current.Sequence,'sdr:ofdm:UEData','Out-of-order completion.');
            if ~isempty(o.QPC)
                o.QPC.mergeDecode(r.Trace);
                o.QPC.mark('DecodeCollected',r.Sequence,o.User);
            end
            iq=o.DecodeIQ; o.DecodeIQ=[]; o.Completed=o.Completed+1;
            o.applyData(r.Data,iq,now);
        end
        function ingest(o,iq,now)
            if ~isempty(o.PrefixTrace), o.PrefixTrace.advance(iq); end
            if ~isempty(o.Prefix)
                % Preserve this DATA while the host is waiting for its permit.
                n=min(numel(iq),o.Link.DataSamples-numel(o.Buffer));
                % A delayed preamble may start inside the final native block.
                if isfield(o.Config.Fast,'IndependentBS'), n=numel(iq); end
                o.Buffer=[o.Buffer;double(iq(1:n,1))]; o.decodeBuffered(now); return
            end
            o.Buffer=[o.Buffer;double(iq)];
            limit=8192;
            % A model push may contain the entire frame. Native prefix search
            % only needs two blocks, even when DATA spans six blocks.
            if ~isempty(o.Link), limit=max(limit,size(iq,1)+4096); end
            removed=max(0,size(o.Buffer,1)-limit);
            o.Buffer=o.Buffer(removed+1:end,:);
            if ~isempty(o.Link)
                o.receivePrefix(now,removed);
            elseif o.User==0
                o.receiveUL(now);
            else
                o.receiveDL(now);
            end
        end
    end
    methods
        function reportSubmitted(o,now)
            if o.Continuous, return; end
            % Finish LDPC only after both blocks have entered native TX.
            if isempty(o.Link) || isempty(o.Prefix), return; end
            o.Submitted=true;
            % Complete DATA can be decoded here, outside the timed RX push.
            if ~isempty(o.QPC), o.QPC.mark('PostULBegin',o.Current.Sequence); end
            o.decodeBuffered(now);
            if ~isempty(o.QPC), o.QPC.mark('PostULEnd',o.Current.Sequence); end
        end
        function deferNextCycle(o,deadline)
            % Hold only the next BS cycle. Finish current feedback and keep RX running.
            validateattributes(deadline,{'double'},{'scalar','finite','real','>',o.Current.Seconds});
            assert(o.User==0 && o.EmbeddedCSI && o.Phase=="ack" && isempty(o.Wave), ...
                'sdr:ofdm:RSMAPause','Expected a submitted embedded DATA on the BS.');
            o.EarliestNextCycle=deadline;
        end
        function poll(o,now)
            if o.Done || o.Phase=="idle", return; end
            if ~isempty(o.Decoder), o.serviceUE(now); return; end
            if o.Pipeline, o.pollPipeline(now,true); return; end
            if o.Phase=="wait"
                if now>=o.EarliestNextCycle && now-o.Current.Seconds>=o.Config.Fast.CycleStartIntervalSeconds
                    o.EarliestNextCycle=-Inf;
                    o.Cycle=o.Cycle+1; o.startCycle(now);
                end
            elseif ~any(o.Phase==["sounding","listen"]) && now-o.StageAt>=o.Config.Fast.PacketTimeoutSeconds
                o.ProtocolEpoch=o.ProtocolEpoch+1; o.Wave=[];
                if o.User==0
                    o.Current.Timeout=true; o.Current.MissedPhase=o.Phase;
                    o.finish(now);
                else
                    o.Current.Timeout=true;
                    if isempty(o.Current.IQ), o.Current.IQ=o.Buffer; end
                    o.archive(now); o.Phase="sounding"; o.Buffer=[];
                end
            end
        end
        function recordAge(o,deadline)
            if ~o.Current.Bootstrap
                o.LastAgeSeconds=deadline-o.SentAt; o.Current.Age=o.LastAgeSeconds;
            end
            if o.Pipeline
                assert(o.AwaitingEnqueue && numel(o.InFlight)<3+5*~isempty(o.Workers),'sdr:ofdm:PipelineOrder','Unexpected admission.');
                x=o.Current; x.Permitted=false(1,2); x.PriorStatus={[],[]};
                x.BeforeGrant=[0 0];
                x.PipelineOccupancy=numel(o.InFlight)+1;
                x.EnqueueSeconds=deadline-o.Config.Fast.TXLeadSeconds;
                o.AwaitingEnqueue=false;
                if ~isempty(o.Workers)
                    period=o.Config.Fast.CycleStartIntervalSeconds;
                    actual=floor((x.EnqueueSeconds-o.StartedAt)/period);
                    o.Slot=max(o.Slot,actual);
                    o.SlotLog(end+1,:)=[o.Slot o.StartedAt+o.Slot*period x.EnqueueSeconds];
                    if isfield(x,'TargetIntervalSeconds')
                        o.AdmissionLog(end+1,:)=[x.TargetIntervalSeconds x.QueueIntervalSeconds x.PairsAtSelection];
                    end
                    o.Slot=o.Slot+1;
                    o.fillDATA(x.EnqueueSeconds);
                end
                if o.Grouped
                    % Archive all admitted DATA. Only report slots occupy the UL pipeline.
                    o.Current=x; o.Current.Delivery(~x.Active)=0;
                    o.Totals.Unknown=o.Totals.Unknown+double(x.Active);
                    o.Totals.Cycles=o.Totals.Cycles+1;
                    o.archive(x.EnqueueSeconds);
                    if mod(o.Cycle-1,3)~=0, return; end
                end
                o.InFlight{end+1}=x;
            end
        end
        function observePermits(o,grants,drained,readBlocks)
            % Host metadata gates reception only. All CSI comes from RF IQ.
            if nargin<4, readBlocks=0; end
            % In steady state both lanes have finite sequence numbers.
            if all(grants==o.Granted) && all(drained==o.Drained), return; end
            o.Drained=drained; o.Granted=grants;
            for k=1:numel(o.InFlight)
                x=o.InFlight{k};
                fresh=~x.Permitted & grants==x.Sequence;
                o.InFlight{k}.BeforeGrant(fresh)=readBlocks;
                o.InFlight{k}.Permitted=x.Permitted | fresh;
            end
        end
        function stale=expiresAtEnqueue(o,now)
            % Reserve one block for host submission in the live pipeline.
            c=o.Config; reserve=0;
            if o.Pipeline, reserve=c.Fast.BlockSamples/c.SampleRateHz; end
            if isfield(c.Fast,'ContinuousUE')
                % Allow two scheduling intervals for host stalls under load.
                reserve=2*c.Fast.CycleStartIntervalSeconds;
            end
            stale=now+c.Fast.TXLeadSeconds-o.SentAt+reserve>c.MU.MaxCSIAgeSeconds;
        end
        function discardStaleDATA(o,now)
            deadline=now+o.Config.Fast.TXLeadSeconds;
            assert(o.User==0 && o.Phase=="ack" && ~o.Current.Bootstrap ...
                && o.expiresAtEnqueue(now), ...
                'sdr:ofdm:RSMAExpiry','Expected expired BS DATA before enqueue.');
            o.ProtocolEpoch=o.ProtocolEpoch+1; o.Wave=[];
            if ~isempty(o.Workers)
                % Reissue this exact sequence without overtaking the next lane.
                o.StaleJobs=o.StaleJobs+1;
                plan=[];
                if isfield(o.Config.Fast,'ContinuousUE') && ~isempty(o.LatestPair)
                    x=o.LatestPair;
                    if ~isempty(x.Design) && deadline+3*o.Config.Fast.CycleStartIntervalSeconds-x.Seconds<=o.Config.MU.MaxCSIAgeSeconds
                        plan=struct('Design',x.Design,'Sequence',x.Sequence,'Seconds',x.Seconds,'CSI',{x.NextCSI});
                    end
                end
                lead=o.Config.Fast.TXLeadSeconds+3*o.Config.Fast.CycleStartIntervalSeconds;
                o.dispatchDATA(o.Cycle,plan,now,lead,true,false);
                o.Cycle=o.Cycle-1; o.AwaitingEnqueue=false;
                return
            end
            if o.EmbeddedCSI
                % Supersede an unsubmitted waveform without consuming its sequence.
                o.bootstrap(now,"expired-enqueue"); return
            end
            o.recordAge(deadline);
            o.Current.Design=[]; o.Current.Active(:)=false; o.Current.UsefulBits(:)=0;
            o.Current.MissedPhase="stale";
            % No DATA was admitted, so no status was due.
            o.Phase="csi"; o.finish(now);
        end
        function [wave,p]=takeTX(o)
            if ~isempty(o.ReadyUL)
                job=o.ReadyUL{1}; o.ReadyUL(1)=[];
                wave=job.Wave; p=job.Packet;
                o.ProtocolEpoch=o.ProtocolEpoch+1; return
            end
            wave=o.Wave; p=o.Packet; o.Wave=[]; o.Packet=[];
        end
        function yes=hasPendingTX(o), yes=~isempty(o.Wave) || ~isempty(o.ReadyUL); end
        function yes=canDiscardRX(o), yes=o.Phase=="wait"; end
        function resyncRX(o)
            o.Buffer=[]; o.BandState=[]; o.PendingBand=[];
            o.Acquisition=[]; o.Prefix=[]; o.Submitted=false;
        end
        function changed=discardRX(o,now), o.resyncRX(); o.poll(now); changed=true; end
        function out=feedbackAudit(~), out=[]; end
        function out=snapshot(o)
            out=o.liveSnapshot(NaN); out.History=o.History; out.CycleLog=o.CycleLog;
            if ~isempty(o.PrefixTrace), out.PrefixTrace=o.PrefixTrace.snapshot(); end
            if ~isempty(o.Decoder)
                out.UEPipeline=struct('DecoderPID',o.Decoder.ready(),'Read',o.ReadCount, ...
                    'Consumed',o.Consumed,'Remaining',o.ReadCount-o.Consumed,'MaxDepth',o.PeakStaged, ...
                    'Capacity',numel(o.StagedIQ),'ReadsWhilePending',o.InFlightReads, ...
                    'Submitted',o.Jobs,'Completed',o.Completed);
                if o.Grouped
                    out.UEPipeline.DecoderPID=cellfun(@(x)x.ready(),o.Lanes);
                    out.UEPipeline.JobsPerDecoder=o.LaneJobs;
                    out.UEPipeline.SubmittedWhileBusy=o.Overlapping;
                    if o.Continuous
                        out.UEPipeline.StageSeconds=o.UETrace;
                        out.UEPipeline.Columns={'Prefix','BuildUL','PublishIQ','Collect','Decode'};
                        out.UEPipeline.PendingReports=numel(o.ReadyUL);
                    end
                end
            end
            if o.Pipeline, out.Outstanding=numel(o.InFlight); end
            if ~isempty(o.Workers)
                out.Scheduler=o.Workers.stats();
                out.Scheduler.Slots=o.SlotLog;
                if ~isempty(o.AdmissionLog)
                    out.Scheduler.TargetIntervalSeconds=o.AdmissionLog(:,1);
                    out.Scheduler.QueueIntervalSeconds=o.AdmissionLog(:,2);
                    out.Scheduler.PairsAtSelection=o.AdmissionLog(:,3);
                    out.Scheduler.AcceptedPairs=o.AcceptedPairs;
                end
                out.Scheduler.Missed=o.Slot-size(o.SlotLog,1);
                out.Scheduler.Stale=o.StaleJobs;
                out.Scheduler.EndTX=o.EndTX;
                out.Scheduler.ULJobs=o.ULJobs;
                out.Scheduler.ULResults=o.ULResults;
                out.Scheduler.CollectedDuringRX=o.CollectedDuringRX;
                if ~isempty(o.Orders)
                    out.Scheduler.Orders=o.Orders;
                    out.Scheduler.OrderColumns={'Position','Reissue','Seconds','LatestSequence', ...
                        'DesignAvailable','HeadroomSeconds','PlannedSequence','LeadSeconds','Early','OrderTick'};
                end
            end
        end
        function out=liveSnapshot(o,now,compact)
            role="bs"; if o.User>0, role="ue"; end
            selected=false(1,2);
            if ~isempty(o.Current), selected=o.Current.Active(1) | o.Current.Active(2:3); end
            out=struct('Role',role,'Users',struct('UserID',o.User),'Phase',o.Phase, ...
                'ElapsedSeconds',now,'Selected',selected,'Current',o.Current,'Totals',o.Totals);
            if ~isempty(o.Link) && isfinite(now)
                history=o.History;
                if o.Grouped
                    % Only DATA carrying a report can be matched to the BS spectrum.
                    first=o.Config.Fast.Sequence; step=2*o.Config.RSMA.GroupPeriod;
                    keep=cellfun(@(x)~isempty(x.IQ) && mod(x.Sequence-first,step)==0,history);
                    history=history(keep);
                end
                out.History=history(max(1,end-2):end);
                if o.User==0
                    recent=o.CycleLog(max(1,end-299):end);
                    if (nargin>=3 && compact) || (isfield(o.Config.Fast,'RingFDMAUL') && o.Config.Fast.RingFDMAUL)
                        % Do not serialize hundreds of nested PHY structs in the RX loop.
                        out.TimingMCS=zeros(0,5);
                        if ~isempty(recent)
                            r=[recent{:}];
                            out.TimingMCS=[[r.StartSeconds].' [r.AgeMs].' vertcat(r.MCS)];
                            if o.Grouped, out.TimingMCS(:,1)=[r.EnqueueSeconds].'; end
                        end
                    else
                        out.CycleLog=recent;
                    end
                end
            end
        end
    end
    methods (Access=private)
        function pollPipeline(o,now,allowStart)
            if o.Grouped
                o.pollGroups(now,allowStart);
                return
            end
            % Retire in send order so delayed status always addresses History{end}.
            while ~isempty(o.InFlight)
                x=o.InFlight{1};
                missing=cellfun(@isempty,x.NextCSI);
                if any(missing)
                    if now-x.Seconds>=o.Config.Fast.PacketTimeoutSeconds
                        x.Timeout=true; x.MissedPhase="ack";
                    elseif allowStart && numel(o.InFlight)==3 && ...
                            now-o.Current.Seconds>=o.Config.Fast.CycleStartIntervalSeconds && ...
                            all(o.Drained(missing)>=x.Sequence) && ...
                            all(~cellfun(@isempty,o.InFlight{2}.NextCSI(missing)))
                        % Each missing lane has already delivered its successor.
                        % Release only the head slot, never manufacture CSI or ACK.
                        x.MissedPhase="superseded";
                    else
                        break
                    end
                end
                if ~isempty(o.History)
                    prev=o.History{end};
                    for u=1:2
                        s=x.PriorStatus{u};
                        if isempty(s) || s.StatusSequence~=prev.Sequence || ...
                                ~isequal(prev.Active([1 u+1]),s.State>0), continue; end
                        prev.Status{u}=struct('State',s.State,'EVM',s.EVM);
                        o.Totals.Status(u)=o.Totals.Status(u)+1;
                    end
                    o.History{end}=prev;
                end
                o.InFlight(1)=[];
                latest=o.Current; o.Current=x;
                o.finish(now);
                o.Current=latest; o.Phase="ack";
                o.Done=o.Totals.Cycles>=o.Config.Fast.MaxCycles;
            end
            if ~allowStart || o.AwaitingEnqueue || numel(o.InFlight)>=3 || o.Cycle>=o.Config.Fast.MaxCycles ...
                    || now-o.Current.Seconds<o.Config.Fast.CycleStartIntervalSeconds, return; end
            % DATA k+1 waits for the digital drain of k-1 on both lanes.
            % If a UE missed the header, no grant exists; retire it by timeout.
            if o.Cycle>=2
                target=o.Current.Sequence-2;
                missing=~(o.Drained>=target);
                if any(missing) && (any(missing & o.Granted==target) || ...
                        now-o.Current.Seconds<o.Config.Fast.PacketTimeoutSeconds), return; end
            end
            o.Cycle=o.Cycle+1;
            o.reset(o.Config.Fast.Sequence+2*(o.Cycle-1),now);
            if ~isempty(o.QPC), o.QPC.mark('Cycle',o.Current.Sequence); end
            o.AwaitingEnqueue=true; o.StageAt=now;
            if isempty(o.LatestPair)
                o.bootstrap(now,"missing");
            else
                o.SentAt=o.LatestPair.Seconds;
                o.Current.CSI=o.LatestPair.NextCSI;
                o.Current.CSISourceSequence=o.LatestPair.Sequence;
                o.schedule(now);
            end
        end
        function pollGroups(o,now,allowStart)
            c=o.Config; f=c.Fast;
            for k=numel(o.InFlight):-1:1
                x=o.InFlight{k}; missing=cellfun(@isempty,x.NextCSI);
                if any(missing) && now-x.Seconds<f.PacketTimeoutSeconds, continue; end
                o.Totals.LostCSI=o.Totals.LostCSI+missing;
                j=1+(x.Sequence-f.Sequence)/2;
                o.CycleLog{j}.NextCSIReceived=~missing;
                if any(missing), o.CycleLog{j}.MissedPhase="ack"; end
                o.InFlight(k)=[];
            end
            if ~isempty(o.Workers)
                if allowStart
                    o.pump(now);
                elseif isfield(f,'ContinuousUE')
                    % Retire at most one ready reply per RX block. Never
                    % advance DATA or wait for a worker inside a drain.
                    o.CollectedDuringRX=o.CollectedDuringRX+o.collectUL(now,1);
                end
                return
            end
            if o.Cycle>=f.MaxCycles
                o.Done=isempty(o.InFlight) && ~o.AwaitingEnqueue;
                return
            end
            if ~allowStart || o.AwaitingEnqueue || numel(o.InFlight)>=3 || ...
                    now-o.Current.Seconds<f.CycleStartIntervalSeconds, return; end
            % Preserve the drain barrier for the most recent report due
            % at least two DATA before the candidate. Silent slots need no grant.
            if o.Cycle>=2
                j=1+3*floor((o.Cycle-2)/3);
                target=f.Sequence+2*(j-1);
                missing=~(o.Drained>=target);
                if any(missing) && (any(missing & o.Granted==target) || ...
                        now-o.CycleLog{j}.StartSeconds<f.PacketTimeoutSeconds), return; end
            end
            o.Cycle=o.Cycle+1; o.AwaitingEnqueue=true;
            o.reset(f.Sequence+2*(o.Cycle-1),now);
            if ~isempty(o.QPC), o.QPC.mark('Cycle',o.Current.Sequence); end
            if isempty(o.LatestPair), o.bootstrap(now,"missing"); return; end
            if ~isempty(o.Held) && now-o.Held.Seconds+f.TXLeadSeconds<=c.MU.MaxCSIAgeSeconds && ...
                    (mod(o.Cycle-1,3)~=0 || o.LatestPair.Sequence==o.Held.Sequence)
                o.SentAt=o.Held.Seconds;
                o.Current.CSI=o.Held.CSI;
                o.Current.CSISourceSequence=o.Held.Sequence;
                d=o.Held.Design; c=o.Config; c.RSMA.MCS=d.MCS;
                [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,d.Weights,[],o.QPC);
                o.queueDATA(wave,tx,d,now);
                return
            end
            o.SentAt=o.LatestPair.Seconds;
            o.Current.CSI=o.LatestPair.NextCSI;
            o.Current.CSISourceSequence=o.LatestPair.Sequence;
            o.schedule(now);
            if ~o.Current.Bootstrap
                o.Held=struct('Design',o.Current.Design,'Sequence',o.LatestPair.Sequence, ...
                    'Seconds',o.SentAt,'CSI',{o.Current.CSI});
            else
                o.Held=[];
            end
        end
        function applyWindow(o,r,u)
            % Credit each (session, DATA, UE) once, including late decisions.
            anchor=1+(r.Sequence-o.Config.Fast.Sequence)/2;
            for offset=find(any(r.Window,2)).'
                j=anchor-offset;
                h=j-numel(o.CycleLog)+numel(o.History);
                assert(j>=1 && h>=1,'sdr:ofdm:GroupACK','Status outside retained window.');
                x=o.History{h}; row=r.Window(offset,:);
                assert(x.Sequence==r.Sequence-2*offset && isequal(x.Token,o.Config.Fast.SessionToken) && ...
                    isequal(x.Active([1 u+1]),row>0),'sdr:ofdm:GroupACK','Unexpected stream identity.');
                if ~isempty(x.Status{u})
                    assert(isequal(x.Status{u}.State,row),'sdr:ofdm:GroupACK','Conflicting decisions.');
                    continue
                end
                x.Status{u}=struct('State',row,'EVM',[NaN NaN]);
                o.Totals.Status(u)=o.Totals.Status(u)+1;
                if all(row==0 | row==2)
                    o.Totals.UserBits(u)=o.Totals.UserBits(u)+x.Design.UserBits(u);
                end
                before=x.Delivery;
                x.Delivery(u+1)=row(2);
                if row(1)==1
                    x.Delivery(1)=1;
                elseif row(1)==2 && ~isempty(x.Status{3-u}) && x.Status{3-u}.State(1)==2
                    x.Delivery(1)=2;
                end
                known=isnan(before) & isfinite(x.Delivery);
                o.Totals.Unknown=o.Totals.Unknown-known;
                o.Totals.ACK=o.Totals.ACK+(known & x.Delivery==2);
                o.Totals.NACK=o.Totals.NACK+(known & x.Delivery==1);
                o.Totals.Bits=o.Totals.Bits+sum(x.UsefulBits(known & x.Delivery==2));
                o.History{h}=x;
                o.CycleLog{j}.Status(u,:)=row;
                o.CycleLog{j}.Delivery=x.Delivery;
            end
        end
        function receivePipeline(o,iq,now,index)
            allowed={[],[]};
            for k=1:numel(o.InFlight)
                x=o.InFlight{k};
                if now-x.Seconds>=o.Config.Fast.PacketTimeoutSeconds, continue; end
                for u=find(x.Permitted & index>x.BeforeGrant & cellfun(@isempty,x.NextCSI))
                    allowed{u}(end+1)=x.Sequence;
                end
            end
            if all(cellfun(@isempty,allowed)), o.resyncRX(); return; end
            if isempty(o.PendingBand), o.PendingBand=iq; return; end
            iq=[o.PendingBand;iq]; o.PendingBand=[];
            if ~isempty(o.Workers)
                o.Workers.submit(3,struct('Index',index,'IQ',iq,'Allowed',{allowed}));
                if isfield(o.Config.Fast,'ContinuousUE')
                    o.ULJobs(end+1,:)=[index now cellfun(@(v)max([-1 v]),allowed)];
                end
                return
            end
            c=o.Config; c.RSMA.Sequence=c.Fast.Sequence; c.RSMA.PendingULSequences=allowed;
            l=o.Link;
            if ~isempty(o.QPC), ulTick=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            [reports,~,~,~,o.BandState]=sdr.ofdm.rsmaFDMAReceive(iq,c, ...
                l.Control,l.CentersHz,l.Filter,o.BandState);
            if ~isempty(o.QPC), o.QPC.slow('SlowULDecode',ulTick); end
            o.Buffer=[o.Buffer;iq]; o.Buffer=o.Buffer(max(1,end-16383):end,:);
            o.acceptReports(reports);
        end
        function acceptReports(o,reports,displayIQ)
            for u=1:2
                r=reports{u}; if isempty(r), continue; end
                if isempty(o.Workers)
                    o.BandState.Reports{u}=[]; o.BandState.Branch(u)=0;
                end
                for k=1:numel(o.InFlight)
                    x=o.InFlight{k};
                    if x.Sequence~=r.Sequence, continue; end
                    assert(x.Permitted(u) && isempty(x.NextCSI{u}),'sdr:ofdm:PipelineOrder','Unexpected report.');
                    x.NextCSI{u}=struct('H',r.H,'Noise',r.Noise);
                    if ~isempty(o.QPC), o.QPC.mark('ReportValid',r.Sequence,u); end
                    x.IQ=o.Buffer;
                    if o.Grouped
                        o.applyWindow(r,u);
                        j=1+(r.Sequence-o.Config.Fast.Sequence)/2;
                        o.CycleLog{j}.NextCSIReceived(u)=true;
                        if nargin>=3 && ~isempty(displayIQ)
                            h=j-numel(o.CycleLog)+numel(o.History);
                            if h>=1, o.History{h}.IQ=displayIQ; end
                        end
                    end
                    x.PriorStatus{u}=r; o.InFlight{k}=x;
                    o.Totals.CSI(u)=o.Totals.CSI(u)+1;
                    if all(~cellfun(@isempty,x.NextCSI))
                        % Only the second valid report for this sequence completes a pair.
                        o.AcceptedPairs=o.AcceptedPairs+1;
                        if isempty(o.LatestPair) || x.Sequence>o.LatestPair.Sequence
                            o.LatestPair=x;
                            % The transmitted design belongs to the source DATA.
                            % Only a matching UL reply can supply the new one.
                            if o.EarlyCSIOrder, o.LatestPair.Design=[]; end
                        end
                    end
                    break
                end
            end
        end
        function count=collectUL(o,now,limit)
            % pollGroups has already retired expired identities at this time.
            count=0;
            for k=1:limit
                r=o.Workers.take(3); if isempty(r), break; end
                count=count+1;
                if isfield(o.Config.Fast,'ContinuousUE')
                    seq=nan(1,2);
                    for u=find(~cellfun(@isempty,r.Reports)), seq(u)=r.Reports{u}.Sequence; end
                    o.ULResults(end+1,:)=[r.Index now seq];
                end
                displayIQ=[];
                if isfield(r,'DisplayIQ'), displayIQ=r.DisplayIQ; end
                o.acceptReports(r.Reports,displayIQ);
                if isfinite(r.Source) && ~isempty(o.LatestPair) && r.Source==o.LatestPair.Sequence
                    o.LatestPair.Design=r.Design;
                end
            end
        end
        function pump(o,now)
            if now-o.LastCheck>.1
                o.Workers.check(); o.LastCheck=now;
            end
            % Bound each pass even when the UL worker catches up in a burst.
            o.collectUL(now,4);
            f=o.Config.Fast;
            if ~isfinite(o.DATAInterval) || o.AwaitingEnqueue || now>=o.EndTX || o.Cycle>=f.MaxCycles, return; end
            % Preparation can overlap the pacing interval. Never take a DATA
            % for transmission while draining RX or before the deadline.
            if o.EarlyCSIOrder, o.orderFromCSI(now); end
            if now<o.nextDATASeconds(), return; end
            % Keep the queue controller running throughout startup. A pair
            % collected on this poll can shorten the wait immediately.
            interval=o.DATAInterval;
            if interval>0 && isfield(f,'StartupIntervalsSeconds') && o.AcceptedPairs<numel(f.StartupIntervalsSeconds)
                interval=max(interval,f.StartupIntervalsSeconds(o.AcceptedPairs+1));
            end
            % Anchor to the last actual enqueue. The first DATA has no wait.
            if interval>0 && ~isempty(o.SlotLog) && now<o.SlotLog(end,3)+interval, return; end
            lane=1+mod(o.Cycle,2);
            r=o.Workers.take(lane); if isempty(r), return; end
            assert(r.Sequence==f.Sequence+2*o.Cycle,'sdr:ofdm:BSQueue','DATA reordered.');
            if ~isempty(o.QPC) && isfield(r,'ReadyTick')
                o.QPC.mark('DataReady',r.Sequence,0,0,0,r.ReadyTick);
            end
            o.Cycle=o.Cycle+1; o.AwaitingEnqueue=true;
            o.reset(r.Sequence,now);
            if interval>0
                o.Current.TargetIntervalSeconds=interval;
                o.Current.QueueIntervalSeconds=o.DATAInterval;
                o.Current.PairsAtSelection=o.AcceptedPairs;
            end
            plan=o.Plans{lane};
            if isempty(plan.CSI)
                o.SentAt=now; o.LastAgeSeconds=NaN;
                o.Current.Bootstrap=true; o.Current.BootstrapReason="missing";
                if o.Cycle==1, o.Current.BootstrapReason="initial"; end
            else
                o.SentAt=plan.Seconds; o.Current.CSI=plan.CSI;
                o.Current.CSISourceSequence=plan.Sequence;
            end
            o.queueDATA(r.Wave,r,plan.Design,now);
        end
        function orderFromCSI(o,now)
            % Keep one ordinary order in flight and use the spare producer
            % as soon as the UL worker supplies a newer complete solution.
            x=o.LatestPair;
            if isempty(x) || isempty(x.Design) || o.Produced~=o.Cycle+1 || ...
                    (~isempty(o.Held) && o.Held.Sequence>=x.Sequence), return; end
            f=o.Config.Fast; limit=o.Config.MU.MaxCSIAgeSeconds;
            lead=f.TXLeadSeconds+3*f.CycleStartIntervalSeconds;
            if now+lead-x.Seconds>limit, return; end
            j=o.Produced; lane=1+mod(j-1,2);
            head=o.Plans{lane}; replace=false;
            if isempty(head.CSI) || now+lead-head.Seconds>limit
                % Only retire a completed, unselected result. Never queue
                % two versions on a lane or wait for the old version.
                old=o.Workers.take(lane);
                if ~isempty(old)
                    assert(old.Sequence==f.Sequence+2*(j-1),'sdr:ofdm:BSQueue','Wrong replacement target.');
                    replace=true;
                end
            end
            if ~replace
                lead=lead+f.CycleStartIntervalSeconds;
                if j>=f.MaxCycles || now+lead-x.Seconds>limit, return; end
                j=j+1; o.Produced=j;
            end
            o.Held=struct('Design',x.Design,'Sequence',x.Sequence,'Seconds',x.Seconds,'CSI',{x.NextCSI});
            o.dispatchDATA(j,o.Held,now,lead,replace,true);
        end
        function fillDATA(o,now)
            f=o.Config.Fast;
            ahead=2;
            if o.EarlyCSIOrder && o.Cycle>0, ahead=1; end
            while o.Produced<min(o.Cycle+ahead,f.MaxCycles)
                o.Produced=o.Produced+1;
                lead=f.TXLeadSeconds+(o.Produced-o.Cycle)*f.CycleStartIntervalSeconds;
                if isfield(f,'ContinuousUE'), lead=lead+2*f.CycleStartIntervalSeconds; end
                if ~isempty(o.Held) && now+lead-o.Held.Seconds>o.Config.MU.MaxCSIAgeSeconds
                    o.Held=[];
                end
                x=o.LatestPair;
                if ~isempty(x) && ~isempty(x.Design) && now+lead-x.Seconds<=o.Config.MU.MaxCSIAgeSeconds && ...
                        (o.EarlyCSIOrder || isempty(o.Held) || mod(o.Produced-1,3)==0)
                    o.Held=struct('Design',x.Design,'Sequence',x.Sequence,'Seconds',x.Seconds,'CSI',{x.NextCSI});
                end
                o.dispatchDATA(o.Produced,o.Held,now,lead,false,false);
            end
        end
        function dispatchDATA(o,j,plan,now,lead,reissue,early)
            if ~isempty(o.QPC) && isfield(o.Config.Fast,'ContinuousUE')
                latest=NaN; design=false; headroom=NaN; chosen=NaN;
                if ~isempty(o.LatestPair)
                    latest=o.LatestPair.Sequence;
                    design=~isempty(o.LatestPair.Design);
                    headroom=o.Config.MU.MaxCSIAgeSeconds-(now+lead-o.LatestPair.Seconds);
                end
                if ~isempty(plan), chosen=plan.Sequence; end
                tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
                o.Orders(end+1,:)=[j reissue now latest design headroom chosen lead early tick];
            end
            if isempty(plan)
                plan=struct('CSI',[],'Design',o.bootstrapDesign());
            end
            lane=1+mod(j-1,2); o.Plans{lane}=plan;
            o.Workers.submit(lane,struct('Sequence',o.Config.Fast.Sequence+2*(j-1), ...
                'MCS',plan.Design.MCS,'Weights',plan.Design.Weights));
        end
        function reset(o,seq,now)
            c=o.Config; c.RSMA.Sequence=seq; c.RSMA.SessionToken=c.Fast.SessionToken;
            if ~o.EmbeddedCSI, c.MURadio.SoundingSequences=seq+[0 1]; end
            o.Config=c;
            o.Current=struct('Token',c.Fast.SessionToken,'Sequence',seq,'Seconds',now, ...
                'UTC',datetime('now','TimeZone','UTC'),'CSI',{{[],[]}},'Status',{{[],[]}}, ...
                'NextCSI',{{[],[]}},'CSISourceSequence',NaN,'Bootstrap',false,'BootstrapReason',"", ...
                'Delivery',NaN(1,3),'Active',false(1,3),'Timeout',false,'MissedPhase',"", ...
                'Age',NaN,'Design',[],'IQ',[],'Decoded',[],'ULIQ',{cell(2,2)},'Complete',false);
        end
        function [wave,scale]=pilot(o)
            c=o.Config; wave=sdr.ofdm.muSounding(c);
            scale=min(c.Radio.RMSAmplitude/sqrt(mean(sum(abs(wave).^2,2))), ...
                c.Radio.PeakAmplitude/max(abs(wave(:))))*(1-8*eps);
            wave=wave*scale;
        end
        function startCycle(o,now,lag)
            if nargin<3, lag=1; end
            if o.Pipeline, o.AwaitingEnqueue=true; end
            if ~isempty(o.QPC), o.QPC.mark('Cycle',o.Config.Fast.Sequence+2*(o.Cycle-1)); end
            previous=o.Current; o.BandState=[]; o.PendingBand=[];
            o.reset(o.Config.Fast.Sequence+2*(o.Cycle-1),now);
            o.SentAt=now; o.StageAt=now; o.Buffer=[];
            if o.EmbeddedCSI
                if isempty(previous)
                    o.bootstrap(now,"initial"); return
                end
                if ~isequal(previous.Token,o.Current.Token) || previous.Sequence+2*lag~=o.Current.Sequence ...
                        || ~previous.Complete || any(cellfun(@isempty,previous.NextCSI))
                    o.bootstrap(now,"missing"); return
                end
                o.SentAt=previous.Seconds;
                o.Current.CSI=previous.NextCSI;
                o.Current.CSISourceSequence=previous.Sequence;
                o.schedule(now); return
            end
            o.Current.CSISourceSequence=o.Current.Sequence; o.Phase="csi";
            o.Wave=o.pilot(); o.Wave(end+1:4096,:)=0;
        end
        function bootstrap(o,now,reason)
            if ~isempty(o.QPC), o.QPC.mark('Bootstrap',o.Current.Sequence); end
            % Common-only on TX1 serves both UEs without assuming a channel.
            c=o.Config; o.SentAt=now; o.LastAgeSeconds=NaN;
            o.Current.Bootstrap=true; o.Current.BootstrapReason=reason;
            o.Current.CSI={[],[]}; o.Current.CSISourceSequence=NaN; o.Current.Age=NaN;
            d=o.bootstrapDesign();
            if isfield(d,'MCS'), c.RSMA.MCS=d.MCS; end
            [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,d.Weights,[],o.QPC);
            o.queueDATA(wave,tx,d,now);
        end
        function d=bootstrapDesign(o)
            c=o.Config;
            w=complex(zeros(numel(c.ActiveCarriers),2,3));
            w(:,1,1)=sqrt(c.RSMA.TotalGridPower);
            d=struct('Weights',w,'PowerFractions',[1 0 0],'PowerSource',"bootstrap", ...
                'Rates',struct('SumSE',NaN),'CSISINRdB',nan(2));
            if isfield(c.RSMA,'Goodput')
                d.MCS=[0 -1 -1];
                d.MessageBLER=[NaN NaN]; d.ExpectedUserBits=[NaN NaN];
            end
        end
        function receivePrefix(o,now,removed)
            c=o.Config; u=o.User; layout=o.Link.Layout;
            first=c.Fast.Sequence;
            if ~isempty(o.Current), first=o.Current.Sequence+2; end
            trace=o.PrefixTrace;
            if isempty(trace)
                [present,~,o.Acquisition]=sdr.ofdm.muFastPreamblePresent(o.Buffer,c,o.Acquisition,removed);
            else
                [present,~,o.Acquisition,probe]=sdr.ofdm.muFastPreamblePresent(o.Buffer,c,o.Acquisition,removed);
                trace.scan(o.Acquisition,probe,o.PrefixBlockTick);
            end
            if ~present, return; end
            % Only the legacy single-LTF gate lacks a paired CFO estimate.
            paired=isfield(o.Acquisition,'Confirmed');
            if paired
                hits=o.Acquisition.Confirmed;
                count=size(hits,1);
            else
                if numel(o.Buffer)<o.Link.Prefix, return; end
                count=1;
            end
            for k=1:count
                sync=[]; start=1; last=numel(o.Buffer);
                if paired
                    sync=hits(k,:);
                    start=sync(1)-numel(layout.Reference.Short)-c.LongPrefix;
                    last=start+o.Link.Prefix-1;
                    % Retain an incomplete hit. Consume each complete one once,
                    % even if its header belongs to another session.
                    if last>numel(o.Buffer), return; end
                    o.Acquisition.Confirmed(1,:)=[];
                    if start<1
                        if ~isempty(trace), trace.record(start,first,sync,"ClippedStart",NaN,NaN,nan(1,3)); end
                        continue
                    end
                    sync(1)=sync(1)-start+1;
                end
                if o.Continuous, prefixClock=tic; end
                if isempty(trace)
                    [d,~,rx]=sdr.ofdm.rsmaDataReceive(o.Buffer(start:last),c,u,first,[],true,layout,sync);
                else
                    [d,~,rx,h]=sdr.ofdm.rsmaDataReceive(o.Buffer(start:last),c,u,first,[],true,layout,sync);
                    seq=NaN;
                    if d.HeaderValid && ~isempty(d.PhysicalCSI) && d.StartSample>=1
                        seq=d.Sequence;
                    elseif d.StartSample<1
                        h.Reason="ClippedStart";
                    end
                    trace.record(start,first,sync,h.Reason,h.CFOHz,seq,h.LTF);
                end
                if ~d.HeaderValid || isempty(d.PhysicalCSI) || d.StartSample<1, continue; end
                if o.Continuous
                    o.UETrace(1+(d.Sequence-c.Fast.Sequence)/2,1)=toc(prefixClock);
                end
                % Keep the original RX window phase for feedback. Payload IQ
                % and its LTFs already share the aligned frame origin.
                rx.WindowOffset=start-1;
                start=start+d.StartSample-1;
                o.Buffer=o.Buffer(start:min(end,start+o.Link.DataSamples-1));
                o.Acquisition=[]; o.Prefix=rx; o.Submitted=false;
                if o.Grouped || isempty(o.DecodeIQ), o.prepareReport(now); end
                return
            end
        end
        function prepareReport(o,now)
            d=o.Prefix.Frame; u=o.User; c=o.Config;
            previous=o.PreviousStatus;
            if ~isempty(previous) && previous.Sequence+2~=d.Sequence, previous=[]; end
            if ~o.Continuous, o.ProtocolEpoch=o.ProtocolEpoch+1; end
            o.Cycle=1+(d.Sequence-c.Fast.Sequence)/2;
            o.reset(d.Sequence,now);
            if o.Grouped
                if mod(o.Cycle-1,3)~=0
                    o.Submitted=true;
                    o.decodeBuffered(now);
                    return
                end
                previous=zeros(16,2);
                count=min(16,o.Cycle-1);
                previous(1:count,:)=o.States(o.Cycle-(1:count),:);
            end
            if o.Continuous, buildClock=tic; end
            csi=d.PhysicalCSI;
            if o.Prefix.WindowOffset>0
                csi.H=csi.H*exp(-1j*2*pi*d.CFOHz*o.Prefix.WindowOffset/c.SampleRateHz);
            end
            o.Wave=sdr.ofdm.rsmaFDMAWave(o.Config,u,csi,previous,o.Link);
            if isfield(o.Config.Fast,'ULWaveformSchedule')
                ctl=sdr.ofdm.rsmaULControl(o.Link.Control,o.Config);
                active=abs(o.Wave(1:o.Link.BurstSamples));
                o.Current.ULMetrics=[ctl.ULWaveform mean(active.^2) max(active)];
            end
            o.Packet=struct('Sequence',d.Sequence+32768,'UserID',u,'Kind',"ACK", ...
                'SlotOffsetSamples',0,'FrameSamples',o.Link.BurstSamples);
            if o.Continuous
                % Keep a granted waveform immutable while assembling later DATA.
                assert(numel(o.ReadyUL)<8,'sdr:ofdm:ULQueue','UE report FIFO full.');
                o.ReadyUL{end+1}=struct('Wave',o.Wave,'Packet',o.Packet);
                o.Wave=[]; o.Packet=[]; o.Submitted=true;
                o.UETrace(o.Cycle,2)=toc(buildClock);
                if ~isempty(o.QPC), o.QPC.mark('ReportBuilt',d.Sequence,u); end
                o.decodeBuffered(now);
            end
        end
        function decodeBuffered(o,now)
            n=o.Link.DataSamples;
            if ~o.Submitted || numel(o.Buffer)<n, return; end
            if o.Grouped && ~isempty(o.Decoder)
                free=find(cellfun(@isempty,o.PendingJobs));
                if isempty(free), return; end
                [~,which]=min(o.LaneJobs(free)); lane=free(which);
            end
            iq=o.Buffer(1:n); o.Buffer=o.Buffer(n+1:end);
            rx=o.Prefix; o.Prefix=[]; o.Submitted=false; o.PreviousStatus=[];
            payload=iq(o.Link.Prefix+(1:o.Link.Layout.PayloadSamples));
            if ~isempty(o.Decoder)
                if o.Grouped
                    o.Overlapping=o.Overlapping+~isempty(o.DecodeIQ);
                    if o.Continuous, txClock=tic; end
                    o.Lanes{lane}.submit(payload,o.Current.Sequence,rx);
                    if o.Continuous, o.UETrace(o.Cycle,3)=toc(txClock); end
                    o.PendingJobs{lane}=struct('Frame',o.Current,'IQ',iq);
                    o.LaneJobs(lane)=o.LaneJobs(lane)+1;
                    o.DecodeIQ=true;
                else
                    o.Decoder.submit(payload,o.Current.Sequence,rx);
                    o.DecodeIQ=iq;
                end
                o.Jobs=o.Jobs+1;
                if ~isempty(o.QPC)
                    o.QPC.matched(o.Current.Sequence,o.User);
                    o.QPC.mark('DecodeSubmitted',o.Current.Sequence,o.User);
                end
                return
            end
            d=sdr.ofdm.rsmaDataPayload(payload,o.Config,o.User,o.Current.Sequence,o.Link.Layout,rx,o.QPC);
            o.applyData(d,iq,now);
        end
        function applyData(o,d,iq,now)
            if ~d.HeaderValid || d.Sequence~=o.Current.Sequence, return; end
            if ~isempty(o.QPC) && isempty(o.Decoder)
                o.QPC.mark('Decoded',d.Sequence,o.User,0,double(d.Valid));
                o.QPC.matched(d.Sequence,o.User);
            end
            o.Current.Decoded=d; o.Current.IQ=iq; o.Current.Active=d.ActiveStreams;
            r=sdr.ofdm.rsmaStatus(d,o.User); r.Sequence=d.Sequence;
            if o.Grouped, o.States(1+(d.Sequence-o.Config.Fast.Sequence)/2,:)=r.State; end
            o.PreviousStatus=r;
            o.archive(now,[]);
        end
        function receiveBands(o,iq,now)
            l=o.Link;
            % Two-block stride leaves a full 8192-sample burst of overlap.
            if isempty(o.PendingBand), o.PendingBand=iq; return; end
            iq=[o.PendingBand;iq]; o.PendingBand=[];
            [reports,~,~,~,o.BandState]=sdr.ofdm.rsmaFDMAReceive(iq,o.Config, ...
                l.Control,l.CentersHz,l.Filter,o.BandState);
            o.Buffer=[o.Buffer;iq]; o.Buffer=o.Buffer(max(1,end-16383):end,:);
            for u=1:2
                r=reports{u};
                if isempty(r) || ~isempty(o.Current.NextCSI{u}), continue; end
                o.Current.NextCSI{u}=struct('H',r.H,'Noise',r.Noise);
                o.Totals.CSI(u)=o.Totals.CSI(u)+1;
                if ~isempty(o.QPC)
                    o.QPC.mark('ReportValid',o.Current.Sequence,u);
                    o.QPC.matched(o.Current.Sequence,u);
                end
                if ~isfinite(r.StatusSequence) || isempty(o.History), continue; end
                prev=o.History{end};
                if prev.Sequence~=r.StatusSequence || ~isequal(prev.Active([1 u+1]),r.State>0), continue; end
                prev.Status{u}=struct('State',r.State,'EVM',r.EVM);
                o.History{end}=prev;
                o.Totals.Status(u)=o.Totals.Status(u)+1;
            end
            if all(~cellfun(@isempty,o.Current.NextCSI)), o.finish(now); end
        end
        function receiveDL(o,now)
            c=o.Config; u=o.User;
            if ~sdr.ofdm.muFastPreamblePresent(o.Buffer,c), return; end
            if o.EmbeddedCSI
                first=c.Fast.Sequence;
                if ~isempty(o.Current), first=o.Current.Sequence+2; end
                grid=[];
                if o.RecordChannels
                    [d,grid]=sdr.ofdm.rsmaDataReceive(o.Buffer,c,u,first,o.QPC);
                else
                    d=sdr.ofdm.rsmaDataReceive(o.Buffer,c,u,first,o.QPC);
                end
                if ~d.HeaderValid || d.EndSample>numel(o.Buffer), return; end
                if ~isempty(o.QPC)
                    o.QPC.mark('Decoded',d.Sequence,u,0,double(d.Valid));
                    o.QPC.matched(d.Sequence,u);
                end
                o.ProtocolEpoch=o.ProtocolEpoch+1;
                o.Cycle=1+(d.Sequence-c.Fast.Sequence)/2;
                o.reset(d.Sequence,now);
                o.Current.Decoded=d; o.Current.IQ=o.Buffer; o.Current.Active=d.ActiveStreams;
                report=sdr.ofdm.rsmaStatus(d,u);
                if ~isempty(d.PhysicalCSI)
                    report.H=d.PhysicalCSI.H; report.Noise=d.PhysicalCSI.Noise;
                end
                o.send(report,true); o.archive(now,grid); o.Buffer=[]; return
            end
            if o.Phase=="data"
                d=sdr.ofdm.rsmaDataReceive(o.Buffer,c,u);
                if isfinite(d.StartSample) && ~d.HeaderValid
                    o.Current.IQ=o.Buffer; o.Current.HeaderFailure=d.Failure;
                end
                if d.HeaderValid
                    if d.EndSample>numel(o.Buffer), return; end
                    o.Current.Decoded=d; o.Current.IQ=o.Buffer;
                    o.Current.Active=d.ActiveStreams;
                    o.send(sdr.ofdm.rsmaStatus(d,u),true);
                    o.archive(now); o.Phase="sounding"; o.Buffer=[]; return
                end
            end
            first=1;
            if ~isempty(o.Current), first=o.Cycle+1; end
            if first>c.Fast.MaxCycles, return; end
            c.MURadio.SoundingAcceptSequences=c.Fast.Sequence+2*((first:c.Fast.MaxCycles)-1);
            local=sdr.ofdm.muFastSoundingReceive(o.Buffer,c);
            if ~local.Valid, return; end
            if o.Phase=="data"
                o.Current.Timeout=true; o.archive(now);
            end
            o.ProtocolEpoch=o.ProtocolEpoch+1;
            o.Cycle=1+(local.GrantSequence-c.Fast.Sequence)/2;
            o.reset(local.GrantSequence,now); [~,scale]=o.pilot();
            o.Current.Sounding=local; o.Current.SoundingIQ=o.Buffer;
            o.send(struct('H',local.H/scale,'Noise',max(realmin,mean(local.NoiseVariance)/scale^2)),false);
            o.Phase="data"; o.StageAt=now; o.Buffer=[];
        end
        function send(o,r,status)
            c=o.Config; u=o.User; ctl=o.Plan.Control;
            if ~isempty(o.QPC), o.QPC.mark('ReportBegin',c.RSMA.Sequence); end
            bits=sdr.ofdm.rsmaFeedbackEncode(c,u,r);
            if ~isempty(o.QPC), o.QPC.mark('ReportBits',c.RSMA.Sequence); end
            ref=sdr.ofdm.training(ctl);
            wave=sdr.ofdm.transmit(ctl,[bits;false(numel(ref.DataBins)*ctl.NumDataSymbols-numel(bits),1)]);
            nodes=sdr.ofdm.muFastNodes(c);
            radio=c.Fast.OwnerRadio(string({c.Fast.OwnerRadio.OwnerID})==nodes.UEs(u).OwnerID);
            scale=min(radio.RMSAmplitude/sqrt(mean(abs(wave).^2)),radio.PeakAmplitude/max(abs(wave)))*(1-8*eps);
            o.Wave=wave*scale; o.Wave(end+1:4096)=0;
            kind="CSI"; if status, kind="ACK"; end
            o.Packet=struct('Sequence',c.RSMA.Sequence+32768*status,'UserID',u, ...
                'Kind',kind,'SlotOffsetSamples',0,'FrameSamples',numel(wave));
            if ~isempty(o.QPC), o.QPC.mark('ReportWave',c.RSMA.Sequence); end
        end
        function receiveUL(o,now)
            c=o.Config; status=o.Phase=="ack"; key="CSI"; if status, key="Status"; end
            if size(o.Buffer,1)<o.Plan.FrameSamples, return; end
            for b=1:size(o.Buffer,2)
                iq=o.Buffer(:,b);
                [present,crop]=sdr.ofdm.muFastPreamblePresent(iq,o.Plan.Control);
                if ~present, continue; end
                if ~isempty(o.QPC), rxStart=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
                found=sdr.ofdm.receive(iq(crop:end),o.Plan.Control);
                if ~isempty(o.QPC)
                    rxEnd=double(System.Diagnostics.Stopwatch.GetTimestamp());
                    o.QPC.mark('ULCandidate',o.Current.Sequence,0,0,numel(found.Frames),rxEnd);
                end
                if ~isempty(found.Frames), o.Current.LastULCandidate{1+status}=iq; end
                for f=found.Frames
                    for u=1:2
                        if ~isempty(o.Current.(key){u}), continue; end
                        r=sdr.ofdm.rsmaFeedbackDecode(f.Bits,c,u,status);
                        if isempty(r) || (status && ~isequal(r.State>0,o.Current.Active([1 u+1]))), continue; end
                        if ~isempty(o.QPC)
                            seq=o.Current.Sequence;
                            o.QPC.mark('ReportValid',seq,u);
                            o.QPC.matched(seq,u);
                            o.QPC.mark('ULSync',seq,u,0,b,rxStart);
                            o.QPC.mark('ULBits',seq,u,0,b,rxEnd);
                        end
                        if o.EmbeddedCSI && isfield(r,'H')
                            o.Current.NextCSI{u}=struct('H',r.H,'Noise',r.Noise);
                            o.Totals.CSI(u)=o.Totals.CSI(u)+1;
                            r=rmfield(r,{'H','Noise'});
                        end
                        o.Current.(key){u}=r; o.Totals.(key)(u)=o.Totals.(key)(u)+1;
                        o.Current.ULIQ{1+status,u}=iq;
                    end
                end
            end
            if any(cellfun(@isempty,o.Current.(key))), return; end
            o.Buffer=[];
            if status, o.finish(now); return; end
            o.schedule(now);
        end
        function schedule(o,now)
            c=o.Config;
            o.LastAgeSeconds=now-o.SentAt+c.Fast.TXLeadSeconds; o.Current.Age=o.LastAgeSeconds;
            if o.LastAgeSeconds>c.MU.MaxCSIAgeSeconds
                if o.EmbeddedCSI, o.bootstrap(now,"expired"); return; end
                o.Current.MissedPhase="stale"; o.finish(now); return
            end
            reports=o.Current.CSI; p=c.RSMA;
            if ~isempty(o.QPC)
                o.QPC.mark('DesignBegin',p.Sequence);
                p.QPC=o.QPC;
            end
            try
                [design,o.CSIState]=sdr.ofdm.rsmaFeedbackDesign( ...
                    reports,p,o.Current.CSISourceSequence,o.CSIState);
            catch exception
                if ~strcmp(exception.identifier,'sdr:ofdm:RSMAPower'), rethrow(exception); end
                if o.EmbeddedCSI, o.bootstrap(now,"rank"); return; end
                o.Current.MissedPhase="rank"; o.finish(now); return
            end
            if isfield(design,'MCS')
                % Nominal cycle duration excludes extra waits for missing feedback.
                design.ModeGoodputKbps=nan(1,4);
                if c.Fast.CycleStartIntervalSeconds>0
                    design.ModeGoodputKbps=design.ModeExpectedBits/(1000*c.Fast.CycleStartIntervalSeconds);
                end
                if ~design.Transmit
                    if o.EmbeddedCSI, o.bootstrap(now,"outage"); return; end
                    o.Current.Design=design; o.Current.MissedPhase="outage";
                    o.finish(now); return
                end
                c.RSMA.MCS=design.MCS;
            end
            [wave,tx]=sdr.ofdm.rsmaDataTransmit(c,design.Weights,[],o.QPC);
            if isfield(design,'CommonSINRdB')
                design.CSISINRdB=[design.CommonSINRdB(:) design.PrivateSINRdB(:)];
            else
                tones=tx.Layout.Reference.DataPositions;
                design.CSISINRdB=10*log10([mean(design.Rates.CommonSINR(tones,:),1).' ...
                    mean(design.Rates.PrivateSINR(tones,:),1).']);
            end
            design.CSISINRdB(~tx.ActiveStreams([1 2;1 3]))=NaN;
            o.queueDATA(wave,tx,design,now);
        end
        function queueDATA(o,wave,tx,design,now)
            balanced=~isempty(o.Link) && o.Link.Layout.WireVersion==10;
            design.UserBits=sdr.ofdm.rsmaCommonShares(tx.UsefulBits,balanced)+tx.UsefulBits(2:3);
            o.Current.Design=design; o.Current.Active=tx.ActiveStreams;
            if o.RecordChannels, o.Current.TxScale=tx.TxScale; end
            o.Current.UsefulBits=tx.UsefulBits;
            n=4096;
            if ~isempty(o.Link), n=o.Link.DataSamples; end
            o.Wave=wave; o.Wave(end+1:n,:)=0; o.StageAt=now; o.Phase="ack";
            if ~isempty(o.QPC), o.QPC.mark('DataWave',o.Current.Sequence); end
        end
        function finish(o,now)
            x=o.Current;
            if ~isempty(o.QPC), o.QPC.mark('Finish',x.Sequence,0,0,double(x.Timeout)); end
            if o.EmbeddedCSI
                o.Totals.LostCSI=o.Totals.LostCSI+cellfun(@isempty,x.NextCSI);
            end
            delayed=~isempty(o.Link);
            if delayed
                if ~o.Pipeline, o.Current.IQ=o.Buffer; end
                o.Current.Delivery(~x.Active)=0;
                o.Totals.Unknown=o.Totals.Unknown+double(x.Active);
                if ~isempty(o.History)
                    x=o.History{end};
                    o.Totals.Unknown=o.Totals.Unknown-double(x.Active);
                    o.Totals.LostStatus=o.Totals.LostStatus+cellfun(@isempty,x.Status);
                end
            end
            if o.Phase=="ack" && (~delayed || ~isempty(o.History))
                states=NaN(2,2);
                for u=1:2
                    if ~isempty(x.Status{u}), states(u,:)=x.Status{u}.State; end
                end
                v=[NaN states(:,2).']; v(~x.Active)=0;
                if any(states(:,1)==1), v(1)=1;
                elseif all(states(:,1)==2), v(1)=2; end
                if delayed
                    x.Delivery=v; o.History{end}=x;
                    row=sdr.ofdm.rsmaCycleSummary(x);
                    o.CycleLog{end}.Delivery=v; o.CycleLog{end}.Status=row.Status;
                    o.CycleLog{end}.EVMPercent=row.EVMPercent;
                else
                    o.Current.Delivery=v;
                end
                o.Totals.ACK=o.Totals.ACK+(v==2); o.Totals.NACK=o.Totals.NACK+(v==1);
                o.Totals.Unknown=o.Totals.Unknown+isnan(v);
                o.Totals.Bits=o.Totals.Bits+sum(x.UsefulBits(v==2));
                % Credit a complete message only on that UE's own status.
                complete=all(states==2 | states==0,2).';
                o.Totals.UserBits=o.Totals.UserBits+complete.*x.Design.UserBits;
            end
            if o.Current.Timeout && ~delayed
                o.Current.LostULIQ=o.Buffer;
                if o.Phase=="ack"
                    o.Totals.LostStatus=o.Totals.LostStatus+cellfun(@isempty,x.Status);
                else
                    o.Totals.LostCSI=o.Totals.LostCSI+cellfun(@isempty,x.CSI);
                end
            end
            o.Totals.Cycles=o.Totals.Cycles+1;
            o.archive(now); o.Phase="wait"; o.Buffer=[];
            if ~isempty(o.QPC), o.QPC.mark('Archived',x.Sequence); end
            o.Done=o.Cycle>=o.Config.Fast.MaxCycles;
        end
        function archive(o,now,grid)
            o.Current.Totals=o.Totals;
            o.Current.Duration=now-o.StartedAt;
            o.Current.Complete=true; o.Current.EndSeconds=now;
            if o.User==0
                r=sdr.ofdm.rsmaCycleSummary(o.Current);
                if o.Pipeline
                    r.PipelineOccupancy=o.Current.PipelineOccupancy;
                    r.EnqueueSeconds=o.Current.EnqueueSeconds;
                    r.Superseded=o.Current.MissedPhase=="superseded";
                end
                if ~isempty(o.Link), r.StartSeconds=o.Current.Seconds; end
                if o.RecordChannels
                    r.Channel=struct('Weights',o.Current.Design.Weights,'TxScale',o.Current.TxScale, ...
                        'CSI',{o.Current.CSI},'NextCSI',{o.Current.NextCSI});
                end
                o.CycleLog{end+1}=r;
            elseif ~isempty(o.Current.Decoded) && ~isempty(o.Current.Decoded.DataLTF)
                % Keep local observations beyond the IQ ring, including lost UL status.
                r=o.Current.Decoded.DataLTF;
                r.Token=o.Current.Token; r.Sequence=o.Current.Sequence;
                r.User=o.User; r.Active=o.Current.Active;
                if isfield(o.Current,'ULMetrics')
                    r.ULMetrics=o.Current.ULMetrics;
                end
                if o.RecordChannels
                    d=o.Current.Decoded;
                    r.Channel=struct('Grid',grid,'PhysicalCSI',d.PhysicalCSI,'CFOHz',d.CFOHz, ...
                        'PilotPhaseRadians',d.PilotPhaseRadians,'PilotSlopeRadiansPerCarrier',d.PilotSlopeRadiansPerCarrier, ...
                        'UsablePilots',d.UsablePilots,'CommonCRCValid',d.CommonCRCValid, ...
                        'PrivateCRCValid',d.PrivateCRCValid,'Valid',d.Valid);
                    if ~isempty(o.Link) && isfield(o.Config.Fast,'CaptureFDMAUL') && o.Config.Fast.CaptureFDMAUL
                        % Keep DL observations aligned with the BS capture beyond the GUI ring.
                        r.Channel.IQ=single(o.Current.IQ);
                        r.Channel.ModulationOrders=d.ModulationOrders;
                        z=d.SIC;
                        if isstruct(z) && isfield(z,'DDEVM')
                            r.Channel.CommonCancelled=z.CommonCancelled;
                            r.Channel.DDEVM=z.DDEVM;
                            r.Channel.CommonEqualized=single(z.CommonEqualized);
                            r.Channel.PrivateBeforeSIC=single(z.PrivateBeforeSIC);
                            r.Channel.PrivateEqualized=single(z.PrivateEqualized);
                        end
                    end
                end
                o.CycleLog{end+1}=r;
            end
            o.History{end+1}=o.Current;
            o.History=o.History(max(1,end-o.Config.Fast.Live.HistoryPackets+1):end);
        end
    end
end
