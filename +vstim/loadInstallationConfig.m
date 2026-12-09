function installation = loadInstallationConfig(projectRoot)
%LOADINSTALLATIONCONFIG Read config/installation.json when it exists.

if nargin < 1
    projectRoot = fileparts(fileparts(mfilename('fullpath')));
end
configFile = fullfile(projectRoot, 'config', 'installation.json');
if ~isfile(configFile)
    installation = struct();
    return
end

installation = jsondecode(fileread(configFile));
if isfield(installation,'platform') && ...
        ~strcmpi(string(installation.platform),string(computer))
    warning('vstim:InstallationPlatformMismatch', ...
        ['The saved installation belongs to %s, but MATLAB is running on ' ...
         '%s. Run installVisualStim on this machine.'], ...
        string(installation.platform),string(computer))
    installation = struct();
    return
elseif ispc && ~isfield(installation,'platform') && hasUnixPath(installation)
    warning('vstim:InstallationPlatformMismatch', ...
        ['The untagged installation contains Unix paths. Run ' ...
         'installVisualStim on this Windows machine.'])
    installation = struct();
    return
end
if ~isfield(installation, 'psychopy')
    % Written by the Psychtoolbox version of installVisualStim. Keep the rig
    % geometry, TTL and folders, but convert the screen numbering and
    % geometry-correction settings. PsychoPy itself is not configured until
    % installVisualStim is run again.
    installation.legacyPsychtoolboxInstallation = true;
    if isfield(installation, 'display') && ...
            isfield(installation.display, 'screenNumber')
        installation.display.screenNumber = ...
            vstim.psychtoolboxToPsychoPyScreen(installation.display.screenNumber);
    end
end
if isfield(installation, 'display')
    installation.display = vstim.migrateDisplaySettings(installation.display);
end
vendorRoot = fullfile(projectRoot,'vendor','in_vivo_patch');
if isfolder(vendorRoot) && ~pathContainsDirectory(vendorRoot)
    addpath(genpath(vendorRoot));
end
if ~pathContainsDirectory(projectRoot)
    addpath(projectRoot,'-begin');
end
end

function present = pathContainsDirectory(directory)
entries = string(strsplit(path,pathsep));
if ispc
    present = any(strcmpi(entries,string(directory)));
else
    present = any(entries == string(directory));
end
end

function unixPath = hasUnixPath(installation)
unixPath = isfield(installation,'psychtoolboxPath') && ...
    startsWith(string(installation.psychtoolboxPath),"/");
if isfield(installation,'psychopy') && ...
        isfield(installation.psychopy,'pythonExecutable')
    unixPath = unixPath || ...
        startsWith(string(installation.psychopy.pythonExecutable),"/");
end
end
