classdef SNRSmoother < handle
    %SNRSmoother Time-aware EMA of per-frame LTF SNR in dB.
    properties (SetAccess=private)
        TimeConstantSeconds = 0
        Value = NaN
        LastSeconds = NaN
    end
    methods
        function obj = SNRSmoother(parameters)
            if isfield(parameters,'SNRSmoothingSeconds')
                obj.TimeConstantSeconds = parameters.SNRSmoothingSeconds;
            end
            validateattributes(obj.TimeConstantSeconds,{'numeric'}, ...
                {'scalar','real','finite','nonnegative'});
        end
        function value = update(obj,snrDb,elapsedSeconds)
            value = NaN;
            if ~isfinite(snrDb), return; end
            if ~isfinite(elapsedSeconds)
                % Untimed callers retain raw estimates, without invented timing.
                obj.Value = NaN; obj.LastSeconds = NaN;
                value = snrDb; return;
            end
            if obj.TimeConstantSeconds==0 || ~isfinite(obj.Value) || elapsedSeconds<obj.LastSeconds
                obj.Value = snrDb;
            else
                alpha = -expm1(-(elapsedSeconds-obj.LastSeconds)/obj.TimeConstantSeconds);
                obj.Value = obj.Value+alpha*(snrDb-obj.Value);
            end
            obj.LastSeconds = elapsedSeconds;
            value = obj.Value;
        end
    end
end
