classdef TestMUFastEmbeddedTraining < matlab.unittest.TestCase
    methods (Test)
        function physicalLTFsRefineHeaderCFOForEveryMCS(testCase)
            [cfg,h,w,selected,token]=fixture();
            for mcs=0:5
                [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,selected,[mcs 5-mcs],100,token);
                for user=1:2
                    iq=wave*h(user,:).'; indices=(0:numel(iq)-1).';
                    % A CFO step after the header isolates a known coarse-error residual.
                    headerHz=775; deltaHz=250*(-1)^user;
                    iq=iq.*exp(2j*pi/cfg.SampleRateHz*(headerHz*indices+ ...
                        deltaHz*max(0,indices-meta.HeaderSamples)));
                    out=sdr.ofdm.muFastDataReceive(iq,cfg,user,100,token);
                    testCase.assertTrue(out.Valid,out.Failure);
                    testCase.verifyEqual(out.HeaderCFOHz,headerHz,'AbsTol',1e-8);
                    testCase.verifyEqual(out.CFODeltaHz,deltaHz,'AbsTol',1e-8);
                    testCase.verifyEqual(out.CFOHz,headerHz+deltaHz,'AbsTol',1e-8);
                    testCase.verifyEqual(out.Bits,meta.Reference{user}.Bits);
                end
            end
        end
        function physicalPairCFORefinementToleratesNoise(testCase)
            [cfg,h,w,selected,token]=fixture();
            [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            iq=wave*h(2,:).'; indices=(0:numel(iq)-1).';
            iq=iq.*exp(2j*pi/cfg.SampleRateHz*(775*indices+250*max(0,indices-meta.HeaderSamples)));
            stream=RandStream('mt19937ar','Seed',317);
            sigma=sqrt(mean(abs(iq).^2)/10^(35/10)/2);
            iq=iq+sigma*(randn(stream,size(iq))+1j*randn(stream,size(iq)));
            out=sdr.ofdm.muFastDataReceive(iq,cfg,2,100,token);
            testCase.assertTrue(out.Valid,out.Failure);
            testCase.verifyEqual(out.CFOHz,1025,'AbsTol',80);
            testCase.verifyGreaterThan(abs(out.CFODeltaHz),100);
            testCase.verifyEqual(out.CFOHz,out.HeaderCFOHz+out.CFODeltaHz,'AbsTol',1e-10);
        end
        function physicalAndEffectiveChannelsRemainDistinct(testCase)
            [cfg,h,w,selected,token] = fixture();
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            testCase.verifyEqual(meta.Version,2);
            testCase.verifyEqual(meta.PhysicalTrainingSamples,4*(cfg.Nfft+cfg.CyclicPrefix));
            testCase.verifyLessThanOrEqual(meta.TxPeak,cfg.Radio.PeakAmplitude);
            testCase.verifyLessThanOrEqual(meta.CombinedRMS,cfg.Radio.RMSAmplitude);
            testCase.verifyLessThanOrEqual(size(wave,1),8192);
            for user = 1:2
                iq = [zeros(71,1);wave*h(user,:).';zeros(90,1)];
                iq = iq.*exp(1j*(.57+2*pi*1375/cfg.SampleRateHz*(0:numel(iq)-1).'));
                out = sdr.ofdm.muFastDataReceive(iq,cfg,user,100,token);
                testCase.assertTrue(out.Valid,out.Failure);
                testCase.assertTrue(out.CSIValid);
                expected = repmat(h(user,:)*meta.TxScale*exp(.57j),numel(cfg.ActiveCarriers),1);
                testCase.verifyEqual(out.Channel,expected,'AbsTol',1e-10);
                for carrier = 1:numel(cfg.ActiveCarriers)
                    effective = expected(carrier,:)*reshape(w(carrier,:,:),2,2);
                    testCase.verifyEqual(out.EffectiveChannel(carrier,:),effective,'AbsTol',1e-10);
                end
                testCase.verifyEqual(out.Bits,meta.Reference{user}.Bits);
                testCase.verifyEqual(out.EndSample,71+size(wave,1));
            end
        end
        function unselectedUserStillReportsPhysicalChannel(testCase)
            [cfg,h,~,~,token] = fixture();
            channel = repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
            [w,selected] = sdr.ofdm.muPrecode(channel,[true false],cfg.MU);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            out = sdr.ofdm.muFastDataReceive(wave*h(2,:).',cfg,2,100,token);
            testCase.verifyTrue(out.HeaderValid);
            testCase.verifyTrue(out.CSIValid);
            testCase.verifyFalse(out.Selected);
            testCase.verifyFalse(out.Valid);
            testCase.verifyEqual(out.Channel,repmat(h(2,:)*meta.TxScale,numel(cfg.ActiveCarriers),1),'AbsTol',1e-10);
        end
        function frequencySelectiveTrainingEstimatesBothAntennas(testCase)
            [cfg,~,~,~,token] = fixture();
            taps = complex(zeros(4,2,2));
            taps(1,:,:) = reshape([1 .3-.1j .2+.1j .9],1,2,2);
            taps(4,:,:) = .08j*taps(1,:,:);
            channel = complex(zeros(numel(cfg.ActiveCarriers),2,2));
            for user = 1:2
                for antenna = 1:2
                    response = fftshift(fft(taps(:,user,antenna),cfg.Nfft));
                    channel(:,user,antenna) = response(cfg.ActiveCarriers+cfg.Nfft/2+1);
                end
            end
            [w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            for user = 1:2
                iq = complex(zeros(size(wave,1),1));
                for antenna = 1:2, iq = iq+filter(taps(:,user,antenna),1,wave(:,antenna)); end
                out = sdr.ofdm.muFastDataReceive([zeros(71,1);iq;zeros(90,1)],cfg,user,100,token);
                testCase.assertTrue(out.Valid,out.Failure);
                testCase.assertTrue(out.CSIValid);
                testCase.verifyEqual(out.Channel,reshape(channel(:,user,:),[],2)*meta.TxScale,'AbsTol',1e-10);
                testCase.verifyEqual(out.Bits,meta.Reference{user}.Bits);
            end
        end
        function badPayloadDoesNotInvalidateChannelTraining(testCase)
            [cfg,h,w,selected,token] = fixture();
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            iq = wave*h(1,:).';
            first = meta.HeaderSamples+meta.PhysicalTrainingSamples+4*(cfg.Nfft+cfg.CyclicPrefix)+1;
            iq(first:first+cfg.Nfft+cfg.CyclicPrefix-1) = 0;
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,100,token);
            testCase.verifyTrue(out.HeaderValid);
            testCase.verifyTrue(out.CSIValid);
            testCase.verifyFalse(out.PayloadCRCValid);
            testCase.verifyEqual(out.Channel,repmat(h(1,:)*meta.TxScale,numel(cfg.ActiveCarriers),1),'AbsTol',1e-10);
        end
        function incompleteDataWaitsForRemainder(testCase)
            [cfg,h,w,selected,token] = fixture();
            [wave,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            iq = [zeros(37,1);wave*h(1,:).'];
            out = sdr.ofdm.muFastDataReceive(iq(1:37+meta.HeaderSamples+meta.PhysicalTrainingSamples),cfg,1,100,token);
            testCase.verifyTrue(out.HeaderValid);
            testCase.verifyFalse(out.CSIValid);
            testCase.verifyEqual(out.ConsumedSamples,37);
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,100,token);
            testCase.verifyTrue(out.Valid);
            testCase.verifyTrue(out.CSIValid);
        end
        function versionAndSessionRemainStrict(testCase)
            [cfg,h,w,selected,token] = fixture();
            wave = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            iq = wave*h(1,:).';
            wrong = cfg; wrong.Fast.EmbeddedCSI = false;
            out = sdr.ofdm.muFastDataReceive(iq,wrong,1,100,token);
            testCase.verifyFalse(out.HeaderValid);
            testCase.verifyFalse(out.CSIValid);
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,102,token);
            testCase.verifyFalse(out.HeaderValid);
            out = sdr.ofdm.muFastDataReceive(iq,cfg,1,100,uint32([1 2 3 5]));
            testCase.verifyFalse(out.HeaderValid);
            testCase.verifyFalse(out.CSIValid);
            wave = sdr.ofdm.muFastDataTransmit(wrong,w,selected,[1 1],100,token);
            out = sdr.ofdm.muFastDataReceive(wave*h(1,:).',cfg,1,100,token);
            testCase.verifyFalse(out.HeaderValid);
        end
        function scheduledSequenceDiscoveryIsBounded(testCase)
            [cfg,h,w,selected,token] = fixture();
            for sequence = [102 101 106 98]
                wave = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],sequence,token);
                out = sdr.ofdm.muFastDataReceive(wave*h(1,:).',cfg,1,[],token);
                expected = sequence==102;
                testCase.verifyEqual(out.HeaderValid,expected);
                testCase.verifyEqual(out.CSIValid,expected);
                if expected, testCase.verifyEqual(out.Sequence,sequence); end
            end
        end
        function disabledModeRetainsLegacyWaveform(testCase)
            [cfg,h,w,selected,token] = fixture();
            cfg.Fast = rmfield(cfg.Fast,'EmbeddedCSI');
            [legacy,meta] = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            cfg.Fast.EmbeddedCSI = false;
            explicit = sdr.ofdm.muFastDataTransmit(cfg,w,selected,[1 1],100,token);
            testCase.verifyEqual(explicit,legacy);
            testCase.verifyEqual(meta.Version,1);
            testCase.verifyEqual(meta.PhysicalTrainingSamples,0);
            out = sdr.ofdm.muFastDataReceive(legacy*h(1,:).',cfg,1,100,token);
            testCase.verifyTrue(out.Valid);
            testCase.verifyEqual(out.CFODeltaHz,0);
            testCase.verifyEqual(out.CFOHz,out.HeaderCFOHz);
            testCase.verifyFalse(out.CSIValid);
            testCase.verifyEmpty(out.Channel);
        end
    end
end

function [cfg,h,w,selected,token] = fixture()
cfg = sdr.ofdm.muFastConfig(); cfg.Fast.EmbeddedCSI = true;
cfg.MU.Precoder = "zf";
cfg.MURadio.ChannelTimingBackoff = 0;
h = [1 .25+.2j;.3-.15j .9*exp(.7j)];
channel = repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
[w,selected] = sdr.ofdm.muPrecode(channel,[true true],cfg.MU);
token = uint32([1 2 3 4]);
end
