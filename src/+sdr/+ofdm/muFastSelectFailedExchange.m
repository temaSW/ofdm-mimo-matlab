function output=muFastSelectFailedExchange(output,cfg)
%MUFASTSELECTFAILEDEXCHANGE Retain the first observed failed transmitted MU DATA.
% Observational post-stop pruning only: no native, IPC, decoding or PHY input.
assert(cfg.Fast.MaxCycles<=200,'sdr:ofdm:MUExchangeSelection','Archive selection is bounded to 200 cycles.');
assert(isfield(output,'BS') && isfield(output,'UEs') && iscell(output.UEs) ...
    && isfield(output,'SessionToken') && isfield(output,'InitialSequence'), ...
    'sdr:ofdm:MUExchangeSelection','Actual session identity and independent owner results required.');
assert(stopped(output.BS) && all(cellfun(@stopped,output.UEs)), ...
    'sdr:ofdm:MUExchangeSelectionRunning','All native owners must be confirmed stopped before selection.');
token=output.SessionToken; initial=output.InitialSequence;
userMap=zeros(1,2); entries=cell(1,2); archiveCounts=zeros(1,2);
for index=1:numel(output.UEs)
    value=output.UEs{index}; ids=field(value,'UEIDs',[]);
    assert(isscalar(ids) && ismember(ids,[1 2]) && userMap(ids)==0, ...
        'sdr:ofdm:MUExchangeSelection','Each result must identify one unique physical UE.');
    userMap(ids)=index; engine=field(value,'Engine',struct());
    archive=field(engine,'ExchangeCaptureArchive',{});
    if isstruct(archive), archive=num2cell(archive); end
    assert(iscell(archive) && numel(archive)<=cfg.Fast.MaxCycles, ...
        'sdr:ofdm:MUExchangeSelection','Per-UE archive exceeds the configured bounded lifetime.');
    archiveCounts(ids)=numel(archive); entries{ids}=archive;
    latest=field(engine,'ExchangeCapture',struct());
    if isstruct(latest) && ~isempty(fieldnames(latest)), entries{ids}{end+1}=latest; end
end
assert(all(userMap>0),'sdr:ofdm:MUExchangeSelection','Both independent UE results are required.');
summary=struct('Found',false,'Sequence',NaN,'Cycle',NaN,'FailingUsers',[], ...
    'Source',"None",'NoFailure',true,'NoFailureProven',false,'CompleteForBoth',false, ...
    'MissingUsers',[],'PartialUsers',[],'MissingPartner',false,'Reason',"No transmitted MU DATA record.", ...
    'SessionToken',token,'InitialSequence',initial,'AllNativeStoppedVerified',true, ...
    'ArchiveEntriesBefore',archiveCounts,'RetainedUsers',[false false], ...
    'TransmittedMUCyclesInRecords',0,'InspectedMUCycles',0,'CompleteCapturedMUCycles',0, ...
    'UnfinishedDataRecordsSkipped',0,'InvalidDataRecordsSkipped',0,'DuplicateSequences',[], ...
    'TransmissionRecordCoverageComplete',false,'EarliestFailureCertain',false, ...
    'EarlierMUPayloadOutcomesKnown',true, ...
    'SelectedNativeSubmission',NaN,'RetainedEntrySources',{{"",""}});
summary.MatchedTransmittedMU=false;
records=field(output.BS,'DataTXRecords',struct([])); completed=field(field(output.BS,'Stats',struct()),'CompletedDataBlocks',NaN);
assert(isscalar(completed) && isfinite(completed) && completed>=0, ...
    'sdr:ofdm:MUExchangeSelection','Final BS native completion count is required.');
accepted=struct([]);
for record=reshape(records,1,[])
    valid=all(isfield(record,{'Sequence','Selected','NativeSubmission'})) ...
        && isscalar(record.Sequence) && isfinite(record.Sequence) && record.Sequence==fix(record.Sequence) ...
        && isequal(size(record.Selected),[1 2]) && all(ismember(record.Selected,[0 1])) ...
        && isscalar(record.NativeSubmission) && isfinite(record.NativeSubmission) && record.NativeSubmission>=1 ...
        && record.NativeSubmission==fix(record.NativeSubmission);
    if ~valid, summary.InvalidDataRecordsSkipped=summary.InvalidDataRecordsSkipped+1; continue; end
    if record.NativeSubmission>completed
        summary.UnfinishedDataRecordsSkipped=summary.UnfinishedDataRecordsSkipped+1; continue;
    end
    offset=record.Sequence-initial; cycle=1+offset/2;
    if offset<0 || mod(offset,2)~=0 || cycle>cfg.Fast.MaxCycles
        summary.InvalidDataRecordsSkipped=summary.InvalidDataRecordsSkipped+1; continue;
    end
    if all(record.Selected), accepted=[accepted record]; end %#ok<AGROW>
