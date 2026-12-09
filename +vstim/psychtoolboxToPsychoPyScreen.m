function screenNumber = psychtoolboxToPsychoPyScreen(screenNumber, isWindows)
%PSYCHTOOLBOXTOPSYCHOPYSCREEN Convert a saved Psychtoolbox screen number.
% On Windows, Psychtoolbox numbers the virtual desktop spanning all monitors
% 0 and the physical displays 1, 2, ...; PsychoPy numbers the physical
% displays 0, 1, .... On macOS and Linux both start at 0. Screen 0 on
% Windows (the whole desktop) has no PsychoPy equivalent and becomes empty
% (automatic: the last screen). Empty/NaN stays automatic.

if nargin < 2
    isWindows = ispc;
end
if isempty(screenNumber) || (isscalar(screenNumber) && isnan(screenNumber))
    screenNumber = [];
    return
end
if isWindows
    if screenNumber >= 1
        screenNumber = screenNumber - 1;
    else
        screenNumber = [];
    end
end
end
