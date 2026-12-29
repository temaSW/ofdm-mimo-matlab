classdef TestMIMOEqualizerWeights < matlab.unittest.TestCase
    %TESTMIMOEQUALIZERWEIGHTS Cached frame equalizers preserve the scalar PHY.
    methods (Test)
        function cachedWeightsMatchOriginalMMSEAndZF(testCase)
            cfg = sdr.ofdm.mimoConfig();
            stream = RandStream('mt19937ar','Seed',183);
            y = randn(stream,2,32)+1j*randn(stream,2,32);
            channels = cat(3,[1 .3j;-.2 .8],[.02 .003;.001 .004]);
            for mode = ["mmse","zf"]
                cfg.MIMO.Equalizer = mode;
                for index = 1:size(channels,3)
                    H = channels(:,:,index);
                    for noiseVariance = [0 1e-5 .01]
                        [~,sinr,usable,~,weights] = sdr.ofdm.mimoEqualize(y(:,1),H,noiseVariance,cfg);
                        testCase.assertTrue(usable);
                        effective = cfg.MIMO.TxScale*H;
                        lambda = noiseVariance;
                        if mode=="zf", lambda = 0; end
                        W = (effective'*effective+lambda*eye(2))\effective';
                        G = W*effective;
                        expected = (W*y)./diag(G);
                        testCase.verifyEqual(weights*y,expected,'AbsTol',1e-10);
                        for symbol = 1:size(y,2)
                            [scalar,scalarSINR] = sdr.ofdm.mimoEqualize(y(:,symbol),H,noiseVariance,cfg);
                            testCase.verifyEqual(weights*y(:,symbol),scalar,'AbsTol',1e-10);
                            testCase.verifyEqual(scalarSINR,sinr);
                        end
                    end
                end
            end
        end

        function unusableChannelNeverProvidesNonzeroWeights(testCase)
            cfg = sdr.ofdm.mimoConfig();
            [~,~,usable,~,weights] = sdr.ofdm.mimoEqualize(ones(2,1),ones(2),0,cfg);
            testCase.verifyFalse(usable);
            testCase.verifyEqual(weights,complex(zeros(2)));
            cfg.MIMO.NoiseGateSigma = 3;
            [~,~,usable,~,weights] = sdr.ofdm.mimoEqualize(ones(2,1),.01*eye(2),.01,cfg);
            testCase.verifyFalse(usable);
            testCase.verifyEqual(weights,complex(zeros(2)));
        end
    end
end
