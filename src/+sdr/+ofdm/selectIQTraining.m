function [estimate,quality] = selectIQTraining(copies,maxNMSE)
%SELECTIQTRAINING Choose mutually consistent training copies, without payload.
arguments
    copies (:,:) double {mustBeFinite,mustBeNonempty}
    maxNMSE (1,1) double {mustBePositive,mustBeFinite} = 0.01
end
count = size(copies,2);
assert(any(count==[1 3]),'sdr:ofdm:IQTrainingCopies', ...
    'Expect one legacy copy or three protected training copies.');
quality = struct('Accepted',true,'NMSE',NaN,'CopiesUsed',false(1,count));
if count==1
    estimate = copies(:,1);
    quality.CopiesUsed(1) = true;
    return;
end
pairs = [1 2;1 3;2 3];
distance = zeros(3,1);
for k = 1:3
    first = copies(:,pairs(k,1));
    second = copies(:,pairs(k,2));
    distance(k) = mean(abs(first-second).^2) ...
        /max(mean((abs(first).^2+abs(second).^2)/2),realmin);
end
[quality.NMSE,best] = min(distance);
quality.Accepted = quality.NMSE<=maxNMSE;
estimate = complex(zeros(size(copies,1),1));
if quality.Accepted
    quality.CopiesUsed(pairs(best,:)) = true;
    if all(distance<=maxNMSE)
        quality.CopiesUsed(:) = true;
    end
    estimate = mean(copies(:,quality.CopiesUsed),2);
end
end
