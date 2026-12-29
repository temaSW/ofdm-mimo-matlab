classdef PerformanceProfile < handle
    %PERFORMANCEPROFILE Bounded timing samples; nested spans are not additive.
    properties (Access=private)
        Samples = struct()
        Counts = struct()
        Events = struct()
        Totals = struct()
        Limit = 20000
    end
    methods
        function count(obj,name,value)
            if ~isfield(obj.Events,name), obj.Events.(name) = 0; end
            obj.Events.(name) = obj.Events.(name)+value;
        end
        function add(obj,name,seconds)
            validateattributes(seconds,{'numeric'},{'scalar','real','finite','nonnegative'});
            if ~isfield(obj.Samples,name)
                obj.Samples.(name) = zeros(obj.Limit,1);
                obj.Counts.(name) = 0;
                obj.Totals.(name) = 0;
            end
            obj.Counts.(name) = obj.Counts.(name)+1;
            obj.Totals.(name) = obj.Totals.(name)+seconds;
            if obj.Counts.(name)<=obj.Limit
                obj.Samples.(name)(obj.Counts.(name)) = seconds;
            end
        end
        function elapsed = stop(obj,name,timer)
            elapsed = toc(timer);
            obj.add(name,elapsed);
        end
        function result = snapshot(obj)
            result.Counters = obj.Events;
            result.TotalSeconds = obj.Totals;
            names = fieldnames(obj.Samples);
            values = zeros(numel(names),8);
            result.SamplesSeconds = struct();
            for k = 1:numel(names)
                count = obj.Counts.(names{k});
                x = obj.Samples.(names{k})(1:min(count,obj.Limit));
                result.SamplesSeconds.(names{k}) = x;
                sorted = sort(x);
                % Nearest-rank percentiles, requiring no statistics toolbox.
                values(k,:) = [count,numel(x),count-numel(x),mean(x),median(x), ...
                    sorted(max(1,ceil(.95*numel(x)))), ...
                    sorted(max(1,ceil(.99*numel(x)))),max(x)];
            end
            result.Summary = array2table(values,'RowNames',names,'VariableNames', ...
                {'Count','Stored','Dropped','MeanSeconds','MedianSeconds', ...
                'P95Seconds','P99Seconds','MaxSeconds'});
            result.SampleLimitPerMetric = obj.Limit;
            result.Note = "Nested inclusive spans; do not sum rows. Statistics use stored samples.";
        end
    end
end
