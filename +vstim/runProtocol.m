function runData = runProtocol(cfg, cancelRequestedFcn, progressFcn)
%RUNPROTOCOL Generate and present one complete experiment with PsychoPy.
% WaveSurfer should already be acquiring. MATLAB validates the settings,
% generates the balanced sequence and all stimulus geometry; a PsychoPy
% child process (python/vstim_present) opens the stimulus display, draws
% the plan, drives the Arduino TTL and returns every flip timestamp.
%
%   1. start the presenter; it opens the display and measures the refresh
%   2. generate the sequence for that refresh rate and window size
%   3. send the pixel-space render plan (vstim.buildRenderPlan); present
%   4. merge the timestamps into runData and save it
%
% The run is saved after completion, cancel or error, and the TTL is left
% low. MATLAB stays responsive throughout: cancelRequestedFcn (optional)
% is polled about 20 times a second and should return true once the
% experimenter pressed Cancel run; progressFcn (optional) is a lightweight
% GUI repaint hook called about four times a second.
%
% Test hooks (environment variables): VSTIM_PRESENTER_BACKEND=simulated
% runs the presenter with a virtual clock and no window; VSTIM_SIMULATION
% holds JSON options for it (frameRateHz, dropFlips, failAtTrial).

if nargin < 2 || ~isa(cancelRequestedFcn, 'function_handle')
    cancelRequestedFcn = [];
end
if nargin < 3
    progressFcn = [];
end
if ~isempty(progressFcn) && ~isa(progressFcn, 'function_handle')
    error('vstim:InvalidProgressFunction', ...
        'The presentation progress function must be a function handle.')
end

cfg = vstim.normalizeDisplayGeometry(cfg);
vstim.validateConfig(cfg);
vstim.checkPresentationSupport(cfg);
installation = vstim.loadInstallationConfig();
backend = presenterBackend();
[pythonExecutable, pythonSource] = vstim.presenterPythonExecutable(installation);
if backend == "psychopy"
    requireVerifiedRendering(cfg, installation);
end
if ~exist(cfg.session.outputDirectory, 'dir')
    mkdir(cfg.session.outputDirectory);
end

runData = struct();
runData.params = cfg;
runData.status.startedAt = datetime('now');
runData.status.completed = false;
runData.status.aborted = false;
runData.status.message = "";
runData.display.presentationBackend = backend;
runData.display.pythonExecutable = pythonExecutable;
runData.display.pythonExecutableSource = pythonSource;
runData.display.guiCancelEnabled = ~isempty(cancelRequestedFcn);
runData.display.guiCancelInputMode = "disabled";
if ~isempty(cancelRequestedFcn)
    runData.display.guiCancelInputMode = "matlab_gui_button_via_presenter_stdin";
end
runData.display.guiProgressUpdateHz = 4*double(~isempty(progressFcn));
runData.display.guiProgressDiagnostic = "";
runData.sync.enabled = logical(cfg.sync.enabled);
runData.sync.device = syncDevice(cfg.sync);
if runData.sync.device == "nidaq"
    runData.sync.nidaqLine = string(cfg.sync.nidaqLine);
end
runData.sync.port = cfg.sync.port;
runData.sync.baudRate = cfg.sync.baudRate;
runData.sync.startedLow = true;
runData.sync.endedLow = false;

workDirectory = string(tempname);
mkdir(workDirectory);
workCleanup = onCleanup(@() removeDirectory(workDirectory));
requestFile = fullfile(workDirectory, "request.json");
planFile = fullfile(workDirectory, "plan.json");
resultFile = fullfile(workDirectory, "result.json");
logFile = fullfile(workDirectory, "presenter.log");
writeJson(requestFile, presenterRequest(cfg, installation, resultFile, backend));

wait = struct('cancelFcn', {cancelRequestedFcn}, 'progressFcn', {progressFcn}, ...
    'cancelSent', false, 'lastRepaint', tic, 'progressTrial', 0, ...
    'backlog', {{}});
