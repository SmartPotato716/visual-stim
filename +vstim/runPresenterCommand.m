function report = runPresenterCommand(pythonExecutable, command, extraArguments, timeoutSec)
%RUNPRESENTERCOMMAND Run a one-shot presenter command and return its report.
%   REPORT = RUNPRESENTERCOMMAND(PYTHON, "check") reports the Python,
%   PsychoPy, pyserial and pyglet versions, the screens PsychoPy sees and
%   the available serial ports.
%   REPORT = RUNPRESENTERCOMMAND(PYTHON, "selftest", ["--screen" "1"])
%   opens a small window and verifies that PsychoPy reproduces the former
%   Psychtoolbox stimuli (see python/vstim_present/selftest.py).
%   REPORT = RUNPRESENTERCOMMAND(PYTHON, "ttllow", ["--request" FILE])
%   drives the TTL output described by FILE (sync settings) low.
%   REPORT.exitCode and REPORT.log (stderr tail) are added for diagnostics.

arguments
    pythonExecutable (1,1) string
    command (1,1) string {mustBeMember(command, ["check", "selftest", "ttllow"])}
    extraArguments string = strings(1, 0)
    timeoutSec (1,1) double {mustBePositive} = 180
end

workDirectory = string(tempname);
mkdir(workDirectory);
cleanup = onCleanup(@() removeDirectory(workDirectory));
reportFile = fullfile(workDirectory, "report.json");
logFile = fullfile(workDirectory, "presenter.log");
presenter = vstim.PresenterProcess(pythonExecutable, ...
    [command, "--out", reportFile, extraArguments(:)'], logFile);
presenter.closeInput();
if ~presenter.waitForExit(timeoutSec)
    presenter.terminate(1);
    error('vstim:PresenterCommandTimeout', ...
        'The presenter "%s" command did not finish within %.0f s.\n%s', ...
        command, timeoutSec, presenter.logTail())
end
if ~isfile(reportFile)
    error('vstim:PresenterCommandFailed', ...
        ['The presenter "%s" command failed (exit code %d). Is this the ' ...
         'Python that comes with PsychoPy?\n  %s\n%s'], command, ...
        presenter.exitCode(), presenter.CommandLine, presenter.logTail())
end
report = jsondecode(fileread(reportFile));
report.exitCode = presenter.exitCode();
report.log = presenter.logTail();
end

function removeDirectory(directory)
% Windows can keep the child's stderr log locked briefly after it exits; a
% leftover file in the temporary folder is harmless.
if isfolder(directory)
    [~] = rmdir(directory, 's');
end
end
