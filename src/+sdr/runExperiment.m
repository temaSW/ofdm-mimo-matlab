function result = runExperiment(experimentFcn, cfg, options)
%RUNEXPERIMENT Run an explicit simulation/Pluto task with provenance and output.
arguments
    experimentFcn (1,1) function_handle
    cfg (1,1) struct
    options.SaveResults (1,1) logical = false
end
assert(isfield(cfg, 'Mode') && isscalar(string(cfg.Mode)) && ...
    any(string(cfg.Mode) == ["simulation", "pluto"]), ...
    'sdr:UnsupportedMode', 'Supported modes: simulation and explicit pluto.');
assert(isfield(cfg, 'Name') && isscalar(string(cfg.Name)) && ...
    ~isempty(regexp(char(cfg.Name), '^[A-Za-z][A-Za-z0-9_-]*$', 'once')), ...
    'sdr:InvalidName', 'Name must be a portable identifier starting with a letter.');
assert(isfield(cfg, 'Seed'), 'sdr:MissingSeed', 'A reproducible seed is required.');
validateattributes(cfg.Seed, {'numeric'}, ...
    {'scalar', 'integer', 'nonnegative', '<=', 2^32-1});

root = fileparts(fileparts(fileparts(mfilename('fullpath'))));
previousRng = rng;
restoreRng = onCleanup(@() rng(previousRng));
rng(cfg.Seed, 'twister');
result.schemaVersion = 1;
result.config = cfg;
result.metadata.startedUTC = datetime('now', 'TimeZone', 'UTC');
result.metadata.environment = sdr.checkEnvironment();
result.metadata.experiment = string(func2str(experimentFcn));
result.metadata.initialRng = rng;
result.metadata.sourceSnapshot = snapshotSources(root, experimentFcn);
result.artifactPath = "";
result.output = experimentFcn(cfg);
assert(isstruct(result.output) && isscalar(result.output) && ...
    isfield(result.output, 'metrics'), 'sdr:InvalidOutput', ...
    'Experiment must return a scalar struct with a metrics field.');
result.metadata.finishedUTC = datetime('now', 'TimeZone', 'UTC');

if options.SaveResults
    outputDir = fullfile(root, 'results');
    if ~isfolder(outputDir)
        mkdir(outputDir);
    end
    % tempname supplies a unique name without creating a temporary file.
    [~, uniqueName] = fileparts(tempname(outputDir));
    result.artifactPath = string(fullfile(outputDir, ...
        char(cfg.Name + "_" + string(uniqueName) + ".mat")));
    save(result.artifactPath, 'result', '-v7.3');
end
end

function sources = snapshotSources(root, experimentFcn)
% Embed source text in the result instead of creating extra provenance files.
files = [dir(fullfile(root, 'src', '**', '*.m')); ...
    dir(fullfile(root, 'src', '**', '*.cpp')); ...
    dir(fullfile(root, 'src', '**', '*.h')); ...
    dir(fullfile(root, 'experiments', '**', '*.m'))];
sources = struct('path', {}, 'text', {});
for k = 1:numel(files)
    absolutePath = fullfile(files(k).folder, files(k).name);
    sources(end+1) = struct('path', string(absolutePath(numel(root)+2:end)), ...
        'text', string(fileread(absolutePath))); %#ok<AGROW>
end
details = functions(experimentFcn);
% Also capture an external entry point when it has a file on disk.
if isfield(details, 'file') && ~isempty(details.file) && isfile(details.file)
    entryPath = string(details.file);
    if startsWith(entryPath,string(root)+filesep,'IgnoreCase',ispc)
        entryPath = extractAfter(entryPath,strlength(root)+1);
        if any([sources.path]==entryPath), return; end
    end
    sources(end+1) = struct('path',entryPath,'text',string(fileread(details.file)));
end
end
