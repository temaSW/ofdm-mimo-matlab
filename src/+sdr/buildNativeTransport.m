function build = buildNativeTransport(options)
%BUILDNATIVETRANSPORT Explicitly build the native IIO transport, without RF.
% No compiler, support package, driver, or firmware is installed or modified.
arguments
    options.CompilerPath (1,1) string = ""
    options.Force (1,1) logical = false
    options.Component (1,1) string {mustBeMember(options.Component,["nativeTransport","nativeUSBTrace"])} = "nativeTransport"
end
folder = fileparts(mfilename('fullpath'));
source = fullfile(folder,options.Component+".cpp");
dependencies=dir(source);
if options.Component=="nativeTransport"
    dependencies=[dependencies;dir(fullfile(folder,'nativeIOGate.h'))];
end
sourceDatenum=max([dependencies.datenum]);
binary = fullfile(folder,options.Component+"."+string(mexext));
provenancePath = fullfile(folder,options.Component+".local.json");
assert(ispc && strcmp(computer('arch'),'win64'), ...
    'sdr:NativeBuildPlatform','This build helper currently supports Windows x64 only.');
assert(isfile(source),'sdr:NativeBuildSource','Native source is missing: %s',source);
selected = mex.getCompilerConfigurations('C++','Selected');
useMex = strlength(options.CompilerPath)==0 && ~isempty(selected);
toolchain = "auto";
runtimeCompiler = options.CompilerPath;
if strlength(runtimeCompiler)==0 && ~isempty(getenv('MW_MINGW64_LOC'))
    candidate = fullfile(getenv('MW_MINGW64_LOC'),'bin','g++.exe');
    if isfile(candidate), runtimeCompiler = string(candidate); end
end
if useMex
    toolchain = "msvc";
    if contains(string(selected(1).Manufacturer)+string(selected(1).Name),["GNU","MinGW"],'IgnoreCase',true)
        toolchain = "mingw";
    end
elseif strlength(runtimeCompiler)>0
    toolchain = "mingw";
end
% The cached binary's compiler family is portable metadata, unlike its paths.
if isfile(binary) && ~options.Force && isfile(provenancePath)
    binaryInfo = dir(binary);
    if binaryInfo.datenum>=sourceDatenum
        cached = jsondecode(fileread(provenancePath));
        if isfield(cached,'Toolchain'), toolchain = string(cached.Toolchain); end
    end
end
iio = sdr.nativeIIOPaths(Toolchain=toolchain);
includeDirectory = char(iio.IncludeDirectory);
dllDirectory = char(iio.DLLDirectory);
assert(isfile(fullfile(includeDirectory,'iio.h')) && ...
    isfile(fullfile(dllDirectory,'libiio.dll')), ...
    'sdr:NativeBuildIIO','The installed Pluto support package must provide libiio.');
runtimeDirectories = string(dllDirectory);
if strlength(runtimeCompiler)>0
    runtimeDirectories(end+1) = string(fileparts(char(runtimeCompiler)));
end
build = struct('Source',string(source),'Binary',string(binary), ...
    'IIOIncludeDirectory',string(includeDirectory),'DLLDirectory',string(dllDirectory), ...
    'RuntimeDirectories',runtimeDirectories,'Toolchain',toolchain, ...
    'Compiler',"",'CompilerSupportedByMathWorks',false,'Built',false, ...
    'MatlabVersion',string(version),'BuiltUTC',NaT('TimeZone','UTC'));
if isfile(binary) && ~options.Force
    binaryInfo = dir(binary);
    if binaryInfo.datenum>=sourceDatenum
        if isfile(provenancePath)
            provenance = jsondecode(fileread(provenancePath));
            % Build-host metadata must not determine local DLL lookup.
            build.Compiler = string(provenance.Compiler);
            build.CompilerSupportedByMathWorks = provenance.CompilerSupportedByMathWorks;
        else
            build.Compiler = "Unrecorded cached binary";
        end
        return;
    end
end
% Never rebuild a loaded MEX with a live transport session.
[~,loaded] = inmem('-completenames');
assert(~any(strcmpi(string(loaded),string(binary))), ...
    'sdr:NativeBuildLoaded','Stop and clear sdr.%s before rebuilding.',options.Component);
if useMex
    build.Compiler = string(selected(1).Name);
    build.CompilerSupportedByMathWorks = true;
    standard = 'CXXFLAGS=$CXXFLAGS -std=c++17';
    if contains(string(selected(1).Manufacturer),'Microsoft','IgnoreCase',true)
        standard = 'COMPFLAGS=$COMPFLAGS /std:c++17';
    end
    iioImport = iio.MSVCImportLibrary;
    if toolchain=="mingw", iioImport = iio.MinGWImportLibrary; end
    assert(strlength(iioImport)>0,'sdr:NativeBuildIIO','libiio import library for %s is missing.',toolchain);
    mex('-R2017b',standard,['-I' includeDirectory],source, ...
        char(iioImport),'-outdir',folder,'-output',char(options.Component));
else
    compiler = runtimeCompiler;
    assert(strlength(compiler)>0,'sdr:NativeBuildCompiler', ...
        'Select a C++ compiler with mex -setup C++ or set MW_MINGW64_LOC to your MinGW installation.');
    assert(isfile(compiler),'sdr:NativeBuildCompiler','Compiler does not exist: %s',compiler);
    % The fallback is an existing GNU compiler, not a qualified MATLAB compiler.
    build.Compiler = compiler;
    build.RuntimeDirectories = [string(dllDirectory),string(fileparts(char(compiler)))];
    matlabLibraries = fullfile(matlabroot,'extern','lib','win64','mingw64');
    iioImport = iio.MinGWImportLibrary;
    assert(strlength(iioImport)>0 && isfile(iioImport),'sdr:NativeBuildIIO','MinGW libiio import library is missing.');
    commandArguments = [compiler,"-std=c++17","-O2","-shared","-DMATLAB_MEX_FILE", ...
        "-DMATLAB_DEFAULT_RELEASE=R2017b", ...
        "-I"+string(fullfile(matlabroot,'extern','include')), ...
        "-I"+string(includeDirectory),string(source),iioImport, ...
        "-L"+string(matlabLibraries),"-lmex","-lmx", ...
        "-static-libgcc","-static-libstdc++", ...
        "-lwinpthread","-o",string(binary)];
    quote = string(char(34));
    assert(~any(contains(commandArguments,[quote,string(newline),string(char(13))])), ...
        'sdr:NativeBuildPath','Build arguments cannot contain quotes or newlines.');
    quoted = quote+commandArguments+quote;
    command = strjoin(quoted,' ');
    previousPath = getenv('PATH');
    restorePath = onCleanup(@()setenv('PATH',previousPath));
    setenv('PATH',[fileparts(char(compiler)) pathsep previousPath]);
    [status,output] = system(command);
    clear restorePath;
    assert(status==0,'sdr:NativeBuildFailed','Native compiler failed:\n%s',output);
    build.CompilerNote = "Existing GNU fallback; not a MathWorks-qualified R2024b MEX toolchain. Validate loading and transport separately.";
end
assert(isfile(binary),'sdr:NativeBuildFailed','The compiler did not produce the MEX binary.');
build.Built = true;
build.BuiltUTC = string(datetime('now','TimeZone','UTC'));
fid = fopen(provenancePath,'w');
assert(fid>=0,'sdr:NativeBuildProvenance','Cannot write local build provenance.');
closeProvenance = onCleanup(@()fclose(fid));
fprintf(fid,'%s',jsonencode(build));
end
