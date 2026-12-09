"""Unit tests for the presenter core (no PsychoPy or numpy required).

Run from the repository's python/ folder:

    python -m unittest discover -s tests -v
"""

import io
import json
import math
import os
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from vstim_present import plan as plan_module  # noqa: E402
from vstim_present.backend_simulated import SimulatedBackend  # noqa: E402
from vstim_present.channel import PREFIX, Channel, sanitize  # noqa: E402
from vstim_present.presenter import (CANCEL_MESSAGE, Presenter,  # noqa: E402
                                     UserAbort)
from vstim_present.session import run_present  # noqa: E402
from vstim_present.ttl import RecordingTTL  # noqa: E402

IFI = 1.0 / 60.0


def raw_plan(trials, pre=2 * IFI, post=2 * IFI, warmup=(1,), grating=None):
    raw = {
        "protocol": "test",
        "window": {"sizePx": [1920, 1080], "backgroundGray": 0.5},
        "timing": {"ifiSec": IFI, "preRunBlankSec": pre,
                   "postRunBlankSec": post},
        "trials": trials,
        "warmupTrialIndices": list(warmup),
    }
    if grating:
        raw["grating"] = grating
    return raw


def rect_trial(n_frames=6, isi=0.1, rects=(10, 20, 30, 40), luminance=1.0):
    return {"kind": "rects", "nFrames": n_frames, "interStimulusSec": isi,
            "rects": list(rects), "luminance": luminance}


GRATING = {
    "cyclesPerPx": 0.01, "contrast": 1.0, "phaseDeg": 0.0,
    "temporalModulation": "drifting", "temporalFrequencyHz": 2.0,
    "aperture": {"supportDiameterPx": 300, "outerRadiusPx": 150,
                 "edgeBlurPx": 50},
}


def quiet_channel():
    return Channel(stdout=io.StringIO(), start_reader=False)


def present(raw, channel=None, options=None):
    plan = plan_module.normalize_plan(raw)
    backend = SimulatedBackend({}, options)
    backend.prepare(plan)
    ttl = RecordingTTL(backend.now)
    presenter = Presenter(backend, channel or quiet_channel(), plan, ttl)
    return presenter.run(), ttl, backend


class PlanNormalizationTests(unittest.TestCase):
    def test_matlab_shape_collapsing_is_undone(self):
        plan = plan_module.normalize_plan(raw_plan([rect_trial()]))
        trial = plan["trials"][0]
        self.assertEqual(trial["rects"], [(10.0, 20.0, 30.0, 40.0)])
        self.assertEqual(trial["luminance"], [1.0])

    def test_single_trial_object_is_accepted(self):
        raw = raw_plan([rect_trial()])
        raw["trials"] = raw["trials"][0]
        self.assertEqual(len(plan_module.normalize_plan(raw)["trials"]), 1)

    def test_null_rows_mean_draw_nothing(self):
        trial = {"kind": "bar_sweep", "nFrames": 3, "interStimulusSec": 0,
                 "luminance": 0,
                 "frameRects": [[None] * 4, [1, 2, 3, 4], [None] * 4]}
        plan = plan_module.normalize_plan(raw_plan([trial]))
        self.assertEqual(plan["trials"][0]["frameRects"],
                         [None, (1.0, 2.0, 3.0, 4.0), None])

    def test_luminance_count_must_match(self):
        trial = rect_trial(rects=[[0, 0, 1, 1], [2, 2, 3, 3]], luminance=[1, 0, 1])
        with self.assertRaises(plan_module.PlanError):
            plan_module.normalize_plan(raw_plan([trial]))

    def test_grating_plan_requires_settings(self):
        trial = {"kind": "grating", "nFrames": 5, "interStimulusSec": 0.5,
                 "stimulusType": "classical", "centerPx": [960, 540],
                 "angleDeg": 45}
        with self.assertRaises(plan_module.PlanError):
            plan_module.normalize_plan(raw_plan([trial]))
        plan = plan_module.normalize_plan(raw_plan([trial], grating=GRATING))
        self.assertEqual(plan["grating"]["aperture"]["outerRadiusPx"], 150.0)


