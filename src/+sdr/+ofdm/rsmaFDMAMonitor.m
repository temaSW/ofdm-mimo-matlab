function rsmaFDMAMonitor(directory)
%RSMAFDMAMONITOR Run the paced experiment outside the graphics process.
s=load(fullfile(directory,'options.mat'),'options');
options=s.options;
map=memmapfile(char(fullfile(directory,'progress.bin')),'Format','double','Writable',true);
args=namedargs2cell(options);
try
    out=ofdmRSMAFDMAProcesses(args{:},PacedOnly=true,Observer=@publish,ViewerDirectory=directory);
    out.Code.rsmaFDMAMonitor=fileread(which('sdr.ofdm.rsmaFDMAMonitor'));
    out.Code.rsmaFDMASnapshot=fileread(which('sdr.ofdm.rsmaFDMASnapshot'));
    out.Code.rsmaFDMASpectrum=fileread(which('sdr.ofdm.rsmaFDMASpectrum'));
    save(fullfile(directory,'result.mat'),'out','-v7.3');
catch ex
    if ~strcmp(ex.identifier,'sdr:ofdm:FDMAStopped'), rethrow(ex); end
end

    function publish(k,b)
        assert(map.Data(1)==0,'sdr:ofdm:FDMAStopped','Stopped by viewer.');
        if k==0, return; end
        i=k-options.Warmup-1;
        if i>0
            % Interval k-1 -> k. The UL in k acknowledges DATA k-1.
            j=k-1;
            fresh=all(b.Received(j,:)) && b.Source(k)==b.Sequence(j) && ~b.Bootstrap(k);
            mcs=b.MCS(j,:); mcs(~b.Active(j,:))=NaN;
            row=[1000*(b.Start(k)-b.Start(j)),1000*(b.Ready(k)-b.Start(j)), ...
                1000*(b.Target(k)-b.Ready(k)),fresh,b.Received(j,:),mcs, ...
                b.State(k,:,1),b.State(k,:,2)];
            map.Data(2+13*(i-1)+(1:13))=row.';
        end
        % Publish the count last. Completed columns are immutable.
        map.Data(2)=k;
    end
end
