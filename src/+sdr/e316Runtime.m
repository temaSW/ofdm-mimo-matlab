function folder = e316Runtime(parent,pluto,archive)
%E316RUNTIME Assemble a private runtime from pinned modules and Pluto files.
% Never modify the support package or use its binaries before verification.
archiveHash = '21f2d249ac71ec6423e114175dee05c1b6650578bbb32bfba9d6eec6b656349a';
manifestHash = '490a99fba9ea9da2f1ac11b807253c459cf79eeb6e840c76e6ecc7237e331bb2';
folder = fullfile(parent,['win64-' archiveHash(1:12)]);
if isfolder(folder)
    verifyFiles(folder,'',manifestHash);
    return
end
if nargin<2
    installed = sdr.nativeIIOPaths(Root="",Toolchain="mingw");
    pluto = char(installed.Root);
end
if ~isfolder(parent), mkdir(parent); end
stage = tempname(parent);
mkdir(stage);
cleanup = onCleanup(@()rmdir(stage,'s'));
if nargin<3
    archive = fullfile(stage,'e316-win64-v1.zip');
    url = ['https://github.com/temaSW/ofdm-mimo-matlab/releases/download/' ...
        'e316-win64-v1/e316-win64-v1.zip'];
    fprintf('Загрузка модулей E316 с GitHub...\n');
    websave(archive,url,weboptions('Timeout',90));
end
checkFile(archive,archiveHash);
ready = fullfile(stage,'runtime');
unzip(archive,ready);
verifyFiles(ready,pluto,manifestHash);
if isfolder(folder)
    verifyFiles(folder,'',manifestHash);
else
    movefile(ready,folder);
end
end

function verifyFiles(folder,pluto,expected)
manifest = fullfile(folder,'files.sha256');
checkFile(manifest,expected);
rows = regexp(strtrim(fileread(manifest)),'\r?\n','split');
for k = 1:numel(rows)
    line = rows{k};
    relative = strsplit(line(66:end),'/');
    target = fullfile(folder,relative{:});
    if ~isempty(pluto) && ~isfile(target)
        % Only fill dependencies listed in the pinned manifest.
        source = fullfile(pluto,relative{2:end});
        assert(isfile(source),'sdr:LabPluto', ...
            'В пакете поддержки ADALM-PLUTO для R2024b не найден %s.',relative{end});
        if ~isfolder(fileparts(target)), mkdir(fileparts(target)); end
        copyfile(source,target);
    end
    checkFile(target,line(1:64));
end
end

function checkFile(path,expected)
fid = fopen(path,'rb');
assert(fid>=0,'sdr:LabModule','Не найден файл E316 %s.',path);
closeFile = onCleanup(@()fclose(fid));
assert(strcmp(sdr.e316Digest(fread(fid,Inf,'*uint8')),expected), ...
    'sdr:LabModule','Файл %s не совпадает с версией для стенда E316.',path);
end
