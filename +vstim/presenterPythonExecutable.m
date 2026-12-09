function [pythonExecutable, source] = presenterPythonExecutable(installation)
%PRESENTERPYTHONEXECUTABLE The Python interpreter that has PsychoPy.
% The VSTIM_PYTHON environment variable overrides the interpreter chosen by
% installVisualStim (config/installation.json, field psychopy). This is
% normally the python.exe inside the PsychoPy standalone installation.

if nargin < 1
    installation = vstim.loadInstallationConfig();
end
override = string(getenv('VSTIM_PYTHON'));
if strlength(override) > 0
    pythonExecutable = override;
    source = "VSTIM_PYTHON environment variable";
    return
end
if isfield(installation, 'psychopy') && ...
        isfield(installation.psychopy, 'pythonExecutable') && ...
        strlength(string(installation.psychopy.pythonExecutable)) > 0
    pythonExecutable = string(installation.psychopy.pythonExecutable);
    source = "config/installation.json";
    if ~isfile(pythonExecutable)
        error('vstim:PsychoPyPythonMissing', ...
            ['The PsychoPy Python selected during installation no longer ' ...
             'exists:\n  %s\nRun installVisualStim to select it again.'], ...
            pythonExecutable)
    end
    return
end
error('vstim:PsychoPyNotConfigured', ...
    ['PsychoPy has not been configured on this computer. Run ' ...
     'installVisualStim and select the Python that comes with PsychoPy ' ...
     '(for example C:\\Program Files\\PsychoPy\\python.exe).'])
end
