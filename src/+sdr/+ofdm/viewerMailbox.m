function [message,publication] = viewerMailbox(action,path,message,observer)
%VIEWERMAILBOX One replaceable MAT message; staging prevents partial reads.
if nargin<4, observer=[]; end
publication=struct('Attempted',false,'Published',false,'MoveAttempts',0,'Error',"");
if action=="stamp"
    message=int64(0);
    if ~isfile(path), return; end
    if ispc
        message=int64(System.IO.File.GetLastWriteTimeUtc(char(path)).Ticks);
    else
        % No reliable subsecond metadata: read latest rather than skip updates.
        message=int64(-1);
    end
elseif action=="read"
    message = [];
    if ~isfile(path), return; end
    try
        saved = load(path,'message'); message = saved.message;
    catch
        % A reader can race the replace operation; retry on the next UI tick.
    end
else
    atomic=action=="tryatomic";
    singleAttempt=atomic || action=="trywrite";
    publication.Attempted=true;
    staged = string(path)+".writing.mat";
    attempts=20;
    if singleAttempt, attempts=1; end
    try
        if ~isempty(observer), timer=tic; observer('MailboxSaveBegin',0); end
        if atomic
            save(staged,'message','-v7','-nocompression');
        else
            save(staged,'message','-v7');
        end
        if ~isempty(observer), observer('MailboxSaveEnd',toc(timer)); end
        for attempt = 1:attempts
            publication.MoveAttempts=attempt;
            if ~isempty(observer), timer=tic; observer('MailboxMoveBegin',attempt); end
            if atomic
                [ok,description]=replaceAtomic(staged,path);
            else
                [ok,description] = movefile(staged,path,'f');
            end
            if ~isempty(observer), observer('MailboxMoveEnd',toc(timer)); end
            if ok, publication.Published=true; publication.Error=""; return; end
            publication.Error=string(description);
            if singleAttempt, return; end
            if ~isempty(observer), observer('MailboxMoveRetry',attempt); end
            pause(0.005);
        end
        assert(ok,'sdr:ofdm:ViewerMailbox','Cannot replace viewer message: %s',description);
    catch exception
        if ~singleAttempt, rethrow(exception); end
        publication.Error=string(exception.message);
    end
end
end

function [ok,description]=replaceAtomic(staged,path)
% Windows NIO replaces an existing sibling in one rename or fails closed.
persistent options
if isempty(options)
    options=javaArray('java.nio.file.CopyOption',1);
    options(1)=java.nio.file.StandardCopyOption.ATOMIC_MOVE;
end
try
    java.nio.file.Files.move(java.io.File(char(staged)).toPath(), ...
        java.io.File(char(path)).toPath(),options);
    ok=true; description="";
catch exception
    ok=false; description=string(exception.message);
end
end
