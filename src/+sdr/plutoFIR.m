function profile = plutoFIR(factor)
%PLUTOFIR Quantized AD936x FIR; passband/stopband relative to USB IQ Fs.
% RX gain -6 dB compensates sum 2^16; TX sum must compensate interpolation.
arguments
    factor (1,1) double {mustBeMember(factor,[2 4])}
end
persistent cached
if isempty(cached), cached = cell(1,4); end
if isempty(cached{factor})
    h = firpm(127,[0 0.84/factor 1.16/factor 1],[1 1 0 0],[1 10]);
    taps = round(h/sum(h)*65536);
    txTaps = round(h/sum(h)*(32768*factor));
    assert(all(abs([taps,txTaps])<=32767),'sdr:PlutoFIRTaps','FIR coefficient range exceeded.');
    [response,f] = freqz(taps/sum(taps),1,32768,factor);
    pass = 20*log10(abs(response(f<=0.42)));
    stop = -20*log10(max(abs(response(f>=0.58))));
    ripple = max(pass)-min(pass);
    txResponse = freqz(txTaps/sum(txTaps),1,32768,factor);
    txPass = 20*log10(abs(txResponse(f<=0.42)));
    txRipple = max(txPass)-min(txPass);
    txStop = -20*log10(max(abs(txResponse(f>=0.58))));
    assert(ripple<0.25 && stop>50 && txRipple<0.25 && txStop>50,'sdr:PlutoFIRResponse', ...
        'Quantized FIR response failed qualification.');
    text = sprintf('RX 3 GAIN -6 DEC %d\nTX 3 GAIN 0 INT %d\n',factor,factor);
    text = [text,sprintf('%d,%d\n',[txTaps;taps])];
    cached{factor} = struct('Factor',factor,'Taps',taps(:), ...
        'TxTaps',txTaps(:),'RxTaps',taps(:), ...
        'TxDCGain',sum(txTaps)/(32768*factor),'RxDCGain',sum(taps)/65536, ...
        'Config',text,'PassbandFraction',0.42,'StopbandFraction',0.58, ...
        'RippleDb',ripple,'StopbandDb',stop,'RxGainDb',-6,'TxGainDb',0);
    cached{factor}.TxRippleDb = txRipple;
    cached{factor}.TxStopbandDb = txStop;
end
profile = cached{factor};
end
