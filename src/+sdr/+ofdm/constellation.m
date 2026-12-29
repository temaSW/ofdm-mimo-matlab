function [points, labels, mapping] = constellation(order)
%CONSTELLATION Unit-average-power BPSK or square Gray QAM, MSB first.
assert(isscalar(order) && any(order==[2 4 16 64 256 1024]), ...
    'sdr:ofdm:Modulation','Supported orders: 2, 4, 16, 64, 256, 1024.');
persistent pointCache labelCache mappingCache
if isempty(pointCache)
    pointCache = cell(1,6);
    labelCache = cell(1,6);
    mappingCache = cell(1,6);
end
index = find([2 4 16 64 256 1024]==order,1);
if isempty(pointCache{index})
    [pointCache{index},labelCache{index}] = buildConstellation(order);
end
points = pointCache{index};
labels = labelCache{index};
mapping = [];
if nargout>2 && order>2
    if isempty(mappingCache{index})
        % Translate the existing bit labels to MATLAB's physical QAM grid order.
        grid = qammod((0:order-1).',order,'bin',UnitAveragePower=true);
        [~,indices] = min(abs(grid-points.').^2,[],2);
        mappingCache{index} = indices.'-1;
    end
    mapping = mappingCache{index};
end
end

function [points,labels] = buildConstellation(order)
width = log2(order);
labels = false(width,order);
for k = 1:width
    labels(k,:) = bitget(uint16(0:order-1),width-k+1)~=0;
end
if order==2
    points = 1-2*double(labels(:));
    return;
end
axisWidth = width/2;
levels = 2^axisWidth;
coordinates = zeros(2,order);
for axis = 1:2
    gray = zeros(1,order,'uint8');
    for k = 1:axisWidth
        gray = bitor(bitshift(gray,1),uint8(labels((axis-1)*axisWidth+k,:)));
    end
    binary = gray;
    shifted = bitshift(gray,-1);
    while any(shifted)
        binary = bitxor(binary,shifted);
        shifted = bitshift(shifted,-1);
    end
    coordinates(axis,:) = levels-1-2*double(binary);
end
points = (coordinates(1,:)+1j*coordinates(2,:)).'/sqrt(2*(levels^2-1)/3);
end
