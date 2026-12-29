classdef TestMUFastData < matlab.unittest.TestCase
    methods (Test)
        function acquiresBothIndependentUsersWithUnknownStartAndCFO(testCase)
            cfg = sdr.ofdm.muFDDRadioConfig(); cfg.MU.Precoder = "zf";
            h = [1 .25+.2j;.3-.15j .9*exp(.7j)];
            channel = repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
            [w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            before = rng; token = uint32([11 22 33 44]);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],7,token);
            testCase.verifyEqual(rng,before);
            testCase.verifyLessThanOrEqual(size(wave,1),8192);
            testCase.verifyLessThanOrEqual(meta.TxPeak,cfg.Radio.PeakAmplitude);
            testCase.verifyLessThanOrEqual(meta.CombinedRMS,cfg.Radio.RMSAmplitude);
            for user = 1:2
                iq = [zeros(71,1);wave*h(user,:).';zeros(90,1)];
                iq = iq.*exp(1j*(.57+2*pi*(1350+user*111)/cfg.SampleRateHz*(0:numel(iq)-1).'));
                out = sdr.ofdm.muFastDataReceive(iq,cfg,user,7,token);
                testCase.assertTrue(out.Valid,out.Failure);
                testCase.verifyEqual(out.Bits,meta.Reference{user}.Bits);
                testCase.verifyLessThan(out.EVMPct,1e-8);
                testCase.verifyEqual(out.EndSample,71+size(wave,1));
                testCase.verifyEqual(out.ConsumedSamples,out.EndSample);
            end
        end
        function rejectsWrongIdentitySessionAndTruncatedFrame(testCase)
            cfg = sdr.ofdm.muFDDRadioConfig(); cfg.MU.Precoder = "zf";
            h = [1 .2;.3 1]; channel = repmat(reshape(h,1,2,2),52,1,1);
            [w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            token = uint32([1 2 3 4]);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],9,token);
            iq = [zeros(37,1);wave*h(1,:).';zeros(80,1)];
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,10,token);
            testCase.verifyFalse(out.HeaderValid);
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,9,uint32([1 2 3 5]));
            testCase.verifyFalse(out.HeaderValid);
            out = sdr.ofdm.muFastDataReceive(iq(1:37+meta.HeaderSamples+50),cfg,1,9,token);
            testCase.verifyTrue(out.HeaderValid); testCase.verifyFalse(out.Valid);
            testCase.verifyEqual(out.ConsumedSamples,37);
        end
        function dataCRCDetectsCorruptionWithoutReference(testCase)
            cfg = sdr.ofdm.muFDDRadioConfig(); cfg.MU.Precoder = "zf";
            h = [1 .2;.3 1]; channel = repmat(reshape(h,1,2,2),52,1,1);
            [w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            token = uint32([1 2 3 4]);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],9,token);
            iq = wave*h(1,:).';
            start = meta.HeaderSamples+4*(cfg.Nfft+cfg.CyclicPrefix)+1;
            iq(start:start+cfg.Nfft+cfg.CyclicPrefix-1) = 0;
            out = sdr.ofdm.muFastDataReceive([zeros(37,1);iq;zeros(80,1)],cfg,1,9,token);
            testCase.verifyTrue(out.HeaderValid); testCase.verifyFalse(out.PayloadCRCValid);
        end
        function frequencySelectiveZFUsesLocalEffectiveScalarChannel(testCase)
            cfg = sdr.ofdm.muFDDRadioConfig(); cfg.MU.Precoder = "zf";
            taps = complex(zeros(4,2,2));
            taps(1,:,:) = reshape([1 .3-.1j .2+.1j .9],1,2,2);
            taps(4,:,:) = .08j*taps(1,:,:);
            channel = complex(zeros(52,2,2));
            for u = 1:2
                for a = 1:2
                    response = fftshift(fft(taps(:,u,a),cfg.Nfft));
                    channel(:,u,a) = response(cfg.ActiveCarriers+cfg.Nfft/2+1);
                end
            end
            [w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            token = uint32([1 2 3 4]);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],9,token);
            for u = 1:2
                iq = complex(zeros(size(wave,1),1));
                for a = 1:2, iq = iq+filter(taps(:,u,a),1,wave(:,a)); end
                out = sdr.ofdm.muFastDataReceive([zeros(71,1);iq;zeros(90,1)],cfg,u,9,token);
                testCase.assertTrue(out.Valid,out.Failure);
                testCase.verifyEqual(out.Bits,meta.Reference{u}.Bits);
            end
        end
        function singleUserScheduleDoesNotCountAsMU(testCase)
            cfg = sdr.ofdm.muFDDRadioConfig();
            h = repmat(reshape([1 .3 .2 1],1,2,2),52,1,1);
            [w,selected] = sdr.ofdm.muPrecode(h,[false true],cfg.MU);
            token = uint32([1 2 3 4]);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],9,token);
            for u = 1:2
                iq = wave*reshape(h(1,u,:),2,1);
                out = sdr.ofdm.muFastDataReceive([zeros(37,1);iq;zeros(90,1)],cfg,u,9,token);
                testCase.verifyTrue(out.HeaderValid);
                testCase.verifyEqual(out.Selected,selected(u));
                testCase.verifyEqual(out.Valid,selected(u));
            end
            testCase.verifyEmpty(meta.Reference{1});
        end
    end
end
