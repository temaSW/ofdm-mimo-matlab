classdef RSMAPrefixTrace < handle
    %RSMAPREFIXTRACE Bounded UE1 search and terminal prefix observations.
    % Sample one is the first IQ sample ingested by this engine. A rejected
    % candidate has no trustworthy DATA number, even after a valid CRC.
    properties (Access=private)
        Samples=0
        WindowOffset=0
        ScanCount=0
        CandidateCount=0
        Scans
        Candidates
        Reasons
        InputPower
        PartialEnergy=0
    end
    properties (Constant,Access=private)
        BinSamples=64
    end
    methods
        function o=RSMAPrefixTrace(c)
            blocks=ceil(c.Fast.MaxSeconds*c.SampleRateHz/c.Fast.BlockSamples);
            o.Scans=zeros(blocks+128,12);
            capacity=2*c.Fast.MaxCycles+128;
            o.Candidates=zeros(capacity,10);
            o.Reasons=strings(capacity,1);
            o.InputPower=zeros(ceil((blocks+128)*c.Fast.BlockSamples/o.BinSamples),1,'single');
        end
        function advance(o,iq)
            % Fixed time bins independent of detection, including missed DATA.
            width=o.BinSamples; first=floor(o.Samples/width)+1;
            left=mod(o.Samples,width); n=size(iq,1);
            o.Samples=o.Samples+n;
            if first>numel(o.InputPower), return; end
            if left>0
                take=min(n,width-left);
                o.PartialEnergy=o.PartialEnergy+sum(abs(iq(1:take)).^2);
                if left+take<width, return; end
                o.InputPower(first)=o.PartialEnergy/width;
                first=first+1; o.PartialEnergy=0; iq=iq(take+1:end); n=n-take;
            end
            count=min(floor(n/width),numel(o.InputPower)-first+1);
            last=count*width;
            if count>0
                o.InputPower(first:first+count-1)=sum(reshape(abs(iq(1:last)).^2,width,count),1).'/width;
            end
            if last<n && first+count<=numel(o.InputPower)
                o.PartialEnergy=sum(abs(iq(last+1:end)).^2);
            end
        end
        function scan(o,s,probe,tick)
            o.WindowOffset=o.Samples-s.InputSamples;
            o.ScanCount=o.ScanCount+1;
            if o.ScanCount>size(o.Scans,1), return; end
            o.Scans(o.ScanCount,:)=[o.Samples tick s.LastScanSamples probe(1) ...
                s.LastCWRejectedCount s.LastCandidateCount s.LastLTFChecks probe(2:3) ...
                size(s.Pending,1) size(s.Confirmed,1) s.InputSamples];
        end
        function record(o,start,minimum,hit,reason,headerCFOHz,seq,ltf)
            o.CandidateCount=o.CandidateCount+1;
            if o.CandidateCount>size(o.Candidates,1), return; end
            o.Candidates(o.CandidateCount,:)=[o.ScanCount o.WindowOffset+start ...
                minimum seq hit(2:3) headerCFOHz ltf];
            o.Reasons(o.CandidateCount)=reason;
        end
        function out=snapshot(o)
            m=min(o.ScanCount,size(o.Scans,1));
            n=min(o.CandidateCount,size(o.Candidates,1));
            out.Samples=o.Samples;
            out.BinSamples=o.BinSamples;
            bins=floor(o.Samples/o.BinSamples);
            out.InputPower=o.InputPower(1:min(bins,numel(o.InputPower)));
            out.DroppedBins=bins-numel(out.InputPower);
            out.ScanColumns={'LastSample','BlockTick','Scanned','PeakSTF','CWRejected', ...
                'STF','LTFChecks','PeakLTF','LTFRejected','Pending','Confirmed','WindowSamples'};
            out.Scans=o.Scans(1:m,:);
            out.CandidateColumns={'Scan','StartSample','MinSequence','Sequence', ...
                'CoarseCFOHz','Score','HeaderCFOHz','HeaderSignalPower','HeaderNoisePower','HeaderSNRdB'};
            out.Candidates=o.Candidates(1:n,:);
            out.Reasons=o.Reasons(1:n);
            out.DroppedScans=o.ScanCount-m;
            out.DroppedCandidates=o.CandidateCount-n;
        end
    end
end
