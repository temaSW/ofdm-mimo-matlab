function copies=muFastFeedbackCopies(cfg)
%MUFASTFEEDBACKCOPIES Bounded repetition of addressed CSI/ACK, default one.
copies=1;
if isfield(cfg.Fast,'FeedbackCopies'), copies=cfg.Fast.FeedbackCopies; end
validateattributes(copies,{'double'},{'scalar','finite','integer','>=',1,'<=',3});
end
