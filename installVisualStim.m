function installation = installVisualStim
%INSTALLVISUALSTIM First-run setup for the visual-stimulation package.
%
% Run once from MATLAB:
%
%   cd('C:\path\to\harnett_in_vivo_patch')  % Windows example
%   installVisualStim
%
% The installer:
%   1. Adds this package to the MATLAB path.
%   2. Selects the Python that comes with PsychoPy and checks it.
%   3. Selects the stimulus screen (PsychoPy numbering) and runs the
%      rendering self-test, which measures PsychoPy's grating convention.
%   4. Collects display geometry, the timing check and display warping.
%   5. Collects optional TTL output settings (NI-DAQmx line or Arduino).
%   6. Activates the bundled in-vivo-patch analysis functions.
%   7. Selects a default output directory.
%   8. Saves readable settings to config/installation.json.

projectRoot = fileparts(mfilename('fullpath'));
addpath(projectRoot);

fprintf('\nVisual stimulation package setup\n');
fprintf('================================\n\n');

%% PsychoPy
% Stimuli are presented by PsychoPy in a separate Python process. Use the
% Python interpreter that ships with the PsychoPy standalone installer: it
% already contains PsychoPy, numpy, pyglet and pyserial.
pythonExecutable = selectPsychoPyPython();
fprintf('Checking PsychoPy in %s ...\n', pythonExecutable);
check = vstim.runPresenterCommand(pythonExecutable, "check", strings(1,0), 180);
if isempty(check.packages.psychopy) || isempty(check.packages.numpy)
    error('vstim:PsychoPyMissing', ...
        ['%s cannot import PsychoPy and numpy:\n%s\nSelect the python ' ...
         'executable inside the PsychoPy installation folder.'], ...
        pythonExecutable, strjoin(string(check.problems), newline))
end
fprintf('PsychoPy %s on Python %s.\n\n', check.packages.psychopy, ...
    check.pythonVersion);

%% Display configuration
screenNumber = NaN; % NaN means the last PsychoPy screen at run time.
resolutionPx = [1920 1080];
screens = check.screens;
if isempty(screens)
    warning('vstim:ScreenEnumerationFailed', ...
        'PsychoPy reported no screens. Automatic selection will be used.')
