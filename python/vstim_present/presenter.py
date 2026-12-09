"""Frame-accurate presentation loop, independent of the drawing back end.

This is a line-for-line port of the timing logic that lived in
runProtocol.m under Psychtoolbox:

* hidden warm-up draws of every stimulus type, then a gray pre-run blank;
* the TTL goes high immediately after the first displayed frame of every
  trial and low immediately after the second, so each pulse spans exactly
  one display frame;
* a gray offset frame ends each trial that has an inter-stimulus interval;
  the next stimulus appears on the vsync nearest the requested interval;
* a gray post-run blank; the TTL always ends low.

PsychoPy flips on every refresh, so the interval is realized by presenting
round(interval / ifi) gray refreshes. The actual interval is measured from
the flip timestamps and checked by vstim.assessPresentationQuality.

Back ends implement: ifi, now(), flip() -> timestamp, idle(), prepare(plan),
begin_trial(trial), draw(trial, frame_index, elapsed_sec), clear_back_buffer(),
poll_escape() -> bool, and keyboard_mode / keyboard_diagnostic attributes.
"""

import math
import traceback

CANCEL_MESSAGE = "User canceled with the VisualStimGUI Cancel run control."
ESCAPE_MESSAGE = "User aborted with Escape."
ABORT_MESSAGE = "MATLAB stopped the presentation."
CHANNEL_CLOSED_MESSAGE = ("MATLAB closed the control channel; presentation "
                          "stopped and the TTL was left low.")


class UserAbort(Exception):
    """A deliberate stop: saved as an aborted (not failed) run."""


def _nan_list(n):
    return [float("nan")] * n


