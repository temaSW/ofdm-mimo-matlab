classdef TestRSMAFDMAPipeline < matlab.unittest.TestCase
    methods (Test)
        function bsReadAheadUnderLoad(t)
            % At the BS hold boundary, adjacent service intervals added
            % 19, 27 and 14 native blocks with eight consumed per pass.
            for continuous=[false true]
                queue=sdr.ofdm.RSMABSRX(8,continuous);
                available=31; taken=0; decoded=[]; peak=0; dropped=0;
                for added=[19 27 14]
                    n=queue.service(available,@readBlock,@decode,@(~)true);
                    t.verifyEqual(n,8);
                    available=available+added;
                    dropped=dropped+max(0,available-64);
                    available=min(64,available);
                    peak=max(peak,available);
                end
                if ~continuous
                    t.verifyEqual([peak dropped],[64 3]);
                    continue
                end
                % The controller must see all unprocessed blocks, including
                % the local backlog, even when native has headroom again.
                t.verifyEqual([available queue.depth() dropped],[43 24 0]);
                for k=1:10
                    queue.service(available,@readBlock,@decode,@(~)true);
                end
                s=queue.stats();
                t.verifyEqual(decoded,1:91);
                t.verifyEqual([s.Read s.Consumed s.Remaining s.MaxBatch s.Capacity],[91 91 0 8 32]);
                t.verifyLessThanOrEqual(s.PeakStaged,s.Capacity);
                t.verifyGreaterThan(s.ReadAhead,0);
            end
            function item=readBlock()
                if available==0, item=[]; return; end
                taken=taken+1; available=available-1;
                item=struct('IQ',complex(taken,-taken),'Meta',struct('Index',taken));
            end
            function decode(iq,m)
                assert(iq==complex(m.Index,-m.Index));
                decoded(end+1)=m.Index;
            end
        end
        function bsReadAheadPreemption(t)
            queue=sdr.ofdm.RSMABSRX(8,true);
            taken=0; consumed=0; permit=false; haltAt=3;
            n=queue.service(80,@readBlock,@decode,@allowed);
            t.verifyEqual([n taken queue.depth()],[0 3 3]);
            haltAt=Inf;
            for k=1:6
                queue.service(80,@readBlock,@decode,@allowed);
            end
            t.verifyEqual([taken consumed queue.depth()],[32 0 32]);
            permit=true;
            for k=1:4
                n=queue.service(0,@readBlock,@decode,@allowed);
                t.verifyEqual(n,8);
            end
            t.verifyEqual([taken consumed queue.depth()],[32 32 0]);
            % An overestimate of native availability must never wait for IQ.
            [n,empty]=queue.service(80,@()[],@decode,@allowed);
            t.verifyTrue(empty); t.verifyEqual(n,0);
            function yes=allowed(processing)
                yes=taken<haltAt && (~processing || permit);
            end
            function item=readBlock()
                taken=taken+1;
                item=struct('IQ',taken,'Meta',taken);
            end
            function decode(iq,m)
                consumed=consumed+1;
                assert(m==consumed && iq==m);
            end
        end
        function ageAndCreditAudit(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            s=c.Fast.Sequence; o.EffectiveConfig=c;
            o.EffectiveConfig.Fast=rmfield(c.Fast,'EarlyCSIOrder');
            q.Names='DataWave'; q.Events=zeros(5,6);
            q.Events(:,2)=s+[0 2 4 6 6]'; q.Events(:,6)=1;
            o.BS.QPC=q; o.BS.FDMAUL.Blocks=[8 .1 100];
            g.ULJobs=[8 .1 s s]; g.ULResults=[8 .20 s s];
            g.ServiceSeconds={[],[],.03}; o.BS.Engine.Scheduler=g;
            for j=1:4
                o.BS.Engine.CycleLog{j}=struct('Sequence',s+2*(j-1),'StartSeconds',.4*(j-1), ...
                    'EnqueueSeconds',.4*j,'MCS',[0 -1 -1],'Status',nan(2),'Bootstrap',true);
            end
            o.BS.Engine.CycleLog{1}.Status=[2 0;2 0];
            ue.QPC=q; ue.Engine.UEPipeline.StageSeconds=zeros(4,5);
            o.UEs={ue ue}; o.metrics.RSMA.UserBits=[695 695];
            a.Token=c.Fast.SessionToken; a.Sequence=[s;s+6]; a.TraceDrops=[0 0 0];
            a.FrequencyHz=1000; a.Live=logical([1 1;0 0]); a.Ticks=nan(2,2,6);
            a.Ticks(1,1,:)=reshape([10 20 30 40 180 190],1,1,6);
            a.Ticks(1,2,:)=reshape([10 25 35 45 200 210],1,1,6);
            a.ReplayWindow={[],[];[2 0],[0 0]};
            d=sdr.ofdm.rsmaLatencyAudit(o,a);
            t.verifyEqual(d.MaxAgeAtOrderMs,340.256,'AbsTol',1e-8);
            t.verifyEqual(d.Frames.Outcome,["noPair";"noPair";"age";"reissued"]);
            t.verifyEqual(d.Pairs.EnqueueToValidMs(1),190,'AbsTol',1e-8);
            t.verifyTrue(d.UnconfirmedInLastReport(3,1));
            t.verifyFalse(d.Credited(3,1));
            % Position 3 was ordered on the poll itself, before the next
            % admission. QPC separates dispatch, worker completion and TX.
            o.EffectiveConfig=c;
            for j=1:4, o.BS.Engine.CycleLog{j}.CSISourceSequence=NaN; end
            o.BS.Engine.CycleLog{3}.CSISourceSequence=s;
            o.BS.Engine.CycleLog{3}.Bootstrap=false;
            q.Names=char('DataWave','DataReady','DataEnqueue');
            q.Events(3,1)=300;
            q.Events(end+1:end+2,:)=[250 s+4 0 0 0 2;310 s+4 0 0 0 3];
            o.BS.QPC=q;
            lead=c.Fast.TXLeadSeconds+[3;4;4;3]*c.Fast.CycleStartIntervalSeconds;
            g.Orders=[(1:4)' zeros(4,1) [0;0;.2;.8] [NaN;NaN;s;s] [0;0;1;1] ...
                [NaN;NaN;.3;-.3]-lead [NaN;NaN;s;NaN] lead [0;0;1;0] [0;0;220;800]];
            o.BS.Engine.Scheduler=g;
            d=sdr.ofdm.rsmaLatencyAudit(o,a);
            t.verifyEqual(d.Frames.LimitAtOrderMs(3:4),[340.256;364.832],'AbsTol',1e-8);
            t.verifyEqual(d.Pairs{1,5:end},[0 s+4 20 50 100 110],'AbsTol',1e-8);
            bad=o; bad.BS.QPC.Events(end-1,1)=190;
            t.verifyError(@()sdr.ofdm.rsmaLatencyAudit(bad,a),'sdr:ofdm:LatencyTrace');
            a.Token=a.Token+1;
            t.verifyError(@()sdr.ofdm.rsmaLatencyAudit(o,a),'sdr:ofdm:LatencyTrace');
        end
        function continuousSubmissionMargin(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            b=sdr.ofdm.RSMAEngine(c,0);
            b.begin(0);
            t.verifyFalse(b.expiresAtEnqueue(.38));
            t.verifyTrue(b.expiresAtEnqueue(.40));
            t.verifyEqual(c.MU.MaxCSIAgeSeconds,.5);
        end
        function continuousFlow(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(ContinuousUE=true),'sdr:ofdm:PipelineConfig');
            c.Fast.ProfileRSMAQPC=true;
            tmp=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            root=string(tmp.Folder);
            sdr.ofdm.RSMAOwnerLink.create(root,c);
            b=sdr.ofdm.RSMAOwnerLink(root,c,0);
            u=sdr.ofdm.RSMAOwnerLink(root,c,1);
            v=sdr.ofdm.RSMAOwnerLink(root,c,2);
            b.begin(struct('StartTick',1000,'FrequencyHz',1000),0,1000);
            base=c.Fast.CycleStartIntervalSeconds;
            t.verifyEqual(b.pace(1000,0,0),Inf);
            rx=@(n,d)struct('ReadBlocks',n,'RxQueueDepth',d,'RxDroppedBlocks',0);
            u.notify(rx(100,0),100,0,1001); v.notify(rx(100,0),100,0,1001);
            t.verifyEqual(b.pace(1002,0,0),base);
            % Transfer four blocks to staging, consume six out of eighteen.
            t.verifyError(@()u.notify(rx(104,4),104,12,1003),'sdr:ofdm:RXPressure');
            u.notify(rx(104,0),104,12,1003,6,.003,.001);
            t.verifyEqual(b.pace(1004,0,0),.04096,'AbsTol',1e-12);
            % Four new arrivals must reduce the rate without a full stop.
            u.notify(rx(108,4),104,12,1005,0,.001,0);
            t.verifyEqual(b.pace(1006,0,0),2*base,'AbsTol',1e-12);
            u.notify(rx(108,0),108,8,1007);
            recovering=b.pace(1008,0,0);
            t.verifyLessThan(recovering,2*base);
            t.verifyGreaterThan(recovering,base);
            t.verifyEqual(b.pace(1008,0,0),recovering);
            u.notify(rx(108,0),108,5,1009);
            t.verifyEqual(b.pace(1010,0,8),2*base,'AbsTol',1e-12);
            t.verifyEqual(b.pace(1011,16,0),2*base,'AbsTol',1e-12);
            t.verifyEqual(b.pace(1012,28,0),3*base,'AbsTol',1e-12);
            t.verifyEqual(b.pace(1013,39,0),3*base,'AbsTol',1e-12);
            t.verifyEqual(b.pace(1014,40,0),Inf);
            t.verifyEqual(b.pace(1015,25,0),Inf);
            t.verifyTrue(isfinite(b.pace(1016,24,0)));
            t.verifyEqual(b.pace(1017,0,20),Inf);
            t.verifyTrue(isfinite(b.pace(1018,0,12)));
            t.verifyEqual(b.pace(1102,0,0),Inf);
            bs=b.snapshot(1105); ue=u.snapshot(1105);
            t.verifyEqual(bs.Holds,4);
            t.verifyEqual(bs.Trace(:,2),[1;0;1;0;1;0;1]);
            t.verifyEqual(bs.Pacing(4,1:8),[1006 0 16 0 1005 1001 0 0]);
            t.verifyEqual(bs.Trace(3,:),[1014 1 5 0 1009 1001 40 0]);
            t.verifyEqual(bs.Trace(5,:),[1017 1 5 0 1009 1001 0 20]);
            t.verifyEqual(ue.Trace,[1003 0 12 6 .003 .001 104 104;1005 4 12 0 .001 0 108 104]);
            t.verifyEqual([bs.Dropped ue.Dropped],[0 0]);
            t.verifyFalse(isfile(fullfile(root,'wire1.bin')));
            u.notify(rx(108,0),108,0,1500); v.notify(rx(100,0),100,0,1500);
            t.verifyEqual(b.pace(1500,0,0),base);
            % Preserve each low byte even when the packed integer exceeds flintmax.
            tick=2^48+37;
            u.notify(rx(172,64),108,64,tick);
            v.notify(rx(105,5),100,2,tick+1);
            t.verifyEqual(b.pace(tick+2,0,0),Inf);
            snap=b.snapshot(tick+3);
            t.verifyEqual(snap.Pacing(end,3:6),[128 7 tick tick+1]);
        end
        function pacingSettings(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            legacy=c; legacy.Fast=rmfield(legacy.Fast,'DATAPacing');
            t.verifyEqual(sdr.ofdm.rsmaDATAPacing(legacy),c.Fast.DATAPacing);
            for f=["RecoverySecondsPerBlock","StopBlocks","MaxIntervalSeconds","SlowBlocks"]
                bad=c; bad.Fast.DATAPacing.(f)=0;
                t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:DATAPacing');
            end
            bad=c; bad.Fast.DATAPacing.StopBlocks=64;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:DATAPacing');
            bad=c; bad.Fast=rmfield(bad.Fast,'ContinuousUE');
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:DATAPacing');
            t.verifyEqual(c.Fast.StartupIntervalsSeconds,[6 3]*c.Fast.CycleStartIntervalSeconds);
            for v={.1,[.1;.05],[.05 .1],[.1 NaN],[.1 0],[c.Fast.PacketTimeoutSeconds .05]}
                bad=c; bad.Fast.StartupIntervalsSeconds=v{1};
                t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:DATAPacing');
            end
        end
        function pacedAdmission(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            % Saved pressure-only profiles have no startup override.
            c.Fast=rmfield(c.Fast,{'StartupIntervalsSeconds','EarlyCSIOrder'});
            sdr.ofdm.rsmaLiveValidate(c);
            base=c.Fast.CycleStartIntervalSeconds; tickets=zeros(1,2);
            w=struct('activate',@()true,'check',@()true,'take',@take,'submit',@submit,'stats',@struct);
            b=sdr.ofdm.RSMAEngine(c,0);
            b.attachWorkers(w); b.paceDATA(Inf); b.begin(0);
            t.verifyFalse(b.hasPendingTX());
            b.paceDATA(base); b.poll(.010); b.takeTX();
            b.recordAge(.019+c.Fast.TXLeadSeconds);
            for now=[.045 .065 .090]
                b.paceDATA(3*base); b.poll(now);
                t.verifyFalse(b.hasPendingTX());
            end
            b.poll(.094); t.verifyTrue(b.hasPendingTX()); b.takeTX();
            b.recordAge(.104+c.Fast.TXLeadSeconds);
            % Missing several slots cannot build up a credit for a burst.
            b.paceDATA(base); b.poll(.265); b.takeTX();
            b.recordAge(.270+c.Fast.TXLeadSeconds);
            b.poll(.288); t.verifyFalse(b.hasPendingTX());
            b.poll(.295); t.verifyTrue(b.hasPendingTX()); b.takeTX();
            b.recordAge(.300+c.Fast.TXLeadSeconds);
            g=b.snapshot().Scheduler;
            t.verifyEqual(g.TargetIntervalSeconds,base*[1;3;1;1]);
            t.verifyEqual(g.Slots(:,3),[.019;.104;.270;.300],'AbsTol',1e-12);
            t.verifyEqual(b.Current.Sequence,c.Fast.Sequence+6);
            function submit(k,job)
                tickets(k)=job.Sequence;
            end
            function r=take(k)
                r=[]; if k==3, return; end
                r=struct('Sequence',tickets(k),'Wave',zeros(22016,2), ...
                    'ActiveStreams',[true false false],'UsefulBits',[1390 0 0]);
            end
        end
        function startupByCompletePairs(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=2);
            % Keep two report identities open at once.
            c.Fast.StartupIntervalsSeconds=[.100 .060];
            sdr.ofdm.rsmaLiveValidate(c);
            base=c.Fast.CycleStartIntervalSeconds; seq=c.Fast.Sequence;
            tickets=zeros(1,2); reply=[];
            w=struct('activate',@()true,'check',@()true,'take',@take,'submit',@submit,'stats',@struct);
            b=sdr.ofdm.RSMAEngine(c,0);
            b.attachWorkers(w); b.paceDATA(base); b.begin(0);
            admit(.001);
            b.observePermits([seq seq],[seq-6 seq-6],0);
            report(1,seq); b.poll(.090); t.verifyFalse(b.hasPendingTX());
            b.poll(.100); t.verifyFalse(b.hasPendingTX());
            b.poll(.102); admit(.103);
            b.poll(.204); admit(.205);
            b.poll(.306); admit(.307);
            b.observePermits([seq+6 seq+6],[seq seq],0);
            % One report per UE from distinct groups is not a pair.
            report(2,seq+6); b.poll(.370); t.verifyFalse(b.hasPendingTX());
            t.verifyEqual(b.Totals.CSI,[1 1]);
            report(2,seq); reply.DisplayIQ=complex(ones(8192,2),-ones(8192,2));
            b.poll(.380); admit(.381);
            % A late result belongs to its original DATA, outside the last three.
            view=b.liveSnapshot(.381,true);
            t.assertNumElements(view.History,1);
            t.verifyEqual(view.History{1}.Sequence,seq);
            t.verifyEqual(view.History{1}.IQ,complex(ones(8192,2),-ones(8192,2)));
            t.verifyEmpty(b.History{end}.IQ);
            b.paceDATA(3*base); b.poll(.445); t.verifyFalse(b.hasPendingTX());
            b.poll(.455); admit(.456);
            b.paceDATA(Inf); b.poll(.530); t.verifyFalse(b.hasPendingTX());
            b.paceDATA(base); b.poll(.531); admit(.532);
            % The second pair releases the floor on this very poll.
            report(1,seq+6); b.poll(.558); admit(.559);
            b.poll(1.100); admit(1.101);
            b.poll(1.127); admit(1.128);
            g=b.snapshot().Scheduler;
            t.verifyEqual(g.AcceptedPairs,2);
            t.verifyEqual(g.PairsAtSelection,[0;0;0;0;1;1;1;2;2;2]);
            t.verifyEqual(g.QueueIntervalSeconds,base*[1;1;1;1;1;3;1;1;1;1]);
            t.verifyEqual(g.TargetIntervalSeconds,[.100;.100;.100;.100;.060;3*base;.060;base;base;base]);
            function admit(now)
                t.assertTrue(b.hasPendingTX());
                b.takeTX(); b.recordAge(now+c.Fast.TXLeadSeconds);
            end
            function report(u,id)
                reply=struct('Index',2,'Reports',{{[],[]}},'Source',NaN,'Design',[]);
                reply.Reports{u}=struct('Sequence',id,'H',ones(52,2),'Noise',1,'Window',zeros(16,2));
            end
            function submit(k,job)
                tickets(k)=job.Sequence;
            end
            function r=take(k)
                if k==3, r=reply; reply=[]; return; end
                r=struct('Sequence',tickets(k),'Wave',zeros(22016,2), ...
                    'ActiveStreams',[true false false],'UsefulBits',[1390 0 0]);
            end
        end
        function earlyOrderOnPair(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            c.Fast.ProfileRSMAQPC=true;
            seq=c.Fast.Sequence; period=c.Fast.CycleStartIntervalSeconds;
            b=[]; jobs={}; reply=[];
            w=struct('activate',@()true,'check',@()true,'take',@take,'submit',@submit,'stats',@struct);
            for busy=[false true]
                start();
                b.paceDATA(Inf); b.poll(.010);
                t.verifyEqual(b.Totals.CSI,[1 1]);
                t.verifySize(b.snapshot().Scheduler.Orders,[2 10]);
                b.paceDATA(period); b.poll(.011); b.poll(.012);
                t.verifyFalse(b.hasPendingTX());
                g=b.snapshot().Scheduler;
                t.verifyEqual(g.Orders(:,1),[1;2;2+busy]);
                t.verifyEqual(g.Orders(end,[2 3 7 9]),[~busy .011 seq 1]);
                % A busy producer keeps its ticket. A ready Common may be
                % replaced but must never appear as an extra transmission.
                blocked=false; b.poll(.076);
                t.verifyEqual(b.Current.Sequence,seq+2);
                t.verifyEqual(b.Current.Bootstrap,busy);
                b.takeTX(); b.recordAge(.078+c.Fast.TXLeadSeconds);
                b.poll(.154);
                t.verifyEqual(b.Current.Sequence,seq+4);
                t.verifyEqual(b.Current.CSISourceSequence,seq);
                t.verifyEqual(b.Current.Design.MCS,[7 -1 -1]);
                b.takeTX(); b.recordAge(.155+c.Fast.TXLeadSeconds);
                t.verifyEqual(b.Totals.Cycles,3);
            end
            % An already selected DATA cannot be replaced. If its CSI
            % expires, only the usual same-number retry may reach TX.
            busy=false; start(); b.poll(.341);
            t.assertTrue(b.hasPendingTX());
            t.verifyEqual(b.Current.CSISourceSequence,seq);
            b.takeTX(); t.verifyTrue(b.expiresAtEnqueue(.391));
            b.discardStaleDATA(.391); b.poll(.392);
            t.verifyTrue(b.Current.Bootstrap);
            t.verifyEqual(b.Current.Sequence,seq+2);
            b.takeTX(); b.recordAge(.393+c.Fast.TXLeadSeconds);
            t.verifyEqual(b.snapshot().Scheduler.Stale,1);
            start(); b.poll(.370);
            t.verifyTrue(b.Current.Bootstrap);
            t.verifySize(b.snapshot().Scheduler.Orders,[2 10]);
            function start()
                jobs={[],[]}; reply=[]; blocked=false;
                b=sdr.ofdm.RSMAEngine(c,0);
                b.attachWorkers(w); b.paceDATA(period); b.begin(0);
                b.takeTX(); b.recordAge(.001+c.Fast.TXLeadSeconds);
                b.observePermits([seq seq],[seq-6 seq-6],0);
                design=b.Current.Design; design.MCS=[7 -1 -1];
                report=struct('Sequence',seq,'H',ones(52,2),'Noise',1,'Window',zeros(16,2));
                reply=struct('Index',2,'Reports',{{report report}},'Source',seq,'Design',design);
                blocked=busy;
            end
            function submit(k,job)
                assert(isempty(jobs{k})); jobs{k}=job;
            end
            function r=take(k)
                if k==3, r=reply; reply=[]; return; end
                r=[];
                if blocked || isempty(jobs{k}), return; end
                r=struct('Sequence',jobs{k}.Sequence,'Wave',zeros(22016,2), ...
                    'ActiveStreams',[true false false],'UsefulBits',[1390 0 0]);
                jobs{k}=[];
            end
        end
        function collectDuringDrain(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            seq=c.Fast.Sequence; ready=false;
            w=struct('activate',@()true,'check',@()true,'take',@take,'submit',@submit,'stats',@struct);
            for expired=[false true]
                b=sdr.ofdm.RSMAEngine(c,0);
                b.attachWorkers(w); b.paceDATA(c.Fast.CycleStartIntervalSeconds); b.begin(0); b.takeTX();
                b.recordAge(.001+c.Fast.TXLeadSeconds);
                b.observePermits([seq seq],[seq-6 seq-6],0);
                for j=1:3
                    now=.01*j+expired*(j==3)*c.Fast.PacketTimeoutSeconds;
                    b.push(zeros(4096,2),now,struct('Index',j));
                end
                t.verifyEqual(b.Totals.CSI,[1 1]*~expired);
                t.verifyEqual(b.snapshot().Scheduler.AcceptedPairs,double(~expired));
                t.verifyEqual(b.snapshot().Scheduler.CollectedDuringRX,1);
                t.verifyEqual(b.Cycle,1);
                t.verifyEmpty(b.takeTX());
            end
            function submit(k,job)
                if k==3, ready=job.Index==2; end
            end
            function r=take(k)
                r=[];
                if k<=2
                    r=struct('Sequence',seq+2*(k-1),'Wave',zeros(22016,2), ...
                        'ActiveStreams',[true false false],'UsefulBits',[1390 0 0]);
                elseif ready
                    ready=false;
                    report=struct('Sequence',seq,'H',ones(52,2),'Noise',1,'Window',zeros(16,2));
                    r=struct('Index',2,'Reports',{{report report}},'Source',NaN,'Design',[]);
                end
            end
        end
        function mockIQOnly(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            c.Fast.MockIQ=true;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:MockIQ');
            c.Fast.UseNativeMock=true;
            sdr.ofdm.rsmaLiveValidate(c);
            bad=c; bad.Mode="pluto";
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:MockIQ');
            tmp=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            root=string(tmp.Folder);
            sdr.ofdm.RSMAOwnerLink.create(root,c);
            b=sdr.ofdm.RSMAOwnerLink(root,c,0);
            u=sdr.ofdm.RSMAOwnerLink(root,c,1);
            window=struct('StartTick',1000,'FrequencyHz',1e6);
            b.begin(window,0,1000); u.begin(window,0,1000);
            w=complex(ones(8192,1),2*ones(8192,1));
            u.send(w,1000);
            r=[b.receive(4);b.receive(5);b.receive(6)];
            t.verifyEqual(r(75:8266,1),w);
            t.verifyEqual(nnz(r(:,1)),8192);
            t.verifyEqual(b.snapshot(2000).MockLate,[0 0 0]);
        end
        function longContinuousSession(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=600);
            f=c.Fast; limits=sdr.ofdm.muFastLimits(c);
            t.verifyEqual([f.MaxCycles f.MaxTXBlocks limits.NativeMaxSeconds],[16384 98308 612]);
            owners=sdr.ofdm.muFastOwnerProfiles(c);
            for k=1:3
                t.verifyEqual(owners(k).Native.TxGapThresholdSeconds,2*4096/c.SampleRateHz);
                t.verifyEqual(isfield(owners(k).Native,'TxEnqueueTraceCapacity'),k==1);
            end
            t.verifyEqual(owners(1).Native.TxEnqueueTraceCapacity,f.MaxTXBlocks);
            t.verifyEqual(c.RSMA.Sequence,f.Sequence);
            t.verifyLessThanOrEqual(f.Sequence+2*(f.MaxCycles-1),32767);
            t.verifyTrue(f.EarlyCSIOrder && f.ULArbitration.StrictRXContinuity);
            bad=c; bad.Fast.Sequence=2; bad.RSMA.Sequence=2;
            t.verifyError(@()sdr.ofdm.muFastLimits(bad),'sdr:ofdm:MUFastSequence');
            bad=c; bad.Fast.MaxCycles=f.MaxCycles+1;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:PipelineConfig');
            bad=c; bad.Fast.CaptureFDMAUL=true; bad.Fast.ProfileRSMAQPC=true;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:FDMACapture');
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,DurationSeconds=61),'sdr:ofdm:PipelineConfig');
            % An uncongested BS still cannot consume the last numbers too early.
            tickets=zeros(1,2);
            w=struct('activate',@()true,'check',@()true,'take',@take,'submit',@submit,'stats',@struct);
            b=sdr.ofdm.RSMAEngine(c,0);
            b.attachWorkers(w); b.begin(0); b.takeTX(); b.recordAge(f.TXLeadSeconds);
            t.verifyEqual(b.liveSnapshot(NaN).Selected,b.snapshot().Selected);
            t.verifyEqual(b.nextDATASeconds(),f.MaxSeconds/f.MaxCycles);
            b.poll(b.nextDATASeconds()-1e-6); t.verifyFalse(b.hasPendingTX());
            b.poll(b.nextDATASeconds()); t.verifyTrue(b.hasPendingTX());
            t.verifyEqual(b.Current.Sequence,f.Sequence+2);
            function submit(k,job)
                tickets(k)=job.Sequence;
            end
            function r=take(k)
                r=[]; if k==3, return; end
                r=struct('Sequence',tickets(k),'Wave',zeros(22016,2), ...
                    'ActiveStreams',[true false false],'UsefulBits',[1390 0 0]);
            end
        end
        function independentProfile(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true);
            profiles=sdr.ofdm.muFastOwnerProfiles(c);
            t.verifyEqual(profiles(1).Native.TxCapacity,12);
            t.verifyFalse(isfield(profiles(1).Native,'TxGapThresholdSeconds'));
            t.verifyEqual(c.Fast.CycleStartIntervalSeconds,6*4096/1e6);
            t.verifyEqual(c.Fast.MaxCycles,123);
            t.verifyEqual(c.Fast.TXLeadSeconds,15*4096/1e6);
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(IndependentBS=true),'sdr:ofdm:PipelineConfig');
            for key=["TXLeadSeconds","CycleStartIntervalSeconds","MaxTXBlocks"]
                bad=c; bad.Fast.(key)=bad.Fast.(key)/2;
                t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:PipelineConfig');
            end
            legacy=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3,GroupedData=true);
            t.verifyEqual(legacy.Fast.CycleStartIntervalSeconds,.075);
            legacy.Fast.CycleStartIntervalSeconds=.024576;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(legacy),'sdr:ofdm:PipelineConfig');
        end
        function independentAdjacentFrames(t)
            % The sixth block ends partway through the next preamble.
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true);
            b=sdr.ofdm.RSMAEngine(c,0);
            b.begin(0); w=b.takeTX();
            u=sdr.ofdm.RSMAEngine(c,1); u.begin(0);
            c.RSMA.Sequence=c.Fast.Sequence+2;
            c.RSMA.MCS=[0 -1 -1];
            v=sdr.ofdm.rsmaDataTransmit(c,b.Current.Design.Weights);
            v(end+1:24576,:)=0;
            iq=[zeros(1107,1);w(:,1);v(:,1);zeros(4096-1107,1)];
            for k=1:13
                u.push(iq((k-1)*4096+(1:4096)),k*.004096);
                if ~isempty(u.takeTX()), u.reportSubmitted(k*.004096); end
            end
            t.verifyEqual(numel(u.History),2);
            t.verifyEqual(u.Current.Sequence,c.Fast.Sequence+2);
            t.verifyTrue(all(cellfun(@(x)x.Decoded.Valid,u.History)));
        end
        function groupedOwners(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3,GroupedData=true);
            t.verifyEqual(c.Fast.DecodersPerUE,2);
            t.verifyEqual(c.RSMA.GroupPeriod,3);
            t.verifyError(@()sdr.ofdm.rsmaFDMARadioConfig(GroupedData=true),'sdr:ofdm:PipelineConfig');
            bad=c; bad.Fast.AsyncUEData=false;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(bad),'sdr:ofdm:PipelineConfig');
            o=sdr.ofdm.rsmaLiveModel(c,10);
            rows=[o.BS.CycleLog{:}]; active=vertcat(rows.MCS)>=0;
            t.verifyEqual(vertcat(rows.NextCSIReceived),repmat(mod((0:9)',3)==0,1,2));
            t.verifyEqual([rows(2:6).CSISourceSequence],repmat(c.Fast.Sequence,1,5));
            t.verifyTrue(all(isnan(rows(1).ZFLeakageFraction)));
            t.verifyEqual(vertcat(rows(2:6).ZFLeakageFraction), ...
                repmat(c.RSMA.Goodput.ZFLeakageFraction,5,1));
            t.verifyGreaterThan(vertcat(rows(2:end).PredictedMUIPower),0);
            t.verifyTrue(all(active(2:end,:),'all'));
            t.verifyEqual(o.metrics.CSI,[4 4]);
            t.verifyEqual(o.metrics.Status,[9 9]);
            t.verifyEqual(o.metrics.Unknown,[1 1 1]);
            sizes=cellfun(@(x)x.Design.UserBits,o.BS.History(1:9),'UniformOutput',false);
            t.verifyEqual(o.metrics.UserBits,sum(vertcat(sizes{:}),1));
            c.RSMA.CorruptDATA(2)=true;
            b=sdr.ofdm.rsmaLiveModel(c,7);
            t.verifyEqual(b.metrics.Status,[6 6]);
            t.verifyEqual(b.metrics.UserBits(2),0);
            t.verifyGreaterThan(b.metrics.UserBits(1),0);
        end
        function groupedFDMA(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            c.RSMA.Sequence=c.Fast.Sequence+40;
            csi=struct('H',ones(numel(c.ActiveCarriers),2),'Noise',1e-4);
            legacy=sdr.ofdm.rsmaFDMAEncode(c,1,csi,[]);
            window=zeros(16,2);
            window([1 2 3 16],:)=[2 2;1 1;2 0;0 2];
            for period=[3 4]
                g=c; g.RSMA.GroupPeriod=period;
                bits=sdr.ofdm.rsmaFDMAEncode(g,1,csi,window);
                t.verifyNumElements(bits,647);
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,c,1));
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(legacy,g,1));
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,g,2));
                other=g; other.RSMA.GroupPeriod=7-period;
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,other,1));
                other=g; other.RSMA.SessionToken(1)=bitxor(other.RSMA.SessionToken(1),uint32(1));
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,other,1));
                other=g; other.RSMA.Sequence=g.RSMA.Sequence+2;
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,other,1));
                corrupt=bits; corrupt(235)=~corrupt(235);
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(corrupt,g,1));
                corrupt(234:235)=true; corrupt(end-15:end)=sdr.ofdm.crc16(corrupt(1:end-16));
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(corrupt,g,1));
                decoded=sdr.ofdm.rsmaFDMADecode(bits,g,1);
                t.verifyEqual(decoded.Window,window);
                link=sdr.ofdm.rsmaFDMALink(c);
                wave=sdr.ofdm.rsmaFDMAWave(g,1,csi,window,link);
                g.Fast.FeedbackEvery=period;
                r=sdr.ofdm.rsmaSpeedULFrame(g,link,g.RSMA.Sequence,{wave,[]});
                t.verifyEqual(r{1}.Window,window); t.verifyEmpty(r{2});
                g.Mode="pluto";
                t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,g,1));
                t.verifyError(@()sdr.ofdm.rsmaFDMAEncode(g,1,csi,window),'sdr:ofdm:SpeedMode');
            end
        end
        function groupedCreditOnce(t)
            seq=(100:2:120)'; n=numel(seq);
            mcs=repmat([12 16 16],n,1); bits=[(1:n)' 2*(1:n)'];
            mcs(1,:)=[0 -1 -1];
            reports=cell(n,2); ticks=nan(n,1); ticks([4 7 10])=[5 12 11];
            for k=[4 7 10]
                w=zeros(16,2); w(k-1,:)=[2 0]; w(k-2,:)=[2 1];
                if k>4, w(k-3,:)=[2 2]; end
                reports{k,1}=struct('Sequence',seq(k),'Window',w);
            end
            reports{10,2}=reports{10,1}; % UE2 lost both earlier reports.
            timely=false(n,1); timely(10)=true;
            d=sdr.ofdm.rsmaSpeedDelivery(seq,bits,mcs,reports,ticks,timely,0);
            t.verifyEqual(d.UserBits,[4 8]); t.verifyEqual(d.TimelyBits,[4 8]);
            t.verifyEqual(d.Repeats,[5 0]);
            t.verifyEqual(d.FirstReport(3,:),[10 10]);
            t.verifyFalse(any(d.Credited(2,:)));
            reports{7,1}.Window(4,:)=[2 1];
            t.verifyError(@()sdr.ofdm.rsmaSpeedDelivery(seq,bits,mcs,reports,ticks,timely,0), ...
                'sdr:ofdm:SpeedConflict');
        end
        function groupedFreshness(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            src=[0;300]; hz=1000;
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(1,2,false,400,src,hz,c),1);
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(1,2,true,400,src,hz,c),2);
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(1,1,true,400,src,hz,c),1);
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(1,2,false,480,src,hz,c),2);
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(1,1,false,480,src,hz,c),0);
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(0,0,false,10,src,hz,c),0);
        end
        function groupedMissingBand(t)
            % Drop the second band of report 4. Report 7 must recover its ACKs.
            t.assumeTrue(ispc);
            tmp=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            root=string(tmp.Folder); folders=fullfile(root,["ue1" "ue2"]);
            cfg=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            cfg.Fast.SpeedBench=true; cfg.Fast.SpeedConcurrentUL=true; cfg.Fast.FeedbackEvery=3;
            link=sdr.ofdm.rsmaFDMALink(cfg);
            model=sdr.ofdm.rsmaLiveModel(cfg,4);
            ref=model.BS.History{end}.Design;
            cfg.RSMA.MCS=ref.MCS;
            [w,tx]=sdr.ofdm.rsmaDataTransmit(cfg,ref.Weights);
            ulRing=struct('BlockSamples',8192,'SampleRateHz',cfg.SampleRateHz, ...
                'TxChannels',1,'TxCapacity',4,'IPCSessionID',42);
            planRing=ulRing; planRing.BlockSamples=numel(ref.Weights)+4;
            plans=sdr.ofdm.NativeIQMailbox(fullfile(root,'plans.bin'),planRing,"tx", ...
                Create=true,Role="consumer",FastMapping=true);
            warm=0; n=7; seq=cfg.Fast.Sequence+2*(0:n-1)';
            save(fullfile(root,'job.mat'),'cfg','warm','n','folders','ulRing','planRing');
            for u=1:2
                y=sdr.ofdm.rsmaSpeedChannel(w,cfg,u,seq(1));
                d=sdr.ofdm.rsmaDataReceive(y(1:4096),cfg,u,seq(1),[],true);
                mkdir(folders(u));
                ring=sdr.ofdm.NativeIQMailbox(fullfile(folders(u),'ul.bin'),ulRing,"tx", ...
                    Create=true,FastMapping=true);
                indices=1:3:n;
                if u==2, indices(2)=[]; end
                for k=indices
                    frame=cfg; frame.RSMA.GroupPeriod=3; frame.RSMA.Sequence=seq(k);
                    window=zeros(16,2); window(1:k-1,:)=2;
                    burst=sdr.ofdm.rsmaFDMAWave(frame,u,d.PhysicalCSI,window,link);
                    t.assertTrue(ring.writeBlock(burst,k,k,false));
                end
                ring.close();
                sdr.ofdm.viewerMailbox("write",fullfile(folders(u),'sent.mat'),numel(indices));
            end
            sdr.ofdm.rsmaSpeedUL(root);
            o=load(fullfile(root,'received.mat'));
            t.verifyEqual(find(~cellfun(@isempty,o.designs)),[1;7]);
            [~,first]=plans.read(); [~,next]=plans.read();
            t.verifyEqual([first.Index next.Index],[1 7]);
            t.verifyTrue(all(o.designs{1}.MCS>=0));
            t.verifyEqual(sdr.ofdm.rsmaSpeedSelect(first.Index,first.Index,true,225,0,1000,cfg),1);
            bits=repmat(tx.UsefulBits(1)/2+tx.UsefulBits(2:3),n,1);
            a=sdr.ofdm.rsmaSpeedDelivery(seq,bits,repmat(tx.MCS,n,1),o.reports,o.ticks(:,2),true(n,1),warm);
            t.verifyEqual(a.FirstReport(1:3,:),repmat([4 7],3,1));
            t.verifyEqual(a.UserBits,6*bits(1,:));
            t.verifyEqual(a.Repeats,[3 0]);
            plans.close();
        end
        function speedRejectsHardware(t)
            t.verifyError(@()ofdmRSMAHighSpeedBench(struct('Mode',"pluto")),'sdr:ofdm:SpeedMode');
        end
        function speedSparseUL(t)
            t.assumeTrue(ispc);
            tmp=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            root=string(tmp.Folder);
            folders=fullfile(root,["ue1" "ue2"]);
            cfg=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            cfg.Fast.SpeedBench=true; cfg.Fast.SpeedConcurrentUL=true;
            link=sdr.ofdm.rsmaFDMALink(cfg);
            ulRing=struct('BlockSamples',8192,'SampleRateHz',cfg.SampleRateHz, ...
                'TxChannels',1,'TxCapacity',4,'IPCSessionID',42);
            warm=1; n=6;
            save(fullfile(root,'job.mat'),'cfg','warm','n','folders','ulRing');
            present=logical([1 1;1 0;0 1;0 0;1 1;0 1]);
            csi=struct('H',ones(numel(cfg.ActiveCarriers),2),'Noise',1e-4);
            for u=1:2
                mkdir(folders(u));
                ring=sdr.ofdm.NativeIQMailbox(fullfile(folders(u),'ul.bin'),ulRing,"tx", ...
                    Create=true,FastMapping=true);
                for k=find(present(:,u)).'
                    cfg.RSMA.Sequence=cfg.Fast.Sequence+2*(k-1);
                    prev=[];
                    if k==6
                        prev=struct('Sequence',cfg.RSMA.Sequence-2,'State',[2 1],'EVM',[.1 .2]);
                    end
                    burst=sdr.ofdm.rsmaFDMAWave(cfg,u,csi,prev,link);
                    t.assertTrue(ring.writeBlock(burst,k,k,false));
                end
                ring.close();
                sdr.ofdm.viewerMailbox("write",fullfile(folders(u),'sent.mat'),nnz(present(:,u)));
            end
            sdr.ofdm.rsmaSpeedUL(root);
            o=load(fullfile(root,'received.mat'));
            t.verifyEqual(~cellfun(@isempty,o.reports),present);
            t.verifyEqual(o.reports{6,2}.State,[2 1]);
            t.verifyEqual(o.reports{6,2}.StatusSequence,cfg.Fast.Sequence+8);
            t.verifyTrue(isnan(o.reports{5,2}.StatusSequence));
            t.verifyEqual([o.stats.Depth],[0 0]);
        end
        function longDataLossAndReordering(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            ue={sdr.ofdm.RSMAEngine(c,1),sdr.ofdm.RSMAEngine(c,2)};
            for u=1:2, ue{u}.begin(0); end
            bursts=cell(1,5); sizes=zeros(5,2);
            for k=1:5
                now=(k-1)*.08; seq=c.Fast.Sequence+2*(k-1);
                bs.poll(now); w=bs.takeTX(); t.assertNotEmpty(w);
                if k>1, t.assertTrue(all(bs.Current.Active)); end
                if k>=4, t.verifyEqual(bs.Current.CSISourceSequence,c.Fast.Sequence+2); end
                bits=bs.Current.UsefulBits;
                sizes(k,:)=bits(1)/2+bits(2:3);
                bs.recordAge(now+c.Fast.TXLeadSeconds);
                bs.observePermits([seq seq],[seq seq]-2);
                bursts{k}=complex(zeros(16384,2));
                for u=1:2
                    y=sdr.ofdm.rsmaSpeedChannel(w,c,u,seq);
                    ue{u}.push([y;zeros(c.RSMA.DelaySamples(u),1)],now+.01);
                    tx=ue{u}.takeTX(); t.assertNotEmpty(tx);
                    ue{u}.reportSubmitted(now+.012);
                    if k==3 && u==2, continue; end
                    ix=4096+37*u+(1:8192);
                    bursts{k}(ix,:)=bursts{k}(ix,:)+tx*[1 .6j];
                end
                if k==4, continue; end
                order=k;
                if k==5, order=[5 4 4]; end
                for j=order
                    for block=0:3
                        bs.push(bursts{j}(4096*block+(1:4096),:),now+.04);
                    end
                end
            end
            bs.poll(.405);
            t.verifyEqual(bs.Current.CSISourceSequence,c.Fast.Sequence+8);
            t.verifyTrue(all(bs.Current.Active));
            t.verifyEqual(bs.Totals.CSI,[5 4]);
            t.verifyEqual(bs.Totals.Status,[4 3]);
            t.verifyEqual(bs.Totals.LostStatus,[0 1]);
            % Report 3 carried status 2. DATA 5 has no status yet.
            t.verifyEqual(bs.Totals.UserBits,sum(sizes(1:4,:),1)-[0 sizes(2,2)]);
        end
        function longData(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            t.verifyEqual(sdr.ofdm.rsmaFrameLayout(c).WireVersion,9);
            owners=sdr.ofdm.muFastOwnerProfiles(c);
            t.verifyEqual(owners(1).Native.TxCapacity,6); % BS first
            o=sdr.ofdm.rsmaLiveModel(c,6);
            t.verifyEqual(o.metrics.CSI,[6 6]);
            t.verifyEqual(o.metrics.Status,[5 5]);
            t.verifyEqual(o.metrics.NACK,[0 0 0]);
            x=o.BS.History{end};
            t.verifyEqual(x.UsefulBits,x.Design.UsefulBits);
            t.verifyGreaterThan(sum(x.UsefulBits),75000);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            w=bs.takeTX(); t.verifySize(w,[24576 2]);
            short=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            short.RSMA.SessionToken=c.RSMA.SessionToken;
            short.Fast.Sequence=c.Fast.Sequence;
            t.verifyFalse(sdr.ofdm.rsmaDataReceive(w(:,1),short,1,c.Fast.Sequence).HeaderValid);
            ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
            y=[zeros(3900,1);w(:,1);zeros(196,1)];
            for k=1:7
                ue.push(y((k-1)*4096+(1:4096)),k*.004096);
                if k==2
                    t.verifySize(ue.takeTX(),[8192 1]);
                    ue.reportSubmitted(.009);
                end
            end
            s=ue.liveSnapshot(.03);
            t.verifyTrue(s.History{1}.Decoded.CommonCRCValid);
            folder=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            view=sdr.ofdm.RSMAUELiveView(folder.Folder,1,true,256);
            writer=sdr.ofdm.RSMAUELiveView(folder.Folder,1,false,256);
            d=s.History{1}.Decoded;
            lean=sdr.ofdm.RSMAUEDecoder.compact(d,1,false);
            t.verifyFalse(isfield(lean.SIC,'CommonEqualized'));
            visible=sdr.ofdm.RSMAUEDecoder.compact(d,1,true);
            t.verifyEqual(sdr.ofdm.rsmaStatus(lean,1),sdr.ofdm.rsmaStatus(visible,1));
            t.verifyEqual(sdr.ofdm.rsmaFDMASnapshot(visible,1,1,d.Sequence), ...
                sdr.ofdm.rsmaFDMASnapshot(d,1,1,d.Sequence));
            s.History{1}.Decoded=visible;
            writer.publish(s); restored=view.read(0);
            t.verifyEqual(restored.History{1}.IQ,s.History{1}.IQ);
            sic=s.History{1}.Decoded.SIC;
            t.verifyEqual(restored.History{1}.Display.Points, ...
                {sic.CommonEqualized,[],sic.PrivateEqualized});
        end
        function asyncUEOrder(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            plain=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256,AsyncUEData=false);
            t.verifyFalse(plain.Fast.AsyncUEData);
            t.verifyEqual(c.RSMA.Goodput,plain.RSMA.Goodput);
            model=sdr.ofdm.rsmaLiveModel(c,3);
            frames=model.UEs{1}.History;
            result=[]; held=true;
            slot=struct('ready',@()1,'submit',@submit,'take',@take);
            ue=sdr.ofdm.RSMAEngine(c,1); ue.attachDecoder(slot); ue.begin(0);
            ref=sdr.ofdm.RSMAEngine(c,1); ref.begin(0);
            for j=1:3
                iq=frames{j}.IQ;
                for block=1:6
                    ref.push(iq(4096*(block-1)+(1:4096)),.1*j);
                    ue.stageRX(iq(4096*(block-1)+(1:4096)));
                end
                t.verifyFalse(ue.hasPendingTX());
                ue.poll(.1*j);
                if j>1
                    t.verifyFalse(ue.hasPendingTX());
                    t.verifyEqual(ue.Buffer,iq);
                    t.verifyEqual(ue.Current.Sequence,frames{j-1}.Sequence);
                    held=false; ue.poll(.1*j); held=true;
                end
                wave=ue.takeTX(); t.verifyNotEmpty(wave);
                t.verifyEqual(wave,ref.takeTX());
                ue.reportSubmitted(.1*j); ref.reportSubmitted(.1*j);
                ue.poll(.1*j);
            end
            held=false; ue.finishDecoder(.4);
            v=ue.snapshot(); t.verifyEqual(v.UEPipeline.ReadsWhilePending,12);
            t.verifyEqual(v.UEPipeline.Remaining,0);
            t.verifyEqual(v.UEPipeline.Completed,3);
            for j=1:3
                t.verifyEqual(v.History{j}.IQ,frames{j}.IQ);
                t.verifyEqual(v.History{j}.Decoded,ref.History{j}.Decoded);
            end
            function submit(iq,seq,rx)
                t.verifySize(iq,[256*80 1]);
                result=struct('Sequence',seq,'Data',sdr.ofdm.rsmaDataPayload(iq,c,1,seq,sdr.ofdm.rsmaFrameLayout(c),rx));
            end
            function r=take()
                r=[];
                if ~held, r=result; result=[]; end
            end
        end
        function asyncUEOverflow(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            slot=struct('ready',@()1,'submit',@(~,~,~)0,'take',@()[]);
            ue=sdr.ofdm.RSMAEngine(c,1); ue.attachDecoder(slot); ue.begin(0);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            ue.push(w(:,1),.01); ue.takeTX(); ue.reportSubmitted(.012);
            for k=1:64, ue.stageRX(zeros(4096,1)); end
            t.verifyEqual(ue.snapshot().UEPipeline.Remaining,64);
            t.verifyFalse(ue.canStageRX());
            [count,~]=sdr.ofdm.muFastServiceRX(8,@()error('Unexpected native read'), ...
                @(~,~)0,@()ue.canStageRX(),@()false);
            t.verifyEqual(count,0);
            t.verifyError(@()ue.stageRX(zeros(4096,1)),'sdr:ofdm:UEDataOverflow');
            t.verifyEqual(ue.snapshot().UEPipeline.Consumed,1);
        end
        function staleUECompletion(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            slot=struct('ready',@()1,'submit',@(~,~,~)0, ...
                'take',@()struct('Sequence',c.Fast.Sequence+2));
            ue=sdr.ofdm.RSMAEngine(c,1); ue.attachDecoder(slot); ue.begin(0);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            ue.push(w(:,1),.01); ue.takeTX(); ue.reportSubmitted(.012);
            t.verifyError(@()ue.poll(.02),'sdr:ofdm:UEData');
            t.verifyEmpty(ue.History);
            t.verifyFalse(ue.hasPendingTX());
        end
        function ue1LDPCProfile(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            c.Fast.ProfileUE1LDPC=true;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:RSMAQPC');
            c.Fast.ProfileRSMAQPC=true;
            sdr.ofdm.rsmaLiveValidate(c);
            o=sdr.ofdm.rsmaLiveModel(c,5);
            q=o.UEs{1}.QPC; labels=strtrim(string(q.Names));
            names=labels(q.Events(:,6));
            first=q.Events(names=="LDPCBegin",:);
            last=q.Events(names=="LDPCEnd",:);
            t.verifyEqual(first(:,2:4),last(:,2:4));
            t.verifyTrue(all(first(:,1)<=last(:,1)));
            t.verifyTrue(all(ismember([1 2],first(:,4))));
            t.verifyEqual(q.Dropped,0);
            t.verifyFalse(any(strcmp(cellstr(o.UEs{2}.QPC.Names),'LDPCBegin')));
            c.Fast.ProfileUE1LDPC=false;
            plain=sdr.ofdm.rsmaLiveModel(c,5);
            t.verifyEqual(plain.metrics,o.metrics);
            t.verifyFalse(any(strcmp(cellstr(plain.UEs{1}.QPC.Names),'LDPCBegin')));
        end
        function postULTiming(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            c.Fast.ProfileRSMAQPC=true;
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            for n=[4096 size(w,1)]
                ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
                ue.push(w(1:n,1),.01); ue.takeTX(); ue.reportSubmitted(.012);
                if n<size(w,1), ue.push(w(n+1:end,1),.03); end
                q=ue.QPC.snapshot(); labels=strtrim(string(q.Names));
                names=labels(q.Events(:,6));
                keep=ismember(names,["PostULBegin","PostULEnd","DataRX","CommonEnd","Decoded"]);
                expected=["PostULBegin";"DataRX";"CommonEnd";"Decoded";"PostULEnd"];
                if n==4096, expected=expected([1 5 2 3 4]); end
                t.verifyEqual(names(keep),expected);
                t.verifyEqual(q.Events(keep,2),repmat(c.Fast.Sequence,5,1));
                t.verifyTrue(all(diff(q.Events(keep,1))>=0));
                t.verifyEqual(q.Dropped,0);
                t.verifyTrue(ue.History{1}.Decoded.CommonCRCValid);
            end
        end
        function clippedPreamble(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3,DataSymbols=256);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            w=bs.takeTX();
            ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
            % The header and physical LTF survive a missing first STF sample.
            clipped=w(2:4097,1);
            d=sdr.ofdm.rsmaDataReceive(clipped,c,1,c.Fast.Sequence,[],true);
            t.assertTrue(d.HeaderValid);
            t.assertNotEmpty(d.PhysicalCSI);
            t.assertEqual(d.StartSample,0);
            ue.push(clipped,.004096);
            t.verifyFalse(ue.hasPendingTX());
            t.verifyEmpty(ue.Current);
            t.verifyEqual(ue.ProtocolEpoch,0);
            ue.push(zeros(4096,1),.008192);
            ue.push(w(1:4096,1),.012288);
            t.verifySize(ue.takeTX(),[8192 1]);
            ue.reportSubmitted(.013);
            for k=2:6
                ue.push(w((k-1)*4096+(1:4096),1),(k+2)*.004096);
            end
            t.assertNumElements(ue.History,1);
            t.verifyTrue(ue.History{1}.Decoded.CommonCRCValid);
        end
        function shortRXRequiresPipeline(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            c.Fast.ShortPipelineRX=true;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:PipelineConfig');
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            t.verifyFalse(isfield(c.Fast,'ShortPipelineRX'));
            c.Fast.ShortPipelineRX=true;
            sdr.ofdm.rsmaLiveValidate(c);
        end
        function sharedFilter(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            l=sdr.ofdm.rsmaFDMALink(c); stream=RandStream('mt19937ar','Seed',44);
            r=complex(randn(stream,20480,2),randn(stream,20480,2));
            direct=[]; fast=[]; i=0;
            for n=[8192 4096 8192]
                x=r(i+(1:n),:); i=i+n;
                [~,~,~,~,direct]=sdr.ofdm.rsmaFDMAReceive(x,c,l.Control,l.CentersHz,l.Filter,direct);
                p=c; p.RSMA.PendingULSequences={[],[]};
                [~,~,~,~,fast]=sdr.ofdm.rsmaFDMAReceive(x,p,l.Control,l.CentersHz,l.Filter,fast);
                for u=1:2
                    t.verifyEqual(fast.History{u},direct.History{u},'AbsTol',1e-10);
                end
            end
        end
        function nativeQueuePriority(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            c.Fast.ProfileRSMAQPC=true;
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            w=bs.takeTX(); bs.recordAge(c.Fast.TXLeadSeconds);
            bs.observePermits(repmat(c.Fast.Sequence,1,2),[NaN NaN],4);
            rx=complex(zeros(16384,2));
            for u=1:2
                ue=sdr.ofdm.RSMAEngine(c,u); ue.begin(0); ue.push(w(:,1),.01);
                ix=4096+37*u+(1:8192);
                rx(ix,:)=rx(ix,:)+ue.takeTX()*[1 .6j];
            end
            for j=1:8
                bs.push(rx(mod(j-1,4)*4096+(1:4096),:),.08+j*.004,struct('Index',j));
                if j==4, t.verifyEqual(bs.Totals.CSI,[0 0]); end
                t.verifyFalse(bs.hasPendingTX());
            end
            bs.poll(.12); t.verifyTrue(bs.hasPendingTX());
            t.verifyEqual(bs.Totals.CSI,[1 1]);
            profile=bs.QPC.snapshot();
            labels=strtrim(string(profile.Names));
            events=profile.Events;
            t.verifyEqual(events(labels(events(:,6))=="Cycle",2),c.Fast.Sequence+[0;2]);
            valid=events(labels(events(:,6))=="ReportValid",2:3);
            t.verifyEqual(sortrows(valid),[c.Fast.Sequence 1;c.Fast.Sequence 2]);
            t.verifyEqual(profile.Dropped,0);
            limit=bs.SentAt+c.MU.MaxCSIAgeSeconds-c.Fast.TXLeadSeconds;
            t.verifyFalse(bs.expiresAtEnqueue(limit-.005));
            t.verifyTrue(bs.expiresAtEnqueue(limit-.001));
            bs.takeTX();
            bs.discardStaleDATA(limit-.001);
            t.verifyTrue(bs.Current.Bootstrap);
            t.verifyTrue(bs.hasPendingTX());
        end
        function radioPathIQ(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            o=sdr.ofdm.rsmaLiveModel(c,8);
            t.verifyEqual(o.metrics.CSI,[8 8]);
            t.verifyEqual(o.metrics.Status,[7 7]);
            t.verifyEqual(o.metrics.Cycles,8);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            bs.takeTX(); bs.recordAge(c.Fast.TXLeadSeconds);
            bs.observePermits([c.Fast.Sequence c.Fast.Sequence],[NaN NaN]);
            bs.poll(.08); bs.takeTX(); bs.recordAge(.08+c.Fast.TXLeadSeconds);
            bs.poll(.6); t.verifyFalse(bs.hasPendingTX());
            bs.observePermits([c.Fast.Sequence c.Fast.Sequence],[c.Fast.Sequence c.Fast.Sequence]);
            bs.poll(.61); t.verifyTrue(bs.hasPendingTX());
        end
        function overlapAndTimeout(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(PipelineDepth=3);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0);
            ue={sdr.ofdm.RSMAEngine(c,1),sdr.ofdm.RSMAEngine(c,2)};
            first=c.Fast.Sequence;
            for u=1:2, ue{u}.begin(0); end
            for k=1:3
                now=(k-1)*.076;
                if k==3
                    bs.poll(now); t.verifyFalse(bs.hasPendingTX());
                    bs.observePermits([first+2 first+2],[first first]);
                end
                bs.poll(now); w=bs.takeTX(); t.assertNotEmpty(w);
                bs.recordAge(now+c.Fast.TXLeadSeconds);
                bursts{k}=complex(zeros(16384,2));
                for u=1:2
                    ue{u}.push(w(:,1),now+.01);
                    tx=ue{u}.takeTX(); t.assertNotEmpty(tx);
                    ue{u}.reportSubmitted(now+.012);
                    ix=4096+37*u+(1:8192);
                    bursts{k}(ix,:)=bursts{k}(ix,:)+tx*[1 .6j];
                end
                if k==1, bs.observePermits([first first],[NaN NaN]); end
                if k==3, bs.observePermits([first+4 first+4],[first+2 first+2]); end
            end
            bs.poll(.23); t.verifyFalse(bs.hasPendingTX());
            % Slot 1 is lost. Receive 3 then 2, followed by a duplicate.
            for k=[3 2 2]
                for j=0:3, bs.push(bursts{k}(4096*j+(1:4096),:),.24); end
            end
            bs.poll(.245);
            rows=[bs.CycleLog{:}];
            t.verifyEqual([rows.Sequence],first+[0 2 4]);
            t.verifyEqual([rows.Superseded],[true false false]);
            t.verifyEqual(bs.Totals.LostCSI,[1 1]);
            t.verifyEqual([rows.PipelineOccupancy],[1 2 3]);
            t.verifyEqual(vertcat(rows.NextCSIReceived),logical([0 0;1 1;1 1]));
            t.verifyEqual(bs.Totals.CSI,[2 2]);
            t.verifyEqual(bs.Totals.Status,[2 2]);
            t.verifyEqual(bs.Current.CSISourceSequence,first+4);
        end
        function delayedIQ(t)
            x=t.trace(); x.Received(2,2)=false;
            r=sdr.ofdm.rsmaPipelineTiming(x,4,55,Inf);
            c=sdr.ofdm.rsmaFDMARadioConfig();
            c.Fast.CIR8LDPC=true;
            o=ofdmRSMAFDMABench(c,Cycles=8,Pipeline=r,DropUL=~x.Received);
            t.verifyEqual(o.CSIReceived,x.Received);
            t.verifyEqual(o.SourceSequence-o.Sequence,r.SourceSequence-r.Sequence);
            t.verifyEqual(o.Bootstrap,isnan(r.SourceSequence));
            t.verifyEqual(o.StatusSequence(2:end,1),o.Sequence(1:end-1));
            t.verifyTrue(isnan(o.StatusSequence(2,2)));
            t.verifyEqual(o.StatusSequence(3:end,2),o.Sequence(2:end-1));
            r.SourceSequence(2)=r.Sequence(1);
            t.verifyError(@()ofdmRSMAFDMABench(c,Cycles=8,Pipeline=r),'sdr:ofdm:PipelineSource');
        end
        function sequentialAndOverlap(t)
            x=t.trace();
            a=sdr.ofdm.rsmaPipelineTiming(x,1,55,Inf);
            b=sdr.ofdm.rsmaPipelineTiming(x,3,55,Inf);
            t.verifyEqual(diff(a.StartMs),125*ones(7,1));
            t.verifyEqual(diff(b.StartMs),55*ones(7,1));
            t.verifyEqual(b.SourceSequence(4:end),x.Sequence(1:5));
            t.verifyEqual(max(b.InFlight),3);
            t.verifyEqual(b.AgeMs(4:end),215*ones(5,1));
        end
        function reorderedMissingAndExpired(t)
            x=t.trace(); x.ResponseMs(1)=190; x.Received(3,2)=false;
            x.MaxAgeMs=230;
            r=sdr.ofdm.rsmaPipelineTiming(x,5,55,Inf);
            t.verifyEqual(r.SourceSequence(5),x.Sequence(2));
            t.verifyTrue(isnan(r.SourceSequence(6)));
            t.verifyEqual(r.FinishMs(3)-r.StartMs(3),450);
            t.verifyFalse(any(r.SourceSequence==x.Sequence(3)));
            t.verifyLessThanOrEqual(max(r.InFlight),5);
        end
        function permitBackpressure(t)
            x=t.trace(); x.SeenMs(:,1)=95; x.DrainMs(:,1)=70;
            for cap=[Inf 5 0]
                r=sdr.ofdm.rsmaPipelineTiming(x,2,55,cap);
                t.verifyTrue(all(r.StartMs(3:end)>=max(r.ReleaseMs(1:end-2,:),[],2)));
                t.verifyTrue(all(r.ReleaseMs-r.GrantMs>=x.DrainMs,'all'));
                t.verifyTrue(all(r.GrantMs(2:end,:)>=r.ReleaseMs(1:end-1,:),'all'));
                t.verifyGreaterThan(r.WaitMs(2,1),0);
                t.verifyEqual(r.WaitMs(:,2),zeros(8,1));
                t.verifyLessThanOrEqual(max(r.InFlight),2);
            end
        end
        function rejectBadTrace(t)
            x=t.trace(); x.Sequence(3)=x.Sequence(2);
            t.verifyError(@()sdr.ofdm.rsmaPipelineTiming(x,2,55,0),'sdr:ofdm:PipelineTrace');
        end
    end
    methods (Static,Access=private)
        function x=trace()
            x=struct('Sequence',(10:2:24)','MinimumMs',53.248,'LeadMs',35, ...
                'PrepMs',15*ones(8,1),'PermitMs',60*ones(8,2), ...
                'DrainMs',45*ones(8,2),'SeenMs',50*ones(8,2), ...
                'ResponseMs',125*ones(8,1),'Received',true(8,2), ...
                'TimeoutMs',450,'MaxAgeMs',500);
        end
    end
end
