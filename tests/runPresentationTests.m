function runPresentationTests
%RUNPRESENTATIONTESTS Exercise the MATLAB side of the PsychoPy presenter.
%   1. vstim.buildRenderPlan reproduces the former drawStimulus geometry.
%   2. Psychtoolbox-era settings migrate (screens, geometry correction).
%   3. End to end: vstim.runProtocol drives the real Python presenter with
%      its simulated back end (virtual clock, no window, no serial port)
%      for every protocol, plus cancel, failure and dropped-frame runs.
%
%   Part 3 needs a Python >= 3.8 on the PATH (or VSTIM_PYTHON); PsychoPy is
%   not required. Rendering itself is verified on the stimulus computer by
%   the installer's PsychoPy self-test.

projectRoot = fileparts(fileparts(mfilename('fullpath')));
addpath(projectRoot);
testRenderPlans();
testMigrations();
testEndToEnd();
fprintf('All presentation tests passed.\n');
end

% -------------------------------------------------------------------------
function testRenderPlans
display = struct('windowSizePx', [1920 1080], 'ifiSec', 1/60);

cfg = shortConfig("Moving bars");
sequence = vstim.generateSequence(cfg, 60);
[plan, frameValues, info] = vstim.buildRenderPlan(cfg, sequence, display);
assert(numel(plan.trials) == height(sequence.trials));
geometry = vstim.visualGeometry([0 0 1920 1080], cfg);
[az, el] = vstim.mappingLimits(cfg);
mapping = [geometry.degToPxX(az(1)), geometry.degToPxY(el(2)), ...
    geometry.degToPxX(az(2)), geometry.degToPxY(el(1))];
for t = 1:numel(plan.trials)
    trial = plan.trials{t};
    centers = sequence.trials.frameCentersDeg{t};
    assert(trial.kind == "bar_sweep");
    assert(trial.nFrames == numel(centers));
    assert(isequal(frameValues{t}, centers(:)));
    rects = trial.frameRects;
    % The sweep starts and ends fully outside the mapped region: those
    % frames are empty (NaN) or degenerate by floating-point roundoff.
    extent = min(rects(:,3) - rects(:,1), rects(:,4) - rects(:,2));
    assert(~(extent(1) > 1e-6) && ~(extent(end) > 1e-6));
    visible = rects(all(isfinite(rects), 2), :);
    assert(all(visible(:,1) >= mapping(1)-1e-9 & visible(:,3) <= mapping(3)+1e-9));
    % Independent check of one visible frame against the drawStimulus math.
    frame = find(all(isfinite(rects), 2), 1) + 3;
    widthPx = cfg.stimulus.barWidthDeg*geometry.pixelsPerDeg;
    if sequence.trials.axis(t) == "azimuth"
        cx = geometry.degToPxX(centers(frame));
        expected = [max(cx-widthPx(1)/2, mapping(1)), mapping(2), ...
            min(cx+widthPx(1)/2, mapping(3)), mapping(4)];
    else
        cy = geometry.degToPxY(centers(frame));
        expected = [mapping(1), max(cy-widthPx(2)/2, mapping(2)), ...
            mapping(3), min(cy+widthPx(2)/2, mapping(4))];
    end
    assert(max(abs(rects(frame, :) - expected)) < 1e-9);
end
assert(isfield(info, 'geometry') && ~isfield(info.geometry, 'degToPxX'));

cfg = shortConfig("Flashed bars");
sequence = vstim.generateSequence(cfg, 60);
plan = vstim.buildRenderPlan(cfg, sequence, display);
trial = plan.trials{1};
assert(trial.kind == "rects" && isequal(size(trial.rects), [1 4]));
assert(trial.nFrames == round(cfg.stimulus.durationSec*60));
assert(isequal(plan.warmupTrialIndices, 1));

cfg = shortConfig("Sparse noise");
sequence = vstim.generateSequence(cfg, 60);
plan = vstim.buildRenderPlan(cfg, sequence, display);
for t = 1:numel(plan.trials)
    active = nnz(sequence.stimulusMatrix(:, t));
    assert(size(plan.trials{t}.rects, 1) == active);
    widths = plan.trials{t}.rects(:,3) - plan.trials{t}.rects(:,1);
    heights = plan.trials{t}.rects(:,4) - plan.trials{t}.rects(:,2);
    assert(max(abs(widths - heights)) < 1e-9);   % forceSquareTiles
