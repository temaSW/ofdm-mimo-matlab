function [weights,selected] = muPrecode(channel,available,options)
%MUPRECODE Select MU or one user and normalize total per-tone grid power.
normalization = "total-power";
if isfield(options,'PrecoderNormalization')
    normalization = string(options.PrecoderNormalization);
end
assert(isscalar(normalization) && any(normalization==["total-power","equal-stream-power"]), ...
    'sdr:ofdm:MUPrecoderNormalization','Unsupported precoder normalization.');
alphaMode="absolute";
if isfield(options,'AlphaMode'), alphaMode=string(options.AlphaMode); end
assert(isscalar(alphaMode) && any(alphaMode==["absolute","relative"]), ...
    'sdr:ofdm:MUAlphaMode','Select absolute or relative RZF alpha.');
if options.Precoder=="rzf"
    validateattributes(options.Alpha,{'numeric'},{'scalar','real','finite','nonnegative'});
end
rankFallbackEnabled=true;
if isfield(options,'RankFallbackEnabled')
    validateattributes(options.RankFallbackEnabled,{'logical'},{'scalar'});
    rankFallbackEnabled=options.RankFallbackEnabled;
end
count = size(channel,1);
weights = complex(zeros(count,2,2));
selected = false(1,2);
users = find(available);
if isempty(users), return; end
if numel(users)==2 && rankFallbackEnabled
    usable = true;
    for k = 1:count
        h = reshape(channel(k,:,:),2,2);
        values = svd(h);
        usable = usable && values(1)>0 && ...
            values(2)/values(1)>=options.MinRelativeSingularValue;
    end
    if ~usable
        energy = squeeze(sum(sum(abs(channel).^2,1),3));
        [~,users] = max(energy);
    end
end
selected(users) = true;
for k = 1:count
    h = reshape(channel(k,:,:),2,2);
    if numel(users)==2
        if options.Precoder=="zf"
            % SVD avoids singular normal equations when rank fallback is disabled.
            v = pinv(h);
        else
            alpha=options.Alpha;
            gram=h*h';
            if alphaMode=="relative", alpha=alpha*real(trace(gram))/2; end
            if alpha==0, v=pinv(h);
            else, v=h'/(gram+alpha*eye(2)); end
        end
    else
        v = complex(zeros(2));
        v(:,users) = h(users,:)';
    end
    if normalization=="equal-stream-power"
        % Scale user beams, not physical TX rows, to preserve spatial nulls.
        for user = users
            power = sum(abs(v(:,user)).^2);
            if power>0
                weights(k,:,user) = v(:,user).'*sqrt(options.TotalGridPower/(numel(users)*power));
            end
        end
    else
        power = sum(abs(v(:)).^2);
        if power>0
            weights(k,:,:) = v*sqrt(options.TotalGridPower/power);
        end
    end
end
end
