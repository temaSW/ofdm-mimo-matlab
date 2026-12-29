classdef MUFastPHYControl < handle
    %MUFASTPHYCONTROL Fixed owner/worker words for one logical-UE PHY process.
    % The owner writes words 4:9; the worker writes words 10:15. Start and
    % terminal flags are published after their supporting values are written.
    properties (SetAccess=private)
        Path
        SessionID
        Role
        Closed = true
    end
    properties (Access=private)
        Mapping = []
        LastWrittenTime = 0
    end
    methods
        function obj = MUFastPHYControl(path,sessionID,options)
            arguments
                path (1,1) string
                sessionID (1,1) double
                options.Role (1,1) string {mustBeMember(options.Role,["owner","worker"])} = "owner"
                options.Create (1,1) logical = false
            end
            id = 'sdr:ofdm:MUFastPHYControlSchema';
            assert(strlength(path)>0,id,'Control path is empty.');
            validateattributes(sessionID,{'double'}, ...
                {'scalar','real','finite','integer','positive','<=',flintmax/2});
            assert(~options.Create || options.Role=="owner", ...
                'sdr:ofdm:MUFastPHYControlRole','Only the owner may create control.');
            obj.Path=path; obj.SessionID=sessionID; obj.Role=options.Role;
            if options.Create
                assert(~isfile(path),'sdr:ofdm:MUFastPHYControlExists','Control file already exists.');
                words=zeros(16,1); words(1:3)=[hex2dec('4D555043');1;sessionID];
                fid=fopen(path,'w');
                assert(fid>=0,'sdr:ofdm:MUFastPHYControlFile','Cannot create control file.');
                cleanup=onCleanup(@()fclose(fid));
                count=fwrite(fid,words,'double'); clear cleanup;
                assert(count==16,'sdr:ofdm:MUFastPHYControlFile','Cannot write all control words.');
            end
            info=dir(path);
            assert(isscalar(info) && info.bytes==16*8,id,'Control must contain exactly 16 double words.');
            try
                obj.Mapping=memmapfile(char(path),'Format','double','Repeat',16,'Writable',true);
                obj.Closed=false;
                words=obj.readWords();
                obj.LastWrittenTime=words(7);
            catch exception
                obj.close(); rethrow(exception);
            end
        end
        function begin(obj,now)
            obj.checkRole("owner"); validateTime(now);
            state=obj.read();
            assert(~state.Started && ~state.Stop && now>=state.NowSeconds, ...
                'sdr:ofdm:MUFastPHYControlState','Control is already started/stopped or time moved backwards.');
            obj.Mapping.Data(5)=now;
            obj.Mapping.Data(6)=qpc();
            obj.Mapping.Data(7)=now;
            obj.LastWrittenTime=now;
            obj.Mapping.Data(4)=1;
        end
        function update(obj,now)
            obj.checkRole("owner"); validateTime(now);
            state=obj.read();
            assert(now>=state.NowSeconds,'sdr:ofdm:MUFastPHYControlState','Owner time cannot move backwards.');
            obj.Mapping.Data(7)=now;
            obj.LastWrittenTime=now;
        end
        function updateTime(obj,now)
            %UPDATETIME Owner-only clock publication between checked snapshots.
            obj.checkRole("owner"); validateTime(now);
            assert(now>=obj.LastWrittenTime, ...
                'sdr:ofdm:MUFastPHYControlState','Owner time cannot move backwards.');
            obj.Mapping.Data(7)=now;
            obj.LastWrittenTime=now;
        end
        function resync(obj)
            obj.checkRole("owner"); state=obj.read();
            assert(state.ResetGeneration<flintmax/2, ...
                'sdr:ofdm:MUFastPHYControlState','Reset generation exhausted.');
            obj.Mapping.Data(8)=state.ResetGeneration+1;
        end
        function requestStop(obj)
            obj.checkRole("owner"); obj.Mapping.Data(9)=1;
        end
        function words = readWords(obj)
            %READWORDS Validated numeric snapshot in the schema's word order.
            obj.checkOpen(); words=obj.Mapping.Data;
            id='sdr:ofdm:MUFastPHYControlSchema';
            assert(all(isfinite(words)) && all(isreal(words)) ...
                && isequal(words(1:3),[hex2dec('4D555043');1;obj.SessionID]) ...
                && words(16)==0,id,'Control version or session identity differs.');
            flags=words([4 9 10 12 13]);
            indices=words([8 14 15]);
            assert(all(flags==0 | flags==1) && all(indices>=0 & indices<=flintmax/2 ...
                & indices==fix(indices)) && all(words([5 6 7 11])>=0),id,'Invalid control values.');
            if words(4)~=0
                assert(words(6)>0 && words(7)>=words(5),id,'Invalid committed start time.');
            end
        end
        function state = read(obj)
            words=obj.readWords();
            state=struct('SessionID',words(3),'Started',words(4)~=0, ...
                'BeginSeconds',words(5),'BeginTick',words(6),'NowSeconds',words(7), ...
                'ResetGeneration',words(8),'Stop',words(9)~=0,'Ready',words(10)~=0, ...
                'HeartbeatTick',words(11),'Finished',words(12)~=0,'Failed',words(13)~=0, ...
                'LastRXIndex',words(14),'LastTXIndex',words(15));
        end
        function report(obj,ready,finished,failed,lastRXIndex,lastTXIndex)
            obj.checkRole("worker");
            validateattributes(ready,{'logical'},{'scalar'});
            validateattributes(finished,{'logical'},{'scalar'});
            validateattributes(failed,{'logical'},{'scalar'});
            validateattributes(lastRXIndex,{'double'}, ...
                {'scalar','real','finite','integer','>=',0,'<=',flintmax/2});
            validateattributes(lastTXIndex,{'double'}, ...
                {'scalar','real','finite','integer','>=',0,'<=',flintmax/2});
            state=obj.read();
            assert(lastRXIndex>=state.LastRXIndex && lastTXIndex>=state.LastTXIndex, ...
                'sdr:ofdm:MUFastPHYControlState','Worker indices cannot move backwards.');
            obj.Mapping.Data(14)=lastRXIndex;
            obj.Mapping.Data(15)=lastTXIndex;
            obj.Mapping.Data(11)=qpc();
            obj.Mapping.Data(10)=double(ready || state.Ready);
            obj.Mapping.Data(13)=double(failed || state.Failed);
            obj.Mapping.Data(12)=double(finished || state.Finished);
        end
        function close(obj)
            obj.Mapping=[]; obj.Closed=true;
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function checkOpen(obj)
            assert(~obj.Closed,'sdr:ofdm:MUFastPHYControlClosed','Control mapping is closed.');
        end
        function checkRole(obj,role)
            obj.checkOpen();
            assert(obj.Role==role,'sdr:ofdm:MUFastPHYControlRole','Wrong control endpoint role.');
        end
    end
end
function validateTime(now)
validateattributes(now,{'double'},{'scalar','real','finite','nonnegative'});
end
function tick=qpc()
tick=double(System.Diagnostics.Stopwatch.GetTimestamp());
end
