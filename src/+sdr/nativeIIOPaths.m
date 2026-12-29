function paths = nativeIIOPaths(options)
%NATIVEIIOPATHS Resolve local libiio layouts and compiler-specific imports.
arguments
    options.Root (1,1) string = string(getenv('SDR_LIBIIO_ROOT'))
    options.Toolchain (1,1) string {mustBeMember(options.Toolchain,["auto","msvc","mingw"])} = "auto"
end
root = strtrim(options.Root);
if strlength(root)==0
    root = string(matlabshared.supportpkg.getSupportPackageRoot());
end
assert(isfolder(root),'sdr:NativeBuildIIO', ...
    'Local libiio root does not exist: %s. Install the Pluto support package or set SDR_LIBIIO_ROOT.',root);
candidates = [root,fullfile(root,'win64'), ...
    fullfile(root,'3P.instrset','libiio.instrset','win64')];
for candidate = candidates
    paths = describe(candidate,options.Toolchain);
    if ~isempty(paths), return; end
end
% Search only the selected installation root, never sibling releases/drives.
dlls = dir(fullfile(root,'**','libiio.dll'));
for index = 1:numel(dlls)
    candidate = string(fileparts(dlls(index).folder));
    paths = describe(candidate,options.Toolchain);
    if ~isempty(paths), return; end
end
error('sdr:NativeBuildIIO', ...
    ['Local libiio headers/DLL for %s were not found under %s. Supported 64-bit layouts: ' ...
    'MS64/MinGW64 and Windows-VS-2019-x64/Windows-VS-2022-x64/Windows-MinGW-W64. ' ...
    'Set SDR_LIBIIO_ROOT to the local libiio win64 directory if necessary.'],options.Toolchain,root);
end

function paths = describe(root,toolchain)
paths = [];
if ~isfile(fullfile(root,'include','iio.h')), return; end
msvc = findDLL(root,["Windows-VS-2022-x64","Windows-VS-2019-x64","MS64"]);
mingw = findDLL(root,["Windows-MinGW-W64","MinGW64"]);
dll = msvc;
if toolchain=="mingw" || (toolchain=="auto" && strlength(dll)==0), dll = mingw; end
if strlength(dll)==0, return; end
paths = struct('Root',root,'IncludeDirectory',fullfile(root,'include'), ...
    'DLLDirectory',dll,'MSVCImportLibrary',importFile(msvc,'libiio.lib'), ...
    'MinGWImportLibrary',importFile(mingw,'libiio.dll.a'));
end

function folder = findDLL(root,names)
folder = "";
for name = names
    candidate = fullfile(root,name);
    if isfile(fullfile(candidate,'libiio.dll')), folder = candidate; return; end
end
end

function path = importFile(folder,name)
path = "";
if strlength(folder)>0 && isfile(fullfile(folder,name)), path = fullfile(folder,name); end
end
