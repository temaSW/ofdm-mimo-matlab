classdef RSMABSLiveView < handle
    % One replaceable display frame. The GUI owns creation and cleanup.
    properties (Access=private)
        Map
    end
    methods
        function o=RSMABSLiveView(directory,create)
            file=fullfile(directory,'live-bs.bin');
            % Header: time, hardware, totals, timing count, IQ count and identity.
            count=26+1500+4*16384;
            if create
                assert(~isfile(file),'sdr:ofdm:BSView','View already exists.');
                fid=fopen(file,'wb');
                assert(fid>=0,'sdr:ofdm:BSView','Cannot create view.');
                guard=onCleanup(@()fclose(fid));
                assert(fwrite(fid,zeros(count+1,1),'double')==count+1);
                clear guard
            end
            info=dir(file);
            assert(isscalar(info) && info.bytes==8*(count+1),'sdr:ofdm:BSView','Invalid view size.');
            o.Map=memmapfile(char(file),'Format',{'uint64',[1 1],'Commit'; ...
                'double',[count 1],'Payload'},'Repeat',1,'Writable',~create);
            assert(o.Map.Data.Commit==0,'sdr:ofdm:BSView','Expected a fresh view.');
        end
        function publish(o,b)
            t=b.Totals; rows=b.TimingMCS; n=size(rows,1);
            payload=zeros(26+1500+4*16384,1);
            payload(1:18)=[b.ElapsedSeconds b.HardwareUsed t.Cycles t.CSI t.LostCSI ...
                t.ACK t.NACK t.Unknown n 0];
            payload(25:26)=t.Status;
            payload(27:26+5*n)=rows(:);
            for k=numel(b.History):-1:1
                h=b.History{k}; iq=h.IQ; m=size(iq,1);
                if m<512 || size(iq,2)~=2, continue; end
                assert(m<=16384 && numel(h.Token)==4,'sdr:ofdm:BSView','Invalid FDMA frame.');
                payload(18:24)=[m h.Sequence h.Totals.Cycles double(h.Token(:).')];
                payload(1527:1526+4*m)=[real(iq(:));imag(iq(:))];
                break
            end
            % Aligned odd/even commit, as in ViewerSnapshot. No reader acknowledgement.
            stamp=o.Map.Data.Commit;
            o.Map.Data.Commit=stamp+1;
            o.Map.Data.Payload=payload;
            o.Map.Data.Commit=stamp+2;
        end
        function [b,stamp]=read(o,previous)
            b=[]; stamp=o.Map.Data.Commit;
            if stamp==0 || stamp==previous || bitand(stamp,uint64(1)), return; end
            data=o.Map.Data.Payload;
            if stamp~=o.Map.Data.Commit, return; end
            b.ElapsedSeconds=data(1); b.HardwareUsed=logical(data(2));
            b.Totals=struct('Cycles',data(3),'CSI',data(4:5).','LostCSI',data(6:7).', ...
                'ACK',data(8:10).','NACK',data(11:13).','Unknown',data(14:16).','Status',data(25:26).');
            n=data(17); m=data(18);
            b.TimingMCS=reshape(data(27:26+5*n),n,5);
            b.History={};
            if m>0
                x=reshape(data(1527:1526+4*m),m,4);
                b.History={struct('Sequence',data(19),'Totals',struct('Cycles',data(20)), ...
                    'Token',uint32(data(21:24).'),'IQ',complex(x(:,1:2),x(:,3:4)))};
            end
        end
    end
end
