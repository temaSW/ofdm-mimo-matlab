function [bits,crcValid,iterations,ddEVM]=rsmaNRDecode(equalized,precision,plan,scramble,trace,seq,source)
%RSMANRDECODE Weight max-log LLRs by post-equalizer precision per carrier.
validateattributes(equalized,{'double'},{'finite','2d','numel',plan.CodedBits/plan.BitsPerSymbol});
validateattributes(precision,{'double'},{'column','real','finite','nonnegative','numel',size(equalized,1)});
llr=nrSymbolDemodulate(equalized(:),plan.Modulation,1);
if nargout>=4
    % Hard decisions before descrambling give DD-EVM even on a failed TB.
    ref=nrSymbolModulate(int8(llr<0),plan.Modulation);
    ddEVM=norm(equalized(:)-ref)/norm(ref);
end
llr=reshape(llr,plan.BitsPerSymbol,[],size(equalized,2)).*precision.';
llr=max(-50,min(50,llr(:)));
if scramble
    mask=sdr.ofdm.scrambleBits(false(size(llr)));
    llr(mask)=-llr(mask);
end
info=plan.Info;
map=sdr.ofdm.rsmaNRRateMap(plan);
if isempty(map)
    soft=nrRateRecoverLDPC(llr,plan.TransportBits,plan.Rate,0,plan.Modulation,1);
else
    soft=map.Template;
    soft(map.Order)=llr;
end
if nargin>=7 && ~isempty(trace), trace.mark('LDPCBegin',seq,trace.User,source); end
[blocks,iterations]=nrLDPCDecode(soft,info.BGN,12,'Algorithm','Normalized min-sum');
if nargin>=7 && ~isempty(trace), trace.mark('LDPCEnd',seq,trace.User,source,max(iterations(:))); end
[tb,cbError]=nrCodeBlockDesegmentLDPC(blocks,info.BGN,plan.TransportBits+info.L);
[raw,tbError]=nrCRCDecode(tb,info.CRC);
bits=logical(raw);
crcValid=~any(cbError(:)) && tbError==0;
end
