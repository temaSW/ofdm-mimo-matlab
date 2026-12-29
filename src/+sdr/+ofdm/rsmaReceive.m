function decoded = rsmaReceive(grid,effectiveChannel,orders,active)
%RSMARECEIVE Hard symbol-layer common-first SIC without FEC or CRC gating.
% Grid: tone x symbol for ONE UE. Effective channel: tone x 3.
if nargin<3, orders=[4 4]; end
if nargin<4, active=[true true]; end
validateattributes(orders,{'numeric'},{'size',[1 2]});
validateattributes(active,{'logical'},{'size',[1 2]});
for order=orders, sdr.ofdm.constellation(order); end
validateattributes(grid,{'double'},{'finite','nonempty','2d'});
validateattributes(effectiveChannel,{'double'}, ...
    {'finite','size',[size(grid,1) 3]});
common = complex(zeros(size(grid)));
private = complex(zeros(size(grid)));
residual = grid;
commonActive = active(1) & abs(effectiveChannel(:,1))>0;
privateActive = active(2) & abs(effectiveChannel(:,2))>0;
commonEqualized=complex(zeros(size(grid)));
privateBefore=complex(zeros(size(grid)));
privateEqualized=complex(zeros(size(grid)));
commonEqualized(commonActive,:)=grid(commonActive,:)./effectiveChannel(commonActive,1);
common(commonActive,:) = decide(commonEqualized(commonActive,:),orders(1));
residual = residual-effectiveChannel(:,1).*common;
% The caller orders columns as common, own private, other private.
privateBefore(privateActive,:)=grid(privateActive,:)./effectiveChannel(privateActive,2);
privateEqualized(privateActive,:)=residual(privateActive,:)./effectiveChannel(privateActive,2);
private(privateActive,:) = decide(privateEqualized(privateActive,:),orders(2));
decoded = struct('CommonSymbols',common,'PrivateSymbols',private, ...
    'CommonEqualized',commonEqualized,'PrivateEqualized',privateEqualized, ...
    'PrivateBeforeSIC',privateBefore,'Residual',residual, ...
    'CommonActive',commonActive,'PrivateActive',privateActive);
end

function symbols = decide(values,order)
if isempty(values), symbols=values; return; end
if order==4
    symbols = ((2*(real(values)>=0)-1)+1j*(2*(imag(values)>=0)-1))/sqrt(2);
elseif order==2
    symbols = complex(2*(real(values)>=0)-1);
else
    symbols=reshape(sdr.ofdm.modulate(sdr.ofdm.demodulate(values,order),order),size(values));
end
end
