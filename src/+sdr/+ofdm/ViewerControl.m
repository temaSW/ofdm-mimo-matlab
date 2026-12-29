classdef ViewerControl < handle
    %VIEWERCONTROL Fixed shared control words; never carries RF observations.
    % The GUI owns writes. A worker attaches read-only before starting radio I/O.
    properties (SetAccess=private)
        Path
        IsOwner = false
        Closed = true
    end
    properties (Access=private)
        Mapping = []
    end
    methods
        function obj = ViewerControl(path,options)
            arguments
                path (1,1) string
                options.Create (1,1) logical = false
            end
            assert(strlength(path)>0,'sdr:ofdm:ViewerControlPath','Control path must not be empty.');
            obj.Path = path; obj.IsOwner = options.Create;
            if options.Create
                assert(~isfile(path),'sdr:ofdm:ViewerControlExists','Control file already exists.');
                fid = fopen(path,'w');
                assert(fid>=0,'sdr:ofdm:ViewerControlCreate','Cannot create control file.');
                cleanup = onCleanup(@()fclose(fid));
                count = fwrite(fid,zeros(2,1,'uint64'),'uint64');
                assert(count==2,'sdr:ofdm:ViewerControlCreate','Cannot initialize both control words.');
                clear cleanup;
            end
            assert(isfile(path),'sdr:ofdm:ViewerControlMissing','Control file is missing.');
            info = dir(path);
            assert(isscalar(info) && info.bytes==16,'sdr:ofdm:ViewerControlSize', ...
                'Control file must contain exactly two uint64 words (16 bytes).');
            try
                obj.Mapping = memmapfile(char(path),'Format','uint64','Repeat',2,'Writable',options.Create);
                obj.Closed = false;
                % Touch both words and compile the hot read path before radio I/O.
                words = obj.Mapping.Data;
                assert(words(1)<=uint64(flintmax) && words(2)<=1, ...
                    'sdr:ofdm:ViewerControlValue','Invalid control words.');
                obj.read();
                if obj.IsOwner, obj.write(0,false); end
            catch exception
                obj.close(); rethrow(exception);
            end
        end
        function command = read(obj)
            assert(~obj.Closed,'sdr:ofdm:ViewerControlClosed','Control mapping is closed.');
            words = obj.Mapping.Data;
            command = struct('ID',double(words(1)),'Stop',words(2)~=0);
        end
        function write(obj,id,stop)
            obj.checkWritable();
            validateattributes(id,{'numeric'},{'scalar','real','finite','integer','>=',0,'<=',flintmax});
            validateattributes(stop,{'logical'},{'scalar'});
            words = obj.Mapping.Data;
            assert(uint64(id)>=words(1),'sdr:ofdm:ViewerControlSequence','Request ID cannot move backwards.');
            % Publish stop first. Once requested it remains true until file disposal.
            obj.Mapping.Data(2) = uint64(stop || words(2)~=0);
            obj.Mapping.Data(1) = uint64(id);
        end
        function requestStop(obj)
            obj.checkWritable();
            obj.Mapping.Data(2) = uint64(1);
        end
        function close(obj)
            obj.Mapping = [];
            obj.Closed = true;
        end
        function delete(obj)
            obj.close();
        end
    end
    methods (Access=private)
        function checkWritable(obj)
            assert(~obj.Closed,'sdr:ofdm:ViewerControlClosed','Control mapping is closed.');
            assert(obj.IsOwner,'sdr:ofdm:ViewerControlReadOnly','Worker control mapping is read-only.');
        end
    end
end
