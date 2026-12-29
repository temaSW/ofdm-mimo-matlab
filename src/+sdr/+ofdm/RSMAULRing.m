classdef RSMAULRing < handle
    %RSMAULRING Preserve both BS branches around FDMA permits without live I/O.
    properties (Access=private)
        Pre=cell(8,1)
        PreMeta=zeros(8,3)
        Head=0
        Fill=0
        Until=-Inf
        Last=[NaN NaN]
        Data
        Page
        Rows
        Count=0
        Truncated=false
        Grants
        N=0
    end
    methods
        function o=RSMAULRing(maxSeconds,maxCycles)
            capacity=ceil(maxSeconds/.004096)+128;
            o.Data=cell(ceil(capacity/64),1);
            o.Page=zeros(4096,4,64,'int16');
            o.Rows=zeros(capacity,3);
            o.Grants=zeros(2*maxCycles,3);
        end
        function permit(o,sequences,seconds)
            users=find(isfinite(sequences) & sequences~=o.Last);
            if isempty(users), return; end
            for u=users
                if o.N>=size(o.Grants,1), o.Truncated=true; return; end
                o.N=o.N+1;
                o.Grants(o.N,:)=[sequences(u) u seconds];
            end
            o.Last=sequences;
            o.Until=max(o.Until,seconds+.100);
            % Flush retained history oldest first. Overlapping grants share blocks.
            for j=1:o.Fill
                i=mod(o.Head-o.Fill+j-1,numel(o.Pre))+1;
                o.keep(o.Pre{i},o.PreMeta(i,:));
            end
            o.Fill=0;
        end
        function push(o,iq,meta,tick)
            row=[double(meta.Index) meta.ElapsedSeconds tick];
            if meta.ElapsedSeconds<=o.Until+.004096
                o.keep(iq,row);
            else
                o.Head=mod(o.Head,numel(o.Pre))+1;
                o.Pre{o.Head}=iq;
                o.PreMeta(o.Head,:)=row;
                o.Fill=min(o.Fill+1,numel(o.Pre));
            end
        end
        function out=finish(o,directory)
            % Write only after quiesce. Keep the path in the parent MAT file.
            file=string(tempname(directory))+"_fdma_ul.i16";
            out=struct('Path',file,'Blocks',o.Rows(1:o.Count,:), ...
                'Columns',{{'Index','NativeSeconds','ReadTick'}}, ...
                'Grants',o.Grants(1:o.N,:),'GrantColumns',{{'Sequence','User','NativeSeconds'}}, ...
                'PreBlocks',numel(o.Pre),'PostSeconds',.100,'Scale',2048, ...
                'Format',"int16-le [4096 x 4 x blocks] I1 Q1 I2 Q2 column-major", ...
                'Truncated',o.Truncated,'WrittenBlocks',0,'Error',"");
            try
                [fid,msg]=fopen(file,'wb','ieee-le');
                assert(fid>=0,'sdr:ofdm:ULWrite','%s',msg);
                guard=onCleanup(@()fclose(fid));
                for j=1:64:o.Count
                    last=min(j+63,o.Count);
                    if last-j==63
                        x=o.Data{ceil(j/64)};
                    else
                        x=o.Page(:,:,1:last-j+1);
                    end
                    assert(fwrite(fid,x,'int16')==numel(x),'sdr:ofdm:ULWrite','Short IQ write.');
                    out.WrittenBlocks=last;
                end
                clear guard
                info=dir(file);
                assert(info.bytes==o.Count*32768,'sdr:ofdm:ULWrite','Unexpected capture size.');
            catch ex
                out.Truncated=true;
                out.Error=string(ex.message);
            end
        end
    end
    methods (Access=private)
        function keep(o,x,row)
            if o.Count==size(o.Rows,1), o.Truncated=true; return; end
            slot=mod(o.Count,64)+1;
            o.Count=o.Count+1;
            o.Rows(o.Count,:)=row;
            o.Page(:,:,slot)=int16(2048*[real(x(:,1)) imag(x(:,1)) real(x(:,2)) imag(x(:,2))]);
            if slot==64
                o.Data{o.Count/64}=o.Page;
                o.Page=zeros(4096,4,64,'int16');
            end
        end
    end
end
