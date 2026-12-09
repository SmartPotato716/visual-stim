"""Report what this Python can do, for the MATLAB installer and checks."""

import platform
import sys


def _version(module_name):
    try:
        module = __import__(module_name)
    except Exception as error:  # ImportError or a broken install
        return None, "%s: %s" % (type(error).__name__, error)
    return str(getattr(module, "__version__", "unknown")), ""


def check_environment(include_screens=True):
    report = {
        "pythonExecutable": sys.executable,
        "pythonVersion": platform.python_version(),
        "platform": platform.platform(),
        "packages": {},
        "problems": [],
        "screens": [],
        "serialPorts": [],
        "nidaqDriverVersion": "",
        "nidaqDevices": [],
    }
    for name, module_name in (("psychopy", "psychopy"), ("numpy", "numpy"),
                              ("pyserial", "serial"), ("pyglet", "pyglet")):
        version, problem = _version(module_name)
        report["packages"][name] = version
        if problem:
            report["problems"].append("%s is not usable: %s" % (name, problem))
    if report["packages"]["pyserial"]:
        try:
            from serial.tools import list_ports
            report["serialPorts"] = [p.device for p in list_ports.comports()]
        except Exception as error:
            report["problems"].append("Could not list serial ports: %s" % error)
    version, _ = _version("nidaqmx")
    report["packages"]["nidaqmx"] = version
    if version:
        # Optional: only needed for an NI-DAQmx TTL line (e.g. USB-6001).
        try:
            from nidaqmx.system import System
            system = System.local()
            driver = system.driver_version
            report["nidaqDriverVersion"] = "%d.%d.%d" % (
                driver.major_version, driver.minor_version,
                driver.update_version)
            for device in system.devices:
                report["nidaqDevices"].append({
                    "name": device.name,
                    "productType": device.product_type,
                    "doLines": [line.name for line in device.do_lines],
                })
        except Exception as error:
            report["problems"].append(
                "nidaqmx is installed but NI-DAQmx devices could not be "
                "listed (is the NI-DAQmx driver installed?): %s" % error)
    if include_screens and report["packages"]["psychopy"]:
        try:
            from .backend_psychopy import list_screens
            report["screens"] = list_screens()
        except Exception as error:
            report["problems"].append("Could not list screens: %s" % error)
    return report