end
if ~isempty(accepted)
    [~,order]=sortrows([[accepted.Sequence].' [accepted.NativeSubmission].'],[1 2]); accepted=accepted(order);
    seqs=[accepted.Sequence]; summary.DuplicateSequences=unique(seqs([false diff(seqs)==0]));
    [~,uniqueRows]=unique(seqs,'stable'); accepted=accepted(uniqueRows);
end
summary.TransmittedMUCyclesInRecords=numel(accepted);
totals=field(output.BS,'TXStatistics',struct()); actual=field(totals,'TransmittedMUCycles',NaN);
summary.TransmissionRecordCoverageComplete=isfinite(actual) && actual==numel(accepted) ...
    && isempty(summary.DuplicateSequences) && summary.InvalidDataRecordsSkipped==0;
chosen={[],[]}; chosenSources={"",""}; control={[],[]}; controlSources={"",""}; controlRecord=struct([]);
allObservedValid=true;
for record=reshape(accepted,1,[])
    cycle=1+(record.Sequence-initial)/2; captures={[],[]}; sources={"",""}; failed=false(1,2);
    for user=1:2
        [captures{user},sources{user}]=candidate(entries{user},archiveCounts(user),token,cycle,record.Sequence,user);
        failed(user)=failure(captures{user});
    end
    summary.InspectedMUCycles=summary.InspectedMUCycles+1;
    pairComplete=all(cellfun(@complete,captures));
    if pairComplete, summary.CompleteCapturedMUCycles=summary.CompleteCapturedMUCycles+1; end
    observedValid=all(cellfun(@selectedValid,captures));
    if any(failed)
        summary.EarlierMUPayloadOutcomesKnown=allObservedValid;
        chosen=captures; chosenSources=sources; summary.Found=true; summary.NoFailure=false;
        summary.Sequence=record.Sequence; summary.Cycle=cycle; summary.FailingUsers=find(failed);
        summary.Source="FirstObservedFailedTransmittedMU"; summary.SelectedNativeSubmission=record.NativeSubmission;
        summary.MatchedTransmittedMU=true;
        summary.Reason="Accepted-header selected UE DATA receiver reported Valid=false; ACK loss alone is not a witness.";
        break;
    end
    allObservedValid=allObservedValid && observedValid;
    if pairComplete && observedValid
        control=captures; controlSources=sources; controlRecord=record;
    end
end
if ~summary.Found && ~isempty(controlRecord)
    chosen=control; chosenSources=controlSources; summary.Sequence=controlRecord.Sequence;
    summary.Cycle=1+(summary.Sequence-initial)/2; summary.SelectedNativeSubmission=controlRecord.NativeSubmission;
    summary.Source="LastCompleteTransmittedMUControl";
    summary.MatchedTransmittedMU=true;
    summary.Reason="No qualifying MU payload error was observed; retained the last complete MU control pair.";
elseif ~summary.Found && ~isempty(accepted)
    summary.Reason="No qualifying MU payload error observed; no complete paired control capture is available.";
end
if ~summary.Found && isempty(controlRecord)
    [observation,observationSources,cycle]=lastObservation(entries,archiveCounts,token,initial,cfg.Fast.MaxCycles);
    if isfinite(cycle)
        chosen=observation; chosenSources=observationSources;
        summary.Cycle=cycle; summary.Sequence=initial+2*(cycle-1);
        summary.Source="LastIncompleteObservation";
        summary.Reason="No failed transmitted MU witness or complete MU control pair; retained coherent last observations without claiming MU transmission.";
    end
end
summary.NoFailureProven=summary.NoFailure && ~isempty(accepted) && allObservedValid ...
    && summary.TransmissionRecordCoverageComplete && summary.MatchedTransmittedMU;
summary.EarliestFailureCertain=summary.Found && summary.TransmissionRecordCoverageComplete ...
    && summary.EarlierMUPayloadOutcomesKnown;
if summary.Found && ~summary.EarliestFailureCertain
    summary.Reason=summary.Reason+" Earlier transmission records or payload outcomes may be missing; global-first certainty is unavailable.";
end
summary.RetainedUsers=~cellfun(@isempty,chosen);
summary.MissingUsers=find(~summary.RetainedUsers); summary.PartialUsers=find(~cellfun(@complete,chosen));
summary.CompleteForBoth=all(cellfun(@complete,chosen));
summary.MissingPartner=isfinite(summary.Cycle) && ~summary.CompleteForBoth;
summary.RetainedEntrySources=chosenSources;
for user=1:2
    index=userMap(user); engine=field(output.UEs{index},'Engine',struct());
    if isfield(engine,'ExchangeCaptureArchive'), engine=rmfield(engine,'ExchangeCaptureArchive'); end
    if isempty(chosen{user})
        if isfinite(summary.Cycle)
            engine.ExchangeCapture=struct('Enabled',true,'TargetCycle',summary.Cycle,'UserID',user, ...
                'SessionToken',token,'Sounding',struct(),'DATA',struct(),'Complete',false, ...
                'HardwareIQTimestampsAvailable',false);
        else
            engine.ExchangeCapture=struct();
        end
    else
        engine.ExchangeCapture=chosen{user};
    end
    output.UEs{index}.Engine=engine;
