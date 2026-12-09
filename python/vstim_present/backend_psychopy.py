"""PsychoPy drawing back end.

Replaces the Psychtoolbox calls that runProtocol.m and drawStimulus.m used:

  Psychtoolbox                                 PsychoPy (this module)
  -------------------------------------------  ------------------------------
  PsychImaging('OpenWindow', screen, gray)     visual.Window(fullscr=True)
  Screen('GetFlipInterval')                    win.getActualFrameRate()
  Screen('FillRect', ...)                      visual.Rect
  CreateProceduralSmoothedApertureSineGrating  GratingStim + smoothstep mask
  CreateProceduralSineGrating (full field)     oversized rotated GratingStim
  PsychImaging GeometryCorrection              visual.windowwarp.Warper
  KbQueueCheck (Escape)                        event.getKeys(['escape'])
  Priority(MaxPriority(win))                   core.rush(True)

Grating luminance follows the Psychtoolbox shader exactly:
background + 0.5 * contrast * alpha * sin(2*pi*f*x + phase), where alpha is
the shader's smoothstep aperture. PsychoPy's standard ("avg") blending gives
0.5 + 0.5*contrast*sin around mid-gray, so grating protocols require
backgroundGray = 0.5; MATLAB enforces this before a run starts.

This module imports PsychoPy lazily so the rest of the package (and its
tests) work on computers without PsychoPy.
"""

import math
import platform

from .plan import (DEFAULT_GRATING_CONVENTION, aperture_alpha, gray_to_rgb,
                   grating_state, psychopy_phase_cycles, window_point_to_center,
                   window_rect_to_center)

SINE_TEXTURE_SIZE = 256
MASK_TEXTURE_SIZE = 1024


def list_screens():
    """Screens as PsychoPy numbers them (pyglet order; 0-based)."""
    import psychopy.visual  # noqa: F401  (configures pyglet before use)
    import pyglet
    try:
        display = pyglet.canvas.get_display()        # pyglet 1.4/1.5
    except AttributeError:
        display = pyglet.display.get_display()       # pyglet 2.x
    return [{"index": i, "widthPx": int(s.width), "heightPx": int(s.height),
             "xPx": int(s.x), "yPx": int(s.y)}
            for i, s in enumerate(display.get_screens())]


def sine_texture(np, size=SINE_TEXTURE_SIZE):
    """One grating period with texture value sin(2*pi*t) at coordinate t.

    Samples sit at texel centres, so linear interpolation reproduces the
    continuous sine without a half-texel phase shift.
    """
    t = (np.arange(size) + 0.5) / size
    row = np.sin(2.0 * np.pi * t)
    return np.tile(row, (size, 1))


def aperture_mask(np, aperture, size=MASK_TEXTURE_SIZE):
    """PsychoPy mask (-1 transparent .. +1 opaque) for a smoothed aperture."""
    support = aperture["supportDiameterPx"]
    outer = aperture["outerRadiusPx"]
    blur = aperture["edgeBlurPx"]
    coords = ((np.arange(size) + 0.5) / size - 0.5) * support
    x, y = np.meshgrid(coords, coords)
    distance = np.hypot(x, y)
    if blur > 0:
        t = np.clip((distance - outer) / (-blur), 0.0, 1.0)
        alpha = t * t * (3.0 - 2.0 * t)
    else:
        alpha = np.ones_like(distance)
    alpha[distance > outer] = 0.0
    return 2.0 * alpha - 1.0


def expected_aperture_alpha(distance_px, aperture):
    return aperture_alpha(distance_px, aperture["outerRadiusPx"],
                          aperture["edgeBlurPx"])


