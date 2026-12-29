classdef RSMAUELiveView < handle
    % Single writer per UE. The GUI owns the file and never acknowledges reads.
    properties (Access=private)
        Map
        User
        Rows
        Samples
    end
    methods
        function o=RSMAUELiveView(directory,user,create,symbols)
            if nargin<4, symbols=32; end
            mustBeMember(symbols,[32 256]);
            o.Samples=4096*(1+5*(symbols==256));
            o.Rows=32+2*(o.Samples+2*48*symbols+52*3+symbols);
            validateattributes(user,{'numeric'},{'scalar','integer','>=',1,'<=',2});
            o.User=user;
            file=fullfile(directory,"live-ue"+user+".bin");
            count=1+3*o.Rows;
            if create
                assert(~isfile(file),'sdr:ofdm:UEView','View already exists.');
                fid=fopen(file,'wb');
                assert(fid>=0,'sdr:ofdm:UEView','Cannot create view.');
                guard=onCleanup(@()fclose(fid));
                assert(fwrite(fid,zeros(count,1),'double')==count);
                clear guard
            end
            info=dir(file);
            assert(isscalar(info) && info.bytes==8*count,'sdr:ofdm:UEView','Invalid view size.');
            o.Map=memmapfile(char(file),'Format',{'uint64',[1 1],'Commit'; ...
                'double',[o.Rows 3],'Frames'},'Repeat',1,'Writable',~create);
            assert(o.Map.Data.Commit==0,'sdr:ofdm:UEView','Expected a fresh view.');
        end
        function publish(o,snapshot)
            history=snapshot.History;
            payload=zeros(o.Rows,3);
            assert(numel(history)<=3,'sdr:ofdm:UEView','Unexpected live history size.');
            for j=1:numel(history)
                x=history{j};
                f=sdr.ofdm.rsmaFDMASnapshot(x.Decoded,o.User,0,x.Sequence);
                fields={x.IQ,f.Points{:},f.Channel,f.Phase};
                dims=cellfun(@size,fields,'UniformOutput',false);
                z=[x.IQ(:);f.Points{1}(:);f.Points{2}(:);f.Points{3}(:);f.Channel(:);f.Phase(:)];
                assert(numel(x.Token)==4 && numel(x.IQ)==o.Samples && 32+2*numel(z)<=o.Rows, ...
                    'sdr:ofdm:UEView','Invalid FDMA display frame.');
                payload(1:29,j)=[double(x.Token(:).') x.Sequence o.User f.Header f.Orders ...
                    f.State f.EVMPercent f.SINRdB f.CFOHz f.Cancelled dims{:}];
                payload(33:32+2*numel(z),j)=[real(z);imag(z)];
            end
            % Prepare all data before opening the odd/even commit window.
            stamp=o.Map.Data.Commit;
            o.Map.Data.Commit=stamp+1;
            o.Map.Data.Frames=payload;
            o.Map.Data.Commit=stamp+2;
        end
        function [snapshot,stamp]=read(o,previous)
            snapshot=[]; stamp=o.Map.Data.Commit;
            if stamp==0 || stamp==previous || bitand(stamp,uint64(1)), return; end
            data=o.Map.Data.Frames;
            if stamp~=o.Map.Data.Commit, return; end
            snapshot=struct('History',{{}});
            for j=1:3
                p=data(:,j);
                if p(6)==0, break; end
                assert(p(6)==o.User,'sdr:ofdm:UEView','Wrong UE.');
                dims=reshape(p(18:29),2,6);
                lengths=prod(dims,1); n=sum(lengths);
                z=complex(p(33:32+n),p(33+n:32+2*n));
                fields=cell(1,6); first=1;
                for k=1:6
                    fields{k}=reshape(z(first:first+lengths(k)-1),dims(:,k).');
                    first=first+lengths(k);
                end
                f=sdr.ofdm.rsmaFDMASnapshot([],o.User,0,p(5));
                f.Header=logical(p(7)); f.Orders=p(8:9).'; f.State=p(10:11).';
                f.EVMPercent=p(12:13).'; f.SINRdB=p(14:15).'; f.CFOHz=p(16);
                f.Cancelled=logical(p(17)); f.Points=fields(2:4);
                f.Channel=fields{5}; f.Phase=fields{6};
                snapshot.History{j}=struct('Token',uint32(p(1:4).'),'Sequence',p(5), ...
                    'IQ',fields{1},'Display',f);
            end
        end
    end
end
