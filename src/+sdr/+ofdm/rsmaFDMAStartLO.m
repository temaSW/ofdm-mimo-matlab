function audit=rsmaFDMAStartLO(c,stopped,invoke)
%RSMAFDMASTARTLO Enable TX synthesizers before GUI RF workers claim USB.
id='sdr:ofdm:FDMATxLO';
assert(c.Mode=="pluto" && isfield(c.Fast,'FDMADiagnostic') && ...
    sdr.ofdm.rsmaFDMAEnabled(c) && c.Radio.Connection=="antennas", ...
    id,'Expected the physical FDMA GUI antenna profile.');
sdr.ofdm.rsmaLiveValidate(c);
serials=reshape([c.Fast.Nodes.Devices.RadioID],1,[]);
assert(sdr.ofdm.rsmaFDMAQualifiedIDs(serials), ...
    id,'Unexpected BS/UE identities for TX LO control.');
if nargin<3, invoke=@command; end
assert(~stopped(),id,'Cancelled before TX LO preflight.');
listing=invoke("iio_info","-S usb");
audit=struct('Serial',{},'URI',{},'Before',{},'Powerdown',{});
lo=" -o -c ad9361-phy altvoltage1 powerdown";
for k=1:3
    sn=extractAfter(serials(k),3);
    tokens=regexp(listing,"serial="+sn+" \[(usb:[0-9.]+)\]",'tokens');
    assert(isscalar(tokens),id,'Expected one USB device for %s.',sn);
    uri=string(tokens{1}{1});
    assert(attr(uri," -C hw_serial")=="hw_serial: "+sn && ...
        attr(uri," -C hw_model")=="hw_model: Analog Devices ANTSDR Rev.C (Z7020-AD9361)" && ...
        attr(uri," -C fw_version")=="fw_version: v0.38-dirty", ...
        id,'Unexpected E316 identity at %s.',uri);
    before=str2double(attr(uri,lo));
    assert(ismember(before,[0 1]),id,'Invalid TX LO state on %s.',sn);
    audit(k)=struct('Serial',sn,'URI',uri,'Before',before,'Powerdown',before);
end
changed=[];
try
    for k=1:3
        assert(~stopped(),id,'Cancelled before enabling TX LO.');
        if audit(k).Before==1
            changed(end+1)=k; %#ok<AGROW>
            attr(audit(k).URI,lo+" 0");
        end
        audit(k).Powerdown=str2double(attr(audit(k).URI,lo));
        assert(audit(k).Powerdown==0,id,'TX LO still disabled on %s.',audit(k).Serial);
    end
    assert(~stopped(),id,'Cancelled during TX LO preflight.');
catch ex
    for j=changed
        try
            attr(audit(j).URI,lo+" 1");
            assert(str2double(attr(audit(j).URI,lo))==1,id,'TX LO rollback failed.');
        catch failure
            ex=addCause(ex,failure);
        end
    end
    rethrow(ex)
end
    function value=attr(uri,args)
        value=strtrim(invoke("iio_attr","-u "+uri+args));
    end
    function value=command(tool,args)
        % Use the bundled CLI in a separate process, including for async USB.
        exe=fullfile(fileparts(c.Fast.RuntimeRoot),'mu_runtime_libusb130','MinGW64',tool+".exe");
        assert(isfile(exe),id,'Missing USB preflight tool: %s',exe);
        p=System.Diagnostics.Process();
        cleanup=onCleanup(@()p.Dispose());
        p.StartInfo.FileName=char(exe);
        p.StartInfo.Arguments=char(args);
        p.StartInfo.UseShellExecute=false;
        p.StartInfo.CreateNoWindow=true;
        p.StartInfo.RedirectStandardOutput=true;
        p.StartInfo.RedirectStandardError=true;
        assert(p.Start(),id,'Could not start %s.',tool);
        stdout=p.StandardOutput.ReadToEndAsync();
        stderr=p.StandardError.ReadToEndAsync();
        if ~p.WaitForExit(int32(5000))
            p.Kill();
            error(id,'USB preflight timeout in %s.',tool);
        end
        % libiio 0.21 returns 1 for a successful scan. Match all serials above.
        assert(p.ExitCode==0 || (tool=="iio_info" && p.ExitCode==1), ...
            id,'%s failed: %s',tool,char(stderr.Result));
        value=string(char(stdout.Result));
    end
end