class DrawingMathTests(unittest.TestCase):
    def test_rect_conversion_to_psychopy_pixels(self):
        pos, size = plan_module.window_rect_to_center((0, 0, 100, 50), (200, 100))
        self.assertEqual(pos, (-50.0, 25.0))
        self.assertEqual(size, (100, 50))

    def test_aperture_matches_psychtoolbox_shader(self):
        alpha = plan_module.aperture_alpha
        self.assertEqual(alpha(0, 100, 40), 1.0)
        self.assertEqual(alpha(60, 100, 40), 1.0)
        self.assertAlmostEqual(alpha(80, 100, 40), 0.5)   # 50% contour
        self.assertEqual(alpha(100, 100, 40), 0.0)
        self.assertEqual(alpha(101, 100, 40), 0.0)        # discarded

    def test_drifting_and_counterphasing_states(self):
        drifting = dict(GRATING)
        self.assertEqual(plan_module.grating_state(drifting, 0.25), (180.0, 1.0))
        counter = dict(GRATING, temporalModulation="counterphasing")
        phase, contrast = plan_module.grating_state(counter, 0.25)
        self.assertEqual(phase, 0.0)
        self.assertAlmostEqual(contrast, -1.0)

    def test_phase_conversion_reproduces_psychtoolbox_formula(self):
        # Model PsychoPy as sin(2*pi*(f*u + sign*p + offset)); any measured
        # convention must reproduce PTB's sin(2*pi*f*(u + S/2) + phase).
        for sign, offset in ((-1.0, 0.5), (1.0, 0.0), (1.0, 0.37)):
            convention = {"phaseSign": sign, "phaseOffsetCycles": offset}
            f, support, phase = 0.013, 240.0, 73.0
            p = plan_module.psychopy_phase_cycles(phase, f, support, convention)
            for u in (-100.0, 0.0, 55.5):
                psychopy = math.sin(2 * math.pi * (f * u + sign * p + offset))
                ptb = math.sin(2 * math.pi * f * (u + support / 2)
                               + math.radians(phase))
                self.assertAlmostEqual(psychopy, ptb, places=9)

    def test_sanitize_turns_nan_into_null(self):
        text = json.dumps(sanitize({"a": [1.0, float("nan")], "b": float("inf")}))
        self.assertEqual(json.loads(text), {"a": [1.0, None], "b": None})


