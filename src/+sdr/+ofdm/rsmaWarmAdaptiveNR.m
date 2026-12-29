function stats=rsmaWarmAdaptiveNR(cfg,nowFcn,epoch,settings)
% One channel realization exercises only a few LDPC block sizes. Run
% the full table twice to detect expensive first use after switching.
if nargin==1
    clock=tic; nowFcn=@()toc(clock); epoch=0;
    settings=sdr.ofdm.muFastReadinessConfig();
end
t=sdr.ofdm.rsmaMCS32();
n=numel(cfg.RSMA.Goodput.DataPositions);
stats=struct('MCS',0:numel(t.M)-1,'Seconds',zeros(2,numel(t.M)));
for pass=1:2
    for k=1:numel(t.M)
        assert(nowFcn()-epoch<settings.MaxSeconds,'sdr:ofdm:RSMAWarm','MCS warmup exceeded readiness budget.');
        timer=tic;
        plan=sdr.ofdm.rsmaNRPlan(n*cfg.NumDataSymbols,t.M(k),t.R(k));
        bits=mod((1:plan.TransportBits).',7)<3;
        symbols=sdr.ofdm.rsmaNREncode(bits,plan,cfg.PayloadScrambling);
        [decoded,ok,~,evm]=sdr.ofdm.rsmaNRDecode(reshape(symbols,n,[]), ...
            1e3*ones(n,1),plan,cfg.PayloadScrambling);
        stats.Seconds(pass,k)=toc(timer);
        assert(ok && isequal(decoded,bits) && isfinite(evm),'sdr:ofdm:RSMAWarm', ...
            'NR loopback failed for MCS %d.',k-1);
    end
end
end
