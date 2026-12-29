classdef TestMUPrecodeNormalization < matlab.unittest.TestCase
    methods (Test)
        function relativeRZFIsInvariantToCommonCSIScale(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            options.Precoder="rzf"; options.AlphaMode="relative"; options.Alpha=.001;
            h=[1 .2+.1j;.3j .15]; channel=reshape(h,1,2,2);
            w=sdr.ofdm.muPrecode(channel,[true true],options);
            gram=h*h'; v=h'/(gram+options.Alpha*real(trace(gram))/2*eye(2));
            expected=v./sqrt(sum(abs(v).^2,1))*sqrt(options.TotalGridPower/2);
            testCase.verifyEqual(reshape(w,2,2),expected,'AbsTol',1e-12);
            for scale=[.02 20*exp(.7j)]
                actual=sdr.ofdm.muPrecode(channel*scale,[true true],options);
                testCase.verifyEqual(actual,w*exp(-1j*angle(scale)),'AbsTol',1e-12);
            end
        end
        function absoluteRZFAndLegacyAlphaRemainCompatible(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU; options.Precoder="rzf";
            options.AlphaMode="absolute";
            h=[1 .2j;.3 .8]; channel=reshape(h,1,2,2);
            v=h'/(h*h'+options.Alpha*eye(2));
            expected=v./sqrt(sum(abs(v).^2,1))*sqrt(options.TotalGridPower/2);
            w=sdr.ofdm.muPrecode(channel,[true true],options);
            testCase.verifyEqual(reshape(w,2,2),expected,'AbsTol',1e-12);
            legacy=rmfield(options,'AlphaMode');
            testCase.verifyEqual(sdr.ofdm.muPrecode(channel,[true true],legacy),w);
        end
        function zeroRelativeAlphaMatchesZFOnSingularChannel(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            channel=reshape([1 2;2 4],1,2,2);
            zf=sdr.ofdm.muPrecode(channel,[true true],options);
            options.Precoder="rzf"; options.AlphaMode="relative"; options.Alpha=0;
            [w,selected]=sdr.ofdm.muPrecode(channel,[true true],options);
            testCase.verifyEqual(selected,[true true]); testCase.verifyEqual(w,zf);
            options.Alpha=.001;
            w=sdr.ofdm.muPrecode(channel,[true true],options);
            testCase.verifyTrue(all(isfinite(w),'all'));
            testCase.verifyEqual(sum(abs(w(:)).^2),options.TotalGridPower,'AbsTol',1e-12);
        end
        function relativeRZFDecodesBothPayloads(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.Fast.EmbeddedCSI=true;
            cfg.MU.Precoder="rzf"; cfg.MU.AlphaMode="relative"; cfg.MU.Alpha=.001;
            h=[1 .2j;.3 .9]; channel=repmat(reshape(h,1,2,2),52,1,1);
            [w,selected]=sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 3],100,cfg.Fast.SessionToken);
            for u=1:2
                rx=sdr.ofdm.muFastDataReceive(wave*h(u,:).',cfg,u,100,cfg.Fast.SessionToken);
                testCase.verifyTrue(rx.Valid,rx.Failure);
                testCase.verifyEqual(rx.Bits,meta.Reference{u}.Bits);
            end
        end
        function invalidAlphaModeFailsBeforeLiveIO(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.MU.AlphaMode="unknown";
            testCase.verifyError(@()sdr.ofdm.muFastLimits(cfg),'sdr:ofdm:MUAlphaMode');
            testCase.verifyError(@()sdr.ofdm.muPrecode(reshape(eye(2),1,2,2), ...
                [true true],cfg.MU),'sdr:ofdm:MUAlphaMode');
        end
        function unequalChannelsKeepZFNullsAndEqualStreamPower(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            options.TotalGridPower=1.7;
            channel=cat(1,reshape([.2 .3;.04j 1],1,2,2), ...
                reshape([.1+.2j -.07j;.3 .9j],1,2,2));
            [weights,selected]=sdr.ofdm.muPrecode(channel,[true true],options);
            testCase.verifyEqual(options.PrecoderNormalization,"equal-stream-power");
            testCase.verifyEqual(selected,[true true]);
            for tone=1:size(channel,1)
                w=reshape(weights(tone,:,:),2,2);
                g=reshape(channel(tone,:,:),2,2)*w;
                testCase.verifyEqual(sum(abs(w).^2,1),[.85 .85],'AbsTol',1e-12);
                testCase.verifyLessThan(abs(g(1,2))+abs(g(2,1)),1e-12);
                testCase.verifyGreaterThan(abs(abs(g(1,1))-abs(g(2,2))),.1);
            end
        end
        function legacyPolicyKeepsEqualEffectiveGains(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            options.PrecoderNormalization="total-power";
            channel=reshape([.2 .04j;.3 1],1,2,2);
            w=sdr.ofdm.muPrecode(channel,[true true],options);
            g=reshape(channel,2,2)*reshape(w,2,2);
            testCase.verifyEqual(g(1,1),g(2,2),'AbsTol',1e-12);
            legacy=rmfield(options,'PrecoderNormalization');
            testCase.verifyEqual(sdr.ofdm.muPrecode(channel,[true true],legacy),w);
        end
        function staleStrongUserCSILeaksLessWithEqualStreamPower(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            cached=[.2 .04j;.3 1]; current=cached; current(2,1)=current(2,1)+.02j;
            channel=reshape(cached,1,2,2);
            balanced=sdr.ofdm.muPrecode(channel,[true true],options);
            options.PrecoderNormalization="total-power";
            old=sdr.ofdm.muPrecode(channel,[true true],options);
            g=current*reshape(balanced,2,2); gOld=current*reshape(old,2,2);
            sir=20*log10(abs(g(2,2)/g(2,1)));
            sirOld=20*log10(abs(gOld(2,2)/gOld(2,1)));
            testCase.verifyGreaterThan(sir-sirOld,10);
        end
        function singleUserAndRankFallbackRetainFullPower(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            options.RankFallbackEnabled=true;
            for available={[false true],[true false],[true true]}
                channel=reshape([.1 .2;1 2],1,2,2);
                [w,selected]=sdr.ofdm.muPrecode(channel,available{1},options);
                testCase.verifyEqual(nnz(selected),1);
                testCase.verifyEqual(sum(abs(w(:)).^2),options.TotalGridPower,'AbsTol',1e-12);
                testCase.verifyEqual(nnz(w(:,:,~selected)),0);
            end
            [w,selected]=sdr.ofdm.muPrecode(channel,[false false],options);
            testCase.verifyFalse(any(selected)); testCase.verifyEqual(nnz(w),0);
        end
        function rzfAlsoUsesEqualStreamPower(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU; options.Precoder="rzf";
            channel=reshape([.2 .04j;.3 1],1,2,2);
            w=reshape(sdr.ofdm.muPrecode(channel,[true true],options),2,2);
            testCase.verifyEqual(sum(abs(w).^2,1),[.5 .5],'AbsTol',1e-12);
            testCase.verifyTrue(all(isfinite(w),'all'));
        end
        function invalidNormalizationIsRejected(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            for value={"unknown",["total-power","equal-stream-power"]}
                options.PrecoderNormalization=value{1};
                testCase.verifyError(@()sdr.ofdm.muPrecode(reshape(eye(2),1,2,2), ...
                    [true true],options),'sdr:ofdm:MUPrecoderNormalization');
            end
        end
        function rankConditionCanBeDisabledWithoutDroppingEitherStream(testCase)
            cfg=sdr.ofdm.muFastConfig(); options=cfg.MU;
            testCase.verifyFalse(options.RankFallbackEnabled);
            for h={ [1 0;1 .01], [1 2;2 4] }
                channel=reshape(h{1},1,2,2);
                [w,selected]=sdr.ofdm.muPrecode(channel,[true true],options);
                testCase.verifyEqual(selected,[true true]);
                testCase.verifyTrue(all(isfinite(w),'all'));
                testCase.verifyEqual(sum(abs(reshape(w,2,2)).^2,1),[.5 .5],'AbsTol',1e-12);
                enabled=options; enabled.RankFallbackEnabled=true;
                [~,selected]=sdr.ofdm.muPrecode(channel,[true true],enabled);
                testCase.verifyEqual(nnz(selected),1);
                legacy=rmfield(enabled,'RankFallbackEnabled');
                [~,selected]=sdr.ofdm.muPrecode(channel,[true true],legacy);
                testCase.verifyEqual(nnz(selected),1);
            end
        end
    end
end
