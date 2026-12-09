"""Verify on the stimulus computer that PsychoPy draws what Psychtoolbox drew.

Run by installVisualStim (and checkVisualStimCompatibility). It opens a small
window, draws reference stimuli into the back buffer, reads the pixels back
and compares them with the Psychtoolbox formulas:

  1. background level;
  2. rectangle placement in the top-left-origin pixel coordinates MATLAB uses;
  3. PsychoPy's grating phase convention (sign and offset), measured from two
     renders, plus the smoothstep aperture profile and amplitude;
  4. end-to-end: a grating drawn through psychopy_phase_cycles with the
     measured convention must equal sin(2*pi*f*x + phase) with x from the
     texture's left edge (this fixes the drift direction for every
     orientation), at 0 degrees and at 90 degrees (clockwise rotation);
  5. the inverse stimulus: full-field grating with a gray smoothed core.

The measured convention is returned and saved in installation.json; the
presenter uses it for every grating. Nothing is shown to the animal: the
reference images are never flipped to the screen.
"""

import math
import platform

from .plan import (gray_to_rgb, psychopy_phase_cycles, window_point_to_center,
                   window_rect_to_center)

WINDOW_SIZE = (400, 300)
TOLERANCE_RMS = 0.012      # ~3/255 after 8-bit quantization and filtering
TOLERANCE_MAX = 0.05


def _wrap(value):
    """Wrap a phase in cycles into [-0.5, 0.5)."""
    return (value + 0.5) % 1.0 - 0.5


class _Checks:
    def __init__(self):
        self.items = []

    def add(self, name, passed, detail, **values):
        item = {"name": name, "passed": bool(passed), "detail": detail}
        item.update(values)
        self.items.append(item)
        return passed

    @property
    def passed(self):
        return bool(self.items) and all(i["passed"] for i in self.items)


