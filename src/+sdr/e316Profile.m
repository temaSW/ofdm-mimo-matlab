function profile = e316Profile(root)
%E316PROFILE Resolve the stand kit without a picker or device discovery.
% Prefer an explicit deployment, then a portable kit or the user's shared kit.
profile = getenv('SDR_FDMA_PROFILE');
if ~isempty(profile), return; end
profile = fullfile(root,'E316','e316.mat');
if isfile(profile), return; end
local = getenv('LOCALAPPDATA');
if ~isempty(local)
    profile = fullfile(local,'ofdm-mimo-matlab','E316','e316.mat');
    if isfile(profile), return; end
end

% Older checkouts may have a profile selected before shared kits existed.
cache = fullfile(root,'results','e316.local.txt');
if isfile(cache)
    profile = strtrim(fileread(cache,'Encoding','UTF-8'));
    if isfile(profile), return; end
end
error('sdr:LabProfile', ...
    'Скопируйте папку E316 из комплекта стенда рядом с setup.m и повторите запуск.');
end