presenter = [];
sequence = [];
frameValues = {};
display = struct();
presenterError = "";
try
    fprintf('[vstim] Starting the PsychoPy presenter (%s)...\n', backend);
    presenter = vstim.PresenterProcess(pythonExecutable, ...
        ["present", "--request", requestFile, "--backend", backend], logFile);
    [message, wait] = awaitPresenter(presenter, "ready", 180, wait);

    if message.event == "ready"
        display = message.display;
        ifi = double(display.ifiSec);
        frameRate = 1/ifi;
        windowSizePx = double(display.windowSizePx(:)');
        fprintf('[vstim] Display open: %dx%d px at %.3f Hz; generating sequence...\n', ...
            windowSizePx, frameRate);
        if any(windowSizePx ~= double(cfg.display.resolutionPx(:)'))
            runData.display.resolutionWarning = sprintf( ...
                ['PsychoPy opened a %dx%d window, but the configuration ' ...
                 'expected %dx%d. The sequence used the actual window.'], ...
                windowSizePx, double(cfg.display.resolutionPx(:)'));
            warning('vstim:ResolutionMismatch', '%s', ...
                runData.display.resolutionWarning)
        end
        % Generate after the display is open, for its measured refresh rate
        % and real pixel size, as the Psychtoolbox version did.
        cfg.display.resolutionPx = windowSizePx;
        runData.params = cfg;
        sequence = vstim.generateSequence(cfg, frameRate);
        runData.sequence = sequence;
        runData.sequence.estimatedStimulusDurationSec = ...
            sequence.estimatedDurationSec;
        runData.sequence.estimatedTotalDurationSec = ...
            sequence.estimatedDurationSec + cfg.display.preRunBlankSec + ...
            cfg.display.postRunBlankSec;
        expectedFrames = max(1, round(double(sequence.trials.durationSec)/ifi));
        if any(expectedFrames < 2)
            error('vstim:StimulusTooShortForFrameTTL', ...
                ['Every stimulus must last at least two display frames when ' ...
                 'using one-frame TTL pulses. Increase its duration to at ' ...
                 'least %.4f seconds for this display.'], 2*ifi)
        end
        [plan, frameValues, planInfo] = vstim.buildRenderPlan(cfg, sequence, display);
        runData.display.geometry = planInfo.geometry;
        for name = ["gaborAperture", "inverseAperture", "inverseDiameterDefinition"]
            if isfield(planInfo, name)
                runData.display.(name) = planInfo.(name);
            end
        end
        writeJson(planFile, plan);

        if ~isempty(cancelRequestedFcn) && cancelRequestedFcn()
            presenter.send(struct('command', 'cancel'));
            wait.cancelSent = true;
        else
            fprintf('[vstim] Presenting %d trials/patterns.\n', height(sequence.trials));
            presenter.send(struct('command', 'go', 'planFile', char(planFile)));
        end
        timeoutSec = 1.5*runData.sequence.estimatedTotalDurationSec + 120;
        [message, wait] = awaitPresenter(presenter, "done", timeoutSec, wait); %#ok<ASGLU>
    end
    presenter.waitForExit(10);
catch ME
    presenterError = string(getReport(ME, 'extended', 'hyperlinks', 'off'));
    if ~isempty(presenter)
        presenter.send(struct('command', 'abort'));
        presenter.terminate(5);
    end
end

result = struct();
if isfile(resultFile)
    try
        result = jsondecode(fileread(resultFile));
    catch decodeError
        presenterError = presenterError + newline + ...
            "Could not read the presenter result: " + decodeError.message;
    end
end
runData = mergePresenterResult(runData, result, sequence, frameValues, display);
if strlength(presenterError) > 0
    runData.status.completed = false;
    runData.status.aborted = false;
    runData.status.message = presenterError;
end
if ~isempty(presenter)
    runData.display.presenterLog = presenter.logTail(8000);
    runData.display.presenterOtherOutput = presenter.OtherOutput;
    runData.display.presenterExitCode = presenter.exitCode();
end
runData.display.presenterLastReportedTrial = wait.progressTrial;

% The presenter lowers the TTL itself. If it could not (crash, kill), reset
% the line from MATLAB so it is never left high.
if runData.sync.enabled && ~runData.sync.endedLow
    [runData.sync.endedLow, runData.sync.forcedLowDiagnostic] = ...
        vstim.forceTtlLow(cfg.sync);
    runData.sync.forcedLowByMatlab = true;
end

try
    runData.display.presentationQuality = ...
        vstim.assessPresentationQuality(runData);
    if runData.status.completed
        runData.status.message = runData.display.presentationQuality.summary;
    end
catch qualityError
    runData.display.presentationQuality = struct( ...
        'verdict', "UNAVAILABLE", ...
        'summary', "Presentation QC could not be calculated.", ...
        'diagnostic', string(qualityError.message));
end

runData.status.endedAt = datetime('now');
stamp = string(datetime('now', 'Format', 'yyyyMMdd_HHmmss'));
filename = vstim.stimulusRunFilename(cfg, stamp);
runData.status.savedFile = fullfile(cfg.session.outputDirectory, filename);
save(runData.status.savedFile, 'runData', '-v7.3');

if ~runData.status.completed && ~runData.status.aborted
    error('vstim:PresentationFailed', '%s', runData.status.message)
end
end

% -------------------------------------------------------------------------

function backend = presenterBackend
backend = string(getenv('VSTIM_PRESENTER_BACKEND'));
if strlength(backend) == 0
    backend = "psychopy";
end
if ~any(backend == ["psychopy", "simulated"])
    error('vstim:UnknownPresenterBackend', ...
        'VSTIM_PRESENTER_BACKEND must be psychopy or simulated, not "%s".', backend)
end
end

function requireVerifiedRendering(cfg, installation)
% Grating phase and drift direction depend on PsychoPy's texture convention,
% which the installer's self-test measures on this computer.
isGrating = any(string(cfg.protocol) == ["Fast Gabor tiling", ...
    "Targeted Gabor grid", "Gabor + inverse stimuli"]);
verified = isfield(installation, 'psychopy') && ...
    isfield(installation.psychopy, 'selftestPassed') && ...
    logical(installation.psychopy.selftestPassed);
if isGrating && ~verified && getenv('VSTIM_ALLOW_UNVERIFIED_RENDERING') ~= "1"
    error('vstim:RenderingNotVerified', ...
        ['PsychoPy grating rendering has not been verified on this computer. ' ...
         'Run installVisualStim and complete the rendering self-test.'])
end
end

function request = presenterRequest(cfg, installation, resultFile, backend)
d = cfg.display;
request.protocolVersion = 1;
request.resultFile = char(resultFile);
request.display.screenNumber = d.screenNumber;
request.display.backgroundGray = double(d.backgroundGray);
request.display.skipSyncTests = logical(d.skipSyncTests);
request.display.warpMode = string(d.warpMode);
request.display.warpFile = string(d.warpFile);
request.display.warpEyepoint = warpEyepoint(d);
request.display.monitorWidthCm = double(d.monitorWidthCm);
request.display.monitorHeightCm = double(d.monitorHeightCm);
% The monitor faces the eye horizontally, so the perpendicular eye-to-
% screen distance is the horizontal distance to the monitor center.
request.display.monitorDistanceCm = double(d.monitorHorizontalDistanceCm);
request.display.expectedResolutionPx = double(d.resolutionPx(:)');
request.sync.enabled = logical(cfg.sync.enabled);
request.sync.device = syncDevice(cfg.sync);
request.sync.nidaqLine = "";
if isfield(cfg.sync, 'nidaqLine')
    request.sync.nidaqLine = string(cfg.sync.nidaqLine);
end
request.sync.port = string(cfg.sync.port);
request.sync.baudRate = double(cfg.sync.baudRate);
request.sync.highCommand = char(cfg.sync.highCommand);
request.sync.lowCommand = char(cfg.sync.lowCommand);
request.sync.initialLowPauseSec = double(cfg.sync.initialLowPauseSec);
if isfield(installation, 'psychopy') && ...
        isfield(installation.psychopy, 'gratingPhaseSign') && ...
        isfinite(double(installation.psychopy.gratingPhaseSign))
    request.gratingConvention.phaseSign = ...
        double(installation.psychopy.gratingPhaseSign);
    request.gratingConvention.phaseOffsetCycles = ...
        double(installation.psychopy.gratingPhaseOffsetCycles);
end
request.goTimeoutSec = 600;
request.progressIntervalSec = 1;
simulation = string(getenv('VSTIM_SIMULATION'));
if backend == "simulated" && strlength(simulation) > 0
    request.simulation = jsondecode(simulation);
end
end

function eyepoint = warpEyepoint(display)
% PsychoPy Warper eyepoint: normalized screen position (origin bottom-left)
% of the point nearest the eye. The monitor is vertical and rotated to face
% the eye horizontally, so it is horizontally centered and lies
% monitorCenterYcm below the monitor center. warpEyepoint overrides this.
if ~isempty(display.warpEyepoint)
    eyepoint = double(display.warpEyepoint(:)');
    return
end
eyepoint = [0.5, min(1, max(0, ...
    0.5 - double(display.monitorCenterYcm)/double(display.monitorHeightCm)))];
end

function [message, wait] = awaitPresenter(presenter, wanted, timeoutSec, wait)
% Wait for one presenter event while keeping MATLAB callbacks running.
% "done" always ends the wait: the presenter stopped (finished, cancelled
% or failed) before reaching the wanted event.
started = tic;
while true
    % Messages that arrived after an earlier wanted event (e.g. "done"
    % right behind "ready" after an early cancel) are kept in the backlog.
    messages = [wait.backlog, presenter.readMessages()];
    wait.backlog = {};
    for i = 1:numel(messages)
        candidate = messages{i};
        if ~isfield(candidate, 'event')
            continue
        end
        event = string(candidate.event);
        if event == "progress"
            wait.progressTrial = double(candidate.trial);
        elseif event == wanted || event == "done"
            candidate.event = event;
            message = candidate;
            wait.backlog = messages(i+1:end);
            return
        end
    end
    if ~wait.cancelSent && ~isempty(wait.cancelFcn)
        cancelRequested = false;
        try
            cancelRequested = logical(wait.cancelFcn());
        catch
        end
        if cancelRequested
            presenter.send(struct('command', 'cancel'));
            wait.cancelSent = true;
            fprintf('[vstim] Cancel requested; stopping presentation...\n');
        end
    end
    if ~isempty(wait.progressFcn) && toc(wait.lastRepaint) >= 0.25
        wait.lastRepaint = tic;
        try
            wait.progressFcn([], []);
        catch
            wait.progressFcn = [];
        end
    end
    if ~presenter.isRunning()
        messages = presenter.readMessages();
        if ~isempty(messages)
            wait.backlog = messages;
            continue        % handle them above before reporting an exit
        end
        error('vstim:PresenterExited', ...
            'The PsychoPy presenter exited unexpectedly (exit code %d).\n%s', ...
            presenter.exitCode(), presenter.logTail())
    end
    if toc(started) > timeoutSec
        error('vstim:PresenterTimeout', ...
            'The PsychoPy presenter did not report "%s" within %.0f s.\n%s', ...
            wanted, timeoutSec, presenter.logTail())
    end
    pause(0.05);
end
end

function runData = mergePresenterResult(runData, result, sequence, frameValues, display)
% Convert the presenter's JSON result into the runData layout that the
% Psychtoolbox version saved, so analysis and QC code are unchanged.
if isfield(result, 'status')
    runData.status.completed = logical(result.status.completed);
    runData.status.aborted = logical(result.status.aborted);
    runData.status.message = string(result.status.message);
    if isfield(result.status, 'traceback') && ...
            strlength(string(result.status.traceback)) > 0
        runData.status.presenterTraceback = string(result.status.traceback);
    end
else
    runData.status.message = "The presenter did not write a result.";
end
if isfield(result, 'display') && isstruct(result.display) && ...
        ~isempty(fieldnames(result.display))
    display = result.display;
end
if isstruct(display) && isfield(display, 'ifiSec')
    ifi = double(display.ifiSec);
    runData.display.ifiSec = ifi;
    runData.display.measuredFrameRate = double(display.measuredFrameRate);
    runData.display.frameRateSource = string(display.frameRateSource);
    runData.display.windowRect = [0 0 double(display.windowSizePx(:)')];
    for name = ["screenNumber", "warpMode", "warpEyepoint", ...
            "psychopyVersion", "pythonVersion", "highPriority"]
        if isfield(display, name)
            runData.display.(name) = display.(name);
        end
    end
end
if isfield(result, 'input')
    runData.display.keyboardInputMode = string(result.input.keyboardInputMode);
    runData.display.keyboardDiagnostic = string(result.input.keyboardDiagnostic);
    runData.display.cancelSource = string(result.input.cancelSource);
end
if isfield(result, 'sync')
    runData.sync.startedLow = logical(result.sync.startedLow);
    runData.sync.endedLow = logical(result.sync.endedLow);
end
if isfield(runData.display, 'ifiSec')
    runData.sync.mode = "onset_frame_pulse";
    runData.sync.modeReason = "one_display_frame_pulse_for_every_trial";
    runData.sync.onsetPulseFrames = 1;
    runData.sync.expectedOnsetPulseSec = runData.display.ifiSec;
    runData.sync.timestampsRepresentPhysicalCommands = runData.sync.enabled;
end

if isempty(sequence) || ~isfield(result, 'presentation')
    return
end
P = result.presentation;
n = height(sequence.trials);
framesPresented = numericColumn(P.framesPresented, n);
framesPresented(~isfinite(framesPresented)) = 0;
flat = numericColumn(P.frameFlipTimesFlat, sum(framesPresented));
flipTimes = mat2cell(flat, framesPresented, 1);
presentation = table((1:n)', numericColumn(P.flipOnsetSec, n), ...
    numericColumn(P.flipOffsetSec, n), numericColumn(P.ttlHighSec, n), ...
    numericColumn(P.ttlLowSec, n), framesPresented, ...
    logical(numericColumn(P.completed, n)), strings(n, 1), ...
    'VariableNames', {'trialIndex', 'flipOnsetSec', 'flipOffsetSec', ...
    'ttlHighSec', 'ttlLowSec', 'framesPresented', 'completed', 'message'});
presentation.frameFlipTimesSec = flipTimes;
presentation.frameValues = cell(n, 1);
presentation.missedFlipCount = numericColumn(P.missedFlipCount, n);
presentation.maximumMissSec = numericColumn(P.maximumMissSec, n);
presentation.longFrameIntervalCount = zeros(n, 1);
presentation.estimatedDroppedRefreshCount = zeros(n, 1);
presentation.maximumFrameIntervalSec = zeros(n, 1);
presentation.actualInterStimulusSec = numericColumn(P.actualInterStimulusSec, n);
ifi = runData.display.ifiSec;
for t = 1:n
    values = frameValues{t};
    presentation.frameValues{t} = values(1:min(numel(values), framesPresented(t)));
    intervals = diff(flipTimes{t});
    if ~isempty(intervals)
        presentation.longFrameIntervalCount(t) = sum(intervals > 1.5*ifi);
        presentation.estimatedDroppedRefreshCount(t) = ...
            sum(max(0, round(intervals/ifi)-1));
        presentation.maximumFrameIntervalSec(t) = max(intervals);
    end
end
runData.presentation = presentation;

for phase = ["pre", "post"]
    blank = result.blank.(phase);
    runData.blank.(phase).requestedSec = double(blank.requestedSec);
    runData.blank.(phase).startedSec = numericColumn(blank.startedSec, 1);
    runData.blank.(phase).endedSec = numericColumn(blank.endedSec, 1);
    runData.blank.(phase).actualSec = numericColumn(blank.actualSec, 1);
    runData.blank.(phase).flipTimesSec = numericColumn(blank.flipTimesSec, []);
    runData.blank.(phase).missedDeadlineCount = double(blank.missedDeadlineCount);
end
runData.display.hiddenWarmupTrialIndices = ...
    numericColumn(result.warmup.trialIndices, []);
runData.display.hiddenWarmupFlipTimesSec = ...
    numericColumn(result.warmup.flipTimesSec, []);
runData.display.hiddenWarmupMissedDeadlineCount = ...
    double(result.warmup.missedDeadlineCount);

runData.display.screenReportedMissedFlipCount = sum(presentation.missedFlipCount);
runData.display.longFrameIntervalCount = sum(presentation.longFrameIntervalCount);
runData.display.estimatedDroppedRefreshCount = ...
    sum(presentation.estimatedDroppedRefreshCount);
runData.display.longFrameIntervalFraction = ...
    runData.display.longFrameIntervalCount / max(1, sum(framesPresented));
runData.display.maximumMissSec = max(presentation.maximumMissSec);
runData.display.maximumFrameIntervalSec = max(presentation.maximumFrameIntervalSec);
if runData.status.completed
    if runData.display.longFrameIntervalCount == 0
        runData.status.message = "Completed normally; no long frame intervals";
    else
        runData.status.message = sprintf( ...
            ['Completed with %d long frame interval(s), approximately %d ' ...
             'dropped refresh(es) (%.3f%% of frames).'], ...
            runData.display.longFrameIntervalCount, ...
            runData.display.estimatedDroppedRefreshCount, ...
            100*runData.display.longFrameIntervalFraction);
    end
end
end

function values = numericColumn(value, n)
% jsondecode returns scalars, column vectors, or (when every element is
% null) a cell array of []. Normalize to a numeric column; null -> NaN.
if iscell(value)
    values = nan(numel(value), 1);
    for i = 1:numel(value)
        if ~isempty(value{i})
            values(i) = double(value{i});
        end
    end
elseif isempty(value)
    values = zeros(0, 1);
else
    values = double(value(:));
end
if ~isempty(n) && numel(values) ~= n
    if isempty(values)
        values = nan(n, 1);
    else
        error('vstim:PresenterResultShape', ...
            'Presenter result has %d values where %d were expected.', ...
            numel(values), n)
    end
end
end

function writeJson(filename, value)
fid = fopen(filename, 'w', 'n', 'UTF-8');
if fid < 0
    error('vstim:PresenterFileWriteFailed', 'Could not write %s.', filename)
end
cleanup = onCleanup(@() fclose(fid));
fwrite(fid, jsonencode(value), 'char');
end

function removeDirectory(directory)
if isfolder(directory)
    try
        rmdir(directory, 's');
    catch
    end
end
end

function device = syncDevice(sync)
% Configurations saved before NI-DAQmx support have no device: Arduino.
device = "arduino";
if isfield(sync, 'device') && strlength(string(sync.device)) > 0
    device = lower(string(sync.device));
end
end