def run_selftest(screen_index=None):
    import numpy as np
    import psychopy
    from psychopy import visual

    from .backend_psychopy import (aperture_mask, expected_aperture_alpha,
                                   list_screens, sine_texture)

    checks = _Checks()
    report = {"psychopyVersion": psychopy.__version__,
              "pythonVersion": platform.python_version(),
              "windowSizePx": list(WINDOW_SIZE), "checks": checks.items,
              "gratingPhaseSign": None, "gratingPhaseOffsetCycles": None,
              "passed": False}
    screens = list_screens()
    if screen_index is None:
        screen_index = len(screens) - 1
    width, height = WINDOW_SIZE
    win = visual.Window(size=WINDOW_SIZE, fullscr=False, screen=int(screen_index),
                        units="pix", color=[0, 0, 0], colorSpace="rgb",
                        allowGUI=False, winType="pyglet", autoLog=False)
    try:
        def capture():
            image = win.getMovieFrame(buffer="back")
            win.movieFrames = []
            win.clearBuffer()
            return np.asarray(image, dtype=float)[:, :, 0] / 255.0

        # 1. Background and frame-buffer size --------------------------------
        frame = capture()
        if frame.shape != (height, width):
            checks.add("frame buffer size", False,
                       "Read back %dx%d pixels for a %dx%d window. Display "
                       "scaling (HiDPI) changes pixel units; set Windows "
                       "display scaling to 100%% for the stimulus monitor."
                       % (frame.shape[1], frame.shape[0], width, height))
            report["passed"] = False
            return report
        checks.add("background", abs(frame.mean() - 0.5) < 2.5 / 255,
                   "mean %.4f, expected 0.5" % frame.mean())

        # 2. Rectangle placement ---------------------------------------------
        window_rect = (60, 40, 160, 100)
        rect = visual.Rect(win, width=1, height=1, units="pix", lineWidth=0,
                           fillColor=[1, 1, 1], lineColor=[1, 1, 1],
                           interpolate=False, autoLog=False)
        pos, (rect_w, rect_h) = window_rect_to_center(window_rect, WINDOW_SIZE)
        rect.pos, rect.width, rect.height = pos, rect_w, rect_h
        rect.draw()
        frame = capture()
        lit = frame > 0.75
        rows = np.where(lit.any(axis=1))[0]
        cols = np.where(lit.any(axis=0))[0]
        found = (int(cols.min()), int(rows.min()), int(cols.max()) + 1,
                 int(rows.max()) + 1) if rows.size else None
        checks.add("rectangle placement",
                   found is not None and all(abs(a - b) <= 1 for a, b in
                                             zip(found, window_rect)),
                   "drew [left top right bottom] %s, found %s"
                   % (list(window_rect), list(found) if found else None))

        # 3. Grating convention ----------------------------------------------
        support, blur, frequency, contrast = 200.0, 40.0, 0.02, 0.8
        aperture = {"supportDiameterPx": support, "outerRadiusPx": support / 2,
                    "edgeBlurPx": blur}
        texture = sine_texture(np)
        patch = visual.GratingStim(win, tex=texture,
                                   mask=aperture_mask(np, aperture), units="pix",
                                   size=(support, support), sf=frequency,
                                   color=[1, 1, 1], contrast=contrast,
                                   interpolate=True, autoLog=False)
        row_index = height // 2
        dy = (row_index + 0.5) - height / 2.0
        u = (np.arange(width) + 0.5) - width / 2.0
        weight = np.array([expected_aperture_alpha(math.hypot(x, dy), aperture)
                           for x in u])
        inside = weight > 0.2

        def fit_phase(psychopy_phase):
            patch.ori = 0
            patch.phase = psychopy_phase
            patch.draw()
            signal = capture()[row_index] - 0.5
            basis_sin = 0.5 * contrast * weight * np.sin(2 * np.pi * frequency * u)
            basis_cos = 0.5 * contrast * weight * np.cos(2 * np.pi * frequency * u)
            design = np.stack([basis_sin[inside], basis_cos[inside]], axis=1)
            coef, _, _, _ = np.linalg.lstsq(design, signal[inside], rcond=None)
            model = design @ coef
            residual = signal[inside] - model
            theta = math.atan2(coef[1], coef[0]) / (2 * math.pi)
            return theta, float(math.hypot(*coef)), float(np.sqrt(np.mean(residual ** 2)))

        p0 = 0.1234
        theta0, amplitude, rms0 = fit_phase(p0)
        theta1, _, rms1 = fit_phase(p0 + 0.25)
        step = _wrap(theta1 - theta0)
        sign = 1.0 if step > 0 else -1.0
        offset = (theta0 - sign * p0) % 1.0
        convention = {"phaseSign": sign, "phaseOffsetCycles": offset}
        report["gratingPhaseSign"] = sign
        report["gratingPhaseOffsetCycles"] = offset
        checks.add("grating aperture and amplitude",
                   abs(amplitude - 1.0) < 0.05 and max(rms0, rms1) < TOLERANCE_RMS,
                   "fitted amplitude %.3f (expected 1), residual RMS %.4f/%.4f"
                   % (amplitude, rms0, rms1))
        checks.add("grating phase step", abs(abs(step) - 0.25) < 0.02,
                   "a 0.25-cycle phase change moved the grating %.3f cycles"
                   % step, phaseSign=sign, phaseOffsetCycles=offset)

        # 4. End-to-end against the Psychtoolbox formula ----------------------
        phase_deg = 37.0

        def ptb_profile(coordinate, distance):
            alpha = np.array([expected_aperture_alpha(d, aperture)
                              for d in distance])
            return 0.5 + 0.5 * contrast * alpha * np.sin(
                2 * np.pi * frequency * (coordinate + support / 2)
                + math.radians(phase_deg))

        patch.phase = psychopy_phase_cycles(phase_deg, frequency, support,
                                            convention)
        patch.ori = 0
        patch.draw()
        measured = capture()[row_index]
        expected = ptb_profile(u, np.hypot(u, dy))
        error = np.abs(measured - expected)[weight > 0]
        checks.add("Psychtoolbox-equivalent grating, 0 deg",
                   np.sqrt(np.mean(error ** 2)) < TOLERANCE_RMS and
                   error.max() < TOLERANCE_MAX,
                   "RMS %.4f, max %.4f" % (np.sqrt(np.mean(error ** 2)),
                                           error.max()))

        column_index = width // 2
        dx = (column_index + 0.5) - width / 2.0
        v = (np.arange(height) + 0.5) - height / 2.0   # downward positive
        expected = ptb_profile(v, np.hypot(v, dx))
        visible = np.array([expected_aperture_alpha(math.hypot(d, dx), aperture)
                            for d in v]) > 0
        patch.ori = 90
        patch.draw()
        measured = capture()[:, column_index]
        error = np.abs(measured - expected)[visible]
        clockwise = np.sqrt(np.mean(error ** 2)) < TOLERANCE_RMS and \
            error.max() < TOLERANCE_MAX
        checks.add("Psychtoolbox-equivalent grating, 90 deg (clockwise)",
                   clockwise, "RMS %.4f, max %.4f"
                   % (np.sqrt(np.mean(error ** 2)), error.max()))

        # 5. Inverse stimulus: full-field grating with a gray core -----------
        core_aperture = {"supportDiameterPx": 120.0, "outerRadiusPx": 60.0,
                         "edgeBlurPx": 20.0}
        diagonal = math.ceil(math.hypot(width, height)) + 4
        full = visual.GratingStim(win, tex=texture, mask=None, units="pix",
                                  size=(diagonal, diagonal), sf=frequency,
                                  color=[1, 1, 1], contrast=contrast,
                                  interpolate=True, autoLog=False)
        core = visual.GratingStim(win, tex=None,
                                  mask=aperture_mask(np, core_aperture),
                                  units="pix", size=(120, 120),
                                  color=[gray_to_rgb(0.5)] * 3,
                                  interpolate=True, autoLog=False)
        full.phase = psychopy_phase_cycles(phase_deg, frequency, width, convention)
        core.pos = window_point_to_center((width / 2.0, height / 2.0), WINDOW_SIZE)
        full.draw()
        core.draw()
        frame = capture()
        yy, xx = np.mgrid[0:height, 0:width]
        radius = np.hypot(xx + 0.5 - width / 2.0, yy + 0.5 - height / 2.0)
        core_region = frame[radius < 60.0 - 20.0 - 1.0]
        ring = radius > 62.0
        expected_full = 0.5 + 0.5 * contrast * np.sin(
            2 * np.pi * frequency * (xx + 0.5) + math.radians(phase_deg))
        ring_error = np.abs(frame - expected_full)[ring]
        checks.add("inverse stimulus gray core",
                   np.abs(core_region - 0.5).max() < 2.5 / 255,
                   "max deviation from gray in the core %.4f"
                   % np.abs(core_region - 0.5).max())
        checks.add("inverse stimulus surround grating",
                   np.sqrt(np.mean(ring_error ** 2)) < TOLERANCE_RMS,
                   "RMS %.4f" % np.sqrt(np.mean(ring_error ** 2)))
    finally:
        win.close()
    report["passed"] = checks.passed
    return report
