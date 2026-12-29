classdef TestMUFastACM < matlab.unittest.TestCase
    methods (Test)
        function outerLoopSuppressesRepeatedHighSINRCRCProbes(testCase)
            before=rng;
            enabled=outerLoopRun(true); disabled=outerLoopRun(false);
            testCase.verifyEqual(enabled.NACKs,1);
            testCase.verifyGreaterThanOrEqual(disabled.NACKs,4);
            testCase.verifyEqual(enabled.MCS(2:end),3*ones(1,19));
            testCase.verifyEqual(enabled.Margins(1),3);
            testCase.verifyEqual(enabled.Margins(end),3-19*(3*.01/.99),'AbsTol',1e-10);
            testCase.verifyEqual(disabled.Margins,zeros(1,20));
            testCase.verifyEqual(enabled.Final.ACM.Policy.ACKStepDb,3*.01/.99,'AbsTol',1e-12);
            testCase.verifyEqual(enabled.Final.ACM.Policy.TargetPER,.01);
            testCase.verifyEqual(enabled.Final.ACM.Policy.MaxMarginDb,12);
            testCase.verifyEqual(enabled.Final.ACM.EffectiveSINRdB, ...
                enabled.Final.ACM.SmoothedSINRdB-enabled.Final.ACM.MarginDb,'AbsTol',1e-12);
            testCase.verifyEqual(rng,before);
        end
        function outerLoopBoundsAndExplicitPolicyAreRecorded(testCase)
            cfg=sdr.ofdm.muFastLiveConfig(DurationSeconds=2,CycleIntervalSeconds=.2);
            cfg.Fast.EmbeddedCSI=true; cfg.Adaptive.SNRSmoothingSeconds=0;
            cfg.Adaptive.CRCOuterLoopEnabled=true;
            cfg.Adaptive.CRCOuterLoopNACKStepDb=1;
            cfg.Adaptive.CRCOuterLoopTargetPER=.5;
            cfg.Adaptive.CRCOuterLoopMaxMarginDb=2.5;
            [h,w]=channel(cfg); ue=sdr.ofdm.MUFastUE(cfg,1); ue.begin(0);
            expected=[1 2 2.5 2.5 2.5 1.5 .5 0 0];
            for cycle=1:numel(expected)
                [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,[true true], ...
                    [0 1],cfg.Fast.Sequence+2*(cycle-1),cfg.Fast.SessionToken);
                iq=wave*h(1,:).';
                if cycle<=5
                    first=meta.HeaderSamples+8*(cfg.Nfft+cfg.CyclicPrefix)+1;
                    iq(first:first+cfg.Nfft+cfg.CyclicPrefix-1)=0;
                end
                ue.push(iq,.2*cycle); ue.takeTX(); snapshot=ue.snapshot();
                testCase.verifyEqual(snapshot.ACM.MarginDb,expected(cycle),'AbsTol',1e-12);
                testCase.verifyEqual(snapshot.ACM.Policy.ACKStepDb,1);
                testCase.verifyEqual(snapshot.ACM.Policy.MaxMarginDb,2.5);
            end
            live=ue.liveSnapshot(1.8);
            testCase.verifyEqual(live.ACM,snapshot.ACM);
            testCase.verifyFalse(isfield(live.Users,'ACM'));
        end
        function invalidOuterLoopPolicyFailsBeforeExchange(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.Adaptive.CRCOuterLoopTargetPER=1;
            testCase.verifyError(@()sdr.ofdm.MUFastUE(cfg,1),'MATLAB:notLess');
        end
        function payloadNACKBacksOffAndRequiresSuccessfulRecoveryACKs(testCase)
            cfg=sdr.ofdm.muFastLiveConfig(DurationSeconds=2,CycleIntervalSeconds=.2);
            cfg.Fast.EmbeddedCSI=true; cfg.Adaptive.SNRSmoothingSeconds=0;
            cfg.Adaptive.FeedbackTimeoutCycles=2;
            [h,w]=channel(cfg); ue=sdr.ofdm.MUFastUE(cfg,1); ue.begin(0);
            % High training SINR must not promote a CRC-failed payload.
            modes=[4 3 3 3]; recommendations=[3 3 3 5];
            for cycle=1:4
                sequence=cfg.Fast.Sequence+2*(cycle-1);
                [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,[true true], ...
                    [modes(cycle) 1],sequence,cfg.Fast.SessionToken);
                iq=wave*h(1,:).';
                if cycle==1
                    first=meta.HeaderSamples+8*(cfg.Nfft+cfg.CyclicPrefix)+1;
                    iq(first:first+cfg.Nfft+cfg.CyclicPrefix-1)=0;
                end
                ue.push(iq,.2*cycle); ue.takeTX(); snapshot=ue.liveSnapshot(.2*cycle);
                testCase.verifyEqual(snapshot.Users.Valid,cycle~=1);
                testCase.verifyGreaterThan(snapshot.Users.SINRdB,40);
                testCase.verifyEqual(snapshot.Users.RecommendedMCS,recommendations(cycle));
            end
        end
        function nonselectedTrainingPreservesMCSRecoveryHold(testCase)
            cfg=sdr.ofdm.muFastLiveConfig(DurationSeconds=2,CycleIntervalSeconds=.2);
            cfg.Fast.EmbeddedCSI=true; cfg.Adaptive.SNRSmoothingSeconds=0;
            [h,w]=channel(cfg); ue=sdr.ofdm.MUFastUE(cfg,1); ue.begin(0);
            modes=[1 0 0 0]; selected={[true true],[false true],[true true],[true true]};
            for cycle=1:4
                [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,selected{cycle}, ...
                    [modes(cycle) 1],cfg.Fast.Sequence+2*(cycle-1),cfg.Fast.SessionToken);
                iq=wave*h(1,:).';
                if cycle==1 || cycle==4
                    first=meta.HeaderSamples+8*(cfg.Nfft+cfg.CyclicPrefix)+1;
                    iq(first:first+cfg.Nfft+cfg.CyclicPrefix-1)=0;
                end
                ue.push(iq,.2*cycle); ue.takeTX(); snapshot=ue.liveSnapshot(.2*cycle);
                testCase.verifyEqual(snapshot.Users.RecommendedMCS,0);
            end
        end
        function allSchemesDecodeIndependentPayloadsAtSameDuration(testCase)
            cfg=sdr.ofdm.muFastConfig(); [h,w]=channel(cfg); lengths=zeros(1,6);
            for m=0:5
                modes=[m 5-m];
                [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,[true true],modes,100,cfg.Fast.SessionToken);
                lengths(m+1)=size(wave,1);
                for user=1:2
                    rx=sdr.ofdm.muFastDataReceive(wave*h(user,:).',cfg,user,100,cfg.Fast.SessionToken);
                    testCase.assertTrue(rx.Valid,rx.Failure);
                    testCase.verifyEqual(rx.MCS,modes(user));
                    testCase.verifyEqual(rx.Bits,meta.Reference{user}.Bits);
                end
                testCase.verifyLessThanOrEqual(meta.TxPeak,.4);
                testCase.verifyLessThanOrEqual(meta.CombinedRMS,.08);
            end
            testCase.verifyEqual(lengths,repmat(lengths(1),1,6));
        end
        function recommendationsArePerUserAndBoundToCurrentACK(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.Fast.MaxCycles=3;
            [h,~]=channel(cfg); bs=sdr.ofdm.MUFastState(cfg,'bs'); bs.begin(0);
            prime(bs,cfg,h,100,.01);
            wrong=feedback(cfg,h,[4 0],100+32768+2);
            bs.push(wrong,.02); testCase.verifyEqual(bs.CurrentMCS,[1 1]);
            wrongCfg=cfg; wrongCfg.Fast.SessionToken=uint32([5 6 7 8]);
            bs.push(feedback(wrongCfg,h,[4 0],100+32768),.03);
            testCase.verifyEqual(bs.CurrentMCS,[1 1]);
            ack=feedback(cfg,h,[3 0],100+32768); first=ack; first(:,2)=0;
            bs.push(first,.04); testCase.verifyEqual(bs.CurrentMCS,[3 1]);
            bs.push(first,.05); testCase.verifyEqual(bs.MCSChanges,[1 0]);
            bs.push(ack,.06); testCase.verifyEqual(bs.CurrentMCS,[3 0]);
            bs.push(ack,.07); testCase.verifyEqual(bs.MCSChanges,[1 1]);
            prime(bs,cfg,h,102,.08);
            state=bs.snapshot(); testCase.verifyEqual(state.PartialReports(1).Valid,false);
            testCase.verifyEqual(state.NextMCS,[3 0]);
            % The new frame carries the independent modes, not only a GUI value.
            testCase.verifyEqual(state.Phase,"ack");
        end
        function missingACKKeepsLastModesAndContinues(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.MU.InitialMCS=3; cfg.Fast.MaxCycles=3;
            [h,~]=channel(cfg); bs=sdr.ofdm.MUFastState(cfg,'bs'); bs.begin(0);
            prime(bs,cfg,h,100,.01); bs.poll(.6);
            testCase.verifyEqual(bs.CurrentMCS,[3 3]);
            prime(bs,cfg,h,102,.61); bs.poll(1.2);
            testCase.verifyEqual(bs.CurrentMCS,[3 3]);
            testCase.verifyEqual(bs.MCSChanges,[0 0]);
            testCase.verifyFalse(bs.Done); testCase.verifyEqual(bs.Cycle,3);
            prime(bs,cfg,h,104,1.21);
            bs.push(feedback(cfg,h,[4 2],104+32768),1.22);
            testCase.verifyEqual(bs.CurrentMCS,[4 2]);
        end
        function fixedPolicyIgnoresRecommendations(testCase)
            cfg=sdr.ofdm.muFastConfig(); cfg.MU.AdaptMCS=false; cfg.Fast.MaxCycles=2;
            [h,~]=channel(cfg); bs=sdr.ofdm.MUFastState(cfg,'bs'); bs.begin(0);
            prime(bs,cfg,h,100,.01);
            bs.push(feedback(cfg,h,[5 0],100+32768),.02);
            testCase.verifyEqual(bs.CurrentMCS,[1 1]);
            testCase.verifyEqual(bs.MCSChanges,[0 0]);
        end
        function scalarUEsRecommendFromTheirOwnSINR(testCase)
            cfg=sdr.ofdm.muFastLiveConfig(DurationSeconds=2); cfg.Adaptive.SNRSmoothingSeconds=0;
            cfg.MURadio.SoundingSequences=cfg.Fast.Sequence+[0 1];
            [h,w]=channel(cfg); [pilot,~]=sdr.ofdm.muSounding(cfg);
            scale=min(cfg.Radio.RMSAmplitude/sqrt(mean(sum(abs(pilot).^2,2))), ...
                cfg.Radio.PeakAmplitude/max(abs(pilot(:))))*(1-8*eps);
            [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,[true true],[1 1],100,cfg.Fast.SessionToken);
            peers={sdr.ofdm.MUFastUE(cfg,1),sdr.ofdm.MUFastUE(cfg,2)};
            random=RandStream('mt19937ar','Seed',317);
            for user=1:2
                ue=peers{user}; ue.begin(0); ue.push(pilot*scale*h(user,:).',.01); ue.takeTX();
                iq=wave*h(user,:).';
                if user==2
                    range=meta.HeaderSamples+(1:meta.DataSamples);
                    sigma=sqrt(mean(abs(iq(range)).^2)/10^(6/10)/2);
                    iq(range)=iq(range)+sigma*(randn(random,numel(range),1)+1j*randn(random,numel(range),1));
                end
                ue.push(iq,.02); snap=ue.liveSnapshot(.02);
                testCase.verifyEqual(snap.Users.MCS,1);
                if user==1, testCase.verifyEqual(snap.Users.RecommendedMCS,5);
                else, testCase.verifyEqual(snap.Users.RecommendedMCS,0); end
            end
        end
    end
end
function result=outerLoopRun(enabled)
cfg=sdr.ofdm.muFastLiveConfig(DurationSeconds=4,CycleIntervalSeconds=.2);
cfg.Fast.EmbeddedCSI=true; cfg.Adaptive.SNRSmoothingSeconds=0;
cfg.Adaptive.CRCOuterLoopEnabled=enabled;
h=[1 .2;.3 1]; leakage=10^(-36.5/20);
weights=h\[1 leakage;leakage 1]; weights=weights/norm(weights,'fro');
w=repmat(reshape(weights,1,2,2),numel(cfg.ActiveCarriers),1,1);
ue=sdr.ofdm.MUFastUE(cfg,1); ue.begin(0);
mcs=4; result=struct('MCS',zeros(1,20),'Margins',zeros(1,20),'NACKs',0,'Final',struct());
for cycle=1:20
    result.MCS(cycle)=mcs;
    [wave,meta]=sdr.ofdm.muFastDataTransmit(cfg,w,[true true], ...
        [mcs 1],cfg.Fast.Sequence+2*(cycle-1),cfg.Fast.SessionToken);
    iq=wave*h(1,:).';
    if mcs>=4
        % Model a payload-only impairment not represented by LTF SINR.
        first=meta.HeaderSamples+8*(cfg.Nfft+cfg.CyclicPrefix)+1;
        iq(first:first+cfg.Nfft+cfg.CyclicPrefix-1)=0;
    end
    ue.push(iq,.2*cycle); ue.takeTX(); snapshot=ue.liveSnapshot(.2*cycle);
    assert(abs(snapshot.Users.SINRdB-36.5)<1e-8,'Expected fixed high training SINR.');
    result.NACKs=result.NACKs+double(~snapshot.Users.Valid);
    result.Margins(cycle)=snapshot.ACM.MarginDb;
    mcs=snapshot.Users.RecommendedMCS;
end
result.Final=ue.snapshot();
end
function [h,w]=channel(cfg)
h=[1 .2;.3 1]; values=repmat(reshape(h,1,2,2),numel(cfg.ActiveCarriers),1,1);
[w,~]=sdr.ofdm.muPrecode(values,[true true],cfg.MU);
end
function prime(bs,cfg,h,sequence,now)
bs.takeTX();
channels={repmat(h(1,:),numel(cfg.ActiveCarriers),1),repmat(h(2,:),numel(cfg.ActiveCarriers),1)};
csi=sdr.ofdm.muFastFeedbackPair(cfg,channels,sequence,cfg.Fast.SessionToken,[false false]);
bs.push(csi,now); [wave,packet]=bs.takeTX();
assert(~isempty(wave) && packet.Kind=="DATA",'Expected a DATA frame.');
for user=1:2
    received=sdr.ofdm.muFastDataReceive(wave*h(user,:).',cfg,user,sequence,cfg.Fast.SessionToken);
    assert(received.HeaderValid && received.MCS==bs.CurrentMCS(user));
end
end
function wave=feedback(cfg,h,modes,sequence)
plan=sdr.ofdm.muFastFeedbackPlan(cfg); wave=complex(zeros(plan.BurstSamples,2));
for user=1:2
    estimate=repmat(h(user,:),numel(cfg.ActiveCarriers),1);
    [part,control]=sdr.ofdm.muFDDFeedbackWaveform(cfg,estimate,user,sequence,cfg.Fast.SessionToken, ...
        true,[],modes(user),10+10*modes(user));
    ref=sdr.ofdm.training(control); index=plan.UserOffsetsSamples(user)+(1:ref.FrameLength);
    wave(index,user)=part(1:ref.FrameLength,user);
end
end
