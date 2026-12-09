"""TTL sync outputs: an Arduino serial-to-TTL adapter or an NI-DAQmx line.

Arduino: stateless; one character sets the line high, another sets it low
(Python port of the former TTLController.m).
NI-DAQmx (e.g. USB-6001): a software-timed digital output line written with
the nidaqmx package; requires NI's NI-DAQmx driver.

The presenter owns the output because the TTL edges must be written
immediately after display flips, inside the timing loop.
"""

import time


class NullTTL:
    """TTL disabled: records state so the run log stays consistent."""

    enabled = False

    def __init__(self):
        self.is_high = False

    def high(self):
        self.is_high = True

    def low(self):
        self.is_high = False

    def close(self):
        self.low()


class RecordingTTL(NullTTL):
    """Test double that records every command with the presenter clock."""

    enabled = True

    def __init__(self, clock):
        NullTTL.__init__(self)
        self._clock = clock
        self.events = []

    def high(self):
        NullTTL.high(self)
        self.events.append(("high", self._clock()))

    def low(self):
        NullTTL.low(self)
        self.events.append(("low", self._clock()))


class SerialTTL:
    """Real Arduino on a serial port (requires pyserial)."""

    enabled = True

    def __init__(self, port, baud_rate, high_command="a", low_command="b",
                 initial_low_pause_sec=0.05):
        import serial  # pyserial ships with the PsychoPy standalone install

        self._high = str(high_command).encode("ascii")
        self._low = str(low_command).encode("ascii")
        self.is_high = False
        self._serial = serial.Serial(port=str(port), baudrate=int(baud_rate),
                                     timeout=0, write_timeout=1)
        self._serial.reset_input_buffer()
        self._serial.reset_output_buffer()
        # Opening the port can reset the Arduino. Force low, wait for it to
        # come up, and force low again, exactly as TTLController did.
        self.low()
        time.sleep(float(initial_low_pause_sec))
        self.low()

    def high(self):
        self._serial.write(self._high)
        self.is_high = True

    def low(self):
        self._serial.write(self._low)
        self.is_high = False

    def close(self):
        # Never leave the physical output high, even after an error.
        try:
            self.low()
            self._serial.flush()
        finally:
            self._serial.close()


class NidaqTTL:
    """One NI-DAQmx digital output line, e.g. "Dev1/port0/line0"."""

    enabled = True

    def __init__(self, line, initial_low_pause_sec=0.05):
        import nidaqmx  # pip install nidaqmx; needs the NI-DAQmx driver
        from nidaqmx.constants import LineGrouping

        self.is_high = False
        self._task = nidaqmx.Task()
        try:
            self._task.do_channels.add_do_chan(
                str(line), line_grouping=LineGrouping.CHAN_PER_LINE)
            self._task.start()
            self.low()
            time.sleep(float(initial_low_pause_sec))
            self.low()
        except Exception:
            self._task.close()
            raise

    def high(self):
        self._task.write(True)
        self.is_high = True

    def low(self):
        self._task.write(False)
        self.is_high = False

    def close(self):
        # Never leave the physical output high, even after an error.
        try:
            self.low()
        finally:
            self._task.close()


SYNC_DEVICES = ("arduino", "nidaq")


def make_physical_ttl(sync):
    """Open the configured hardware output (Arduino or NI-DAQmx line)."""
    device = str(sync.get("device") or "arduino").lower()
    if device == "nidaq":
        return NidaqTTL(sync["nidaqLine"], sync.get("initialLowPauseSec", 0.05))
    if device == "arduino":
        return SerialTTL(sync["port"], sync["baudRate"],
                         sync.get("highCommand", "a"),
                         sync.get("lowCommand", "b"),
                         sync.get("initialLowPauseSec", 0.05))
    raise ValueError("unknown sync device %r (expected one of %s)"
                     % (device, ", ".join(SYNC_DEVICES)))


def make_ttl(sync, simulated, clock):
    """Build the TTL controller described by the request's sync settings."""
    if simulated:
        return RecordingTTL(clock) if sync.get("enabled") else NullTTL()
    if not sync.get("enabled"):
        return NullTTL()
    return make_physical_ttl(sync)


def force_low(sync):
    """Open the output, drive it low, and close it (recovery after a crash)."""
    ttl = make_physical_ttl(dict(sync, enabled=True))
    ttl.close()