class PresenterTimingTests(unittest.TestCase):
    def test_ttl_pulse_spans_the_first_frame(self):
        result, ttl, _ = present(raw_plan([rect_trial(), rect_trial()]))
        self.assertTrue(result["status"]["completed"])
        p = result["presentation"]
        for t in range(2):
            self.assertGreaterEqual(p["ttlHighSec"][t], p["flipOnsetSec"][t])
            self.assertAlmostEqual(p["ttlLowSec"][t] - p["flipOnsetSec"][t], IFI)
        kinds = [k for k, _ in ttl.events]
        # Two one-frame pulses, then the final low written by close().
        self.assertEqual(kinds, ["high", "low", "high", "low", "low"])
        self.assertTrue(result["sync"]["endedLow"])

    def test_frames_intervals_and_blanks(self):
        trials = [rect_trial(n_frames=6, isi=0.1), rect_trial(n_frames=6, isi=0.1)]
        result, _, _ = present(raw_plan(trials, pre=0.5, post=0.25))
        p = result["presentation"]
        self.assertEqual(p["framesPresented"], [6, 6])
        self.assertEqual(len(p["frameFlipTimesFlat"]), 12)
        self.assertAlmostEqual(p["flipOffsetSec"][0] - p["flipOnsetSec"][0], 6 * IFI)
        # 0.1 s at 60 Hz is exactly 6 refreshes.
        self.assertAlmostEqual(p["actualInterStimulusSec"][0], 6 * IFI)
        self.assertTrue(math.isnan(p["actualInterStimulusSec"][1]))
        self.assertAlmostEqual(result["blank"]["pre"]["actualSec"], 30 * IFI)
        self.assertAlmostEqual(result["blank"]["post"]["actualSec"], 15 * IFI)
        self.assertEqual(p["missedFlipCount"], [0, 0])

    def test_interval_rounds_to_nearest_refresh(self):
        trials = [rect_trial(isi=0.104), rect_trial()]   # 6.24 refreshes -> 6
        result, _, _ = present(raw_plan(trials))
        self.assertAlmostEqual(
            result["presentation"]["actualInterStimulusSec"][0], 6 * IFI)

    def test_gapless_patterns_share_onset_and_offset(self):
        trials = [rect_trial(isi=0), rect_trial(isi=0), rect_trial(isi=0)]
        result, _, _ = present(raw_plan(trials))
        p = result["presentation"]
        self.assertEqual(p["flipOffsetSec"][0], p["flipOnsetSec"][1])
        self.assertEqual(p["flipOffsetSec"][1], p["flipOnsetSec"][2])
        self.assertAlmostEqual(p["flipOnsetSec"][1] - p["flipOnsetSec"][0], 6 * IFI)

    def test_dropped_refresh_is_reported(self):
        options = {"dropFlips": [[1, 3, IFI]]}
        result, _, _ = present(raw_plan([rect_trial(), rect_trial()]),
                               options=options)
        p = result["presentation"]
        self.assertEqual(p["missedFlipCount"], [1, 0])
        self.assertAlmostEqual(p["maximumMissSec"][0], IFI)

    def test_drifting_grating_receives_elapsed_time(self):
        trial = {"kind": "grating", "nFrames": 30, "interStimulusSec": 0.5,
                 "stimulusType": "classical", "centerPx": [960, 540],
                 "angleDeg": 0}
        result, _, backend = present(raw_plan([trial], grating=GRATING))
        self.assertTrue(result["status"]["completed"])
        self.assertEqual(backend.draw_count, 30 + 1)   # + one warm-up draw

    def test_warmup_is_drawn_but_not_presented(self):
        result, _, _ = present(raw_plan([rect_trial(), rect_trial()],
                                        warmup=(1, 2)))
        self.assertEqual(len(result["warmup"]["flipTimesSec"]), 2)
        self.assertEqual(result["warmup"]["trialIndices"], [1, 2])


class PresenterStopTests(unittest.TestCase):
    def test_cancel_saves_partial_run_and_lowers_ttl(self):
        channel = quiet_channel()
        trials = [rect_trial(n_frames=10, isi=0.05) for _ in range(5)]
        plan = plan_module.normalize_plan(raw_plan(trials))
        backend = SimulatedBackend({})
        ttl = RecordingTTL(backend.now)

        original_draw = backend.draw

        def draw(trial, frame, elapsed):
            if trial is plan["trials"][2] and frame == 1:
                channel.cancel.set()     # experimenter presses Cancel mid-pulse
            original_draw(trial, frame, elapsed)

        backend.draw = draw
        backend.prepare(plan)
        result = Presenter(backend, channel, plan, ttl).run()
        self.assertTrue(result["status"]["aborted"])
        self.assertEqual(result["status"]["message"], CANCEL_MESSAGE)
        self.assertEqual(result["presentation"]["completed"],
                         [True, True, False, False, False])
        self.assertEqual(result["presentation"]["framesPresented"][2], 2)
        self.assertFalse(ttl.is_high)
        self.assertTrue(result["sync"]["endedLow"])

    def test_backend_failure_is_reported_not_raised(self):
        result, ttl, _ = present(raw_plan([rect_trial(), rect_trial()]),
                                 options={"failAtTrial": 2})
        self.assertTrue(result["status"]["error"])
        self.assertIn("simulated presenter failure", result["status"]["message"])
        self.assertFalse(ttl.is_high)

    def test_closed_matlab_channel_stops_presentation(self):
        channel = quiet_channel()
        channel.stdin_closed.set()
        result, _, _ = present(raw_plan([rect_trial()]), channel=channel)
        self.assertTrue(result["status"]["aborted"])