class Presenter:
    def __init__(self, backend, channel, plan, ttl, escape_polling_hz=10.0,
                 progress_interval_sec=1.0):
        self.backend = backend
        self.channel = channel
        self.plan = plan
        self.ttl = ttl
        self.ifi = float(backend.ifi)
        self.trials = plan["trials"]
        self.escape_stride = max(1, int(round((1.0 / self.ifi) / escape_polling_hz)))
        self.progress_interval_sec = progress_interval_sec
        self._frame_counter = 0
        self._next_progress = None
        self._current_trial = 0
        self.result = self._empty_result()

    # ------------------------------------------------------------------
    def _empty_result(self):
        n = len(self.trials)
        timing = self.plan["timing"]
        return {
            "status": {"completed": False, "aborted": False, "error": False,
                       "message": "", "traceback": ""},
            "presentation": {
                "flipOnsetSec": _nan_list(n),
                "flipOffsetSec": _nan_list(n),
                "ttlHighSec": _nan_list(n),
                "ttlLowSec": _nan_list(n),
                "framesPresented": [0] * n,
                "completed": [False] * n,
                "frameFlipTimesFlat": [],
                "missedFlipCount": [0] * n,
                "maximumMissSec": [0.0] * n,
                "actualInterStimulusSec": _nan_list(n),
            },
            "blank": {
                "pre": self._empty_blank(timing["preRunBlankSec"]),
                "post": self._empty_blank(timing["postRunBlankSec"]),
            },
            "warmup": {"trialIndices": list(self.plan["warmupTrialIndices"]),
                       "flipTimesSec": [], "missedDeadlineCount": 0},
            "sync": {"enabled": bool(getattr(self.ttl, "enabled", False)),
                     "startedLow": True, "endedLow": False},
            "input": {"keyboardInputMode": getattr(self.backend, "keyboard_mode",
                                                   "unavailable"),
                      "keyboardDiagnostic": getattr(self.backend,
                                                    "keyboard_diagnostic", ""),
                      "cancelSource": "",
                      "progressUpdateCount": 0},
        }

    @staticmethod
    def _empty_blank(requested):
        return {"requestedSec": requested, "startedSec": float("nan"),
                "endedSec": float("nan"), "actualSec": float("nan"),
                "flipTimesSec": [], "missedDeadlineCount": 0}

    # ------------------------------------------------------------------
    def run(self):
        """Present the whole plan. Always returns a result dictionary."""
        try:
            self._present()
            self.result["status"]["completed"] = True
            self.result["status"]["message"] = "Completed"
        except UserAbort as stop:
            self.result["status"]["aborted"] = True
            self.result["status"]["message"] = str(stop)
        except Exception as error:  # report, never leave the TTL high
            self.result["status"]["error"] = True
            self.result["status"]["message"] = "%s: %s" % (
                type(error).__name__, error)
            self.result["status"]["traceback"] = traceback.format_exc()
        finally:
            try:
                self.ttl.close()
                self.result["sync"]["endedLow"] = not self.ttl.is_high
            except Exception as error:
                self.result["sync"]["endedLow"] = False
                self.result["status"]["message"] += (
                    " TTL cleanup failed: %s" % error)
        return self.result

    # ------------------------------------------------------------------
    def _check_controls(self):
        """Cancel, abort and Escape checks; called after every flip."""
        self._frame_counter += 1
        channel = self.channel
        if channel.cancel.is_set():
            self.result["input"]["cancelSource"] = "matlab_gui_cancel_button"
            raise UserAbort(CANCEL_MESSAGE)
        if channel.abort.is_set():
            self.result["input"]["cancelSource"] = "matlab_abort_command"
            raise UserAbort(ABORT_MESSAGE)
        if channel.stdin_closed.is_set():
            self.result["input"]["cancelSource"] = "matlab_channel_closed"
            raise UserAbort(CHANNEL_CLOSED_MESSAGE)
        if self._frame_counter % self.escape_stride == 0 and \
                self.backend.poll_escape():
            self.result["input"]["cancelSource"] = "escape_key"
            raise UserAbort(ESCAPE_MESSAGE)
        now = self.backend.now()
        if self._next_progress is None:
            self._next_progress = now + self.progress_interval_sec
        elif now >= self._next_progress:
            self._next_progress = now + self.progress_interval_sec
            self.result["input"]["progressUpdateCount"] += 1
            channel.emit("progress", trial=self._current_trial,
                         nTrials=len(self.trials))

    def _flip(self, expected):
        """Flip and return (timestamp, lateness beyond the expected vsync)."""
        timestamp = self.backend.flip()
        return timestamp, timestamp - expected

    def _is_miss(self, lateness):
        return lateness > 0.5 * self.ifi

    # ------------------------------------------------------------------
    def _present(self):
        backend, ifi = self.backend, self.ifi
        result = self.result
        presentation = result["presentation"]
        n_trials = len(self.trials)

        backend.prepare(self.plan)
        vbl = backend.flip()

        # Exercise every rendering path in the back buffer. The buffer is
        # cleared to gray before each flip, so nothing becomes visible.
        warmup = result["warmup"]
        for trial_number in warmup["trialIndices"]:
            trial = self.trials[trial_number - 1]
            backend.begin_trial(trial)
            backend.draw(trial, 0, 0.0)
            backend.clear_back_buffer()
            timestamp, lateness = self._flip(vbl + ifi)
            warmup["flipTimesSec"].append(timestamp)
            warmup["missedDeadlineCount"] += int(self._is_miss(lateness))
            vbl = timestamp

        # Visible gray baseline. The first stimulus flip completes the final
        # interval, so n intervals need n-1 explicit gray flips.
        pre = result["blank"]["pre"]
        pre["startedSec"] = vbl
        n_pre = max(0, int(round(pre["requestedSec"] / ifi)))
        for _ in range(max(0, n_pre - 1)):
            timestamp, lateness = self._flip(vbl + ifi)
            pre["flipTimesSec"].append(timestamp)
            pre["missedDeadlineCount"] += int(self._is_miss(lateness))
            vbl = timestamp
            self._check_controls()

        for t, trial in enumerate(self.trials):
            self._current_trial = t + 1
            backend.begin_trial(trial)
            flips = []
            missed = 0
            max_miss = 0.0
            onset = float("nan")
            try:
                for frame in range(trial["nFrames"]):
                    if frame == 0:
                        elapsed = 0.0
                    else:
                        # Predict this frame's display time from the last
                        # actual flip so a missed refresh catches up in phase
                        # instead of permanently slowing a drifting grating.
                        elapsed = max(0.0, vbl + ifi - onset)
                    backend.draw(trial, frame, elapsed)
                    timestamp, lateness = self._flip(vbl + ifi)
                    vbl = timestamp
                    if self._is_miss(lateness):
                        missed += 1
                    max_miss = max(max_miss, lateness, 0.0)
                    if frame == 0:
                        onset = timestamp
                        presentation["flipOnsetSec"][t] = timestamp
                        if t == 0:
                            pre["endedSec"] = timestamp
                            pre["actualSec"] = timestamp - pre["startedSec"]
                        if t > 0:
                            previous_offset = presentation["flipOffsetSec"][t - 1]
                            if self.trials[t - 1]["interStimulusSec"] == 0:
                                # Gapless patterns: this onset is the previous
                                # pattern's actual display offset.
                                presentation["flipOffsetSec"][t - 1] = timestamp
                            elif not math.isnan(previous_offset):
                                presentation["actualInterStimulusSec"][t - 1] = \
                                    timestamp - previous_offset
                        self.ttl.high()
                        presentation["ttlHighSec"][t] = backend.now()
                    elif frame == 1:
                        # Lower the line only after the second frame appeared:
                        # the pulse spans exactly the first displayed frame.
                        self.ttl.low()
                        presentation["ttlLowSec"][t] = backend.now()
                    flips.append(timestamp)
                    presentation["framesPresented"][t] = frame + 1
                    self._check_controls()
            finally:
                presentation["frameFlipTimesFlat"].extend(flips)
                presentation["missedFlipCount"][t] = missed
                presentation["maximumMissSec"][t] = max_miss

            last_trial = t == n_trials - 1
            interval = trial["interStimulusSec"]
            if interval > 0 or last_trial:
                timestamp, _ = self._flip(vbl + ifi)
                presentation["flipOffsetSec"][t] = timestamp
                vbl = timestamp
            presentation["completed"][t] = True

            if interval > 0 and not last_trial:
                # The offset flip started the gray interval. The next stimulus
                # flip is the k-th refresh after it.
                k = max(1, int(round(interval / ifi)))
                for _ in range(k - 1):
                    vbl, _ = self._flip(vbl + ifi)
                    self._check_controls()

        post = result["blank"]["post"]
        post["startedSec"] = presentation["flipOffsetSec"][-1]
        n_post = max(0, int(round(post["requestedSec"] / ifi)))
        for _ in range(n_post):
            timestamp, lateness = self._flip(vbl + ifi)
            post["flipTimesSec"].append(timestamp)
            post["missedDeadlineCount"] += int(self._is_miss(lateness))
            vbl = timestamp
            self._check_controls()
        post["endedSec"] = post["flipTimesSec"][-1] if post["flipTimesSec"] \
            else post["startedSec"]
        post["actualSec"] = post["endedSec"] - post["startedSec"]
