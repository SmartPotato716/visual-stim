"""Line-oriented JSON messages between MATLAB and the presenter process.

Events go to stdout as single lines starting with PREFIX, so stray prints
from PsychoPy or its dependencies can never be mistaken for a message.
Commands arrive on stdin. A background thread reads them so the timing loop
only ever checks thread-safe flags and never blocks on the pipe.

On Windows the thread must never sit in a blocking read of the stdin pipe:
while a synchronous ReadFile is pending, other threads that touch the
standard handles block too, and the C runtime of some DLLs does exactly that
when it loads (importing numpy hung forever). There the thread polls the
pipe with PeekNamedPipe and reads only bytes that are already waiting.
"""

import json
import math
import queue
import sys
import threading
import time

PREFIX = "@@VSTIM "


def sanitize(value):
    """Return a JSON-safe copy: NaN/Inf become null (MATLAB reads null as NaN)."""
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, dict):
        return {str(k): sanitize(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [sanitize(v) for v in value]
    return value


def dumps(value):
    return json.dumps(sanitize(value), allow_nan=False)


class Channel:
    """Event output plus asynchronously received commands.

    cancel      the experimenter pressed Cancel run in the MATLAB GUI
    abort       MATLAB asked the presenter to stop (e.g. MATLAB-side error)
    stdin_closed  MATLAB went away; stop and leave the TTL low
    """

    def __init__(self, stdin=None, stdout=None, start_reader=True):
        self._out = stdout if stdout is not None else sys.stdout
        self._commands = queue.Queue()
        self._lock = threading.Lock()
        self.cancel = threading.Event()
        self.abort = threading.Event()
        self.stdin_closed = threading.Event()
        if start_reader:
            stream = stdin if stdin is not None else sys.stdin
            pipe = _windows_pipe(stream)
            if pipe is not None:
                target, args = self._read_windows_pipe, pipe
            else:
                target, args = self._read, (stream,)
            thread = threading.Thread(target=target, args=args,
                                      name="vstim-stdin", daemon=True)
            thread.start()

    def _read_windows_pipe(self, fd, handle, peek, poll_sec=0.01):
        import ctypes
        import os
        available = ctypes.c_ulong(0)
        pending = b""
        try:
            while True:
                if not peek(handle, None, 0, None, ctypes.byref(available),
                            None):
                    break                   # broken pipe: MATLAB closed stdin
                if available.value == 0:
                    time.sleep(poll_sec)
                    continue
                chunk = os.read(fd, available.value)   # data is waiting
                if not chunk:
                    break
                pending += chunk
                while b"\n" in pending:
                    line, pending = pending.split(b"\n", 1)
                    self.receive(line.decode("utf-8", "replace"))
        except (OSError, ValueError):
            pass
        finally:
            self.stdin_closed.set()

    def _read(self, stream):
        try:
            while True:
                line = stream.readline()
                if not line:
                    break
                self.receive(line)
        except (OSError, ValueError):
            pass
        finally:
            self.stdin_closed.set()

    def receive(self, line):
        """Handle one command line (also used directly by tests)."""
        line = line.strip()
        if not line:
            return
        try:
            message = json.loads(line)
        except ValueError:
            return
        if not isinstance(message, dict):
            return
        command = message.get("command")
        if command == "cancel":
            self.cancel.set()
        elif command == "abort":
            self.abort.set()
        self._commands.put(message)

    def next_command(self):
        """Return the next queued command without blocking, or None."""
        try:
            return self._commands.get_nowait()
        except queue.Empty:
            return None

    def emit(self, event, **fields):
        fields["event"] = event
        text = PREFIX + dumps(fields)
        with self._lock:
            self._out.write(text + "\n")
            self._out.flush()


def _windows_pipe(stream):
    """(fd, handle, PeekNamedPipe) when stream is a Windows pipe, else None."""
    if sys.platform != "win32":
        return None
    try:
        import ctypes
        import msvcrt
        from ctypes import wintypes
        fd = stream.fileno()
        handle = msvcrt.get_osfhandle(fd)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.GetFileType.argtypes = [wintypes.HANDLE]
        kernel32.GetFileType.restype = wintypes.DWORD
        if kernel32.GetFileType(handle) != 3:      # FILE_TYPE_PIPE
            return None
        peek = kernel32.PeekNamedPipe
        peek.argtypes = [wintypes.HANDLE, wintypes.LPVOID, wintypes.DWORD,
                         wintypes.LPVOID, ctypes.POINTER(ctypes.c_ulong),
                         wintypes.LPVOID]
        peek.restype = wintypes.BOOL
        return fd, handle, peek
    except (AttributeError, OSError, ValueError, ImportError):
        return None                     # e.g. io.StringIO in tests