class PsychoPyBackend:
    name = "psychopy"

    def __init__(self, display_request, convention=None):
        self.request = display_request
        self.convention = convention or dict(DEFAULT_GRATING_CONVENTION)
        self.keyboard_mode = "unavailable"
        self.keyboard_diagnostic = ""
        self.win = None
        self.warper = None
        self.ifi = None
        self._rush = False

    # ------------------------------------------------------------------
    def open(self):
        import numpy
        import psychopy
        from psychopy import core, event, logging, monitors, visual

        self._np = numpy
        self._core = core
        self._event = event
        self._visual = visual
        self._clock = logging.defaultClock

        request = self.request
        screens = list_screens()
        index = request.get("screenNumber")
        if index is None or index == []:
            index = len(screens) - 1
        index = int(index)
        if not 0 <= index < len(screens):
            raise ValueError(
                "screenNumber %d does not exist. PsychoPy found %d screen(s): %s. "
                "Choose a PsychoPy screen index (0 = first screen) in the "
                "Display tab, or leave it empty for the last screen."
                % (index, len(screens), ", ".join(
                    "%d (%dx%d)" % (s["index"], s["widthPx"], s["heightPx"])
                    for s in screens)))
        screen = screens[index]
        size = (screen["widthPx"], screen["heightPx"])

        warp_mode = request.get("warpMode", "none") or "none"
        monitor = monitors.Monitor("vstim_runtime",
                                   width=float(request["monitorWidthCm"]),
                                   distance=float(request["monitorDistanceCm"]))
        monitor.setSizePix(list(size))
        background = gray_to_rgb(request["backgroundGray"])
        self.win = visual.Window(
            size=size, fullscr=True, screen=index, units="pix",
            color=[background] * 3, colorSpace="rgb", allowGUI=False,
            monitor=monitor, useFBO=(warp_mode != "none"), waitBlanking=True,
            winType="pyglet", autoLog=False)
        self.win.mouseVisible = False
        if warp_mode != "none":
            from psychopy.visual.windowwarp import Warper
            self.warper = Warper(
                self.win, warp=warp_mode,
                warpfile=request.get("warpFile") or "",
                eyepoint=list(request.get("warpEyepoint") or [0.5, 0.5]),
                flipHorizontal=False, flipVertical=False)

        rate = self.win.getActualFrameRate(nIdentical=30, nMaxFrames=360,
                                           nWarmUpFrames=30, threshold=1)
        source = "psychopy_getActualFrameRate"
        if rate is None:
            if not request.get("skipSyncTests"):
                raise RuntimeError(
                    "PsychoPy could not measure a stable display refresh rate. "
                    "Close other applications and check the display driver. "
                    "skipSyncTests=true bypasses this check for testing only.")
            stamps = []
            for _ in range(121):
                self.win.flip()
                stamps.append(self._clock.getTime())
            rate = 120.0 / (stamps[-1] - stamps[0])
            source = "mean_of_unstable_flips_skipSyncTests"
        self.ifi = 1.0 / float(rate)

        try:
            core.rush(True)
            self._rush = True
        except Exception:  # priority is best-effort, as in Psychtoolbox
            self._rush = False
        try:
            event.getKeys(keyList=["escape"])
            self.keyboard_mode = "psychopy_event_escape_polling_10_Hz"
        except Exception as error:
            self.keyboard_mode = "disabled_unavailable"
            self.keyboard_diagnostic = str(error)

        window_size = [int(v) for v in self.win.size]
        return {
            "backend": self.name,
            "ifiSec": self.ifi,
            "measuredFrameRate": float(rate),
            "frameRateSource": source,
            "windowSizePx": window_size,
            "screenNumber": index,
            "screens": screens,
            "warpMode": warp_mode,
            "warpEyepoint": list(request.get("warpEyepoint") or []),
            "highPriority": self._rush,
            "keyboardInputMode": self.keyboard_mode,
            "psychopyVersion": psychopy.__version__,
            "pythonVersion": platform.python_version(),
        }

    # ------------------------------------------------------------------
    def now(self):
        return self._clock.getTime()

    def flip(self):
        self.win.flip()
        return self._clock.getTime()

    def idle(self):
        self.win.flip()

    def clear_back_buffer(self):
        self.win.clearBuffer()

    def poll_escape(self):
        if self.keyboard_mode.startswith("disabled"):
            return False
        try:
            return bool(self._event.getKeys(keyList=["escape"]))
        except Exception as error:
            # Keyboard trouble must never stop a visually valid run.
            self.keyboard_mode = "disabled_after_runtime_error"
            self.keyboard_diagnostic = str(error)
            return False

    def close(self):
        if self._rush:
            try:
                self._core.rush(False)
            except Exception:
                pass
        if self.win is not None:
            self.win.close()
            self.win = None

    # ------------------------------------------------------------------
    def prepare(self, plan):
        visual, np = self._visual, self._np
        self.plan = plan
        self.size = plan["window"]["sizePx"]
        self._rects = []
        self._n_active_rects = 0
        self._bar = self._new_rect()
        self._patch = self._full_field = self._core_mask = None
        grating = plan.get("grating")
        if grating is None:
            return
        texture = sine_texture(np)
        aperture = grating["aperture"]
        support = aperture["supportDiameterPx"]
        types = {t.get("stimulusType") for t in plan["trials"]}
        self._patch = visual.GratingStim(
            self.win, tex=texture, mask=aperture_mask(np, aperture),
            units="pix", size=(support, support), sf=grating["cyclesPerPx"],
            color=[1, 1, 1], interpolate=True, autoLog=False)
        if types & {"inverse", "full_field"}:
            # Rotating the quad of an oversized grating keeps the whole window
            # covered at every orientation, like Psychtoolbox's texture-matrix
            # rotation of the full-window grating.
            diagonal = math.ceil(math.hypot(*self.size)) + 4
            self._full_field = visual.GratingStim(
                self.win, tex=texture, mask=None, units="pix",
                size=(diagonal, diagonal), sf=grating["cyclesPerPx"],
                pos=(0, 0), color=[1, 1, 1], interpolate=True, autoLog=False)
        if "inverse" in types:
            inverse = grating["inverseAperture"]
            core = inverse["supportDiameterPx"]
            background = gray_to_rgb(plan["window"]["backgroundGray"])
            self._core_mask = visual.GratingStim(
                self.win, tex=None, mask=aperture_mask(np, inverse),
                units="pix", size=(core, core), color=[background] * 3,
                interpolate=True, autoLog=False)

    def _new_rect(self):
        return self._visual.Rect(self.win, width=1, height=1, pos=(0, 0),
                                 units="pix", lineWidth=0, interpolate=False,
                                 autoLog=False)

    @staticmethod
    def _set_rect_color(rect, luminance):
        rgb = [gray_to_rgb(luminance)] * 3
        rect.fillColor = rgb
        rect.lineColor = rgb

    def _place_rect(self, rect, window_rect):
        pos, (width, height) = window_rect_to_center(window_rect, self.size)
        rect.pos = pos
        rect.width = width
        rect.height = height

    def begin_trial(self, trial):
        kind = trial["kind"]
        if kind == "rects":
            while len(self._rects) < len(trial["rects"]):
                self._rects.append(self._new_rect())
            for rect, window_rect, luminance in zip(
                    self._rects, trial["rects"], trial["luminance"]):
                self._place_rect(rect, window_rect)
                self._set_rect_color(rect, luminance)
            self._n_active_rects = len(trial["rects"])
        elif kind == "bar_sweep":
            self._set_rect_color(self._bar, trial["luminance"])
        else:
            angle = trial["angleDeg"]
            center = window_point_to_center(trial["centerPx"], self.size)
            if trial["stimulusType"] == "classical":
                self._patch.pos = center
                self._patch.ori = angle
            else:
                self._full_field.ori = angle
                if trial["stimulusType"] == "inverse":
                    self._core_mask.pos = center

    def draw(self, trial, frame_index, elapsed_sec):
        kind = trial["kind"]
        if kind == "rects":
            for rect in self._rects[:self._n_active_rects]:
                rect.draw()
            return
        if kind == "bar_sweep":
            frames = trial["frameRects"]
            window_rect = frames[min(frame_index, len(frames) - 1)]
            # A sweep starts and ends fully outside the mapped region; those
            # frames have no visible rectangle and draw nothing.
            if window_rect is not None and window_rect[2] > window_rect[0] \
                    and window_rect[3] > window_rect[1]:
                self._place_rect(self._bar, window_rect)
                self._bar.draw()
            return
        grating = self.plan["grating"]
        phase_deg, contrast = grating_state(grating, elapsed_sec)
        frequency = grating["cyclesPerPx"]
        if trial["stimulusType"] == "classical":
            support = grating["aperture"]["supportDiameterPx"]
            self._patch.phase = psychopy_phase_cycles(
                phase_deg, frequency, support, self.convention)
            self._patch.contrast = contrast
            self._patch.draw()
            return
        self._full_field.phase = psychopy_phase_cycles(
            phase_deg, frequency, self.size[0], self.convention)
        self._full_field.contrast = contrast
        self._full_field.draw()
        if trial["stimulusType"] == "inverse":
            self._core_mask.draw()
