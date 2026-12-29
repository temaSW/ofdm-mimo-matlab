function row=rsmaCycleSummary(b)
%RSMACYCLESUMMARY One completed BS cycle, without IQ or precoder matrices.
snr=[NaN NaN]; evm=NaN(2,2); state=NaN(2,2);
for u=1:2
    if ~isempty(b.CSI{u})
        report=b.CSI{u};
        snr(u)=10*log10(mean(abs(report.H(:)).^2)/report.Noise);
    end
    if ~isempty(b.Status{u})
        evm(u,:)=100*b.Status{u}.EVM; state(u,:)=b.Status{u}.State;
    end
end
power=NaN(1,3); se=NaN;
if ~isempty(b.Design), power=b.Design.PowerFractions; se=b.Design.Rates.SumSE; end
row=struct('Sequence',b.Sequence,'UTC',b.UTC,'EndSeconds',b.Duration, ...
    'MissedPhase',b.MissedPhase,'AgeMs',1000*b.Age,'Power',power,'SE',se, ...
    'SNRdB',snr,'Status',state,'EVMPercent',evm,'Delivery',b.Delivery);
row.MCS=nan(1,3); row.PredictedBLER=nan(1,2);
row.Token=b.Token;
row.Bootstrap=b.Bootstrap; row.BootstrapReason=b.BootstrapReason;
row.CSISourceSequence=b.CSISourceSequence;
row.NextCSIReceived=~cellfun(@isempty,b.NextCSI);
row.CSISINRdB=nan(2); row.LTFSINRdB=nan(2);
row.LTFPrivateSIRdB=nan(1,2); row.LTFMUIINRdB=nan(1,2);
row.LTFMUIPower=nan(1,2); row.LTFNoisePower=nan(1,2); row.LTFExcessMUIPower=nan(1,2);
if isfield(b.Design,'CSISINRdB'), row.CSISINRdB=b.Design.CSISINRdB; end
row.ExpectedUserBits=nan(1,2); row.Served=false(1,2);
row.ChannelCorrelation=NaN; row.ConditionNumber=NaN; row.ZFLossDB=NaN;
row.ZFLeakageFraction=nan(1,2); row.PredictedMUIPower=nan(1,2);
row.PrivateMarginDB=nan(1,2); row.PrivateLossDB=nan(1,2); row.QPSKOnly=false(1,2);
row.ModeExpectedBits=nan(1,4); row.ModeGoodputKbps=nan(1,4);
if ~isempty(b.Design) && isfield(b.Design,'MCS')
    row.MCS=b.Design.MCS; row.PredictedBLER=b.Design.MessageBLER;
    row.ExpectedUserBits=b.Design.ExpectedUserBits; row.Served=b.Design.UserBits>0;
    if isfield(b.Design,'ZFLeakageFraction')
        row.ZFLeakageFraction=b.Design.ZFLeakageFraction;
        row.PredictedMUIPower=b.Design.PredictedMUIPower;
    end
    if isfield(b.Design,'PrivateMarginDB')
        row.PrivateMarginDB=b.Design.PrivateMarginDB;
        row.PrivateLossDB=b.Design.PrivateLossDB;
        row.QPSKOnly=b.Design.QPSKOnly;
    end
    if isfield(b.Design,'ModeGoodputKbps')
        row.ChannelCorrelation=b.Design.ChannelCorrelation;
        row.ConditionNumber=b.Design.ConditionNumber;
        row.ZFLossDB=b.Design.ZFLossDB;
        row.ModeExpectedBits=b.Design.ModeExpectedBits;
        row.ModeGoodputKbps=b.Design.ModeGoodputKbps;
    end
end
end
