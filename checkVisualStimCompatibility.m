function report = checkVisualStimCompatibility
%CHECKVISUALSTIMCOMPATIBILITY Check requirements for both MATLAB GUIs.
% This is read-only and safe to run before connecting the Arduino or monitor.
% It starts PsychoPy's Python briefly to list its packages and screens; no
% stimulus window is opened.

component = strings(0,1);
status = strings(0,1);
detail = strings(0,1);
release = string(version('-release'));
[year,half] = parseRelease(release);
releaseOK = year>2023 || (year==2023 && half=="b");
addCheck("MATLAB release",releaseOK,"FAIL", ...
    "Running "+release+"; MATLAB R2023b or newer is supported.");

required = ["uifigure","uigridlayout","serialport","jsonencode", ...
    "h5read","h5create"];
for name = required
    addCheck("MATLAB function: "+name,~isempty(which(name)),"FAIL", ...
        "Required by the GUIs or installer.");
end

projectRoot = fileparts(mfilename('fullpath'));
installation = vstim.loadInstallationConfig(projectRoot);
addCheck("Installation configuration",~isempty(fieldnames(installation)), ...
    "WARN","Run installVisualStim if this is missing.");
addCheck("MATLAB Java (presenter process control)",usejava('jvm'), ...
    "FAIL","Start MATLAB normally (not with -nojvm).");
pythonExecutable = "";
try
    [pythonExecutable, pythonSource] = ...
        vstim.presenterPythonExecutable(installation);
    addCheck("PsychoPy Python",true,"FAIL", ...
        pythonExecutable+" ("+pythonSource+")");
catch pythonError
    addCheck("PsychoPy Python",false,"FAIL",string(pythonError.message));
end
if strlength(pythonExecutable) > 0 && usejava('jvm')
    try
        environment = vstim.runPresenterCommand(pythonExecutable, "check", ...
            strings(1,0), 180);
        packages = environment.packages;
        addCheck("PsychoPy",~isempty(packages.psychopy),"FAIL", ...
            "Version "+packageText(packages.psychopy)+" on Python "+ ...
            string(environment.pythonVersion));
        addCheck("numpy",~isempty(packages.numpy),"FAIL", ...
            "Version "+packageText(packages.numpy));
        ttlConfigured = isfield(installation,'sync') && installation.sync.enabled;
        nidaqConfigured = ttlConfigured && isfield(installation.sync,'device') && ...
            string(installation.sync.device) == "nidaq";
        serialStatus = "WARN";
        if ttlConfigured && ~nidaqConfigured
            serialStatus = "FAIL";
        end
        addCheck("pyserial (Arduino TTL)",~isempty(packages.pyserial), ...
            serialStatus,"Version "+packageText(packages.pyserial));
        screenCount = numel(environment.screens);
        screenDetail = sprintf('%d screen(s) visible to PsychoPy.',screenCount);
        screenOK = screenCount > 0;
        if isfield(installation,'display') && ...
                isfield(installation.display,'screenNumber') && ...
                ~isempty(installation.display.screenNumber)
            configured = double(installation.display.screenNumber);
            screenOK = screenOK && configured < screenCount;
            screenDetail = screenDetail + sprintf( ...
                ' Configured stimulus screen: %d.',configured);
        end
        addCheck("Stimulus screen",screenOK,"FAIL",screenDetail);
        for problem = string(environment.problems(:))'
            addCheck("Python environment note",false,"WARN",problem);
        end
    catch environmentError
        addCheck("PsychoPy environment",false,"FAIL", ...
            string(environmentError.message));
    end
end
verified = isfield(installation,'psychopy') && ...
    isfield(installation.psychopy,'selftestPassed') && ...
    logical(installation.psychopy.selftestPassed);
addCheck("PsychoPy rendering self-test",verified,"WARN", ...
    "Required for grating protocols; run installVisualStim to repeat it.");
