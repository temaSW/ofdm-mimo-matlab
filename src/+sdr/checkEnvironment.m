function report = checkEnvironment()
%CHECKENVIRONMENT Inventory software without accessing or configuring a radio.
report.MATLABVersion = string(version);
report.MATLABRelease = string(version('-release'));
report.Computer = string(computer);
report.Products = ver;
report.HasCommunicationsToolbox = any(strcmp({report.Products.Name}, ...
    'Communications Toolbox'));
report.HasPlutoReceiver = ~isempty(which('comm.SDRRxPluto'));
report.HasSdrrx = ~isempty(which('sdrrx'));
report.HardwareProbed = false;
report.Note = "Software inventory only; licenses and radio compatibility not verified.";
if nargout == 0
    disp(report);
end
end
