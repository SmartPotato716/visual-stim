"""A display-free back end with a virtual clock, for automated tests.

flip() advances virtual time by exactly one refresh, so a full protocol runs
in well under a second and yields ideal timestamps. Optional "dropFlips"
entries add a late refresh at a given (1-based) trial and frame so tests can
exercise the presentation-quality warnings. draw() validates every trial so
plan-format errors surface here exactly as they would with PsychoPy.
"""

import time

from .plan import GRATING_TYPES


class SimulatedBackend:
    name = "simulated"
    keyboard_mode = "simulated_none"
    keyboard_diagnostic = ""

    def __init__(self, display_request, options=None):
        options = options or {}
        self.request = display_request
        self.frame_rate = float(options.get("frameRateHz", 60.0))
        self.ifi = 1.0 / self.frame_rate
        size = options.get("windowSizePx") or \
            display_request.get("expectedResolutionPx") or [1920, 1080]
        self.size = (int(size[0]), int(size[1]))
        drops = options.get("dropFlips") or []
        if drops and not isinstance(drops[0], (list, tuple)):
            drops = [drops]     # MATLAB's jsonencode flattens a single row
        self._drops = {(int(t), int(f)): float(extra)
                       for t, f, extra in drops}
        self._fail_at_trial = options.get("failAtTrial")
        # realTime: flips also wait one refresh of wall-clock time, so a
        # MATLAB test can cancel a run while it is being presented.
        self._real_time = bool(options.get("realTime", False))
        self._time = 1000.0
        self._trial = 0
        self._frame = -1
        self.draw_count = 0
        self.trial_count = 0

    def open(self):
        return {
            "backend": self.name,
            "ifiSec": self.ifi,
            "measuredFrameRate": self.frame_rate,
            "frameRateSource": "simulated",
            "windowSizePx": list(self.size),
            "screenNumber": self.request.get("screenNumber"),
            "warpMode": self.request.get("warpMode", "none"),
            "psychopyVersion": "",
            "pythonVersion": "",
        }

    def now(self):
        return self._time

    def flip(self):
        extra = self._drops.pop((self._trial, self._frame + 1), 0.0) \
            if self._frame >= 0 else 0.0
        self._time += self.ifi + extra
        self._frame = -1
        if self._real_time:
            time.sleep(self.ifi + extra)
        return self._time

    def idle(self):
        time.sleep(0.005)

    def prepare(self, plan):
        self.plan = plan

    def begin_trial(self, trial):
        self.trial_count += 1
        # Identity, not equality: repeated conditions produce equal trials.
        self._trial = next(i for i, candidate in
                           enumerate(self.plan["trials"], 1) if candidate is trial)
        if self._fail_at_trial is not None and \
                self._trial == int(self._fail_at_trial):
            raise RuntimeError("simulated presenter failure at trial %d"
                               % self._trial)
        if trial["kind"] == "grating":
            if trial["stimulusType"] not in GRATING_TYPES:
                raise ValueError("unknown grating type")
            if "grating" not in self.plan:
                raise ValueError("grating settings missing")

    def draw(self, trial, frame_index, elapsed_sec):
        if frame_index < 0 or frame_index >= trial["nFrames"]:
            raise IndexError("frame %d outside trial" % frame_index)
        if elapsed_sec < 0:
            raise ValueError("negative elapsed time")
        self._frame = frame_index
        self.draw_count += 1

    def clear_back_buffer(self):
        self._frame = -1

    def poll_escape(self):
        return False

    def close(self):
        pass
