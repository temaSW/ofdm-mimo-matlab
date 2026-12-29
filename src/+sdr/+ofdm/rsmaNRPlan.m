function plan=rsmaNRPlan(numSymbols,order,rate)
%RSMANRPLAN One custom RSMA transport block per active stream, RV0, one layer.
validateattributes(numSymbols,{'double'},{'scalar','integer','positive','finite'});
validateattributes(rate,{'double'},{'scalar','real','finite','>',0,'<',1});
names=["BPSK" "QPSK" "16QAM" "64QAM" "256QAM" "1024QAM"];
index=find(order==[2 4 16 64 256 1024],1);
assert(~isempty(index),'sdr:ofdm:RSMAOrders','Invalid NR modulation.');
% Keep the returned plan compact: it is part of the stored TX reference.
persistent plans
if isempty(plans), plans=cell(6,31,2); end
slot=32*rate;
page=1+(numSymbols==12288);
cacheable=(numSymbols==1536 || page==2) && slot==fix(slot) && slot>=1 && slot<=31;
if cacheable && ~isempty(plans{index,slot,page})
    plan=plans{index,slot,page}; return
end
G=numSymbols*log2(order);
A=8*floor(G*rate/8);
assert(A>=152,'sdr:ofdm:RSMATBSize','Transport block cannot hold the 146-bit identity.');
info=nrDLSCHInfo(A,rate);
assert(A+info.L+info.C*info.Lcb<=G,'sdr:ofdm:RSMATBSize','Insufficient space for CRC.');
plan=struct('Modulation',names(index),'BitsPerSymbol',log2(order), ...
    'Rate',rate,'CodedBits',G,'TransportBits',A,'Info',info);
if cacheable, plans{index,slot,page}=plan; end
end
