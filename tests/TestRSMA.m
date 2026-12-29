classdef TestRSMA < matlab.unittest.TestCase
    methods (Test)
        function beamsPreserveComplexChannelConvention(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            h=[1 .3j;.2+.1j .7]; channel=repmat(reshape(h,1,2,2),2,1,1);
            d=sdr.ofdm.rsmaPrecode(channel,p);
            v=reshape(d.Directions(1,:,:),2,3);
            [~,~,right]=svd(h);
            testCase.verifyEqual(abs(right(:,1)'*v(:,1)),1,'AbsTol',1e-12);
            gain=h*v(:,2:3);
            testCase.verifyLessThan(abs(gain(1,2))+abs(gain(2,1)),1e-12);
            testCase.verifyEqual(sum(abs(v).^2,1),ones(1,3),'AbsTol',1e-12);
            testCase.verifyEqual(sum(abs(d.Weights).^2,[2 3]),ones(2,1),'AbsTol',1e-12);
        end
        function privatePhaseTracksCommonPerUserAndTone(t)
            c=sdr.ofdm.rsmaConfig(); p=c.RSMA; p.PowerFractions=[.8 .1 .1];
            tones=[-26 -13 -1 1 11 26].';
            channel=reshape([1 .3j;.2+.1j .7],1,2,2).* ...
                exp(-2j*pi*tones*[4 -3]/64);
            d=sdr.ofdm.rsmaDesign(channel,p);
            t.verifyEqual(sum(abs(d.Weights).^2,2), ...
                repmat(reshape(p.PowerFractions,1,1,3),numel(tones),1,1),'AbsTol',1e-12);
            for k=1:numel(tones)
                h=reshape(channel(k,:,:),2,2);
                g=h*reshape(d.Weights(k,:,:),2,3);
                ratio=diag(g(:,2:3))./g(:,1);
                t.verifyEqual(angle(ratio),zeros(2,1),'AbsTol',1e-12);
                t.verifyEqual([g(1,3) g(2,2)],[0 0],'AbsTol',1e-12);
                zf=h\eye(2);
                t.verifyEqual(abs(g(:,2:3)),diag(sqrt(.1)./vecnorm(zf)),'AbsTol',1e-12);
            end
        end
        function commonNullKeepsOriginalPrivateBeam(t)
            c=sdr.ofdm.rsmaConfig();
            h=diag([2 1j]);
            d=sdr.ofdm.rsmaPrecode(reshape(h,1,2,2),c.RSMA);
            t.verifyEqual(d.Directions(:,:,3),[0 -1j],'AbsTol',1e-12);
        end
        function identityHasKnownSumCapacity(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            d=sdr.ofdm.rsmaPrecode(reshape(eye(2),1,2,2),p);
            testCase.verifyEqual(d.PowerFractions,[0 .5 .5],'AbsTol',1e-12);
            testCase.verifyEqual(d.Rates.SumSE,2*log2(1+.5/.01),'AbsTol',1e-12);
        end
        function commonCodeUsesMinimumAfterToneAverage(testCase)
            channel=cat(1,reshape(diag([1 3]),1,2,2),reshape(diag([3 1]),1,2,2));
            weights=complex(zeros(2,2,3)); weights(:,:,1)=1/sqrt(2);
            r=sdr.ofdm.rsmaRates(channel,weights,1);
            expected=(log2(1+.5)+log2(1+4.5))/2;
            testCase.verifyEqual(r.CommonSE,expected,'AbsTol',1e-12);
            testCase.verifyGreaterThan(r.CommonSE,mean(min(log2(1+r.CommonSINR),[],2)));
            testCase.verifyEqual(r.SumSE,r.CommonSE);
        end
        function searchMatchesIndependentRateEvaluation(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA; p.PowerSearchSteps=8;
            p.NoiseVariance=[.03 .07]; p.TotalGridPower=1.7;
            channel=cat(1,reshape([1 .3j;.6 .4],1,2,2), ...
                reshape([.2j 1;.4 .6j],1,2,2));
            d=sdr.ofdm.rsmaPrecode(channel,p);
            testCase.verifySize(d.Search.PowerFractions,[45 3]);
            for i=1:numel(d.Search.SumSE)
                w=d.Directions.*reshape(sqrt(p.TotalGridPower*d.Search.PowerFractions(i,:)),1,1,3);
                r=sdr.ofdm.rsmaRates(channel,w,p.NoiseVariance);
                testCase.verifyEqual(d.Search.SumSE(i),r.SumSE,'AbsTol',1e-12);
            end
            testCase.verifyEqual(d.Rates.SumSE,max(d.Search.SumSE),'AbsTol',1e-12);
            testCase.verifyEqual(sum(d.StreamPower),1.7,'AbsTol',1e-12);
        end
        function singularChannelUsesCommonOnly(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            for h={ [1 2;2 4], zeros(2) }
                d=sdr.ofdm.rsmaPrecode(reshape(h{1},1,2,2),p);
                testCase.verifyTrue(d.CommonOnlyFallback);
                testCase.verifyEqual(d.PowerFractions,[1 0 0]);
                testCase.verifyEqual(d.Rates.PrivateSE,[0 0]);
                testCase.verifyTrue(isfinite(d.Rates.SumSE));
                testCase.verifyEqual(sum(abs(d.Weights(:)).^2),1,'AbsTol',1e-12);
            end
        end
        function correlatedChannelBenefitsFromCommonStream(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            h=reshape([1 0;1 .1],1,2,2);
            d=sdr.ofdm.rsmaPrecode(h,p);
            baseline=sdr.ofdm.rsmaRates(h, ...
                d.Directions.*reshape(sqrt([0 .5 .5]),1,1,3),p.NoiseVariance);
            testCase.verifyFalse(d.CommonOnlyFallback);
            testCase.verifyGreaterThan(d.StreamPower(1),0);
            testCase.verifyGreaterThan(d.Rates.SumSE,baseline.SumSE);
        end
        function unequalUsersCanTurnOffOnePrivateStream(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            d=sdr.ofdm.rsmaPrecode(reshape(diag([1 .001]),1,2,2),p);
            testCase.verifyFalse(d.CommonOnlyFallback);
            testCase.verifyEqual(d.PowerFractions,[0 1 0]);
        end
        function sicRecoversAllThreeStreamsFromSuperposition(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA;
            h=[1 .15j;.2 .9]; channel=repmat(reshape(h,1,2,2),2,1,1);
            d=sdr.ofdm.rsmaPrecode(channel,p);
            w=d.Directions.*reshape(sqrt([.98 .01 .01]),1,1,3);
            alphabet=[1+1j 1-1j -1+1j -1-1j]/sqrt(2);
            [a,b,c]=ndgrid(alphabet,alphabet,alphabet);
            symbols=repmat(reshape([a(:) b(:) c(:)],1,64,3),2,1,1);
            tx=sdr.ofdm.rsmaTransmit(symbols,w);
            for u=1:2
                rx=complex(zeros(2,64)); g=complex(zeros(2,3));
                for k=1:2
                    rx(k,:) = h(u,:)*reshape(tx(k,:,:),64,2).';
                    allG=h(u,:)*reshape(w(k,:,:),2,3);
                    g(k,:)=allG([1 u+1 4-u]);
                end
                decoded=sdr.ofdm.rsmaReceive(rx,g);
                testCase.verifyEqual(decoded.CommonSymbols,symbols(:,:,1),'AbsTol',1e-12);
                testCase.verifyEqual(decoded.PrivateSymbols,symbols(:,:,u+1),'AbsTol',1e-12);
            end
        end
        function ratesIncludeResidualPrivateInterference(testCase)
            h=reshape([1 1;1 -1],1,2,2);
            w=reshape([1 1 1;0 0 0],1,2,3);
            r=sdr.ofdm.rsmaRates(h,w,[1 2]);
            testCase.verifyEqual(r.CommonSINR,[1/3 1/4],'AbsTol',1e-12);
            testCase.verifyEqual(r.PrivateSINR,[1/2 1/3],'AbsTol',1e-12);
        end
        function modelIsReproducibleAndPreservesCallerRNG(testCase)
            cfg=sdr.ofdm.rsmaConfig(); cfg.RSMA.NumSymbols=16;
            cfg.RSMA.Channel=reshape([1 .1j;.2 1],1,2,2);
            before=rng; a=ofdmRSMABench(cfg); after=rng; b=ofdmRSMABench(cfg);
            testCase.verifyEqual(after,before);
            testCase.verifyEqual(a,b);
            testCase.verifyTrue(isfinite(a.metrics.CSISumSE));
            cfg.Mode="pluto";
            testCase.verifyError(@()ofdmRSMABench(cfg),'sdr:ofdm:RSMAModelOnly');
        end
        function invalidInputsAreRejected(testCase)
            cfg=sdr.ofdm.rsmaConfig(); p=cfg.RSMA; h=reshape(eye(2),1,2,2);
            p.NoiseVariance=[1 2 3];
            testCase.verifyError(@()sdr.ofdm.rsmaPrecode(h,p),'sdr:ofdm:RSMANoise');
            p=cfg.RSMA; p.PowerSearchSteps=0;
            testCase.verifyError(@()sdr.ofdm.rsmaPrecode(h,p),'MATLAB:notGreaterEqual');
        end
    end
end