end

cfg = shortConfig("Fast Gabor tiling");
cfg.stimulus.orientationDefinition = "spatial_frequency_vector";
sequence = vstim.generateSequence(cfg, 60);
[plan, ~, info] = vstim.buildRenderPlan(cfg, sequence, display);
aperture = vstim.circularApertureGeometry(cfg.stimulus.diameterDeg, ...
    cfg.stimulus.edgeBlurDeg, info.geometry.pixelsPerDegAtCenter);
assert(plan.grating.aperture.supportDiameterPx == aperture.supportDiameterPx);
assert(abs(plan.grating.cyclesPerPx - cfg.stimulus.spatialFrequencyCyclesPerDeg/ ...
    info.geometry.pixelsPerDegAtCenter) < 1e-12);
assert(plan.trials{1}.angleDeg == sequence.trials.orientationDeg(1) + 90);
assert(plan.trials{1}.stimulusType == "classical");

cfg = shortConfig("Gabor + inverse stimuli");
sequence = vstim.generateSequence(cfg, 60);
[plan, ~, info] = vstim.buildRenderPlan(cfg, sequence, display);
types = cellfun(@(trial) trial.stimulusType, plan.trials);
assert(all(ismember(["classical" "inverse" "full_field"], types)));
assert(numel(plan.warmupTrialIndices) == 3);
assert(isfield(plan.grating, 'inverseAperture') && ...
    isfield(info, 'inverseAperture'));
decoded = jsondecode(jsonencode(plan));     % plan must survive JSON
assert(numel(decoded.trials) == numel(plan.trials));
fprintf('  render plans: ok\n');
end

% -------------------------------------------------------------------------
function testMigrations
legacy.geometryCorrectionEnabled = true;
legacy.geometryCalibrationFile = "C:\cal\ptb_warp.mat";
migrated = vstim.migrateDisplaySettings(legacy);
assert(migrated.warpMode == "ptb_calibration_unsupported");
assert(migrated.warpFile == "C:\cal\ptb_warp.mat");
assert(~isfield(migrated, 'geometryCorrectionEnabled'));
legacy.geometryCorrectionEnabled = false;
assert(vstim.migrateDisplaySettings(legacy).warpMode == "none");

assert(vstim.psychtoolboxToPsychoPyScreen(2, true) == 1);
assert(isempty(vstim.psychtoolboxToPsychoPyScreen(0, true)));
assert(vstim.psychtoolboxToPsychoPyScreen(1, false) == 1);
assert(isempty(vstim.psychtoolboxToPsychoPyScreen(NaN, true)));

% A schema-2 (Psychtoolbox) GUI file with a geometry calibration still
% loads, but presentation is refused until a PsychoPy warp is chosen.
cfg = vstim.defaultConfig("Flashed bars");
cfg.display = rmfield(cfg.display, {'warpMode', 'warpFile', 'warpEyepoint'});
cfg.display.geometryCorrectionEnabled = true;
cfg.display.geometryCalibrationFile = "C:\cal\ptb_warp.mat";
cfg.display.screenNumber = 2;
cfg.sync = rmfield(cfg.sync, {'device', 'nidaqLine'});   % pre-NI-DAQmx file
file = [tempname '.mat'];
cleanup = onCleanup(@() delete(file));
guiConfig = struct('schemaVersion', "2.0.0", 'platform', string(computer), ...
    'cfg', cfg, 'activeProtocol', cfg.protocol);
guiConfig.protocolConfigs.(vstim.protocolConfigKey(cfg.protocol)) = cfg;
save(file, 'guiConfig');
loaded = vstim.loadGuiConfig(file);
assert(loaded.display.warpMode == "ptb_calibration_unsupported");
% A file saved before sync.device existed takes this computer's installed
% TTL device (Arduino when the installation does not name one).
installedDefault = vstim.defaultConfig("Flashed bars");
assert(string(loaded.sync.device) == string(installedDefault.sync.device) && ...
    strlength(loaded.sync.nidaqLine) > 0);
if ispc
    assert(loaded.display.screenNumber == 1);