class SessionHandshakeTests(unittest.TestCase):
    def test_full_handshake_over_pipes(self):
        workdir = tempfile.mkdtemp()
        request_path = os.path.join(workdir, "request.json")
        plan_path = os.path.join(workdir, "plan.json")
        result_path = os.path.join(workdir, "result.json")
        with open(request_path, "w") as handle:
            json.dump({"protocolVersion": 1, "resultFile": result_path,
                       "display": {"expectedResolutionPx": [800, 600]},
                       "sync": {"enabled": True}}, handle)
        out = io.StringIO()
        read_end, write_end = os.pipe()
        reader = os.fdopen(read_end, "r")
        writer = os.fdopen(write_end, "w")
        channel = Channel(stdin=reader, stdout=out)

        def matlab_side():
            # Wait for "ready", then send the plan for that display.
            while PREFIX + "" not in out.getvalue():
                threading.Event().wait(0.01)
            ready = json.loads(out.getvalue().splitlines()[0][len(PREFIX):])
            raw = raw_plan([rect_trial(), rect_trial()])
            raw["window"]["sizePx"] = ready["display"]["windowSizePx"]
            raw["timing"]["ifiSec"] = ready["display"]["ifiSec"]
            with open(plan_path, "w") as handle:
                json.dump(raw, handle)
            writer.write(json.dumps({"command": "go", "planFile": plan_path}) + "\n")
            writer.flush()

        thread = threading.Thread(target=matlab_side)
        thread.start()
        code = run_present(request_path, "simulated", channel)
        thread.join()
        writer.close()
        reader.close()
        self.assertEqual(code, 0)
        events = [json.loads(line[len(PREFIX):])["event"]
                  for line in out.getvalue().splitlines()]
        self.assertEqual(events[0], "ready")
        self.assertEqual(events[-1], "done")
        with open(result_path) as handle:
            result = json.load(handle)
        self.assertTrue(result["status"]["completed"])
        self.assertEqual(result["display"]["windowSizePx"], [800, 600])

    def test_version_mismatch_is_refused(self):
        workdir = tempfile.mkdtemp()
        request_path = os.path.join(workdir, "request.json")
        with open(request_path, "w") as handle:
            json.dump({"protocolVersion": 999,
                       "resultFile": os.path.join(workdir, "r.json")}, handle)
        code = run_present(request_path, "simulated", quiet_channel())
        self.assertEqual(code, 1)


class FakeNidaqmx:
    """Stand-in for the nidaqmx package: records lines and written values."""

    def __init__(self, fail_on_add=False):
        self.tasks = []
        self.fail_on_add = fail_on_add
        fake = self

        class Channels:
            def __init__(self, task):
                self.task = task

            def add_do_chan(self, line, line_grouping=None):
                if fake.fail_on_add:
                    raise RuntimeError("Device identifier is invalid.")
                self.task.lines.append(line)

        class Task:
            def __init__(self):
                self.lines, self.writes = [], []
                self.started = self.closed = False
                self.do_channels = Channels(self)
                fake.tasks.append(self)

            def start(self):
                self.started = True

            def write(self, value):
                self.writes.append(bool(value))

            def close(self):
                self.closed = True

        self.Task = Task
        self.constants = type("constants", (), {})()
        self.constants.LineGrouping = type(
            "LineGrouping", (), {"CHAN_PER_LINE": "per_line"})

    def install(self, test):
        import types
        package = types.ModuleType("nidaqmx")
        package.Task = self.Task
        constants = types.ModuleType("nidaqmx.constants")
        constants.LineGrouping = self.constants.LineGrouping
        package.constants = constants
        saved = {k: sys.modules.get(k) for k in ("nidaqmx", "nidaqmx.constants")}
        sys.modules["nidaqmx"] = package
        sys.modules["nidaqmx.constants"] = constants

        def restore():
            for key, value in saved.items():
                if value is None:
                    sys.modules.pop(key, None)
                else:
                    sys.modules[key] = value
        test.addCleanup(restore)


