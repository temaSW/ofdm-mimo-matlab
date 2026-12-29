classdef AutoTXLevel < handle
    %AUTOTXLEVEL Calibrate once for Manual RX; slowly probe SNR only with AGC.
    properties (SetAccess=private)
        RMSAmplitude
        PendingRMSAmplitude
        MaxRMSAmplitude
        MinRMSAmplitude
        FeedbackEnabled
        State = "calibrating"
        Calibrating = true
        CalibrationComplete = false
        Failed = false
        SelectedRMSAmplitude = NaN
        SelectedSNRdB = NaN
        Updates = 0
        PeakBackoffs = 0
        DigitalLimits = 0
        AcquisitionSteps = 0
        CalibrationCycles = 0
        MeasuredRxRMSAmplitude = NaN
        RxPeakAmplitude = 0
        GainBinding = struct()
    end
    properties (Constant)
        TargetRxRMSAmplitude = NaN
    end
    properties (Access=private)
        Candidates
        Point = 1
        Records
        SNRSamples
        EVMSamples
        PointLimited = false
        CycleEnded = false
        CycleValid = false
        CycleSNRdB = NaN
        CycleEVMPercent = NaN
        CycleRxRMS = NaN
        PeakBackoffInCycle = false
        Phase = "hold"
        HoldCycles = 0
        SettleCycles = 0
        Direction = 1
        BestRMS = NaN
        BaselineSNRdB = NaN
        BaselineSamples = NaN(8,1)
        BaselineCount = 0
        ProbeSamples = NaN(8,1)
        ProbeCount = 0
    end
    methods
        function obj = AutoTXLevel(plan,adaptive)
            if nargin<2, adaptive = false; end
            required = {'InitialRMSAmplitude','MaxRMSAmplitude','MinRMSAmplitude'};
            assert(isstruct(plan) && isscalar(plan) && all(isfield(plan,required)), ...
                'sdr:ofdm:AutoTXPlan','Auto TX requires initial, maximum and minimum RMS.');
            for k = 1:numel(required)
                validateattributes(plan.(required{k}),{'numeric'}, ...
                    {'scalar','real','finite','positive'});
            end
            assert(plan.MinRMSAmplitude<=plan.InitialRMSAmplitude && ...
                plan.InitialRMSAmplitude<=plan.MaxRMSAmplitude, ...
                'sdr:ofdm:AutoTXPlan','Require minimum <= initial <= maximum RMS.');
            validateattributes(adaptive,{'logical'},{'scalar'});
            obj.MinRMSAmplitude = plan.MinRMSAmplitude;
            obj.MaxRMSAmplitude = plan.MaxRMSAmplitude;
            obj.FeedbackEnabled = adaptive;
            obj.Candidates = unique(max(obj.MinRMSAmplitude, ...
                [0.25 0.5 0.75 1]*obj.MaxRMSAmplitude),'stable');
            obj.RMSAmplitude = obj.Candidates(1);
            obj.PendingRMSAmplitude = obj.RMSAmplitude;
            template = struct('RMSAmplitude',0,'Attempts',0,'ValidFrames',0, ...
                'MedianSNRdB',NaN,'MedianEVMPercent',NaN,'RxPeakAmplitude',0, ...
                'Qualified',false);
            obj.Records = repmat(template,numel(obj.Candidates),1);
            for k = 1:numel(obj.Candidates), obj.Records(k).RMSAmplitude = obj.Candidates(k); end
            obj.SNRSamples = NaN(3,numel(obj.Candidates));
            obj.EVMSamples = NaN(3,numel(obj.Candidates));
            fields = {'RxGainDb','RxGainDbIsFixed','TxGainDb','RxGainSource','CenterFrequencyHz', ...
                'SampleRateHz','Nfft','OversamplingFactor','RateConversion'};
            for k = 1:numel(fields)
                if isfield(plan,fields{k}), obj.GainBinding.(fields{k}) = plan.(fields{k}); end
            end
        end

        function amplitude = beginCycle(obj)
            % A completed measurement changes only the following whole cycle.
            next = obj.clamp(obj.PendingRMSAmplitude);
            if abs(20*log10(next/obj.RMSAmplitude))>1e-10
                obj.RMSAmplitude = next;
                obj.Updates = obj.Updates+1;
            end
            obj.PendingRMSAmplitude = obj.RMSAmplitude;
            obj.RxPeakAmplitude = 0;
            obj.PeakBackoffInCycle = false;
            obj.CycleEnded = false;
            obj.CycleValid = false;
            obj.CycleSNRdB = NaN;
            obj.CycleEVMPercent = NaN;
            obj.CycleRxRMS = NaN;
            amplitude = obj.RMSAmplitude;
        end

        function observePeak(obj,rxPeak)
            if ~finiteScalar(rxPeak) || rxPeak<0, return; end
            obj.RxPeakAmplitude = max(obj.RxPeakAmplitude,rxPeak);
            if obj.Calibrating || ~obj.FeedbackEnabled || obj.Failed || ...
                    obj.RxPeakAmplitude<=0.90, return; end
            if ~obj.PeakBackoffInCycle, obj.PeakBackoffs = obj.PeakBackoffs+1; end
            obj.PeakBackoffInCycle = true;
            obj.PendingRMSAmplitude = min(obj.PendingRMSAmplitude, ...
                obj.clamp(obj.RMSAmplitude*10^(-3/20)));
            obj.State = "rx-peak-backoff";
        end

        function observe(obj,rxRMS,rxPeak,valid,snrDb,evmPercent)
            if nargin<5, snrDb = NaN; end
            if nargin<6, evmPercent = NaN; end
            obj.observePeak(rxPeak);
            if obj.CycleEnded || obj.CycleValid || ~valid || ~finiteScalar(rxRMS) || rxRMS<=0 ...
                    || ~finiteScalar(snrDb) || ~finiteScalar(evmPercent) || evmPercent<0
                return;
            end
            obj.CycleValid = true;
            obj.CycleSNRdB = snrDb;
            obj.CycleEVMPercent = evmPercent;
            obj.CycleRxRMS = rxRMS;
        end

        function endCycle(obj)
            if obj.CycleEnded || obj.Failed, return; end
            obj.CycleEnded = true;
            if obj.CycleValid, obj.MeasuredRxRMSAmplitude = obj.CycleRxRMS; end
            if obj.Calibrating
                obj.finishCalibrationCycle();
            elseif obj.FeedbackEnabled
                obj.finishAdaptiveCycle();
            end
        end

        function timeout(obj)
            % Completion is idempotent even if a caller also reports timeout.
            obj.endCycle();
        end

        function digitalLimit(obj,achievedRMS)
            if ~finiteScalar(achievedRMS) || achievedRMS<=0, return; end
            obj.DigitalLimits = obj.DigitalLimits+1;
            % The packet guard remains active; Manual never rewrites its lock.
            if obj.CalibrationComplete && ~obj.FeedbackEnabled, return; end
            if achievedRMS>=obj.MaxRMSAmplitude*(1-1e-12), return; end
            obj.MaxRMSAmplitude = achievedRMS;
            obj.MinRMSAmplitude = min(obj.MinRMSAmplitude,obj.MaxRMSAmplitude);
            obj.PendingRMSAmplitude = min(obj.PendingRMSAmplitude,obj.MaxRMSAmplitude);
            if obj.Calibrating
                obj.PointLimited = true;
                obj.Candidates(obj.Point:end) = min(obj.Candidates(obj.Point:end),achievedRMS);
            else
                obj.State = "digital-limit";
                obj.BestRMS = min(obj.BestRMS,achievedRMS);
                obj.SelectedRMSAmplitude = obj.BestRMS;
                obj.SelectedSNRdB = NaN;
                obj.resetAdaptiveHold();
            end
        end

        function report = snapshot(obj)
            report = struct('State',obj.State,'FeedbackEnabled',obj.FeedbackEnabled, ...
                'RMSAmplitude',obj.RMSAmplitude,'PendingRMSAmplitude',obj.PendingRMSAmplitude, ...
                'MaxRMSAmplitude',obj.MaxRMSAmplitude,'MinRMSAmplitude',obj.MinRMSAmplitude, ...
                'TargetRxRMSAmplitude',obj.TargetRxRMSAmplitude, ...
                'MeasuredRxRMSAmplitude',obj.MeasuredRxRMSAmplitude, ...
                'RxPeakAmplitude',obj.RxPeakAmplitude,'Updates',obj.Updates, ...
                'PeakBackoffs',obj.PeakBackoffs,'DigitalLimits',obj.DigitalLimits, ...
                'AcquisitionSteps',obj.AcquisitionSteps,'Calibrating',obj.Calibrating, ...
                'CalibrationComplete',obj.CalibrationComplete,'Failed',obj.Failed, ...
                'SelectedRMSAmplitude',obj.SelectedRMSAmplitude,'SelectedSNRdB',obj.SelectedSNRdB, ...
                'CalibrationCycles',obj.CalibrationCycles, ...
                'Calibration',struct2table(obj.Records),'GainBinding',obj.GainBinding, ...
                'CalibrationRxPeakLimit',obj.calibrationPeakLimit());
        end
    end
    methods (Access=private)
        function finishCalibrationCycle(obj)
            obj.CalibrationCycles = obj.CalibrationCycles+1;
            k = obj.Point;
            row = obj.Records(k);
            row.Attempts = row.Attempts+1;
            row.RxPeakAmplitude = max(row.RxPeakAmplitude,obj.RxPeakAmplitude);
            peakLimit = obj.calibrationPeakLimit();
            qualified = obj.CycleValid && obj.CycleEVMPercent<=15 ...
                && obj.RxPeakAmplitude<=peakLimit && ~obj.PointLimited;
            if qualified && row.ValidFrames<3
                row.ValidFrames = row.ValidFrames+1;
                obj.SNRSamples(row.ValidFrames,k) = obj.CycleSNRdB;
                obj.EVMSamples(row.ValidFrames,k) = obj.CycleEVMPercent;
            end
            % AGC may settle after a rejected transient; each retained sample
            % has individually passed the soft peak bound. Manual stays strict.
            row.Qualified = row.ValidFrames>=3 && ~obj.PointLimited ...
                && (obj.FeedbackEnabled || row.RxPeakAmplitude<=peakLimit);
            if row.ValidFrames>0
                row.MedianSNRdB = median(obj.SNRSamples(1:row.ValidFrames,k));
                row.MedianEVMPercent = median(obj.EVMSamples(1:row.ValidFrames,k));
            end
            obj.Records(k) = row;
            if row.RxPeakAmplitude>peakLimit && (~obj.FeedbackEnabled ...
                    || (row.Attempts>=6 && ~row.Qualified))
                obj.selectCalibrationResult();
                return;
            end
            if ~row.Qualified && row.Attempts<6, return; end
            if k==numel(obj.Candidates)
                obj.selectCalibrationResult();
                return;
            end
            next = obj.Candidates(k+1);
            predictedPeak = row.RxPeakAmplitude*next/obj.RMSAmplitude;
            % A fixed Manual gain permits a linear peak forecast. AGC gain
            % changes between probes, so that extrapolation is invalid.
            if ~obj.FeedbackEnabled && predictedPeak>peakLimit
                obj.selectCalibrationResult();
                return;
            end
            obj.Point = k+1;
            obj.PointLimited = false;
            obj.Records(k+1).RMSAmplitude = next;
            obj.PendingRMSAmplitude = next;
            obj.AcquisitionSteps = obj.AcquisitionSteps+1;
        end

        function selectCalibrationResult(obj)
            candidates = find([obj.Records.Qualified] & ...
                [obj.Records.RMSAmplitude]<=obj.MaxRMSAmplitude*(1+1e-12));
            obj.Calibrating = false;
            if isempty(candidates)
                obj.Failed = true;
                obj.State = "calibration-failed";
                return;
            end
            scores = [obj.Records(candidates).MedianSNRdB];
            plateau = candidates(scores>=max(scores)-0.5);
            [~,smallest] = min([obj.Records(plateau).RMSAmplitude]);
            chosen = plateau(smallest);
            obj.SelectedRMSAmplitude = obj.Records(chosen).RMSAmplitude;
            obj.SelectedSNRdB = obj.Records(chosen).MedianSNRdB;
            obj.PendingRMSAmplitude = obj.SelectedRMSAmplitude;
            obj.CalibrationComplete = true;
            obj.BestRMS = obj.SelectedRMSAmplitude;
            obj.BaselineSNRdB = obj.SelectedSNRdB;
            obj.State = "fixed";
            if obj.FeedbackEnabled, obj.State = "adaptive-hold"; end
            obj.resetAdaptiveHold();
        end

        function finishAdaptiveCycle(obj)
            if obj.PeakBackoffInCycle
                obj.BestRMS = obj.PendingRMSAmplitude;
                obj.SelectedRMSAmplitude = obj.BestRMS;
                obj.SelectedSNRdB = NaN;
                obj.resetAdaptiveHold();
                return;
            end
            good = obj.CycleValid && obj.CycleEVMPercent<=15 && obj.RxPeakAmplitude<=0.90;
            switch obj.Phase
                case "hold"
                    obj.HoldCycles = obj.HoldCycles+1;
                    if good
                        obj.BaselineSamples = [obj.BaselineSamples(2:end);obj.CycleSNRdB];
                        obj.BaselineCount = min(8,obj.BaselineCount+1);
                    end
                    if obj.HoldCycles<32 || obj.BaselineCount<8, return; end
                    obj.BaselineSNRdB = median(obj.BaselineSamples);
                    candidate = obj.clamp(obj.RMSAmplitude*10^(obj.Direction/20));
                    if abs(20*log10(candidate/obj.RMSAmplitude))<1e-10
                        obj.Direction = -obj.Direction;
                        candidate = obj.clamp(obj.RMSAmplitude*10^(obj.Direction/20));
                    end
                    if abs(20*log10(candidate/obj.RMSAmplitude))<1e-10
                        obj.HoldCycles = 0; obj.State = "adaptive-limit";
                        return;
                    end
                    obj.BestRMS = obj.RMSAmplitude;
                    obj.PendingRMSAmplitude = candidate;
                    obj.Phase = "settling"; obj.SettleCycles = 4;
                    obj.ProbeCount = 0; obj.State = "adaptive-probe";
                case "settling"
                    obj.SettleCycles = obj.SettleCycles-1;
                    if obj.SettleCycles<=0, obj.Phase = "measuring"; end
                case "measuring"
                    if ~good
                        obj.PendingRMSAmplitude = obj.BestRMS;
                        obj.Direction = -obj.Direction;
                        obj.resetAdaptiveHold(); obj.State = "adaptive-hold";
                        return;
                    end
                    obj.ProbeCount = obj.ProbeCount+1;
                    obj.ProbeSamples(obj.ProbeCount) = obj.CycleSNRdB;
                    if obj.ProbeCount<8, return; end
                    score = median(obj.ProbeSamples);
                    if score>obj.BaselineSNRdB+0.5
                        obj.BestRMS = obj.RMSAmplitude;
                        obj.SelectedRMSAmplitude = obj.BestRMS;
                        obj.SelectedSNRdB = score;
                    else
                        obj.PendingRMSAmplitude = obj.BestRMS;
                        obj.Direction = -obj.Direction;
                    end
                    obj.resetAdaptiveHold(); obj.State = "adaptive-hold";
            end
        end

        function resetAdaptiveHold(obj)
            obj.Phase = "hold"; obj.HoldCycles = 0;
            obj.BaselineCount = 0; obj.BaselineSamples(:) = NaN;
            obj.ProbeCount = 0; obj.ProbeSamples(:) = NaN;
        end

        function value = clamp(obj,value)
            value = max(obj.MinRMSAmplitude,min(obj.MaxRMSAmplitude,value));
        end

        function limit = calibrationPeakLimit(obj)
            limit = 0.70;
            if obj.FeedbackEnabled, limit = 0.90; end
        end
    end
end

function valid = finiteScalar(value)
valid = isnumeric(value) && isscalar(value) && isreal(value) && isfinite(value);
end
