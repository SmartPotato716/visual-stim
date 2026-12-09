"""Command-line entry point, called from MATLAB.

  python -m vstim_present check    --out report.json
  python -m vstim_present selftest --out report.json [--screen N]
  python -m vstim_present present  --request request.json [--backend simulated]
  python -m vstim_present ttllow   --request sync.json --out report.json

Run from the repository's python/ folder (MATLAB sets the working directory).
"""

import argparse
import sys
import traceback

from .channel import dumps


def _write(path, report):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(dumps(report))


def main(argv=None):
    parser = argparse.ArgumentParser(prog="vstim_present")
    sub = parser.add_subparsers(dest="command")
    check = sub.add_parser("check", help="report Python, PsychoPy and screens")
    check.add_argument("--out", required=True)
    selftest = sub.add_parser("selftest", help="verify PsychoPy rendering")
    selftest.add_argument("--out", required=True)
    selftest.add_argument("--screen", type=int, default=None)
    present = sub.add_parser("present", help="run one stimulus presentation")
    present.add_argument("--request", required=True)
    present.add_argument("--backend", default="psychopy",
                         choices=("psychopy", "simulated"))
    ttllow = sub.add_parser("ttllow", help="force the TTL output low")
    ttllow.add_argument("--request", required=True,
                        help="JSON file with the run's sync settings")
    ttllow.add_argument("--out", required=True)
    args = parser.parse_args(argv)

    if args.command == "check":
        from .environment import check_environment
        _write(args.out, check_environment())
        return 0
    if args.command == "selftest":
        try:
            from .selftest import run_selftest
            report = run_selftest(args.screen)
        except Exception as error:
            report = {"passed": False, "checks": [],
                      "error": "%s: %s" % (type(error).__name__, error),
                      "traceback": traceback.format_exc()}
        _write(args.out, report)
        return 0 if report.get("passed") else 1
    if args.command == "ttllow":
        import json
        from .ttl import force_low
        try:
            with open(args.request, "r", encoding="utf-8") as handle:
                force_low(json.load(handle))
            report = {"passed": True, "error": ""}
        except Exception as error:
            report = {"passed": False,
                      "error": "%s: %s" % (type(error).__name__, error)}
        _write(args.out, report)
        return 0 if report["passed"] else 1
    if args.command == "present":
        from .session import run_present
        return run_present(args.request, args.backend)
    parser.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
