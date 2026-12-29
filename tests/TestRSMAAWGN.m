classdef TestRSMAAWGN < matlab.unittest.TestCase
    methods (Test)
        function countsAndSeed(t)
            before=rng;
            r=ofdmRSMABLER(Orders=[4 1024],RateIndices=16,Blocks=8,StepdB=.5,SaveResults=false);
            t.verifyEqual(rng,before);
            t.verifyEqual(r.config.Tones*r.config.Symbols,1536);
            t.verifyEqual(r.output.Curves(1).UsefulBits,1390);
            for c=r.output.Curves.'
                a=c.Points;
                t.verifyTrue(all(diff(a.EsN0dB)>0));
                t.verifyTrue(all(a.Blocks==8 & a.Errors>=a.Undetected));
                t.verifyEqual(a.BLER,a.Errors./a.Blocks);
                t.verifyTrue(all(a.Lower95<=a.BLER+eps & a.BLER<=a.Upper95+eps));
                t.verifyEmpty(c.Fine);
                t.verifyEqual(c.Trials,c.ProbeBlocks+sum(a.Blocks));
            end
            other=ofdmRSMABLER(Orders=4,RateIndices=16,Blocks=8,StepdB=.5, ...
                Refine=true,GoalErrors=3,MaxBlocks=16,SaveResults=false);
            c=other.output.Curves;
            t.verifyEqual(c.Points.Errors,r.output.Curves(1).Points.Errors);
            t.verifyEqual(c.Fine.Blocks,16*ones(3,1));
            t.verifyEqual(diff(c.Fine.EsN0dB),[.1;.1],'AbsTol',1e-12);
            report=sdr.ofdm.rsmaBLERReport(other);
            t.verifyEqual(report.Timing.RequiredBlocks,[30;300;3000]);
            t.verifyEqual(report.Timing.CappedBlocks,16*ones(3,1));
            t.verifyEqual(nnz(report.Points.Fine),3);
        end
        function extendMissingBracket(t)
            % Deliberately coarse pilot puts the initial QPSK grid above the crossing.
            args={'Orders',4,'RateIndices',16,'Blocks',8,'StepdB',1, ...
                'Refine',true,'GoalErrors',3,'SaveResults',false};
            capped=ofdmRSMABLER(args{:},'MaxExtraPoints',1);
            first=capped.output.Curves;
            t.verifyEqual(height(first.Fine),4);
            t.verifyTrue(isnan(first.FineThresholdDB));
            extended=ofdmRSMABLER(args{:},'MaxExtraPoints',5);
            c=extended.output.Curves;
            t.verifyTrue(isfinite(c.FineThresholdDB));
            t.verifyGreaterThan(height(c.Fine),4);
            t.verifyLessThanOrEqual(height(c.Fine),8);
            t.verifyEqual(c.Fine.Errors(end-3:end),first.Fine.Errors);
            t.verifyEqual(diff(c.Fine.EsN0dB),.1*ones(height(c.Fine)-1,1),'AbsTol',1e-12);
            t.verifyEqual(c.Trials,c.ProbeBlocks+sum(c.Points.Blocks)+sum(c.Fine.Blocks));
        end
        function duplicateGridRejected(t)
            t.verifyError(@()ofdmRSMABLER(Orders=[4 4],SaveResults=false),'sdr:ofdm:BLERGrid');
            t.verifyError(@()ofdmRSMACalibrate256(Indices=[8 8]),'sdr:ofdm:BLERGrid');
        end
        function longTransportValidation(t)
            before=rng; threads=maxNumCompThreads;
            r=ofdmRSMACalibrate256(Indices=0,Blocks=16*ones(1,7),ValidationBlocks=[8 9 10]);
            t.verifyEqual(rng,before);
            t.verifyEqual(maxNumCompThreads,threads);
            a=r.output.Points; m=r.output.metrics;
            t.verifyEqual(m.TransportBits,1536);
            t.verifyEqual(m.CodeBlocks,1);
            t.verifyEqual(numel(unique(a.Seed)),height(a));
            t.verifyEqual(a.Blocks(a.Stage=="fit"),16*ones(7,1));
            h=a(a.Stage=="check",:);
            t.verifyEqual(h.Blocks,[8;9;10]);
            t.verifyEqual(h.FittedBLER,r.config.ValidationLevels(:),'AbsTol',1e-10);
            t.verifyEqual(h.EsN0dB,m.SNRdB([1 4 7]).');
            t.verifyTrue(all(diff(m.SNRdB)>0));
            t.verifyEqual(a.BLER,a.Errors./a.Blocks);
            t.verifyTrue(all(a.Lower95<=a.BLER+eps & a.BLER<=a.Upper95+eps));
            t.verifyEmpty(char(r.artifactPath));
            % Changing the holdout must not change the fit.
            second=ofdmRSMACalibrate256(Indices=0,Blocks=r.config.Blocks,ValidationBlocks=[7 6 5]);
            t.verifyEqual(second.output.metrics,m);
            t.verifyEqual(second.output.Points.Errors(a.Stage=="fit"),a.Errors(a.Stage=="fit"));
            folder=t.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            file=fullfile(folder.Folder,'part.mat'); result=r;
            save(file,'result');
            t.verifyError(@()sdr.ofdm.rsmaBLER256Merge(string(file)),'sdr:ofdm:BLERParts');
        end
    end
end