end
assertError(@() vstim.checkPresentationSupport(loaded), ...
    'vstim:PsychtoolboxCalibrationUnsupported');

% Schema 3 files already use PsychoPy numbering: no second conversion.
guiConfig.schemaVersion = "3.0.0";
guiConfig.cfg = loaded;
guiConfig.protocolConfigs.(vstim.protocolConfigKey(cfg.protocol)) = loaded;
save(file, 'guiConfig');
reloaded = vstim.loadGuiConfig(file);
assert(isequal(reloaded.display.screenNumber, loaded.display.screenNumber));

badSync = vstim.defaultConfig("Flashed bars");
badSync.sync.device = "parallel";
assertError(@() vstim.validateConfig(badSync), 'MATLAB:validators:mustBeMember');
badSync.sync.device = "nidaq";
badSync.sync.nidaqLine = "";
assertError(@() vstim.validateConfig(badSync), 'vstim:MissingNidaqLine');

gabor = vstim.defaultConfig("Fast Gabor tiling");
gabor.display.backgroundGray = 0.4;
assertError(@() vstim.checkPresentationSupport(gabor), ...
    'vstim:GratingBackgroundUnsupported');
fprintf('  migrations: ok\n');
end

% -------------------------------------------------------------------------
function testEndToEnd
python = string(getenv('VSTIM_PYTHON'));
if strlength(python) == 0
    python = "python";
end
[status, versionText] = system(sprintf('"%s" --version', python));
if status ~= 0
    fprintf('  end-to-end: SKIPPED (no Python on the PATH; set VSTIM_PYTHON)\n');
    return
end
fprintf('  end-to-end with %s', versionText);
restore = setEnvironment(struct('VSTIM_PYTHON', python, ...
    'VSTIM_PRESENTER_BACKEND', 'simulated', 'VSTIM_SIMULATION', ''));
cleanupEnvironment = onCleanup(restore);
outputDirectory = string(tempname);
mkdir(outputDirectory);
cleanupOutput = onCleanup(@() rmdir(outputDirectory, 's'));

protocols = ["Moving bars", "Flashed bars", "Sparse noise", ...
    "Fast Gabor tiling", "Targeted Gabor grid", "Gabor + inverse stimuli"];
for protocol = protocols
    cfg = shortConfig(protocol);
    cfg.session.outputDirectory = outputDirectory;
    runData = vstim.runProtocol(cfg);
    assert(runData.status.completed, '%s: %s', protocol, runData.status.message);
    quality = runData.display.presentationQuality;
    assert(quality.verdict == "PASS", '%s: %s', protocol, quality.summary);
    p = runData.presentation;
    trials = runData.sequence.trials;
    assert(height(p) == height(trials) && all(p.completed));
    ifi = runData.display.ifiSec;
    assert(isequal(p.framesPresented, max(1, round(trials.durationSec/ifi))));
    assert(all(abs(p.ttlLowSec - p.flipOnsetSec - ifi) < 1e-9));
    assert(all(cellfun(@numel, p.frameFlipTimesSec) == p.framesPresented));
    assert(runData.sync.endedLow && runData.sync.expectedOnsetPulseSec == ifi);
    if protocol == "Moving bars"
        assert(isequal(p.frameValues{1}, trials.frameCentersDeg{1}(:)));
    end
    saved = vstim.loadRun(runData.status.savedFile);
    assert(height(saved.presentation) == height(p));
    fprintf('    %-24s %4d trials  PASS\n', protocol, height(p));
end

% Dropped refresh -> QC warns.
setenv('VSTIM_SIMULATION', '{"dropFlips": [[1, 3, 0.0166667]]}');
runData = vstim.runProtocol(withOutput(shortConfig("Flashed bars"), outputDirectory));
assert(runData.status.completed);
assert(runData.display.presentationQuality.verdict == "WARN");
assert(runData.presentation.longFrameIntervalCount(1) == 1);
fprintf('    dropped refresh reported as WARN\n');

% NI-DAQmx TTL selection reaches the presenter and the saved run.
setenv('VSTIM_SIMULATION', '');
cfg = withOutput(shortConfig("Flashed bars"), outputDirectory);
cfg.sync.device = "nidaq";
cfg.sync.nidaqLine = "Dev1/port0/line0";
pause(1.1);     % run filenames have one-second resolution
runData = vstim.runProtocol(cfg);
assert(runData.status.completed && runData.sync.endedLow);
assert(runData.sync.device == "nidaq" && runData.sync.nidaqLine == "Dev1/port0/line0");
fprintf('    NI-DAQmx TTL settings recorded\n');

