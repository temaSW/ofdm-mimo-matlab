classdef MIMOStreamACM < handle
    %MIMOSTREAMACM Shared-MCS recommendations and ordered RF feedback policy.
    % Sender records only submitted DATA. Receiver never receives payload truth.
    properties (SetAccess=private)
        CurrentMCS
        MCSChanges = 0
        LastFeedbackSequence = -1
    end
    properties (Access=private)
        Config
        Smoother
        Submitted = false(1,65536)
        Accepted = false(1,65536)
    end
    methods
        function obj = MIMOStreamACM(cfg)
            obj.Config = cfg;
            obj.CurrentMCS = cfg.MIMO.InitialMCS;
            obj.Smoother = sdr.ofdm.SNRSmoother(cfg.Adaptive);
        end
        function noteTransmitted(obj,sequence)
            validateattributes(sequence,{'double'},{'scalar','integer','>=',0,'<=',65535});
            obj.Submitted(sequence+1) = true;
        end
        function [mcs,smoothedSINRdB] = recommend(obj,decoded,seconds)
            raw = min(decoded.PostEqualizationSINRdB);
            if ~isfinite(raw), raw = -120; end
            smoothedSINRdB = obj.Smoother.update(raw,seconds);
            mcs = decoded.Header.MCS;
            if obj.Config.MIMO.AdaptMCS
                mcs = sdr.ofdm.recommendMCS(smoothedSINRdB,mcs,obj.Config.Adaptive);
            end
        end
        function [accepted,reason] = acceptFeedback(obj,bits)
            accepted = false; reason = "invalid";
            [packet,valid] = sdr.ofdm.decodeControl(bits);
            if ~valid || packet.Type~=2 || ~sdr.ofdm.matchesControlAddress(packet,obj.Config), return; end
            index = packet.Sequence+1;
            if ~obj.Submitted(index), reason = "unknown"; return; end
            if obj.Accepted(index), reason = "duplicate"; return; end
            if packet.Sequence<=obj.LastFeedbackSequence, reason = "stale"; return; end
            obj.Accepted(index) = true;
            obj.LastFeedbackSequence = packet.Sequence;
            previous = obj.CurrentMCS;
            if obj.Config.MIMO.AdaptMCS, obj.CurrentMCS = packet.MCS; end
            obj.MCSChanges = obj.MCSChanges+double(obj.CurrentMCS~=previous);
            accepted = true; reason = "accepted";
        end
    end
end
