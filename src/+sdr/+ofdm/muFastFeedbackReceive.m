function [reports,consumed,acceptedFrames,states] = muFastFeedbackReceive(iq,control,cfg,sequence,token,reports,trace,context,states,removed,ioProfile)
%MUFASTFEEDBACKRECEIVE Stop searching once both addressed reports are decoded.
% Optional states cache preamble search per RX branch; removed counts leading
% samples trimmed since the previous call. Reset states when replacing IQ.
% consumed is a safe common prefix for both RX columns, not the largest
% accepted frame end when another report may still be incomplete.
if nargin<7, trace=[]; end
if nargin<8, context=[]; end
incremental=nargin>=9;
if ~incremental || isempty(states), states={[],[]}; end
if nargin<10, removed=0; end
if nargin<11, ioProfile=[]; end
profiled=~isempty(ioProfile);
if (~isempty(trace) || profiled) && isempty(context)
    context=struct('Phase','','Cycle',0,'Sequence',sequence,'RXIndex',0);
end
consumed = 0; ref = sdr.ofdm.training(control);
acceptedFrames=struct('UserID',{},'Sequence',{},'Symbols',{});
for branch = 1:2
    if all([reports.Valid]), return; end
    if profiled, tick=ioProfile.nowTick(); end
    if incremental
        [present,crop,states{branch}] = sdr.ofdm.muFastPreamblePresent( ...
            iq(:,branch),control,states{branch},removed);
    else
        [present,crop] = sdr.ofdm.muFastPreamblePresent(iq(:,branch),control);
    end
    if profiled, ioProfile.finish(11,tick); end
    if ~present, continue; end
    if profiled, ioProfile.feedback('GateFound',context,branch,0,0,crop); end
    mark(trace,context,'FeedbackLTF',branch);
    if profiled, tick=ioProfile.nowTick(); end
    decoded = sdr.ofdm.receive(iq(crop:end,branch),control);
    if profiled
        ioProfile.finish(12,tick);
        if isempty(decoded.Frames), ioProfile.feedback('NoOFDMFrame',context,branch,0,0,crop); end
    end
    for frame = decoded.Frames
        frame.StartSample = frame.StartSample+crop-1;
        mark(trace,context,'FeedbackFrame',branch);
        if profiled
            tick=ioProfile.nowTick();
            [packet,h,valid,reason] = sdr.ofdm.muDecodeCSI(frame.Bits,numel(cfg.ActiveCarriers),token);
            ioProfile.finish(13,tick);
        else
            [packet,h,valid] = sdr.ofdm.muDecodeCSI(frame.Bits,numel(cfg.ActiveCarriers),token);
        end
        frameEnd=frame.StartSample+ref.FrameLength-1;
        if ~valid
            % Do not decode untrusted identity again after CRC/session failure.
            if profiled, ioProfile.feedback("CSIRejected"+reason,context,branch,0,0,frameEnd); end
            mark(trace,context,'FeedbackCSIRejected',branch); continue;
        end
        mark(trace,context,'FeedbackCSIValid',branch);
        if packet.DestinationAddress~=cfg.DeviceAddress
            if profiled, ioProfile.feedback('WrongDestination',context,branch,0,packet.Sequence,frameEnd); end
            mark(trace,context,'FeedbackIdentityRejected',branch); continue;
        end
        user = find(cfg.MU.UserAddresses==packet.SourceAddress,1);
        if isempty(user)
            if profiled, ioProfile.feedback('UnknownSource',context,branch,0,packet.Sequence,frameEnd); end
            continue;
        end
        if packet.Sequence~=sequence
            % Complete CRC/session/address-checked old reports cannot become
            % the pending reply after appending more IQ. Retire their prefix.
            oldBase=mod(packet.Sequence,32768); wantedBase=mod(sequence,32768);
            if oldBase<wantedBase || (oldBase==wantedBase && sequence>=32768 && packet.Sequence<32768)
                consumed=max(consumed,frame.StartSample+ref.FrameLength-1);
                mark(trace,context,'FeedbackStaleDiscarded',user);
                if profiled, ioProfile.feedback('StaleSequence',context,branch,user,packet.Sequence,frameEnd); end
            elseif profiled
                ioProfile.feedback('FutureSequence',context,branch,user,packet.Sequence,frameEnd);
            end
            mark(trace,context,'FeedbackIdentityRejected',branch); continue;
        end
        if reports(user).Valid
            if profiled, ioProfile.feedback('Duplicate',context,branch,user,packet.Sequence,frameEnd); end
            consumed=max(consumed,frame.StartSample+ref.FrameLength-1);
            mark(trace,context,'FeedbackDuplicateDiscarded',user); continue;
        end
        consumed = max(consumed,frame.StartSample+ref.FrameLength-1);
        reports(user).Valid=true; reports(user).Channel=h;
        reports(user).ACK=packet.ACK; reports(user).DetectionRX=branch;
        reports(user).ControlBits=frame.Bits(1:77);
        if nargout>=3
            acceptedFrames(end+1)=struct('UserID',user,'Sequence',packet.Sequence, ...
                'Symbols',frame.Symbols); %#ok<AGROW>
        end
        mark(trace,context,'FeedbackReportAccepted',user);
        if profiled
            name='AcceptedCSI';
            if sequence>=32768
                name='AcceptedNACK'; if packet.ACK, name='AcceptedACK'; end
            end
            ioProfile.feedback(name,context,branch,user,packet.Sequence,frameEnd);
        end
        if all([reports.Valid]), return; end
    end
end
% A complete frame on one branch does not retire a partial frame on the
% other. Every not-yet-complete frame starts within the last FrameLength-1
% samples; keep that shared suffix until both addressed reports are valid.
% This also covers a preamble too short to have opened the incremental gate.
consumed=min(consumed,max(0,size(iq,1)-ref.FrameLength+1));
end

function mark(trace,context,name,value)
if ~isempty(trace)
    trace.record(name,context.Phase,context.Cycle,context.Sequence,context.RXIndex,value);
end
end
