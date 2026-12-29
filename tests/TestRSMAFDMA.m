classdef TestRSMAFDMA < matlab.unittest.TestCase
    methods (Test)
        function compressedFeedback(t)
            bins=[-26:-1 1:26]';
            for k=[4 8 16]
                delays=-2+(0:k-1);
                taps=[1i.^(0:k-1)' (-1i).^(0:k-1)'];
                h=exp(-2j*pi*bins*delays/64)*taps;
                [hat,start,q]=sdr.ofdm.rsmaCIRFeedback(h,bins,k);
                t.verifyEqual(start,62);
                t.verifyEqual(size(q),[k 2]);
                t.verifyEqual(hat,h,'AbsTol',1e-10);
                t.verifyEqual(exp(-2j*pi*bins*(start+(0:k-1))/64)*q,hat,'AbsTol',1e-10);
            end
            c=sdr.ofdm.rsmaFDMARadioConfig();
            info=struct('H',h,'Noise',.001);
            bits=sdr.ofdm.rsmaFDMAEncode(c,1,info,[]);
            r=sdr.ofdm.rsmaFDMADecode(bits,c,1);
            t.verifyEqual(sdr.ofdm.rsmaCIRFeedback(h,bins,52),r.H,'AbsTol',1e-12);
        end
        function preambleFamilies(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            l=sdr.ofdm.rsmaFDMALink(c); ctl=l.Control;
            ctl.TimingBackoff=4; ctl.PilotCarriers=[-26;-25;25;26];
            ctl.ULWaveform=4; ctl.SimULUseDC=true;
            baseline=sdr.ofdm.training(ctl);
            for m=[1:4 1]
                ctl.SimULPreamble=m;
                ref=sdr.ofdm.training(ctl);
                if m==1, t.verifyEqual(ref,baseline); end
                t.verifyEqual(ref.Pilots,baseline.Pilots);
                t.verifyEqual(ref.FrameLength,baseline.FrameLength);
                t.verifyEqual(abs(ref.LongGrid(ref.ActiveBins)),ones(52,1),'AbsTol',1e-12);
                t.verifyEqual(norm(ref.Short),norm(baseline.Short),'AbsTol',1e-12);
                [x,tx]=sdr.ofdm.transmit(ctl);
                y=[zeros(400,1); x; zeros(400,1)];
                y=y.*exp(2j*pi*425*(0:numel(y)-1)'/ctl.SampleRateHz);
                t.verifyTrue(sdr.ofdm.muFastPreamblePresent(y,ctl));
                r=sdr.ofdm.receive(y,ctl);
                t.verifyEqual(r.Frames(1).Bits,tx.Bits);
                t.verifyEqual(r.Frames(1).CFOHz,425,'AbsTol',1e-6);
            end
            ctl.Mode="pluto";
            t.verifyError(@()sdr.ofdm.training(ctl),'MATLAB:assertion:failed');
        end
        function continuousULGrid(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            l=sdr.ofdm.rsmaFDMALink(c); ctl=l.Control;
            ctl.TimingBackoff=4; ctl.PilotCarriers=[-26;-25;25;26];
            ref=sdr.ofdm.training(ctl);
            for mode=3:4
                ctl.ULWaveform=mode;
                ctl.SimULUseDC=false;
                [original,tx]=sdr.ofdm.transmit(ctl);
                ctl.SimULUseDC=true;
                wave=sdr.ofdm.transmit(ctl,tx.Bits);
                t.verifyEqual(wave(1:ref.PayloadOffset),original(1:ref.PayloadOffset));
                ix=ref.PayloadOffset+(1:ref.SymbolLength*ctl.NumDataSymbols);
                payload=reshape(wave(ix),ref.SymbolLength,[]);
                grid=fftshift(fft(payload(ctl.CyclicPrefix+1:end,:),[],1),1)/8;
                t.verifyEqual(grid((-23:24)+33,:),tx.Symbols,'AbsTol',1e-12);
                t.verifyEqual(grid(ctl.PilotCarriers+33,:),ref.Pilots,'AbsTol',1e-12);
                t.verifyLessThan(max(abs(grid(33-24,:))),1e-12);
                r=sdr.ofdm.receive([zeros(400,1);wave;zeros(400,1)],ctl);
                t.verifyEqual(r.Frames(1).Bits,tx.Bits);
            end
        end
        function scheduledWaveforms(t)
            c=sdr.ofdm.rsmaFDMARadioConfig();
            l=sdr.ofdm.rsmaFDMALink(c);
            info=struct('H',repmat([1 .2j],numel(c.ActiveCarriers),1),'Noise',.001);
            legacy=sdr.ofdm.rsmaFDMAWave(c,1,info,[],l);
            c.Fast.ULWaveformSchedule=1:4;
            c.RSMA.Sequence=0;
            for mode=1:4
                c.RSMA.Sequence=2*(mode-1);
                control=sdr.ofdm.rsmaULControl(l.Control,c);
                t.verifyEqual(control.ULWaveform,mode);
                rx=zeros(16384,2);
                for u=1:2
                    x=sdr.ofdm.rsmaFDMAWave(c,u,info,[],l);
                    t.verifyLessThanOrEqual(max(abs(x)),.4);
                    t.verifyEqual(size(x),[8192 1]);
                    rx(801:8992,:)=rx(801:8992,:)+x*[1 .5j];
                end
                state=[];
                for first=[1 8193]
                    [reports,~,~,~,state]=sdr.ofdm.rsmaFDMAReceive(rx(first:first+8191,:),c,l.Control,l.CentersHz,l.Filter,state);
                end
                t.verifyFalse(any(cellfun(@isempty,reports)));
            end
            c.RSMA.Sequence=l.Control.RSMA.Sequence;
            c.Fast.ULWaveformSchedule=1;
            t.verifyEqual(sdr.ofdm.rsmaFDMAWave(c,1,info,[],l),legacy);
        end
        function decimatedFilterContinuity(t)
            c=profileConfig(); l=sdr.ofdm.rsmaFDMALink(c);
            old=rng; t.addTeardown(@()rng(old)); rng(73);
            x=complex(randn(6*4096+133,2),randn(6*4096+133,2));
            state=[];
            for k=1:4096:size(x,1)
                last=min(k+4095,size(x,1));
                [~,~,~,~,state]=sdr.ofdm.rsmaFDMAReceive(x(k:last,:),c,l.Control,l.CentersHz,l.Filter,state);
                for u=1:2
                    mixed=x(1:last,:).*exp(-2j*pi*l.CentersHz(u)*((0:last-1)'/c.SampleRateHz));
                    full=filter(l.Filter,1,mixed,[],1);
                    y=full(1:2:end,:);
                    t.verifyEqual(state.History{u},y(max(1,end-6143):end,:),'AbsTol',1e-11);
                end
            end
        end
        function sameIQByBlocks(t)
            c=profileConfig(); L=sdr.ofdm.rsmaFDMALink(c);
            block=c.Fast.BlockSamples;
            % Straddle multiple boundaries and end with a partial block.
            for delay=[.0 .012 .0197]
                o=ofdmRSMAFDMABench(c,Cycles=2,TransportSeconds=delay,ULGainDB=[0 -15]);
                c.Fast.Sequence=o.Sequence(end); c.RSMA.Sequence=o.Sequence(end);
                rx=o.LastIQ(1:o.CutoffSeconds*c.SampleRateHz,:);
                [full,hz,path,total]=sdr.ofdm.rsmaFDMAReceive(rx,c,L.Control,L.CentersHz,L.Filter);
                state=[];
                for first=1:block:size(rx,1)
                    part=rx(first:min(end,first+block-1),:);
                    [reports,f,b,count,state]=sdr.ofdm.rsmaFDMAReceive(part,c,L.Control,L.CentersHz,L.Filter,state);
                    if count<4*block, t.verifyEqual(b,[0 0]); end
                    if all(b), break; end
                end
                t.verifyEqual(reports,full); t.verifyEqual(hz,f,'AbsTol',1e-8);
                t.verifyEqual(b,path); t.verifyEqual(count,total);
                t.verifyNotEmpty(reports{1});
                if delay==.0197, t.verifyEmpty(reports{2}); else, t.verifyNotEmpty(reports{2}); end
                c=profileConfig();
                t.verifyError(@()sdr.ofdm.rsmaFDMAReceive(rx(1:block,:),c,L.Control,L.CentersHz,L.Filter,state), ...
                    'sdr:ofdm:FDMAState');
            end
        end
        function prefixMatchesFull(t)
            c=profileConfig(); bs=sdr.ofdm.RSMAEngine(c,0);
            bs.begin(0); w=bs.takeTX(); y=w*[1;.2j];
            l=sdr.ofdm.rsmaFrameLayout(c);
            n=l.HeaderSamples+l.TrainingSymbols*l.Reference.SymbolLength;
            a=sdr.ofdm.rsmaDataReceive(y(1:n),c,1,c.Fast.Sequence,[],true);
            b=sdr.ofdm.rsmaDataReceive(y,c,1,c.Fast.Sequence);
            t.assertTrue(b.Valid); t.verifyTrue(a.HeaderValid);
            t.verifyFalse(a.Valid); t.verifyEmpty(a.SIC);
            t.verifyNotEmpty(a.PhysicalCSI); t.verifyEqual(a.PhysicalCSI,b.PhysicalCSI);
            short=sdr.ofdm.rsmaDataReceive(y(1:n-1),c,1,c.Fast.Sequence,[],true);
            t.verifyEmpty(short.PhysicalCSI);
        end
        function identityAndCRC(t)
            c=profileConfig(); h=struct('H',repmat([1 -.3j],52,1),'Noise',.01);
            a=struct('Sequence',c.RSMA.Sequence-2,'State',[2 1],'EVM',[.2 .4]);
            bits=sdr.ofdm.rsmaFDMAEncode(c,2,h,a);
            r=sdr.ofdm.rsmaFDMADecode(bits,c,2);
            t.verifyEqual(r.StatusSequence,a.Sequence); t.verifyEqual(r.State,a.State);
            t.verifyEqual(r.H,h.H,'AbsTol',.004);
            t.verifyEmpty(sdr.ofdm.rsmaFeedbackDecode(bits,c,2,true));
            t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,c,1));
            bad=bits; bad(400)=~bad(400);
            t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bad,c,2));
            bad=bits; bad(end-16)=~bad(end-16);
            bad(end-15:end)=sdr.ofdm.crc16(bad(1:end-16));
            t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bad,c,2));
            foreign=c; foreign.RSMA.SessionToken(2)=42;
            t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,foreign,2));
            c.RSMA.Sequence=c.RSMA.Sequence+2;
            t.verifyEmpty(sdr.ofdm.rsmaFDMADecode(bits,c,2));
            t.verifyError(@()sdr.ofdm.rsmaFDMAEncode(c,2,h,a),'sdr:ofdm:RSMAFDMA');
        end
        function simultaneous(t)
            c=profileConfig(); before=rng;
            o=ofdmRSMAFDMABench(c,Cycles=4,ULGainDB=[0 -15],ULCFOHz=[1600 -2100]);
            t.verifyEqual(rng,before); t.verifyFalse(o.HardwareUsed);
            t.verifyTrue(all(o.CSIReceived,'all')); t.verifyTrue(all(o.OverlapSamples>5000));
            t.verifyEqual(o.Bootstrap,[true;false;false;false]);
            t.verifyEqual(o.SourceSequence(2:end),o.Sequence(1:end-1));
            t.verifyEqual(o.StatusSequence(2:end,:),repmat(o.Sequence(1:end-1),1,2));
            t.verifyTrue(all(isnan(o.StatusSequence(1,:))));
            t.verifyTrue(all(isnan(o.StateByDATA(end,:,:)),'all'));
            t.verifyEqual(o.StartSeconds,(0:3)'*.05);
            t.verifyLessThan(max(abs(o.CFOHz-o.Options.ULCFOHz),[],'all'),150);
        end
        function lossAndRecovery(t)
            c=profileConfig(); drop=false(4,2); drop(2,2)=true;
            o=ofdmRSMAFDMABench(c,Cycles=4,DropUL=drop);
            t.verifyEqual(o.CSIReceived,~drop);
            t.verifyEqual(o.Bootstrap,[true;false;true;false]);
            t.verifyTrue(isnan(o.SourceSequence(3)));
            t.verifyTrue(all(isnan(o.StateByDATA(1,2,:))));
            t.verifyEqual(o.StatusSequence(3,2),o.Sequence(2));
        end
        function nackAndLateDecode(t)
            c=profileConfig(); c.RSMA.CorruptDATA(1)=true;
            o=ofdmRSMAFDMABench(c,Cycles=3,DecodeSeconds=[.018 .080]);
            t.verifyTrue(all(o.CSIReceived,'all'));
            t.verifyFalse(o.LocalValid(1,1));
            t.verifyEqual(o.StateByDATA(1,1,1),1);
            t.verifyTrue(all(isnan(o.StatusSequence(:,2))));
            t.verifyFalse(o.Bootstrap(2));
        end
        function deadlinesAndIsolation(t)
            c=profileConfig();
            o=ofdmRSMAFDMABench(c,Cycles=2,ReportSeconds=[.005 .033]);
            t.verifyEqual(o.CSIReceived,[true false;true false]);
            t.verifyTrue(all(o.Bootstrap)); t.verifyTrue(all(o.Late(:,2)));
            c.MU.MaxCSIAgeSeconds=.04;
            o=ofdmRSMAFDMABench(c,Cycles=2);
            t.verifyTrue(all(o.CSIReceived,'all')); t.verifyTrue(all(o.Bootstrap));
            c.Mode="pluto";
            t.verifyError(@()ofdmRSMAFDMABench(c),'sdr:ofdm:RSMAFDMAModel');
        end
        function fragmentedReturnAndSingleBranch(t)
            c=profileConfig();
            o=ofdmRSMAFDMABench(c,Cycles=2,TransportSeconds=.012,ULChannel=[0 1;0 .8j]);
            t.verifyTrue(all(o.CSIReceived,'all'));
            t.verifyTrue(all(o.ConsumedSamples>6*4096));
            t.verifyEqual(o.Branch,2*ones(2));
            t.verifyFalse(o.Bootstrap(2));
        end
    end
end

function c=profileConfig()
c=sdr.ofdm.rsmaGoodputConfig(sdr.ofdm.rsmaLiveConfig(CycleIntervalSeconds=.05));
end
