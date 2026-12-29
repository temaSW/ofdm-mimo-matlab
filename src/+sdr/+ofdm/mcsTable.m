function tableOut = mcsTable()
%MCSTABLE Five-bit MCS namespace; uncoded entries 0 through 5 are enabled.
index = (0:31).';
enabled = index < 6;
modulation = repmat("reserved",32,1);
modulation(1:6) = ["BPSK";"QPSK";"16-QAM";"64-QAM";"256-QAM";"1024-QAM"];
order = NaN(32,1);
order(1:6) = [2;4;16;64;256;1024];
codeRate = NaN(32,1);
codeRate(1:6) = 1;
tableOut = table(index,enabled,modulation,order,log2(order),codeRate, ...
    'VariableNames',{'MCS','Enabled','Modulation','Order','BitsPerSymbol','CodeRate'});
end
