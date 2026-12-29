classdef TestRSMAPrefix < matlab.unittest.TestCase
    methods (Test)
        function diagnosticPrefix(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            c.Fast.ProfileRSMAQPC=true;
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            L=sdr.ofdm.rsmaFrameLayout(c); seq=c.Fast.Sequence;
            x=w(1:L.PrefixSamples,1);
            bad=c; bad.RSMA.SessionToken=bitcmp(c.RSMA.SessionToken);
            [d,~,~,h]=sdr.ofdm.rsmaDataReceive(x,bad,1,seq,[],true,L);
            t.verifyFalse(d.HeaderValid); t.verifyEqual(h.Reason,"Identity");
            [d,~,~,h]=sdr.ofdm.rsmaDataReceive(x,c,1,seq+2,[],true,L);
            t.verifyFalse(d.HeaderValid); t.verifyEqual(h.Reason,"Sequence");
            noCSI=x; noCSI(L.HeaderSamples+1:end)=0;
            [d,~,~,h]=sdr.ofdm.rsmaDataReceive(noCSI,c,1,seq,[],true,L);
            t.verifyTrue(d.HeaderValid); t.verifyEmpty(d.PhysicalCSI);
            t.verifyEqual(h.Reason,"PhysicalCSI");
            % Invert one header data carrier without touching STF/LTF or pilots.
            rows=numel(L.Reference.Short)+c.LongPrefix+2*c.Nfft+c.CyclicPrefix+(1:c.Nfft);
            y=x; z=fftshift(fft(x(rows))); k=L.Reference.DataBins(1);
            z(k)=-z(k); y(rows)=ifft(ifftshift(z));
            [d,~,~,h]=sdr.ofdm.rsmaDataReceive(y,c,1,seq,[],true,L);
            t.verifyFalse(d.HeaderValid); t.verifyEqual(h.Reason,"CRC");
            % Scale just the second long symbol. The difference is measured
            % before rejecting the damaged header, even without valid CSI.
            z=y; rows=numel(L.Reference.Short)+c.LongPrefix+c.Nfft+(1:c.Nfft);
            z(rows)=.98*z(rows);
            [~,~,~,a]=sdr.ofdm.rsmaDataReceive(z,c,1,seq,[],true,L);
            [~,~,~,b]=sdr.ofdm.rsmaDataReceive(z/2,c,1,seq,[],true,L);
            t.verifyEqual(a.Reason,"CRC");
            t.verifyEqual(a.LTF(3),10*log10(.98/(.02^2/2)),'AbsTol',1e-5);
            t.verifyEqual(b.LTF,a.LTF.*[.25 .25 1],'AbsTol',1e-8);
            % Reject two prefixes, then keep a split pair until block three.
            iq=[y;zeros(4096-numel(y),1);noCSI;zeros(3200-numel(x),1);w(:,1);zeros(896,1)];
            for enabled=[false true]
                c.Fast.ProfileUE1Prefix=enabled; sdr.ofdm.rsmaLiveValidate(c);
                ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
                for j=1:8
                    ue.push(iq((j-1)*4096+(1:4096)),j*.004096);
                    if j==3, report=ue.takeTX(); ue.reportSubmitted(.013); end
                end
                a=ue.snapshot();
                t.assertNumElements(ue.History,1);
                t.verifyTrue(ue.History{1}.Decoded.Valid);
                if ~enabled
                    t.verifyFalse(isfield(a,'PrefixTrace'));
                    expected=report; data=ue.History{1}.Decoded;
                    continue
                end
                t.verifyEqual(report,expected); t.verifyEqual(ue.History{1}.Decoded,data);
                q=a.PrefixTrace;
                t.verifyEqual(q.Reasons,["CRC";"PhysicalCSI";"Accepted"]);
                t.verifyEqual(q.Candidates(:,2),[1;4097;7297]);
                t.verifyEqual(q.Candidates(:,4),[NaN;NaN;seq]);
                t.verifyEqual(q.Samples,8*4096);
                t.verifyEqual([q.DroppedCandidates q.DroppedScans],[0 0]);
                t.verifyEqual(q.Candidates(:,8:10),repmat(h.LTF,3,1));
                t.verifyGreaterThan(q.Candidates(:,8),0);
                t.verifyEqual(q.DroppedBins,0);
                t.verifyEqual(q.InputPower,single(mean(reshape(abs(iq).^2,64,[]),1).'));
                trace=sdr.ofdm.RSMAPrefixTrace(c);
                trace.advance(iq(1:13)); trace.advance(iq(14:117)); trace.advance(iq(118:end-1));
                t.verifyEqual(trace.snapshot().InputPower,q.InputPower(1:end-1),'AbsTol',single(1e-8));
                t.verifyFalse(isfield(sdr.ofdm.RSMAEngine(c,2).snapshot(),'PrefixTrace'));
            end
            c.Fast.PreambleDetector="ltf";
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:PrefixTrace');
        end
        function diagnosticSIC(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true,DurationSeconds=1);
            c.Fast.ProfileUE2SIC=true; c.Fast.ProfileRSMAQPC=false;
            t.verifyError(@()sdr.ofdm.rsmaLiveValidate(c),'sdr:ofdm:SICTrace');
            c.Fast.ProfileRSMAQPC=true; sdr.ofdm.rsmaLiveValidate(c);
            c.RSMA.MCS=[0 -1 11];
            w=complex(zeros(52,2,3)); w(:,1,1)=.85; w(:,1,3)=.2;
            [tx,meta]=sdr.ofdm.rsmaDataTransmit(c,w);
            x=tx(:,1); L=meta.Layout; seq=c.Fast.Sequence;
            rows=L.PrefixSamples+(224*L.Reference.SymbolLength+1:L.PayloadSamples);
            x(rows)=1.04*x(rows);
            plain=c; plain.Fast=rmfield(plain.Fast,'ProfileUE2SIC');
            expected=sdr.ofdm.rsmaDataReceive(x,plain,2,seq);
            d=sdr.ofdm.rsmaDataReceive(x,c,2,seq);
            q=d.DataLTF.SICWindows;
            reply=sdr.ofdm.RSMAUEDecoder.compact(d,2,false);
            t.verifyEqual(reply.DataLTF.SICWindows,q);
            d.DataLTF=rmfield(d.DataLTF,'SICWindows');
            t.verifyEqual(d,expected);
            t.assertTrue(q.CommonCancelled && q.PrivateAttempted);
            t.verifyEqual(q.CommonPilotEVM,[0 .04],'AbsTol',1e-5);
            t.verifyEqual(q.PrivatePilotEVM,[0 .04],'AbsTol',1e-5);
            t.verifyGreaterThan(diff(q.PrivateDDEVM),.05);
            t.verifyGreaterThan(diff(q.CommonCoherentPower),0);
            % CRC rejection of Common must not produce private/SIC evidence.
            x(L.PrefixSamples+(1:L.PayloadSamples))=0;
            d=sdr.ofdm.rsmaDataReceive(x,c,2,seq);
            q=d.DataLTF.SICWindows;
            t.verifyFalse(q.CommonCancelled || q.PrivateAttempted);
            t.verifyTrue(all(isnan([q.CommonCoherentPower q.PostSICPower q.PrivateDDEVM])));
        end
        function incompleteLongPair(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3);
            r=sdr.ofdm.training(c); x=[r.Short;zeros(4096,1)];
            [ok,~,s,p]=sdr.ofdm.muFastPreamblePresent(x(1:numel(r.Short)),c);
            t.verifyFalse(ok); t.verifyNotEmpty(s.Pending); t.verifyEqual(p(3),0);
            [ok,~,s,p]=sdr.ofdm.muFastPreamblePresent(x,c,s,0);
            t.verifyFalse(ok); t.verifyEmpty(s.Pending); t.verifyEqual(p(3),1);
            t.verifyLessThan(p(2),c.TrainingThreshold);
            [~,~,s,p]=sdr.ofdm.muFastPreamblePresent(x,c,s,0);
            t.verifyEqual(s.LastScanSamples,0); t.verifyEqual(p(3),0);
        end
        function samePayloadAfterSplit(t)
            for ns=[32 256]
                c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=ns,PipelineDepth=3);
                c.RSMA.MCS=[0 2 2];
                w=complex(zeros(52,2,3)); w(:,1,1)=.8;
                w(:,:,2)=repmat([.3 .3],52,1);
                w(:,:,3)=repmat([.3 -.3],52,1);
                [tx,meta]=sdr.ofdm.rsmaDataTransmit(c,w);
                L=meta.Layout; seq=c.Fast.Sequence;
                for u=1:2
                    y=[zeros(91,1);tx*[1;3-2*u]];
                    hz=[-17940 26650];
                    y=y.*exp(2j*pi*hz(u)*(0:numel(y)-1)'/c.SampleRateHz);
                    [whole,grid]=sdr.ofdm.rsmaDataReceive(y,c,u,seq);
                    t.assertTrue(whole.Valid,whole.Failure);
                    t.verifyEqual(whole.UserMessage,meta.UserMessages{u});
                    last=91+L.PrefixSamples;
                    [early,~,rx]=sdr.ofdm.rsmaDataReceive(y(1:last),c,u,seq,[],true,L);
                    t.assertEqual(early.EndSample,last);
                    t.verifyEmpty(early.SIC);
                    t.verifyEqual(early.PhysicalCSI,whole.PhysicalCSI);
                    iq=y(last+(1:L.PayloadSamples));
                    % No header, preamble, training or tail enters the second stage.
                    [part,data]=sdr.ofdm.rsmaDataPayload(iq,c,u,seq,L,rx);
                    t.verifyEqual(part,whole);
                    t.verifyEqual(single(data),grid(:,L.TrainingSymbols+1:end));
                    t.verifyEqual(part.CFOHz,hz(u),'AbsTol',1e-6);
                end
            end
        end
        function wrongJobRejected(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3);
            b=sdr.ofdm.RSMAEngine(c,0); b.begin(0); w=b.takeTX();
            L=sdr.ofdm.rsmaFrameLayout(c); seq=c.Fast.Sequence;
            [~,~,rx]=sdr.ofdm.rsmaDataReceive(w(1:L.PrefixSamples,1),c,1,seq,[],true,L);
            y=w(L.PrefixSamples+(1:L.PayloadSamples),1);
            id='sdr:ofdm:RSMAContinuation';
            t.verifyError(@()sdr.ofdm.rsmaDataPayload(y,c,1,seq+2,L,rx),id);
            t.verifyError(@()sdr.ofdm.rsmaDataPayload(y,c,2,seq,L,rx),id);
            t.verifyError(@()sdr.ofdm.rsmaDataPayload(y(2:end),c,1,seq,L,rx),id);
            bad=c; bad.RSMA.SessionToken=bitcmp(c.RSMA.SessionToken);
            t.verifyError(@()sdr.ofdm.rsmaDataPayload(y,bad,1,seq,L,rx),id);
            rx.WireVersion=8;
            t.verifyError(@()sdr.ofdm.rsmaDataPayload(y,c,1,seq,L,rx),id);
        end
        function keepCFOWithEachHit(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3);
            b=sdr.ofdm.RSMAEngine(c,0); b.begin(0); w=b.takeTX();
            n=(0:sdr.ofdm.rsmaFrameLayout(c).PrefixSamples-1)'; x=w(n+1,1);
            y=[zeros(300,1);x.*exp(2j*pi*3500*n/c.SampleRateHz); ...
                zeros(500,1);x.*exp(-2j*pi*31800*n/c.SampleRateHz)];
            [ok,~,s]=sdr.ofdm.muFastSTFPreamblePresent(y,c);
            t.assertTrue(ok);
            t.assertSize(s.Confirmed,[2 3]);
            t.verifyEqual(s.Confirmed(:,2),[3500;-31800],'AbsTol',1e-5);
            [~,~,next]=sdr.ofdm.muFastSTFPreamblePresent(y(201:end),c,s,200);
            t.verifyEqual(next.LastScanSamples,0);
            t.verifyEqual(next.LastLTFChecks,0);
            t.verifyEqual(next.Confirmed,s.Confirmed-[200 0 0]);
        end
        function rejectForeignThenFinishAfterTrim(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
                GroupedData=true,IndependentBS=true,ContinuousUE=true);
            b=sdr.ofdm.RSMAEngine(c,0); b.begin(0); w=b.takeTX();
            bad=c; bad.Fast.SessionToken=bitcmp(c.Fast.SessionToken);
            bad.RSMA.SessionToken=bad.Fast.SessionToken;
            other=sdr.ofdm.RSMAEngine(bad,0); other.begin(0); foreign=other.takeTX();
            % Both paired LTFs are in block two, only the foreign prefix is complete.
            n=(0:size(w,1)-1)';
            y=[zeros(4096,1);foreign(1:2000,1);zeros(1200,1); ...
                w(:,1).*exp(-2j*pi*31800*n/c.SampleRateHz);zeros(896,1)];
            ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
            for k=1:8
                ue.push(y((k-1)*4096+(1:4096)),.004096*k);
                if k<=2
                    t.verifyEmpty(ue.Current);
                    t.verifyFalse(ue.hasPendingTX());
                elseif k==3
                    t.verifySize(ue.takeTX(),[8192 1]);
                    ue.reportSubmitted(.013);
                end
            end
            t.assertNumElements(ue.History,1);
            d=ue.History{1}.Decoded;
            t.verifyTrue(d.Valid);
            t.verifyEqual(d.Sequence,c.Fast.Sequence);
            t.verifyEqual(d.CFOHz,-31800,'AbsTol',1e-6);
        end
        function reportRetainsWindowPhase(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3);
            bs=sdr.ofdm.RSMAEngine(c,0); bs.begin(0); w=bs.takeTX();
            link=sdr.ofdm.rsmaFDMALink(c);
            x=[zeros(437,1);w(:,1)+.26j*w(:,2)];
            x=x(1:4096).*exp(2j*pi*15370*(0:4095)'/c.SampleRateHz);
            stream=RandStream('mt19937ar','Seed',44);
            x=x+.0001*complex(randn(stream,size(x)),randn(stream,size(x)));
            d=sdr.ofdm.rsmaDataReceive(x,c,1,c.Fast.Sequence,[],true);
            expected=sdr.ofdm.rsmaFDMAWave(c,1,d.PhysicalCSI,[],link);
            for detector=["stf" "ltf"]
                c.Fast.PreambleDetector=detector;
                ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
                ue.push(x,.004);
                t.verifyEqual(ue.takeTX(),expected,'AbsTol',1e-10);
            end
        end
        function resetForgetsPartialHeader(t)
            c=sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3);
            b=sdr.ofdm.RSMAEngine(c,0); b.begin(0); w=b.takeTX();
            ue=sdr.ofdm.RSMAEngine(c,1); ue.begin(0);
            ue.push(w(1:1000,1),.001); ue.resyncRX();
            ue.push([zeros(1000,1);w(1001:4096,1)],.005);
            t.verifyFalse(ue.hasPendingTX());
            ue.push(w(1:4096,1),.009);
            t.verifySize(ue.takeTX(),[8192 1]);
        end
        function latePrefixStillDecodes(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            b=sdr.ofdm.RSMAEngine(c,0); b.begin(0); w=b.takeTX();
            link=sdr.ofdm.rsmaFDMALink(c);
            y=[zeros(300,1);w(:,1)];
            [burst,rx]=sdr.ofdm.rsmaFDMAReport(y,c,1,[],link);
            t.verifyEmpty(burst); t.verifyEmpty(rx);
            d=sdr.ofdm.rsmaFDMAComplete(y,c,1,link,rx);
            t.verifyTrue(d.Valid);
        end
    end
end
