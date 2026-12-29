function [errors,undetected,elapsed]=rsmaAWGNPoint(plan,scramble,tones,seed,snr,n)
%RSMAAWGNPOINT Count transport-block errors in complex AWGN at one Es/N0.
clock=tic;
stream=RandStream('mt19937ar','Seed',seed);
gamma=10^(snr/10); scale=sqrt(.5/gamma);
precision=gamma*ones(tones,1); errors=0; undetected=0;
for trial=1:n
    bits=rand(stream,plan.TransportBits,1)>.5;
    x=sdr.ofdm.rsmaNREncode(bits,plan,scramble);
    y=x+scale*complex(randn(stream,size(x)),randn(stream,size(x)));
    [d,valid]=sdr.ofdm.rsmaNRDecode(reshape(y,tones,[]),precision,plan,scramble);
    mismatch=~isequal(bits,d);
    errors=errors+(~valid || mismatch);
    undetected=undetected+(valid && mismatch);
end
elapsed=toc(clock);
end