% Presenter failure -> partial run saved, error raised, TTL low.
setenv('VSTIM_SIMULATION', '{"failAtTrial": 3}');
pause(1.1);     % run filenames have one-second resolution
before = dir(fullfile(outputDirectory, '*.mat'));
assertError(@() vstim.runProtocol(withOutput(shortConfig("Flashed bars"), ...
    outputDirectory)), 'vstim:PresentationFailed');
after = dir(fullfile(outputDirectory, '*.mat'));
newest = setdiff({after.name}, {before.name});
assert(isscalar(newest));
failed = vstim.loadRun(fullfile(outputDirectory, newest{1}));
assert(~failed.status.completed && contains(failed.status.message, 'failure'));
assert(isequal(failed.presentation.completed(1:3)', [true true false]));
assert(failed.sync.endedLow);
fprintf('    presenter failure saved and reported\n');

% Cancel during presentation (real-time simulation).
setenv('VSTIM_SIMULATION', '{"realTime": true}');
cfg = withOutput(shortConfig("Flashed bars"), outputDirectory);
cfg.stimulus.repetitionsPerCondition = 3;
started = tic;
runData = vstim.runProtocol(cfg, @() toc(started) > 2.0);
assert(runData.status.aborted && ~runData.status.completed);
assert(contains(runData.status.message, 'Cancel run'));
nDone = sum(runData.presentation.completed);
assert(nDone > 0 && nDone < height(runData.presentation));
assert(runData.sync.endedLow);
assert(runData.display.presentationQuality.verdict == "INCOMPLETE");
fprintf('    cancel mid-run saved after %d of %d trials\n', nDone, ...
    height(runData.presentation));

% Cancel before the presenter is ready -> aborted, nothing presented.
setenv('VSTIM_SIMULATION', '');
runData = vstim.runProtocol(withOutput(shortConfig("Flashed bars"), ...
    outputDirectory), @() true);
assert(runData.status.aborted && ~isfield(runData, 'presentation'));
fprintf('    cancel during startup saved as aborted\n');
end

% -------------------------------------------------------------------------
function cfg = shortConfig(protocol)
cfg = vstim.defaultConfig(protocol);
cfg.sync.enabled = true;            % simulated: recorded, no serial port
cfg.sync.port = "SIMULATED";
cfg.display.screenNumber = [];
cfg.display.resolutionPx = [1920 1080];
cfg.display.backgroundGray = 0.5;
cfg.display.warpMode = "none";
cfg.display.preRunBlankSec = 0.1;
cfg.display.postRunBlankSec = 0.1;
cfg.session.randomSeed = 7;
switch protocol
    case "Moving bars"
        cfg.stimulus.repetitionsPerCondition = 1;
        cfg.stimulus.barSpeedDegPerSec = 200;
    case "Flashed bars"
        cfg.stimulus.repetitionsPerCondition = 1;
    case "Sparse noise"
        cfg.stimulus.totalDurationSec = 3;
    case "Fast Gabor tiling"
        cfg.stimulus.repetitionsPerCondition = 1;
        cfg.stimulus.orientationsDeg = [0 90];
    case "Targeted Gabor grid"
        cfg.stimulus.repetitionsPerCondition = 1;
    case "Gabor + inverse stimuli"
        cfg.stimulus.repetitionsPerCondition = 1;
end
end

function cfg = withOutput(cfg, outputDirectory)
cfg.session.outputDirectory = outputDirectory;
end

function restore = setEnvironment(values)
names = fieldnames(values);
previous = cellfun(@getenv, names, 'UniformOutput', false);
for i = 1:numel(names)
    setenv(names{i}, values.(names{i}));
end
restore = @() cellfun(@setenv, names, previous);
end

function assertError(fcn, identifier)
try
    fcn();
catch ME
    assert(strcmp(ME.identifier, identifier), ...
        'Expected %s, got %s: %s', identifier, ME.identifier, ME.message);
    return
end
error('Expected error %s was not raised.', identifier)
end
