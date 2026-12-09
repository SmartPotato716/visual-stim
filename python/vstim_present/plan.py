"""Load the MATLAB render plan and the drawing math shared by all back ends.

MATLAB's jsonencode collapses shapes: a 1x4 rectangle becomes a flat list,
a one-element vector becomes a bare number and NaN becomes null. Everything
is normalized here so the presenter and back ends see one consistent form.

Pixel coordinates in the plan use the Psychtoolbox convention the package
always used: origin at the top-left of the window, y increasing downward,
rectangles as [left, top, right, bottom].
"""

import json
import math

TRIAL_KINDS = ("rects", "bar_sweep", "grating")
GRATING_TYPES = ("classical", "inverse", "full_field")

# PsychoPy's own texture-coordinate convention (see psychopy_phase_cycles).
# The installer's self-test measures these on the stimulus computer.
DEFAULT_GRATING_CONVENTION = {"phaseSign": -1.0, "phaseOffsetCycles": 0.5}


class PlanError(ValueError):
    pass


def _number(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise PlanError("%s must be a number, got %r" % (name, value))
    return float(value)


def _optional_number(value):
    return float("nan") if value is None else float(value)


def number_list(value):
    """Scalar, list or None -> list of floats (null becomes NaN)."""
    if value is None:
        return []
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return [float(value)]
    return [_optional_number(v) for v in value]


def rect_list(value, name="rects"):
    """Normalize one rectangle, a list of rectangles, or nothing.

    A row of nulls (MATLAB NaN) is kept as None: "draw nothing this frame".
    """
    if value is None or value == []:
        return []
    if not isinstance(value, list):
        raise PlanError("%s must be a list" % name)
    # MATLAB encodes a 1x4 matrix as a flat list and an Nx4 matrix as a list
    # of rows, so a list without nested lists is exactly one rectangle.
    rows = value if any(isinstance(v, list) for v in value) else [value]
    out = []
    for row in rows:
        if row is None or all(v is None for v in row):
            out.append(None)
            continue
        if len(row) != 4:
            raise PlanError("%s entries must have four values" % name)
        if any(v is None for v in row):
            out.append(None)
            continue
        left, top, right, bottom = (float(v) for v in row)
        out.append((left, top, right, bottom))
    return out


def _normalize_trial(index, trial):
    kind = trial.get("kind")
    if kind not in TRIAL_KINDS:
        raise PlanError("trial %d has unknown kind %r" % (index + 1, kind))
    out = {
        "kind": kind,
        "nFrames": int(_number(trial.get("nFrames"), "nFrames")),
        "interStimulusSec": _number(trial.get("interStimulusSec"),
                                    "interStimulusSec"),
    }
    if out["nFrames"] < 1:
        raise PlanError("trial %d must have at least one frame" % (index + 1))
    if out["interStimulusSec"] < 0:
        raise PlanError("trial %d has a negative interval" % (index + 1))
    if kind == "rects":
        rects = [r for r in rect_list(trial.get("rects")) if r is not None]
        luminance = number_list(trial.get("luminance"))
        if len(luminance) == 1 and len(rects) > 1:
            luminance = luminance * len(rects)
        if len(luminance) != len(rects):
            raise PlanError("trial %d has %d rectangles but %d luminance values"
                            % (index + 1, len(rects), len(luminance)))
        out["rects"] = rects
        out["luminance"] = luminance
    elif kind == "bar_sweep":
        out["frameRects"] = rect_list(trial.get("frameRects"), "frameRects")
        if not out["frameRects"]:
            raise PlanError("trial %d has no bar positions" % (index + 1))
        out["luminance"] = _number(trial.get("luminance"), "luminance")
    else:
        stimulus_type = trial.get("stimulusType")
        if stimulus_type not in GRATING_TYPES:
            raise PlanError("trial %d has unknown grating type %r"
                            % (index + 1, stimulus_type))
        center = number_list(trial.get("centerPx"))
        if len(center) != 2:
            raise PlanError("trial %d centerPx must have two values" % (index + 1))
        out["stimulusType"] = stimulus_type
        out["centerPx"] = (center[0], center[1])
        out["angleDeg"] = _number(trial.get("angleDeg"), "angleDeg")
    return out


def _normalize_aperture(value, name):
    if not isinstance(value, dict):
        raise PlanError("%s is missing" % name)
    return {
        "supportDiameterPx": _number(value.get("supportDiameterPx"),
                                     name + ".supportDiameterPx"),
        "outerRadiusPx": _number(value.get("outerRadiusPx"),
                                 name + ".outerRadiusPx"),
        "edgeBlurPx": _number(value.get("edgeBlurPx"), name + ".edgeBlurPx"),
    }


def normalize_plan(raw):
    """Validate and normalize a decoded plan dictionary."""
    if not isinstance(raw, dict):
        raise PlanError("plan must be a JSON object")
    window = raw.get("window") or {}
    size = number_list(window.get("sizePx"))
    if len(size) != 2:
        raise PlanError("window.sizePx must have two values")
    timing = raw.get("timing") or {}
    trials_raw = raw.get("trials")
    if isinstance(trials_raw, dict):
        trials_raw = [trials_raw]
    if not trials_raw:
        raise PlanError("plan contains no trials")
    plan = {
        "protocol": str(raw.get("protocol", "")),
        "window": {
            "sizePx": (int(round(size[0])), int(round(size[1]))),
            "backgroundGray": _number(window.get("backgroundGray"),
                                      "backgroundGray"),
        },
        "timing": {
            "ifiSec": _number(timing.get("ifiSec"), "ifiSec"),
            "preRunBlankSec": _number(timing.get("preRunBlankSec"),
                                      "preRunBlankSec"),
            "postRunBlankSec": _number(timing.get("postRunBlankSec"),
                                       "postRunBlankSec"),
        },
        "trials": [_normalize_trial(i, t) for i, t in enumerate(trials_raw)],
        "warmupTrialIndices": [int(v) for v in
                               number_list(raw.get("warmupTrialIndices"))],
    }
    n_trials = len(plan["trials"])
    for index in plan["warmupTrialIndices"]:
        if not 1 <= index <= n_trials:
            raise PlanError("warm-up trial %d is outside 1..%d" % (index, n_trials))
    if any(t["kind"] == "grating" for t in plan["trials"]):
        grating = raw.get("grating")
        if not isinstance(grating, dict):
            raise PlanError("grating settings are missing")
        modulation = grating.get("temporalModulation")
        if modulation not in ("drifting", "counterphasing"):
            raise PlanError("unknown temporal modulation %r" % modulation)
        plan["grating"] = {
            "cyclesPerPx": _number(grating.get("cyclesPerPx"), "cyclesPerPx"),
            "contrast": _number(grating.get("contrast"), "contrast"),
            "phaseDeg": _number(grating.get("phaseDeg"), "phaseDeg"),
            "temporalModulation": modulation,
            "temporalFrequencyHz": _number(grating.get("temporalFrequencyHz"),
                                           "temporalFrequencyHz"),
            "aperture": _normalize_aperture(grating.get("aperture"), "aperture"),
        }
        if any(t.get("stimulusType") == "inverse" for t in plan["trials"]):
            plan["grating"]["inverseAperture"] = _normalize_aperture(
                grating.get("inverseAperture"), "inverseAperture")
    return plan


def load_plan(path):
    with open(path, "r", encoding="utf-8") as handle:
        return normalize_plan(json.load(handle))


# --------------------------------------------------------------------------
# Drawing math shared by the PsychoPy back end and the rendering self-test.
# --------------------------------------------------------------------------

def gray_to_rgb(level):
    """Psychtoolbox 0..1 luminance -> PsychoPy 'rgb' space (-1..1)."""
    return 2.0 * float(level) - 1.0


def window_rect_to_center(rect, size_px):
    """[left, top, right, bottom] (top-left origin) -> PsychoPy pix pos/size."""
    left, top, right, bottom = rect
    width_px, height_px = size_px
    center_x = 0.5 * (left + right) - 0.5 * width_px
    center_y = 0.5 * height_px - 0.5 * (top + bottom)
    return (center_x, center_y), (right - left, bottom - top)


def window_point_to_center(point, size_px):
    x, y = point
    return (x - 0.5 * size_px[0], 0.5 * size_px[1] - y)


def grating_state(grating, elapsed_sec):
    """Phase (degrees) and signed contrast for one frame.

    Identical to the former drawStimulus: drifting advances spatial phase at
    the temporal frequency; counterphasing modulates contrast sinusoidally.
    """
    frequency = grating["temporalFrequencyHz"]
    if grating["temporalModulation"] == "drifting":
        return (grating["phaseDeg"] + 360.0 * frequency * elapsed_sec,
                grating["contrast"])
    return (grating["phaseDeg"],
            grating["contrast"] * math.cos(2.0 * math.pi * frequency * elapsed_sec))


def psychopy_phase_cycles(phase_deg, cycles_per_px, reference_width_px,
                          convention=None):
    """Convert a Psychtoolbox grating phase into PsychoPy's phase value.

    Psychtoolbox's procedural grating evaluates sin(2*pi*f*x + phase) with x
    measured in pixels from the left edge of the grating texture (before
    rotation). PsychoPy places texture coordinates relative to the stimulus
    centre, so that left-edge reference adds f*width/2 cycles.

    PsychoPy renders sin(2*pi*(f*u + sign*p + offset)) for PsychoPy phase p at
    centre-relative position u. Solving for p gives the expression below;
    sign and offset are measured by the self-test on the stimulus computer.
    """
    convention = convention or DEFAULT_GRATING_CONVENTION
    target = cycles_per_px * reference_width_px / 2.0 + phase_deg / 360.0
    return convention["phaseSign"] * (target - convention["phaseOffsetCycles"])


def smoothstep(edge0, edge1, x):
    """GLSL smoothstep, including the reversed-edge form Psychtoolbox uses."""
    if edge0 == edge1:
        return 0.0 if x < edge0 else 1.0
    t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)


def aperture_alpha(distance_px, outer_radius_px, edge_blur_px):
    """Opacity of Psychtoolbox's smoothed aperture (shader Method 1).

    Fully opaque inside outer-blur, smoothstep down to zero at the outer
    radius, discarded (transparent) beyond it.
    """
    if distance_px > outer_radius_px:
        return 0.0
    return smoothstep(outer_radius_px, outer_radius_px - edge_blur_px,
                      distance_px)