class SyncDeviceTests(unittest.TestCase):
    def test_nidaq_line_starts_low_pulses_and_ends_low(self):
        from vstim_present.ttl import NidaqTTL, make_ttl
        fake = FakeNidaqmx()
        fake.install(self)
        ttl = make_ttl({"enabled": True, "device": "nidaq",
                        "nidaqLine": "Dev1/port0/line0",
                        "initialLowPauseSec": 0}, False, None)
        self.assertIsInstance(ttl, NidaqTTL)
        ttl.high()
        ttl.low()
        ttl.high()
        ttl.close()
        task = fake.tasks[0]
        self.assertEqual(task.lines, ["Dev1/port0/line0"])
        self.assertTrue(task.started and task.closed)
        self.assertEqual(task.writes, [False, False, True, False, True, False])

    def test_bad_nidaq_line_closes_task_and_raises(self):
        from vstim_present.ttl import make_ttl
        fake = FakeNidaqmx(fail_on_add=True)
        fake.install(self)
        with self.assertRaises(RuntimeError):
            make_ttl({"enabled": True, "device": "nidaq",
                      "nidaqLine": "Dev9/port0/line0"}, False, None)
        self.assertTrue(fake.tasks[0].closed)

    def test_force_low_and_unknown_device(self):
        from vstim_present.ttl import force_low, make_ttl
        fake = FakeNidaqmx()
        fake.install(self)
        force_low({"device": "nidaq", "nidaqLine": "Dev1/port0/line1",
                   "initialLowPauseSec": 0})
        self.assertEqual(fake.tasks[0].writes[-1], False)
        self.assertTrue(fake.tasks[0].closed)
        with self.assertRaises(ValueError):
            make_ttl({"enabled": True, "device": "parallel"}, False, None)

    def test_disabled_and_simulated_never_touch_hardware(self):
        from vstim_present.ttl import NullTTL, make_ttl
        fake = FakeNidaqmx()
        fake.install(self)
        sync = {"enabled": False, "device": "nidaq", "nidaqLine": "Dev1/port0/line0"}
        self.assertIsInstance(make_ttl(sync, False, None), NullTTL)
        sync["enabled"] = True
        self.assertIsInstance(make_ttl(sync, True, lambda: 0.0), RecordingTTL)
        self.assertEqual(fake.tasks, [])


CHILD_SCRIPT = r"""
import sys, time
sys.path.insert(0, %r)
from vstim_present.channel import Channel
channel = Channel()
time.sleep(0.2)              # the reader thread is now waiting on stdin
import numpy                 # hung on Windows with a blocking stdin read
channel.emit("imported")
deadline = time.time() + 10
while not channel.cancel.is_set() and time.time() < deadline:
    time.sleep(0.01)
channel.emit("cancel", received=channel.cancel.is_set())
while not channel.stdin_closed.is_set() and time.time() < deadline:
    time.sleep(0.01)
channel.emit("closed", received=channel.stdin_closed.is_set())
"""


class PipeChannelTests(unittest.TestCase):
    def test_dll_import_cancel_and_eof_over_a_real_pipe(self):
        try:
            import numpy  # noqa: F401
        except ImportError:
            self.skipTest("numpy is not installed for this Python")
        import subprocess
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        child = subprocess.Popen(
            [sys.executable, "-u", "-c", CHILD_SCRIPT % root],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE)
        self.addCleanup(child.kill)
        events = []
        timer = threading.Timer(20, child.kill)
        timer.start()
        try:
            def next_event():
                line = child.stdout.readline().decode()
                if not line.startswith(PREFIX):
                    child.kill()        # stderr can only be read once it exits
                    self.fail("child stalled or failed: %r %s" % (
                        line, child.stderr.read().decode()[-500:]))
                return json.loads(line[len(PREFIX):])
            events.append(next_event())
            child.stdin.write(b'{"command": "cancel"}\n')
            child.stdin.flush()
            events.append(next_event())
            child.stdin.close()
            events.append(next_event())
        finally:
            timer.cancel()
        self.assertEqual([e["event"] for e in events],
                         ["imported", "cancel", "closed"])
        self.assertTrue(events[1]["received"] and events[2]["received"])


if __name__ == "__main__":
    unittest.main()
