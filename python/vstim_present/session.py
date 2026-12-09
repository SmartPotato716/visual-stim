"""One presentation run, driven by MATLAB over stdin/stdout.

Handshake (all messages are single JSON lines; see channel.py):

  MATLAB starts:  python -m vstim_present present --request request.json
  Python:         opens the display, measures the refresh rate
                  -> {"event": "ready", "display": {...}}
  MATLAB:         generates the sequence for that refresh rate and window
                  size, writes plan.json
                  -> {"command": "go", "planFile": ".../plan.json"}
  Python:         presents; {"event": "progress", ...} about once a second
  MATLAB (any time):  {"command": "cancel"} or {"command": "abort"}
  Python:         writes the result file -> {"event": "done", ...}

The display stays open and gray while MATLAB generates the sequence, which
matches the former behaviour of generating it after Screen('OpenWindow').
"""

import json
import os
import platform
import time
import traceback

from . import PROTOCOL_VERSION
from .channel import Channel, dumps
from .plan import DEFAULT_GRATING_CONVENTION, load_plan
from .presenter import (ABORT_MESSAGE, CANCEL_MESSAGE, CHANNEL_CLOSED_MESSAGE,
                        ESCAPE_MESSAGE, Presenter, UserAbort)
from .ttl import make_ttl


def make_backend(name, request):
    display = request.get("display", {})
    if name == "simulated":
        from .backend_simulated import SimulatedBackend
        return SimulatedBackend(display, request.get("simulation"))
    if name == "psychopy":
        from .backend_psychopy import PsychoPyBackend
        convention = request.get("gratingConvention") or DEFAULT_GRATING_CONVENTION
        return PsychoPyBackend(display, convention)
    raise ValueError("unknown presenter back end %r" % name)


def _startup_failure(message, trace=""):
    return {"status": {"completed": False, "aborted": False, "error": True,
                       "message": message, "traceback": trace}}


def _wait_for_go(backend, channel, request):
    """Keep the gray display alive until MATLAB sends the plan."""
    deadline = time.monotonic() + float(request.get("goTimeoutSec", 600))
    polls = 0
    while True:
        command = channel.next_command()
        if command is not None and command.get("command") == "go":
            return load_plan(command["planFile"])
        if channel.cancel.is_set():
            raise UserAbort(CANCEL_MESSAGE)
        if channel.abort.is_set():
            raise UserAbort(ABORT_MESSAGE)
        if channel.stdin_closed.is_set():
            raise UserAbort(CHANNEL_CLOSED_MESSAGE)
        polls += 1
        if polls % 6 == 0 and backend.poll_escape():
            raise UserAbort(ESCAPE_MESSAGE)
        if time.monotonic() > deadline:
            raise RuntimeError("Timed out waiting for MATLAB to send the "
                               "stimulus plan.")
        backend.idle()


def _check_plan(plan, display):
    """The plan must have been built for the display that is actually open."""
    if abs(plan["timing"]["ifiSec"] - display["ifiSec"]) > 1e-9:
        raise ValueError("Plan frame interval %.9f s does not match the "
                         "measured %.9f s." % (plan["timing"]["ifiSec"],
                                              display["ifiSec"]))
    if list(plan["window"]["sizePx"]) != list(display["windowSizePx"]):
        raise ValueError("Plan window size %s does not match the open "
                         "window %s." % (list(plan["window"]["sizePx"]),
                                         display["windowSizePx"]))


def run_present(request_path, backend_name="psychopy", channel=None):
    with open(request_path, "r", encoding="utf-8") as handle:
        request = json.load(handle)
    result_path = request.get("resultFile") or os.path.join(
        os.path.dirname(os.path.abspath(request_path)), "result.json")
    channel = channel or Channel()
    if int(request.get("protocolVersion", 0)) != PROTOCOL_VERSION:
        result = _startup_failure(
            "MATLAB and the Python presenter disagree on protocol version "
            "(%s vs %s). Update both from the same repository version."
            % (request.get("protocolVersion"), PROTOCOL_VERSION))
        _finish(channel, result, result_path)
        return 1

    backend = None
    display = {}
    try:
        backend = make_backend(backend_name, request)
        display = backend.open()
        channel.emit("ready", display=display)
        plan = _wait_for_go(backend, channel, request)
        _check_plan(plan, display)
        ttl = make_ttl(request.get("sync", {}), backend_name == "simulated",
                       backend.now)
        presenter = Presenter(
            backend, channel, plan, ttl,
            progress_interval_sec=float(request.get("progressIntervalSec", 1.0)))
        result = presenter.run()
        result["input"]["keyboardInputMode"] = getattr(
            backend, "keyboard_mode", "unavailable")
        result["input"]["keyboardDiagnostic"] = getattr(
            backend, "keyboard_diagnostic", "")
    except UserAbort as stop:
        result = {"status": {"completed": False, "aborted": True,
                             "error": False, "message": str(stop),
                             "traceback": ""}}
    except Exception as error:
        result = _startup_failure("%s: %s" % (type(error).__name__, error),
                                  traceback.format_exc())
    finally:
        if backend is not None:
            try:
                backend.close()
            except Exception:
                pass
    result["display"] = display
    result["presenter"] = {"backend": backend_name,
                           "protocolVersion": PROTOCOL_VERSION,
                           "pythonVersion": platform.python_version()}
    _finish(channel, result, result_path)
    return 1 if result["status"].get("error") else 0


def _finish(channel, result, result_path):
    with open(result_path, "w", encoding="utf-8") as handle:
        handle.write(dumps(result))
    status = result["status"]
    channel.emit("done", resultFile=result_path,
                 completed=bool(status.get("completed")),
                 aborted=bool(status.get("aborted")),
                 error=bool(status.get("error")),
                 message=status.get("message", ""))
