function [success, diagnostic] = forceTtlLow(sync, pythonExecutable)
%FORCETTLLOW Last-resort TTL reset after the presenter stopped abnormally.
% The Python presenter normally owns the TTL output and always leaves the
% line low. If it was killed or crashed, the output is reopened and driven
% low so it is never left high between runs:
%   Arduino: MATLAB reopens the serial port (which also resets the Arduino)
%            and sends the low command.
%   NI-DAQmx: PsychoPy's Python writes 0 to the line (python -m
%            vstim_present ttllow), so the Data Acquisition Toolbox is not
%            needed. PYTHONEXECUTABLE defaults to the configured one.

success = true;
diagnostic = "";
if ~isfield(sync, 'enabled') || ~logical(sync.enabled)
    return
end
if nargin < 2
    pythonExecutable = "";
end
device = "arduino";
if isfield(sync, 'device') && strlength(string(sync.device)) > 0
    device = lower(string(sync.device));
end
try
    if device == "nidaq"
        forceNidaqLow(sync, pythonExecutable);
    else
        port = serialport(string(sync.port), sync.baudRate);
        cleanup = onCleanup(@() delete(port));
        flush(port);
        write(port, char(sync.lowCommand), 'char');
        pause(max(0.05, double(sync.initialLowPauseSec)));
        write(port, char(sync.lowCommand), 'char');
    end
catch resetError
    success = false;
    diagnostic = string(resetError.message);
end
end

function forceNidaqLow(sync, pythonExecutable)
if strlength(string(pythonExecutable)) == 0
    pythonExecutable = vstim.presenterPythonExecutable();
end
requestFile = string(tempname) + "_sync.json";
cleanup = onCleanup(@() deleteIfPresent(requestFile));
request = struct('device', "nidaq", 'nidaqLine', string(sync.nidaqLine), ...
    'initialLowPauseSec', 0);
fid = fopen(requestFile, 'w', 'n', 'UTF-8');
fwrite(fid, jsonencode(request), 'char');
fclose(fid);
report = vstim.runPresenterCommand(pythonExecutable, ...
    "ttllow", ["--request", requestFile], 60);
if ~report.passed
    error('vstim:NidaqTtlLowFailed', 'Could not drive %s low: %s', ...
        string(sync.nidaqLine), string(report.error))
end
end

function deleteIfPresent(file)
if isfile(file)
    delete(file);
end
end
