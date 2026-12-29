function design = rsmaPrecode(channel,options)
%RSMAPRECODE ZF private beams, dominant right-SVD common beam, grid search.
validateattributes(channel,{'double'},{'nonempty','finite','size',[NaN 2 2]});
validateattributes(options.TotalGridPower,{'numeric'},{'scalar','real','finite','positive'});
validateattributes(options.PowerSearchSteps,{'numeric'}, ...
    {'scalar','integer','>=',1,'<=',1000});
validateattributes(options.MinRelativeSingularValue,{'numeric'}, ...
    {'scalar','real','finite','positive','<=',1});
% Validate the noise contract before evaluating candidates.
n = size(channel,1);
sdr.ofdm.rsmaRates(channel,complex(zeros(n,2,3)),options.NoiseVariance);
directions = complex(zeros(n,2,3));
rankUsable = true;
if isfield(options,'QPC'), options.QPC.mark('BeamsBegin',options.Sequence); end
condition=inf(n,1);
for k = 1:n
    h = reshape(channel(k,:,:),2,2);
    [~,s,v] = svd(h);
    if s(2,2)>0, condition(k)=s(1,1)/s(2,2); end
    directions(k,:,1) = v(:,1).';
    usable = s(1,1)>0 && s(2,2)/s(1,1)>=options.MinRelativeSingularValue;
    rankUsable = rankUsable && usable;
    if usable
        zf = h\eye(2);
        zf = zf./vecnorm(zf);
        % Match each UE's private phase to its own effective common phase.
        % A scalar per column preserves the ZF null and unit beam power.
        common = h*v(:,1);
        own = diag(h*zf);
        rotation = ones(2,1);
        use = min(abs(common),abs(own)) > eps(s(1,1));
        rotation(use) = exp(1j*(angle(common(use))-angle(own(use))));
        directions(k,:,2:3) = zf.*rotation.';
    end
end
steps = options.PowerSearchSteps;
if isfield(options,'QPC'), options.QPC.mark('BeamsEnd',options.Sequence); end
fractions = zeros((steps+1)*(steps+2)/2,3);
index = 0;
for common = 0:steps
    for private1 = 0:steps-common
        index = index+1;
        fractions(index,:) = [common private1 steps-common-private1]/steps;
    end
end
if ~rankUsable
    % A rank-deficient pseudo-inverse is not ZF: use common-only transmission.
    directions(:,:,2:3) = 0;
    fractions = [1 0 0];
end
if isfield(options,'Goodput')
    if isfield(options,'QPC'), options.QPC.mark('SearchBegin',options.Sequence); end
    design=sdr.ofdm.rsmaGoodputSearch(channel,directions,fractions,options);
    if isfield(options,'QPC'), options.QPC.mark('SearchEnd',options.Sequence); end
    design.CommonOnlyFallback=~rankUsable;
    design.ConditionNumber=median(condition(options.Goodput.DataPositions));
    return
end
powers = fractions*options.TotalGridPower;
commonSE = zeros(size(powers,1),2); privateSE = commonSE;
noise = reshape(options.NoiseVariance,1,[])+zeros(1,2);
for k = 1:n
    gain = abs(reshape(channel(k,:,:),2,2)*reshape(directions(k,:,:),2,3)).^2;
    for u = 1:2
        received = powers.*gain(u,:);
        commonSE(:,u) = commonSE(:,u)+log2(1+received(:,1)./ ...
            (sum(received(:,2:3),2)+noise(u)))/n;
        privateSE(:,u) = privateSE(:,u)+log2(1+received(:,u+1)./ ...
            (received(:,4-u)+noise(u)))/n;
    end
end
scores = min(commonSE,[],2)+sum(privateSE,2);
[~,best] = max(scores); % First grid point wins an exact tie.
weights = directions.*reshape(sqrt(powers(best,:)),1,1,3);
design = struct('Weights',weights,'Directions',directions, ...
    'PowerFractions',fractions(best,:),'StreamPower',powers(best,:), ...
    'CommonOnlyFallback',~rankUsable, ...
    'Rates',sdr.ofdm.rsmaRates(channel,weights,noise), ...
    'Search',struct('PowerFractions',fractions,'SumSE',scores,'BestIndex',best));
end
