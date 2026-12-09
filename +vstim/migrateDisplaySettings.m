function display = migrateDisplaySettings(display)
%MIGRATEDISPLAYSETTINGS Convert Psychtoolbox-era display settings.
% geometryCorrectionEnabled/geometryCalibrationFile configured
% Psychtoolbox's PsychImaging GeometryCorrection. PsychoPy cannot read
% those calibration files, so they become warpMode:
%   disabled  -> "none"
%   enabled   -> "ptb_calibration_unsupported" (warpFile keeps the old
%                path); vstim.checkPresentationSupport refuses to present
%                until a PsychoPy warp mode is chosen, so a warp that was
%                in use is never silently dropped.
% Missing PsychoPy warp fields are added with their defaults.

if isfield(display, 'geometryCorrectionEnabled')
    if logical(display.geometryCorrectionEnabled)
        display.warpMode = "ptb_calibration_unsupported";
        if isfield(display, 'geometryCalibrationFile')
            display.warpFile = string(display.geometryCalibrationFile);
        end
    elseif ~isfield(display, 'warpMode')
        display.warpMode = "none";
    end
    display = rmfield(display, 'geometryCorrectionEnabled');
end
if isfield(display, 'geometryCalibrationFile')
    display = rmfield(display, 'geometryCalibrationFile');
end
if ~isfield(display, 'warpMode')
    display.warpMode = "none";
end
if ~isfield(display, 'warpFile')
    display.warpFile = "";
end
if ~isfield(display, 'warpEyepoint')
    display.warpEyepoint = [];
end
display.warpMode = string(display.warpMode);
display.warpFile = string(display.warpFile);
end
