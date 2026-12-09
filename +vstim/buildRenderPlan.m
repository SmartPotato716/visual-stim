function [plan, frameValues, info] = buildRenderPlan(cfg, sequence, display)
%BUILDRENDERPLAN Pixel-space drawing instructions for the PsychoPy presenter.
%   [PLAN, FRAMEVALUES, INFO] = BUILDRENDERPLAN(CFG, SEQUENCE, DISPLAY)
%   evaluates the former drawStimulus once per trial instead of inside the
%   frame loop, so all stimulus geometry stays in MATLAB and the Python
%   presenter only draws what it is given. DISPLAY is the presenter's
%   "ready" report: windowSizePx [width height] and ifiSec.
%
%   Coordinates use the window's top-left origin with y increasing
%   downward; rectangles are [left top right bottom] in pixels, exactly as
%   Screen('FillRect') used them. Trial kinds:
%     rects      static rectangles with one luminance each (flashed bars,
%                sparse noise)
%     bar_sweep  one rectangle per display frame (moving bars); NaN rows
%                are frames on which the bar is outside the mapped region
%     grating    a drifting/counterphasing grating: classical patch,
%                inverse (full field with a gray core) or full field
%
%   FRAMEVALUES{t} is the moving-bar center (deg) of every frame, saved as
%   runData.presentation.frameValues; NaN for the other protocols. INFO
%   holds the display geometry and aperture records saved in runData.

arguments
    cfg (1,1) struct
    sequence (1,1) struct
    display (1,1) struct
end

