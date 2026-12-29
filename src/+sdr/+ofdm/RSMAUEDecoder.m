classdef RSMAUEDecoder < handle
    %RSMAUEDECODER Single outstanding DATA per UE. Only the owner touches radio I/O.
    % Request and reply each have one writer. Publish the aligned counter last.
    properties (Access=private)
        Map
        Timer
        Ticket=0
        Wake=[]
        DisplayUL=false
        Sequence
        User
        Token
        Layout
    end
    properties (Constant,Access=private)
        MaxBytes=4*1024^2
    end
    methods
        function o=RSMAUEDecoder(directory,c,u,create)
            o.User=u; o.Token=c.Fast.SessionToken;
            if isfield(c.Fast,'ContinuousUE') && ~create
                name=regexprep(char(directory),'[^a-zA-Z0-9]','_');
                o.Wake=System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,name);
            end
            link=sdr.ofdm.rsmaFDMALink(c);
            o.Layout=link.Layout;
            n=link.DataSamples;
            path=fullfile(directory,'ue-data.bin');
            if create
                assert(~isfile(path),'sdr:ofdm:UEData','Decoder slot exists.');
                fid=fopen(path,'w'); assert(fid>=0);
                guard=onCleanup(@()fclose(fid));
                bytes=8*(7+2*n)+o.MaxBytes;
                assert(fwrite(fid,zeros(bytes,1,'uint8'),'uint8')==bytes);
                clear guard
            end
            o.Map=memmapfile(char(path),'Format',{'double',[1 1],'Ready'; ...
                'double',[1 1],'Request';'double',[1 1],'Reply';'double',[1 1],'Stop'; ...
                'double',[1 1],'Sequence';'double',[1 1],'Length';'double',[1 1],'Failed'; ...
                'double',[n 2],'IQ';'uint8',[o.MaxBytes 1],'Payload'},'Repeat',1,'Writable',true);
        end
        function delete(o)
            if ~isempty(o.Wake), o.Wake.Dispose(); end
        end
        function pid=ready(o)
            pid=o.Map.Data.Ready;
        end
        function prime(o,c)
            % Round-trip the worker's synthetic frame before opening the radio.
            assert(o.ready()>0 && o.Map.Data.Request==0 && o.Map.Data.Reply==0);
            v=o.Map.Data.IQ;
            iq=complex(v(:,1),v(:,2));
            % Warm the actual owner FIFO, prefix search and result collection.
            % The synthetic engine and its feedback never reach native TX.
            e=sdr.ofdm.RSMAEngine(c,o.User);
            e.attachDecoder(o); e.begin(0);
            for k=1:6
                e.stageRX(iq(4096*(k-1)+(1:4096)),struct('Index',k,'ElapsedSeconds',k*.004096));
            end
            for pass=1:8
                e.poll(.025);
                if e.snapshot().UEPipeline.Consumed==6, break; end
            end
            assert(~isempty(e.takeTX()),'sdr:ofdm:UEData','Missing warmup report.');
            e.reportSubmitted(.026); e.poll(.027); e.finishDecoder(.03);
            assert(numel(e.History)==1 && e.History{1}.Decoded.Valid && ...
                e.History{1}.Sequence==o.Sequence,'sdr:ofdm:UEData','Decoder round trip failed.');
        end
        function released=submit(o,iq,seq,rx)
            assert(o.ready()>0 && o.Map.Data.Reply==o.Ticket && isempty(o.Timer) ...
                && ~o.Map.Data.Stop,'sdr:ofdm:UEData','Decoder unavailable or busy.');
            assert(numel(iq)==o.Layout.PayloadSamples && rx.Frame.Sequence==seq && ...
                rx.User==o.User && isequal(rx.Token,o.Token), ...
                'sdr:ofdm:UEData','Payload and prefix must belong to this request.');
            % The slot is idle until Request changes. Reuse its reply area
            % for the prefix, which the worker consumes before publishing.
            o.writeMessage(rx);
            o.Map.Data.IQ(1:o.Layout.PayloadSamples,:)=[real(iq) imag(iq)];
            o.Sequence=seq; o.Ticket=o.Ticket+1;
            o.Map.Data.Sequence=seq;
            o.Timer=tic;
            % Timestamp before publication. The worker may run before submit returns.
            if nargout, released=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            o.Map.Data.Request=o.Ticket;
            if ~isempty(o.Wake), o.Wake.Set(); end
        end
        function [r,observed]=take(o)
            if nargout>1, observed=NaN; end
            r=[];
            if isempty(o.Timer), return; end
            if o.Map.Data.Reply~=o.Ticket
                assert(toc(o.Timer)<2,'sdr:ofdm:UEDataTimeout','UE decoder timed out.');
                return
            end
            % A reply may appear while take is checking the ticket.
            if nargout>1, observed=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
            r=o.readMessage();
            assert(r.Sequence==o.Sequence && r.User==o.User && isequal(r.Token,o.Token), ...
                'sdr:ofdm:UEData','Stale or foreign decoder result.');
            o.Timer=[];
        end
        function stop(o)
            o.Map.Data.Stop=1;
        end
    end
    methods (Static)
        function reply=compact(d,u,forDisplay)
            % Grouped ACK needs the same CRC and EVM with or without a viewer.
            sic=[];
            if d.HeaderValid
                v=sdr.ofdm.rsmaStatus(d,u);
                sic=struct('DDEVM',v.EVM);
            end
            reply=struct('HeaderValid',d.HeaderValid,'Sequence',d.Sequence,'Valid',d.Valid, ...
                'CommonCRCValid',d.CommonCRCValid,'PrivateCRCValid',d.PrivateCRCValid, ...
                'ActiveStreams',d.ActiveStreams,'DataLTF',d.DataLTF,'SIC',sic,'Failure',d.Failure);
            if ~forDisplay || ~d.HeaderValid, return; end
            reply.ModulationOrders=d.ModulationOrders;
            reply.CFOHz=d.CFOHz;
            reply.EffectiveChannel=d.EffectiveChannel;
            reply.PilotPhaseRadians=d.PilotPhaseRadians;
            if ~isempty(d.SIC)
                reply.SIC.CommonCancelled=d.SIC.CommonCancelled;
                reply.SIC.CommonEqualized=d.SIC.CommonEqualized;
                reply.SIC.PrivateEqualized=d.SIC.PrivateEqualized;
            else
                reply.SIC=[];
            end
        end
        function run(directory,u,parentPID)
            job=load(fullfile(directory,'decode.mat'),'cfg');
            c=job.cfg;
            compute=sdr.ofdm.muFastComputeGuard(c); %#ok<NASGU>
            o=sdr.ofdm.RSMAUEDecoder(directory,c,u,false);
            folder=c.Fast.Live.Directory;
            o.DisplayUL=~isempty(o.Wake) && strlength(folder)>0 && ...
                isfile(fullfile(folder,"live-ue"+u+".bin"));
            % Warm the complete receive path before the ready/go barrier.
            warm=c; warm.Mode="simulation"; warm.RSMA.DropUL(:)=false;
            warm.RSMA.CorruptDATA(:)=false;
            cycles=2;
            if isfield(c.Fast,'DecodersPerUE'), cycles=4; end
            model=sdr.ofdm.rsmaLiveModel(warm,cycles);
            % LDPC plans and rate recovery caches are process-local. Exercise
            % the same table as the radio owners before accepting live IQ.
            warmClock=tic;
            sdr.ofdm.rsmaWarmAdaptiveNR(warm,@()toc(warmClock),0,c.Fast.Readiness);
            x=model.UEs{u}.History{end};
            [~,~,rx]=sdr.ofdm.rsmaDataReceive(x.IQ(1:o.Layout.PrefixSamples),c,u,x.Sequence,[],true,o.Layout);
            r=o.decode(c,x.IQ(o.Layout.PrefixSamples+(1:o.Layout.PayloadSamples)),x.Sequence,rx);
            assert(r.Data.Valid && r.Data.Sequence==x.Sequence,'sdr:ofdm:UEData','Decoder warmup failed.');
            o.Map.Data.IQ=[real(x.IQ) imag(x.IQ)];
            o.Map.Data.Sequence=x.Sequence;
            o.publish(r,0);
            o.Map.Data.Ready=feature('getpid');
            profile=c.Mode=="simulation" && isfield(c.Fast,'SpeedBench') && c.Fast.SpeedBench;
            if profile, timing=zeros(c.Fast.MaxCycles,6); end
            clock=tic; check=-Inf;
            while toc(clock)<c.Fast.MaxSeconds+300 && ~o.Map.Data.Stop
                if toc(clock)-check>.25
                    if isfile(fullfile(directory,'decode-stop')), return; end
                    parent=System.Diagnostics.Process.GetProcessById(parentPID);
                    alive=~parent.HasExited; parent.Dispose();
                    if ~alive, return; end
                    check=toc(clock);
                end
                ticket=o.Map.Data.Request;
                if ticket==o.Ticket
                    if ~isempty(o.Wake)
                        o.Wake.WaitOne(int32(100));
                    elseif ticket==0 && isfield(c.Fast,'IndependentBS')
                        System.Threading.Thread.Sleep(int32(12));
                    else
                        pause(.001);
                    end
                    continue
                end
                try
                    assert(ticket==o.Ticket+1,'sdr:ofdm:UEData','Request order lost.');
                    if profile, t0=double(System.Diagnostics.Stopwatch.GetTimestamp()); end
                    rx=o.readMessage();
                    v=o.Map.Data.IQ(1:o.Layout.PayloadSamples,:);
                    r=o.decode(c,complex(v(:,1),v(:,2)),o.Map.Data.Sequence,rx);
                    if profile
                        if c.Fast.SpeedCompact
                            % Offline A/B only. Keep the same CRC and identity decisions.
                            d=r.Data;
                            r.Data=struct('Valid',d.Valid,'HeaderValid',d.HeaderValid, ...
                                'Sequence',d.Sequence,'Status',sdr.ofdm.rsmaStatus(d,u));
                        end
                        t1=double(System.Diagnostics.Stopwatch.GetTimestamp());
                        [encoded,published,bytes]=o.publish(r,ticket);
                        timing(ticket,:)=[r.Sequence t0 t1 encoded published bytes];
                    else
                        o.publish(r,ticket);
                    end
                    o.Ticket=ticket;
                catch ex
                    msg=unicode2native(getReport(ex,'extended','hyperlinks','off'),'UTF-8');
                    o.Map.Data.Payload(1:numel(msg))=msg(:);
                    o.Map.Data.Length=numel(msg); o.Map.Data.Failed=1;
                    o.Map.Data.Reply=ticket; return
                end
            end
            if profile, save(fullfile(directory,'timing.mat'),'timing'); end
        end
    end
    methods (Access=private)
        function r=readMessage(o)
            len=o.Map.Data.Length;
            assert(len>0 && len<=o.MaxBytes && len==fix(len),'sdr:ofdm:UEData','Invalid message size.');
            % Private, session-local same-release MATLAB IPC. Never read external files.
            bytes=o.Map.Data.Payload(1:len);
            if o.Map.Data.Failed
                error('sdr:ofdm:UEDataWorker','%s',native2unicode(bytes.','UTF-8'));
            end
            r=getArrayFromByteStream(bytes.');
        end
        function r=decode(o,c,iq,seq,rx)
            trace=[]; stamps=[];
            if isfield(c.Fast,'ProfileRSMAQPC') && c.Fast.ProfileRSMAQPC
                small=c; small.Fast.MaxCycles=1; small.Fast.MaxSeconds=1;
                trace=sdr.ofdm.RSMAQPC(small,o.User,o.User==1 && ...
                    isfield(c.Fast,'ProfileUE1LDPC') && c.Fast.ProfileUE1LDPC);
            end
            timer=tic;
            d=sdr.ofdm.rsmaDataPayload(iq,c,o.User,seq,o.Layout,rx,trace);
            elapsed=toc(timer);
            if ~isempty(o.Wake)
                display=o.DisplayUL && mod(seq-c.Fast.Sequence,2*c.RSMA.GroupPeriod)==0;
                d=sdr.ofdm.RSMAUEDecoder.compact(d,o.User,display);
            end
            if ~isempty(trace)
                trace.mark('Decoded',seq,o.User,0,double(d.Valid));
                stamps=trace.snapshot();
            end
            r=struct('Sequence',seq,'User',o.User,'Token',o.Token,'Data',d,'Trace',stamps);
            if ~isempty(o.Wake), r.DecodeSeconds=elapsed; end
        end
        function [encoded,count]=writeMessage(o,r)
            bytes=getByteStreamFromArray(r);
            if nargout, encoded=double(System.Diagnostics.Stopwatch.GetTimestamp()); count=numel(bytes); end
            assert(numel(bytes)<=o.MaxBytes,'sdr:ofdm:UEData','Decoder message too large.');
            o.Map.Data.Payload(1:numel(bytes))=bytes(:);
            o.Map.Data.Length=numel(bytes);
        end
        function [encoded,published,count]=publish(o,r,ticket)
            if nargout
                [encoded,count]=o.writeMessage(r);
                published=double(System.Diagnostics.Stopwatch.GetTimestamp());
            else
                o.writeMessage(r);
            end
            o.Map.Data.Reply=ticket;
        end
    end
end
