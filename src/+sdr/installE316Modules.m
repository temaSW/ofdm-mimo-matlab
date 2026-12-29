function installE316Modules(profileFolder)
%INSTALLE316MODULES Import missing MEX files from the selected stand kit.
% No builds, device access or replacement of installed binaries.
arguments
    profileFolder (1,1) string
end
folder = string(fileparts(mfilename('fullpath')));
locations = profileFolder;
[parent,name] = fileparts(profileFolder);
if strcmpi(name,"results")
    locations(end+1) = fullfile(parent,"src","+sdr");
end

% Each release pin covers the listed source files followed by the MEX bytes.
install("nativeTransport",["nativeTransport.cpp","nativeIOGate.h","nativeAsyncUSB.h"], ...
    "d29dac23dde19662989c1826d75a8d5402658645a4a244fb8e643e6c8d8197cd");
install("nativeUSBTrace","nativeUSBTrace.cpp", ...
    "f12465c0f29e94150b94b54d9b1e609ab8341bfb4444d26dbcd03dd4f9912ddd");

    function install(component,sources,expected)
        name = component+".mexw64";
        target = fullfile(folder,name);
        if isfile(target), return; end
        candidates = fullfile(locations,name);
        idx = find(isfile(candidates),1);
        if isempty(idx), return; end
        bytes = System.IO.File.ReadAllBytes(char(candidates(idx)));
        data = uint8.empty(1,0);
        for file = sources
            part = uint8(System.IO.File.ReadAllBytes(char(fullfile(folder,file))));
            data = [data reshape(part,1,[])]; %#ok<AGROW>
        end
        algorithm = System.Security.Cryptography.SHA256.Create();
        dispose = onCleanup(@()algorithm.Dispose());
        digest = uint8(algorithm.ComputeHash([data reshape(uint8(bytes),1,[])]));
        assert(strcmpi(reshape(dec2hex(digest,2).',1,[]),expected), ...
            'sdr:LabModule','The supplied %s does not match this E316 release.',name);

        % Write the verified bytes as a fresh installation. Copying an older
        % timestamp would trigger a rebuild on a newly extracted checkout.
        stream = System.IO.File.Open(char(target),System.IO.FileMode.CreateNew);
        closeFile = onCleanup(@()stream.Dispose());
        stream.Write(bytes,0,bytes.Length);
        clear closeFile
        metadata = fullfile(folder,component+".local.json");
        if ~isfile(metadata)
            info = struct('Toolchain',"mingw",'Compiler',"g++.exe", ...
                'CompilerSupportedByMathWorks',false);
            writelines(string(jsonencode(info)),metadata,Encoding="UTF-8");
        end
    end
end