vendorRoot = fullfile(projectRoot,'vendor','in_vivo_patch');
addpath(genpath(vendorRoot));
addCheck("Bundled WaveSurfer loadws",~isempty(which('loadws')),"FAIL", ...
    "Copied into vendor/in_vivo_patch.");
addCheck("Bundled WaveSurfer raw loader", ...
    ~isempty(which('loadDataFile')),"FAIL", ...
    "Copied into vendor/in_vivo_patch.");
addCheck("Bundled standard preprocessing", ...
    ~isempty(which('preprocess')),"FAIL", ...
    "Copied into vendor/in_vivo_patch.");

if ispc
    platformDetail = "Windows "+string(computer('arch'));
    windowsMex = ~isempty(which('scaledDoubleAnalogDataFromRawMex'));
    if windowsMex
        mexDetail = "Windows WaveSurfer scaling MEX found.";
    else
        mexDetail = ...
            "Windows scaling MEX not found; portable MATLAB fallback will be used.";
    end
    addCheck("Windows platform",true,"FAIL",platformDetail);
    addCheck("WaveSurfer analog scaling",true,"WARN",mexDetail);
else
    addCheck("Host platform",true,"FAIL", ...
        string(computer)+" (Windows should run this check separately).");
end

syncConfigured = ~isempty(fieldnames(installation)) && ...
    isfield(installation,'sync') && installation.sync.enabled;
if syncConfigured && isfield(installation.sync,'device') && ...
        string(installation.sync.device) == "nidaq"
    configuredLine = string(installation.sync.nidaqLine);
    if exist('environment','var') && isfield(environment,'nidaqDevices')
        hasNidaqmx = isfield(environment.packages,'nidaqmx') && ...
            ~isempty(environment.packages.nidaqmx);
        addCheck("nidaqmx (NI-DAQmx TTL)",hasNidaqmx,"FAIL", ...
            "Version "+packageText(getfieldOr(environment.packages,'nidaqmx'))+ ...
            "; install with: python -m pip install nidaqmx");
        availableLines = strings(1,0);
        devices = environment.nidaqDevices;
        if ~iscell(devices)
            devices = num2cell(devices);
        end
        for k = 1:numel(devices)
            availableLines = [availableLines, string(devices{k}.doLines)']; %#ok<AGROW>
        end
        addCheck("Configured NI-DAQmx line",any(strcmpi(availableLines,configuredLine)), ...
            "FAIL","Configured: "+configuredLine+"; available: "+ ...
            strjoin(availableLines,", "));
    else
        addCheck("Configured NI-DAQmx line","", "WARN", ...
            "Configured: "+configuredLine+" (PsychoPy check unavailable).");
    end
elseif syncConfigured
    availablePorts = string(serialportlist("all"));
    configuredPort = string(installation.sync.port);
    portFound = any(strcmpi(availablePorts,configuredPort));
    addCheck("Configured Arduino port",portFound,"WARN", ...
        "Configured: "+configuredPort+"; available: "+ ...
        strjoin(availablePorts,", "));
else
    addCheck("TTL output","", "WARN", ...
        "TTL is disabled or not configured; dry runs remain available.");
end

report = table(component,status,detail);
disp(report);
if any(status=="FAIL")
    warning('vstim:CompatibilityCheckFailed', ...
        'One or more required compatibility checks failed.')
end

    function addCheck(name,passed,failureStatus,message)
        component(end+1,1) = name;
        if islogical(passed) && isscalar(passed) && passed
            status(end+1,1) = "PASS";
        else
            status(end+1,1) = failureStatus;
        end
        detail(end+1,1) = message;
    end
end

function [year,half] = parseRelease(release)
tokens = regexp(char(release),'(20\d{2})([ab])','tokens','once');
if isempty(tokens)
    year = 0;
    half = "";
else
    year = str2double(tokens{1});
    half = string(tokens{2});
end
end

function text = packageText(version)
if isempty(version)
    text = "missing";
else
    text = string(version);
end
end

function value = getfieldOr(s, name)
value = [];
if isfield(s, name)
    value = s.(name);
end
end
