function [discarded,lastIndex] = muFastDiscardRX(engine,count,now,lastIndex,readBlock,onDiscard,canContinue,checkIndex)
%MUFASTDISCARDRX Bounded deliberate RX loss; never hides native index gaps.
% The owner must have no externally pending TX before calling this function.
validateattributes(count,{'double'},{'scalar','integer','>=',0,'<=',64});
discarded=0;
if count==0 || ~engine.canDiscardRX(), return; end
% Release queue space before resetting PHY or capturing discarded IQ.
blocks=cell(1,count); metadata=cell(1,count);
try
    for k=1:count
        if ~canContinue(), break; end
        [iq,meta]=readBlock();
        if isempty(iq), break; end
        if nargin<8
            assert(lastIndex==0 || meta.Index==lastIndex+1, ...
                'sdr:ofdm:MUFastGap','RX block index discontinuity during deliberate discard.');
        else
            checkIndex(meta,lastIndex);
        end
        lastIndex=meta.Index; discarded=discarded+1;
        blocks{discarded}=iq; metadata{discarded}=meta;
    end
catch failure
    finishDiscard();
    rethrow(failure);
end
finishDiscard();
    function finishDiscard()
        if discarded==0, return; end
        assert(engine.discardRX(now),'sdr:ofdm:MUFastDiscard','RX discard state changed before drain.');
        for index=1:discarded
            onDiscard(blocks{index},metadata{index});
        end
    end
end
