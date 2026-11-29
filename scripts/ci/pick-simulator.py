#!/usr/bin/env python3
"""Print the UDID of an available simulated iPhone, or nothing if there is none.

    pick-simulator.py          the newest iPhone that is not an iPhone Duo
    pick-simulator.py --duo    the newest iPhone Duo

"Newest" is the newest iOS runtime installed, compared as a version (so iOS 27.10
beats iOS 27.9). Within a runtime the devices are taken in name order, so the same
runner image always gives the same device.

Used by .github/workflows/ci.yml on a Mac runner.
"""

import json
import re
import subprocess
import sys


def runtime_version(identifier: str) -> tuple[int, ...]:
    # com.apple.CoreSimulator.SimRuntime.iOS-27-2 -> (27, 2)
    match = re.search(r"iOS-([0-9-]+)$", identifier)
    return tuple(int(part) for part in match.group(1).split("-") if part) if match else ()


def main() -> int:
    duo = "--duo" in sys.argv[1:]
    listing = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "--json"],
        check=True, capture_output=True, text=True,
    ).stdout
    devices = json.loads(listing)["devices"]
    for runtime in sorted((r for r in devices if ".iOS-" in r), key=runtime_version, reverse=True):
        for device in sorted(devices[runtime], key=lambda d: d["name"]):
            name = device["name"]
            if name.startswith("iPhone") and ("Duo" in name) == duo:
                print(device["udid"])
                print(f"{name} on {runtime.rsplit('.', 1)[-1]}", file=sys.stderr)
                return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