end
output.ExchangeCaptureSelection=summary;
end

function [best,source]=candidate(entries,archiveCount,token,cycle,sequence,user,preferSounding)
if nargin<7, preferSounding=false; end
best=[]; source=""; score=-Inf;
for index=1:numel(entries)
    value=entries{index};
    if ~matching(value,token,cycle,sequence,user), continue; end
    rank=100*failure(value)+10*complete(value)+double(hasRow(value,'Sounding'))+double(hasRow(value,'DATA'));
    if preferSounding
        rank=100*hasRow(value,'Sounding')+10*complete(value)+double(hasRow(value,'DATA'));
    end
    if rank>score
        score=rank; best=value; source="Archive";
        if index>archiveCount, source="LatestCandidate"; end
    end
end
end
function [chosen,sources,selectedCycle]=lastObservation(entries,archiveCounts,token,initial,maxCycles)
chosen={[],[]}; sources={"",""}; selectedCycle=NaN;
latest={[],[]}; latestSources={"",""}; latestCycle=NaN;
for cycle=maxCycles:-1:1
    rows={[],[]}; origins={"",""};
    for user=1:2
        [rows{user},origins{user}]=candidate(entries{user},archiveCounts(user),token,cycle, ...
            initial+2*(cycle-1),user,true);
    end
    if all(cellfun(@(row)hasRow(row,'Sounding'),rows))
        chosen=rows; sources=origins; selectedCycle=cycle; return;
    end
    if ~isfinite(latestCycle) && any(~cellfun(@isempty,rows))
        latest=rows; latestSources=origins; latestCycle=cycle;
    end
end
if isfinite(latestCycle), chosen=latest; sources=latestSources; selectedCycle=latestCycle; end
end
function yes=matching(value,token,cycle,sequence,user)
yes=isstruct(value) && isscalar(value) && all(isfield(value,{'SessionToken','TargetCycle','UserID','Sounding','DATA'})) ...
    && isequal(value.SessionToken,token) && isequal(value.TargetCycle,cycle) && isequal(value.UserID,user);
if ~yes, return; end
anyRow=false;
for name=["Sounding","DATA"]
    row=value.(name);
    if ~isstruct(row) || ~isscalar(row), yes=false; return; end
    if isempty(fieldnames(row)), continue; end
    anyRow=true;
    if ~all(isfield(row,{'Sequence','Cycle'})) || ~isequal(row.Sequence,sequence) || ~isequal(row.Cycle,cycle)
        yes=false; return;
    end
end
yes=yes && anyRow;
end
function yes=failure(value)
yes=false;
if ~hasRow(value,'DATA') || ~isfield(value.DATA,'Receiver'), return; end
receiver=value.DATA.Receiver;
yes=isstruct(receiver) && isscalar(receiver) && all(isfield(receiver,{'HeaderValid','Selected','Valid'})) ...
    && flag(receiver.HeaderValid,true) && flag(receiver.Selected,true) && flag(receiver.Valid,false);
end
function yes=selectedValid(value)
yes=false;
if ~hasRow(value,'DATA') || ~isfield(value.DATA,'Receiver'), return; end
r=value.DATA.Receiver;
yes=isstruct(r) && isscalar(r) && all(isfield(r,{'HeaderValid','Selected','Valid'})) ...
    && flag(r.HeaderValid,true) && flag(r.Selected,true) && flag(r.Valid,true);
end
function yes=complete(value)
yes=isstruct(value) && isscalar(value) && flag(field(value,'Complete',false),true) ...
    && hasRow(value,'Sounding') && hasRow(value,'DATA');
if ~yes, return; end
for name=["Sounding","DATA"]
    row=value.(name);
    yes=yes && isnumeric(field(row,'IQ',[])) && ~isempty(field(row,'IQ',[])) ...
        && flag(field(row,'NativeCoverageComplete',false),true) ...
        && flag(field(row,'PushCoverageComplete',false),true) && flag(field(row,'Truncated',true),false);
end
end
function yes=hasRow(value,name)
yes=isstruct(value) && isscalar(value) && isfield(value,name) ...
    && isstruct(value.(name)) && isscalar(value.(name)) && ~isempty(fieldnames(value.(name)));
end
function yes=stopped(value)
status=field(value,'Stats',struct());
yes=isfield(status,'Running') && isscalar(status.Running) && isequal(double(status.Running),0);
if ~yes
    yes=isequal(field(value,'NativeStarted',[]),false) && isequal(field(value,'NativeStartCount',NaN),0);
end
end
function value=field(input,name,default)
value=default; if isstruct(input) && isscalar(input) && isfield(input,name), value=input.(name); end
end
function yes=flag(value,expected)
yes=(islogical(value) || isnumeric(value)) && isreal(value) && isscalar(value) ...
    && isfinite(value) && double(value)==double(expected);
end