sizePx = double(display.windowSizePx(:)');
ifi = double(display.ifiSec);
geometry = vstim.visualGeometry([0 0 sizePx], cfg);
p = cfg.stimulus;
trials = sequence.trials;
nTrials = height(trials);
protocol = string(cfg.protocol);
[azLimits, elLimits] = vstim.mappingLimits(cfg);
mappingRectPx = [geometry.degToPxX(azLimits(1)), ...
    geometry.degToPxY(elLimits(2)), geometry.degToPxX(azLimits(2)), ...
    geometry.degToPxY(elLimits(1))];

plan.protocolVersion = 1;
plan.protocol = protocol;
plan.window.sizePx = sizePx;
plan.window.backgroundGray = double(cfg.display.backgroundGray);
plan.timing.ifiSec = ifi;
plan.timing.preRunBlankSec = double(cfg.display.preRunBlankSec);
plan.timing.postRunBlankSec = double(cfg.display.postRunBlankSec);
plan.warmupTrialIndices = warmupTrialIndices(trials);
plan.trials = cell(nTrials, 1);
frameValues = cell(nTrials, 1);
nFrames = max(1, round(double(trials.durationSec)/ifi));

info.geometry = rmfield(geometry, {'degToPxX', 'degToPxY', 'sizeDegToPx'});
isGrating = any(protocol == ["Fast Gabor tiling", "Targeted Gabor grid", ...
    "Gabor + inverse stimuli"]);
if isGrating
    pxPerDeg = geometry.pixelsPerDegAtCenter;
    % diameterDeg is the 50% contour; edgeBlurDeg is the full smoothstep
    % transition centred on it (see circularApertureGeometry).
    info.gaborAperture = vstim.circularApertureGeometry( ...
        p.diameterDeg, p.edgeBlurDeg, pxPerDeg);
    plan.grating.cyclesPerPx = p.spatialFrequencyCyclesPerDeg/pxPerDeg;
    plan.grating.contrast = double(p.contrast);
    plan.grating.phaseDeg = double(p.spatialPhaseDeg);
    plan.grating.temporalModulation = string(p.temporalModulation);
    plan.grating.temporalFrequencyHz = double(p.temporalFrequencyHz);
    plan.grating.aperture = apertureRecord(info.gaborAperture);
    if protocol == "Gabor + inverse stimuli"
        % inverseDiameterDeg is the completely gray core; the blur starts
        % at that boundary and extends outward.
        info.inverseAperture = vstim.circularCoreApertureGeometry( ...
            p.inverseDiameterDeg, p.edgeBlurDeg, pxPerDeg);
        info.inverseDiameterDefinition = ...
            "fully gray core; edge blur extends outward";
        plan.grating.inverseAperture = apertureRecord(info.inverseAperture);
    end
end

for t = 1:nTrials
    tr = trials(t, :);
    trial = struct('kind', "", 'nFrames', nFrames(t), ...
        'interStimulusSec', double(tr.interStimulusSec));
    frameValues{t} = nan(nFrames(t), 1);
    switch protocol
        case "Moving bars"
            centers = tr.frameCentersDeg{1};
            barWidthPx = geometry.sizeDegToPx([p.barWidthDeg, p.barWidthDeg]);
            rects = nan(nFrames(t), 4);
            for frame = 1:nFrames(t)
                center = centers(min(frame, numel(centers)));
                frameValues{t}(frame) = center;
                if tr.axis == "azimuth"
                    centerPx = [geometry.degToPxX(center), ...
                        mean(mappingRectPx([2 4]))];
                    sizePxBar = [barWidthPx(1), ...
                        mappingRectPx(4)-mappingRectPx(2)];
                else
                    centerPx = [mean(mappingRectPx([1 3])), ...
                        geometry.degToPxY(center)];
                    sizePxBar = [mappingRectPx(3)-mappingRectPx(1), ...
                        barWidthPx(2)];
                end
                rect = centeredRect(sizePxBar, centerPx);
                rect = [max(rect(1), mappingRectPx(1)), ...
                    max(rect(2), mappingRectPx(2)), ...
                    min(rect(3), mappingRectPx(3)), ...
                    min(rect(4), mappingRectPx(4))];
                % A sweep begins and ends fully outside the target; those
                % frames clip to an empty rectangle and draw nothing.
                if rect(3) > rect(1) && rect(4) > rect(2)
                    rects(frame, :) = rect;
                end
            end
            trial.kind = "bar_sweep";
            trial.frameRects = rects;
            trial.luminance = vstim.polarityColor(tr.polarity, cfg);

        case "Flashed bars"
            barWidthPx = geometry.sizeDegToPx([p.barWidthDeg, p.barWidthDeg]);
            if tr.axis == "azimuth"
                centerPx = [geometry.degToPxX(tr.positionDeg), ...
                    mean(mappingRectPx([2 4]))];
            else
                centerPx = [mean(mappingRectPx([1 3])), ...
                    geometry.degToPxY(tr.positionDeg)];
            end
            rect = vstim.barRectanglePx(mappingRectPx, centerPx, ...
                barWidthPx, tr.axis);
            trial.kind = "rects";
            if rect(3) > rect(1) && rect(4) > rect(2)
                trial.rects = rect;
                trial.luminance = vstim.polarityColor(tr.polarity, cfg);
            else
                trial.rects = zeros(0, 4);
                trial.luminance = zeros(0, 1);
            end

        case "Sparse noise"
            pattern = sequence.stimulusMatrix(:, t);
            active = find(pattern ~= 0);
            tilePx = geometry.sizeDegToPx(p.tileSizeDeg);
            if p.forceSquareTiles
                % One common pixel side length; no position-dependent warp.
                tilePx(:) = mean(tilePx);
            end
            rects = zeros(numel(active), 4);
            luminance = zeros(numel(active), 1);
            for i = 1:numel(active)
                index = active(i);
                centerPx = [geometry.degToPxX(sequence.grid.azimuthDeg(index)), ...
                    geometry.degToPxY(sequence.grid.elevationDeg(index))];
                rects(i, :) = centeredRect(tilePx, centerPx);
                luminance(i) = vstim.polarityColor(pattern(index), cfg);
            end
            trial.kind = "rects";
            trial.rects = rects;
            trial.luminance = luminance;

        case {"Fast Gabor tiling", "Targeted Gabor grid", ...
                "Gabor + inverse stimuli"}
            angle = double(tr.orientationDeg);
            if p.orientationDefinition == "spatial_frequency_vector"
                angle = angle + 90;
            end
            trial.kind = "grating";
            if protocol == "Gabor + inverse stimuli"
                trial.stimulusType = string(tr.stimulusType);
            else
                trial.stimulusType = "classical";
            end
            trial.centerPx = [geometry.degToPxX(tr.azimuthDeg), ...
                geometry.degToPxY(tr.elevationDeg)];
            trial.angleDeg = angle;

        otherwise
            error('vstim:UnknownProtocol', 'Unknown protocol "%s".', protocol)
    end
    plan.trials{t} = trial;
end
end

function rect = centeredRect(sizePx, centerPx)
% Equivalent of Psychtoolbox CenterRectOnPointd([0 0 size], x, y).
rect = [centerPx(1)-sizePx(1)/2, centerPx(2)-sizePx(2)/2, ...
    centerPx(1)+sizePx(1)/2, centerPx(2)+sizePx(2)/2];
end

function record = apertureRecord(aperture)
record = struct('supportDiameterPx', aperture.supportDiameterPx, ...
    'outerRadiusPx', aperture.outerRadiusPx, ...
    'edgeBlurPx', aperture.edgeBlurPx);
end

function indices = warmupTrialIndices(trials)
% Draw one trial of every stimulus type (or just the first trial) into the
% back buffer before recording so each rendering path is initialized.
indices = 1;
if ismember('stimulusType', trials.Properties.VariableNames)
    types = unique(trials.stimulusType, 'stable');
    indices = zeros(numel(types), 1);
    for i = 1:numel(types)
        indices(i) = find(trials.stimulusType == types(i), 1, 'first');
    end
end
end
