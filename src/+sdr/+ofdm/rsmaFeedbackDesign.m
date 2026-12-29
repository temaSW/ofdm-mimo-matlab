function [design,state]=rsmaFeedbackDesign(reports,p,source,state)
%RSMAFEEDBACKDESIGN Use only complete CSI pairs available at the BS.
% The state belongs to one BS session. Source identifies the measured DATA,
% not the new DATA to be transmitted with these weights.
p.NoiseVariance=[reports{1}.Noise reports{2}.Noise];
h=permute(cat(3,reports{1}.H,reports{2}.H),[1 3 2]);
if isfield(p,'Goodput') && isfield(p.Goodput,'ZFLeakageFraction')
    if ~isempty(state) && ~isequal(p.SessionToken,state.Token), state=[]; end
    q=p.Goodput.ZFLeakageFraction;
    if ~isempty(state) && source==state.Source
        % Reusing a pair is not a new observation of a stationary channel.
        q=state.Fraction;
    elseif ~isempty(state) && source>state.Source
        ix=p.Goodput.DataPositions;
        a=state.H(ix,:,:); b=h(ix,:,:);
        % Squared projection on the previous unit null beam. A per-tone
        % scalar (AGC, oscillator phase or timing offset) cancels out.
        cross=abs(a(:,:,1).*b(:,:,2)-a(:,:,2).*b(:,:,1)).^2;
        scale=sum(abs(a).^2,3).*sum(abs(b).^2,3);
        observed=min(1,mean(cross./max(scale,realmin),1));
        % Increase immediately. Let repeated quiet intervals retire the
        % initial uncertainty, without resetting it on one observation.
        q=max(observed,(state.Fraction+observed)/2);
    end
    if isempty(state) || source>state.Source
        state=struct('Token',p.SessionToken,'Source',source,'H',h,'Fraction',q);
    end
    p.Goodput.ZFLeakageFraction=q;
end
design=sdr.ofdm.rsmaDesign(h,p);
end