else
    screenLabels = ["Automatic (last screen)", arrayfun(@(sc) string(sprintf( ...
        'Screen %d: %dx%d at (%d, %d)', sc.index, sc.widthPx, sc.heightPx, ...
        sc.xPx, sc.yPx)), screens(:)')];
    [selection, accepted] = listdlg('PromptString', ...
        'Select the stimulus display (PsychoPy screen numbering):', ...
        'SelectionMode', 'single', 'ListString', cellstr(screenLabels), ...
        'InitialValue', 1, 'Name', 'Stimulus display', 'ListSize', [360 160]);
    if ~accepted
        error('vstim:InstallCancelled', 'Installation cancelled.')
    end
    if selection > 1
        screenNumber = screens(selection-1).index;
        geometryScreen = screens(selection-1);
    else
        geometryScreen = screens(end);
    end
    resolutionPx = [geometryScreen.widthPx, geometryScreen.heightPx];
end

%% Rendering self-test
% Draws reference stimuli off-screen in a small window and compares the
% pixels with the formulas Psychtoolbox used. This measures PsychoPy's
% grating phase convention (and therefore drift direction) on this computer.
selftestScreen = strings(1,0);
if ~isnan(screenNumber)
    selftestScreen = ["--screen", string(screenNumber)];
end
fprintf('Running the PsychoPy rendering self-test ...\n');
selftest = vstim.runPresenterCommand(pythonExecutable, "selftest", ...
    selftestScreen, 180);
printSelftest(selftest);
if ~selftest.passed
    choice = questdlg({ ...
        'The PsychoPy rendering self-test did not pass (details are in the', ...
        'Command Window). Grating protocols will refuse to run until it', ...
        'passes. Bars and sparse noise are unaffected.', ' ', ...
        'Continue the installation anyway?'}, 'Rendering self-test', ...
        'Continue', 'Cancel', 'Cancel');
    if ~strcmp(choice, 'Continue')
        error('vstim:InstallCancelled', ...
            'Installation cancelled after a failed rendering self-test.')
    end
end

defaults = {'52.7', '29.6', '9', '0', '0'};
answers = inputdlg({ ...
    'Monitor width (cm):', ...
    'Monitor height (cm):', ...
    'Straight-line distance from eye to monitor center (cm):', ...
    'Monitor-center horizontal offset from head (cm; + animal-right):', ...
    'Monitor-center vertical offset from head (cm; + above head):'}, ...
    'Display geometry', [1 48], defaults);
if isempty(answers)
    error('vstim:InstallCancelled', 'Installation cancelled.')
end

monitorWidthCm = parsePositiveScalar(answers{1}, 'Monitor width');
monitorHeightCm = parsePositiveScalar(answers{2}, 'Monitor height');
viewingDistanceCm = parsePositiveScalar(answers{3}, 'Viewing distance');
monitorCenterXcm = parseFiniteScalar(answers{4}, 'Horizontal offset');
monitorCenterYcm = parseFiniteScalar(answers{5}, 'Vertical offset');

geometryCfg = vstim.defaultConfig("Moving bars");
geometryCfg.display.monitorWidthCm = monitorWidthCm;
geometryCfg.display.monitorHeightCm = monitorHeightCm;
geometryCfg.display.viewingDistanceCm = viewingDistanceCm;
geometryCfg.display.monitorCenterXcm = monitorCenterXcm;
geometryCfg.display.monitorCenterYcm = monitorCenterYcm;
geometryCfg = vstim.normalizeDisplayGeometry(geometryCfg);
azimuthLimitsDeg = geometryCfg.display.azimuthLimitsDeg;
elevationLimitsDeg = geometryCfg.display.elevationLimitsDeg;
monitorCenterAzimuthDeg = geometryCfg.display.monitorCenterAzimuthDeg;
monitorCenterElevationDeg = geometryCfg.display.monitorCenterElevationDeg;

skipAnswer = questdlg( ...
    ['Require a stable refresh-rate measurement before each run? ' ...
     'This is strongly recommended for experiments.'], ...
    'Timing check', 'Require (recommended)', 'Skip for testing', ...
    'Require (recommended)');
skipSyncTests = strcmp(skipAnswer, 'Skip for testing');

warpChoices = ["No warp (default)", "Spherical (PsychoPy Warper)", ...
    "Cylindrical (PsychoPy Warper)", "PsychoPy warp file"];
[warpSelection, accepted] = listdlg('PromptString', ...
    {'Display warping. The default is unwarped, constant-pixel', ...
     'presentation. Psychtoolbox calibration files cannot be used.'}, ...
    'SelectionMode', 'single', 'ListString', cellstr(warpChoices), ...
    'InitialValue', 1, 'Name', 'Display warping', 'ListSize', [360 100]);
if ~accepted
    error('vstim:InstallCancelled', 'Installation cancelled.')
end
warpModes = ["none", "spherical", "cylindrical", "warpfile"];
warpMode = warpModes(warpSelection);
warpFile = "";
if warpMode == "warpfile"
    [warpName, warpPath] = uigetfile('*.*', 'Select a PsychoPy warp file');
    if isequal(warpName, 0)
        error('vstim:InstallCancelled', ...
            'Installation cancelled before selecting a warp file.')
    end
    warpFile = string(fullfile(warpPath, warpName));
end

%% Optional TTL output
% The TTL marks each stimulus onset for the recording system. It can come
% from an NI-DAQmx digital line (e.g. a USB-6001) or from an Arduino.
nidaqLines = nidaqDigitalLines(check);
ttlChoices = ["NI-DAQmx digital line (e.g. USB-6001)", ...
    "Arduino (serial port)", "Disabled"];
initialChoice = 2;
if ~isempty(nidaqLines)
    initialChoice = 1;
end
[ttlSelection, accepted] = listdlg('PromptString', ...
    'TTL output marking each stimulus onset:', 'SelectionMode', 'single', ...
    'ListString', cellstr(ttlChoices), 'InitialValue', initialChoice, ...
    'Name', 'TTL output', 'ListSize', [340 80]);
if ~accepted
    error('vstim:InstallCancelled', 'Installation cancelled.')
end
ttlEnabled = ttlSelection ~= 3;
syncDevice = "arduino";
nidaqLine = "Dev1/port0/line0";
serialPort = "COM9";
baudRate = 128000;

if ttlSelection == 1
    syncDevice = "nidaq";
    if ~isfield(check.packages, 'nidaqmx') || isempty(check.packages.nidaqmx)
        error('vstim:NidaqmxMissing', ...
            ['PsychoPy''s Python cannot import nidaqmx. Install it (from an ' ...
             'administrator command prompt if PsychoPy is in Program Files):' ...
             '\n  "%s" -m pip install nidaqmx\nThe NI-DAQmx driver must also ' ...
             'be installed. Then run installVisualStim again.'], pythonExecutable)
    end
    if isempty(nidaqLines)
        lineAnswer = inputdlg({['No NI-DAQmx digital lines were found. ' ...
            'Digital output line:']}, 'NI-DAQmx line', [1 50], {char(nidaqLine)});
        if isempty(lineAnswer)
            error('vstim:InstallCancelled', 'Installation cancelled.')
        end
        nidaqLine = string(strtrim(lineAnswer{1}));
    else
        [lineSelection, accepted] = listdlg('PromptString', ...
            'Select the digital output line wired to the recording system:', ...
            'SelectionMode', 'single', 'ListString', cellstr(nidaqLines), ...
            'InitialValue', 1, 'Name', 'NI-DAQmx line', 'ListSize', [340 200]);
        if ~accepted
            error('vstim:InstallCancelled', 'Installation cancelled.')
        end
        nidaqLine = extractBefore(nidaqLines(lineSelection) + " ", " ");
    end
    fprintf('Driving %s low to check it ...\n', nidaqLine);
    [lineOK, lineDiagnostic] = vstim.forceTtlLow(struct('enabled', true, ...
        'device', "nidaq", 'nidaqLine', nidaqLine), pythonExecutable);
    if ~lineOK
        error('vstim:NidaqLineFailed', 'Could not use %s:\n%s', ...
            nidaqLine, lineDiagnostic)
    end
    fprintf('%s is usable and low.\n\n', nidaqLine);
elseif ttlSelection == 2
    ports = string(serialportlist("all"));
    portChoices = [ports(:); "Enter another port"];
    if isempty(ports)
        portChoices = "Enter another port";
    end
    [selection, accepted] = listdlg('PromptString', ...
        'Select the Arduino serial port:', 'SelectionMode', 'single', ...
        'ListString', cellstr(portChoices), 'InitialValue', 1, ...
        'Name', 'Arduino serial port');
    if ~accepted
        error('vstim:InstallCancelled', 'Installation cancelled.')
    end
    if selection <= numel(ports)
        serialPort = ports(selection);
    else
        portAnswer = inputdlg({'Serial port:', 'Baud rate:'}, ...
            'Arduino connection', [1 40], {'COM9', '128000'});
        if isempty(portAnswer)
            error('vstim:InstallCancelled', 'Installation cancelled.')
        end
        serialPort = string(strtrim(portAnswer{1}));
        baudRate = parsePositiveScalar(portAnswer{2}, 'Baud rate');
    end
end

%% Bundled in-vivo-patch analysis functions
vendorRoot = fullfile(projectRoot,'vendor','in_vivo_patch');
requiredVendorFiles = {
    fullfile(vendorRoot,'toolbox','io','loadws.m')
    fullfile(vendorRoot,'toolbox','io','ws','loadDataFile.m')
    fullfile(vendorRoot,'toolbox','preprocess','preprocess.m')};
if ~all(cellfun(@isfile,requiredVendorFiles))
    error('vstim:BundledAnalysisMissing', ...
        'The package-local in-vivo-patch analysis files are incomplete.')
end
addpath(genpath(vendorRoot));

%% Output directory
uiwait(msgbox({ ...
    'Select where stimulus-run log files will be saved.', ...
    'Each log contains the exact stimulus sequence, presentation', ...
    'timestamps, display geometry, TTL settings, and run status.', ...
    ' ', ...
    'This is the fallback location used when no recent WaveSurfer H5 is', ...
    'detected. When detection succeeds, the log is automatically saved', ...
    'beside that H5. You can change this fallback later in the Session tab.'}, ...
    'Stimulus log output folder', 'modal'));
outputDirectory = uigetdir(projectRoot, ...
    'Select the default stimulus-run output folder');
if isequal(outputDirectory, 0)
    error('vstim:InstallCancelled', 'Installation cancelled.')
end

%% Save installation settings
% 2.0.0: PsychoPy presenter (psychopy section, warpMode, PsychoPy screens).
installation.schemaVersion = "2.0.0";
installation.projectRoot = string(projectRoot);
installation.platform = string(computer);
installation.matlabRelease = string(version('-release'));
installation.psychopy.pythonExecutable = string(pythonExecutable);
installation.psychopy.pythonVersion = string(check.pythonVersion);
installation.psychopy.psychopyVersion = string(check.packages.psychopy);
installation.psychopy.pyserialVersion = string(check.packages.pyserial);
installation.psychopy.selftestPassed = logical(selftest.passed);
installation.psychopy.selftestAt = string(datetime('now', ...
    'Format', 'yyyy-MM-dd HH:mm:ss'));
installation.psychopy.gratingPhaseSign = selftestValue(selftest, 'gratingPhaseSign');
installation.psychopy.gratingPhaseOffsetCycles = ...
    selftestValue(selftest, 'gratingPhaseOffsetCycles');
installation.display.screenNumber = screenNumber;
installation.display.monitorWidthCm = monitorWidthCm;
installation.display.monitorHeightCm = monitorHeightCm;
installation.display.resolutionPx = resolutionPx;
installation.display.viewingDistanceCm = viewingDistanceCm;
installation.display.monitorCenterXcm = monitorCenterXcm;
installation.display.monitorCenterYcm = monitorCenterYcm;
installation.display.monitorCenterAzimuthDeg = monitorCenterAzimuthDeg;
installation.display.monitorCenterElevationDeg = monitorCenterElevationDeg;
installation.display.monitorHorizontalDistanceCm = ...
    geometryCfg.display.monitorHorizontalDistanceCm;
installation.display.monitorForwardDistanceCm = ...
    geometryCfg.display.monitorForwardDistanceCm;
installation.display.azimuthLimitsDeg = azimuthLimitsDeg;
installation.display.elevationLimitsDeg = elevationLimitsDeg;
installation.display.skipSyncTests = skipSyncTests;
installation.display.warpMode = warpMode;
installation.display.warpFile = warpFile;
installation.display.warpEyepoint = [];
installation.sync.enabled = ttlEnabled;
installation.sync.device = syncDevice;
installation.sync.nidaqLine = nidaqLine;
installation.sync.port = serialPort;
installation.sync.baudRate = baudRate;
installation.session.outputDirectory = string(outputDirectory);
if ispc
    installation.session.wavesurferParentDirectory = "D:\ephys\btsp";
end
installation.installedAt = string(datetime('now', ...
    'Format', 'yyyy-MM-dd HH:mm:ss Z'));

configDirectory = fullfile(projectRoot, 'config');
if ~exist(configDirectory, 'dir')
    mkdir(configDirectory);
end
configFile = fullfile(configDirectory, 'installation.json');
fid = fopen(configFile, 'w');
if fid < 0
    error('vstim:ConfigWriteFailed', ...
        'Could not write installation configuration to %s.', configFile)
end
cleanup = onCleanup(@() fclose(fid));
fprintf(fid, '%s\n', jsonencode(installation, PrettyPrint=true));
clear cleanup

% Persist package paths when MATLAB permits it. The JSON configuration
% remains valid even if savepath is unavailable.
addpath(projectRoot);
addpath(genpath(vendorRoot));
addpath(projectRoot,'-begin');
pathStatus = savepath;
if pathStatus ~= 0
    warning('vstim:PathNotSaved', ...
        ['MATLAB could not persist its search path. Run setupVisualStim ' ...
         'at the beginning of future MATLAB sessions.'])
end

fprintf('PsychoPy Python: %s\n', pythonExecutable);
fprintf('Rendering self-test passed: %s\n', string(selftest.passed));
fprintf('Bundled in-vivo-patch code: %s\n', vendorRoot);
fprintf('Configuration: %s\n', configFile);
fprintf('Output folder: %s\n', outputDirectory);
if ttlEnabled && syncDevice == "nidaq"
    fprintf('TTL output: NI-DAQmx line %s\n\n', nidaqLine);
elseif ttlEnabled
    fprintf('TTL output: Arduino on %s\n\n', serialPort);
else
    fprintf('TTL output: disabled\n\n');
end
fprintf('Monitor azimuth limits: [%.2f %.2f] deg\n', azimuthLimitsDeg);
fprintf('Monitor elevation limits: [%.2f %.2f] deg\n\n', elevationLimitsDeg);

msgbox({ ...
    'Visual stimulation setup is complete.', ...
    'Start the application with:', ...
    'VisualStimGUI', ...
    ' ', ...
    'Start quick RF analysis with:', ...
    'VisualAnalysisGUI'}, 'Installation complete', 'modal');
end

function value = parsePositiveScalar(text, label)
value = str2double(text);
if ~isfinite(value) || value <= 0
    error('vstim:InvalidInstallationValue', ...
        '%s must be a positive number.', label)
end
end

function value = parseFiniteScalar(text, label)
value = str2double(text);
if ~isfinite(value)
    error('vstim:InvalidInstallationValue', ...
        '%s must be a finite number.', label)
end
end

function pythonExecutable = selectPsychoPyPython
% Prefer VSTIM_PYTHON, then a previous selection, then the standard
% PsychoPy standalone locations; otherwise ask for the file.
candidates = string(getenv('VSTIM_PYTHON'));
previous = vstim.loadInstallationConfig();
if isfield(previous, 'psychopy') && isfield(previous.psychopy, 'pythonExecutable')
    candidates(end+1) = string(previous.psychopy.pythonExecutable);
end
if ispc
    roots = [string(getenv('ProgramFiles')), ...
        string(getenv('LOCALAPPDATA')) + "\Programs"];
    for root = roots
        candidates = [candidates, root + "\PsychoPy\python.exe", ...
            root + "\PsychoPy3\python.exe"]; %#ok<AGROW>
    end
elseif ismac
    candidates(end+1) = "/Applications/PsychoPy.app/Contents/MacOS/python";
end
candidates = candidates(strlength(candidates) > 0);
found = candidates(arrayfun(@isfile, candidates));
if ~isempty(found)
    choice = questdlg({'Use this Python for PsychoPy?', char(found(1))}, ...
        'PsychoPy Python', 'Use it', 'Choose another', 'Use it');
    if strcmp(choice, 'Use it')
        pythonExecutable = found(1);
        return
    elseif isempty(choice)
        error('vstim:InstallCancelled', 'Installation cancelled.')
    end
end
uiwait(msgbox({ ...
    'Select the python executable that comes with PsychoPy.', ...
    'With the PsychoPy standalone installer this is python.exe in the', ...
    'PsychoPy installation folder, e.g. C:\Program Files\PsychoPy.'}, ...
    'Select PsychoPy Python', 'modal'));
if ispc
    filter = {'python.exe', 'Python executable (python.exe)'};
else
    filter = {'*', 'Python executable'};
end
[name, folder] = uigetfile(filter, 'Select the PsychoPy python executable');
if isequal(name, 0)
    error('vstim:InstallCancelled', ...
        'Installation cancelled before selecting PsychoPy''s Python.')
end
pythonExecutable = string(fullfile(folder, name));
end

function printSelftest(report)
if isfield(report, 'error') && strlength(string(report.error)) > 0
    fprintf('  Self-test error: %s\n', string(report.error));
end
if isfield(report, 'checks') && ~isempty(report.checks)
    checks = report.checks;
    if ~iscell(checks)
        % The checks carry different fields, so jsondecode may return a
        % cell array; never concatenate them into one struct array.
        checks = num2cell(checks);
    end
    for k = 1:numel(checks)
        check = checks{k};
        if check.passed
            mark = 'PASS';
        else
            mark = 'FAIL';
        end
        fprintf('  [%s] %s: %s\n', mark, check.name, check.detail);
    end
end
fprintf('\n');
end

function value = selftestValue(report, name)
value = NaN;
if isfield(report, name) && ~isempty(report.(name))
    value = double(report.(name));
end
end

function lines = nidaqDigitalLines(check)
% "Dev1/port0/line0 (USB-6001)" for every NI-DAQmx digital output line.
lines = strings(0, 1);
if ~isfield(check, 'nidaqDevices') || isempty(check.nidaqDevices)
    return
end
devices = check.nidaqDevices;
if ~iscell(devices)
    devices = num2cell(devices);
end
for k = 1:numel(devices)
    doLines = string(devices{k}.doLines);
    lines = [lines; doLines(:) + " (" + string(devices{k}.productType) + ")"]; %#ok<AGROW>
end
end
