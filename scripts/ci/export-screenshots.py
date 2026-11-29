#!/usr/bin/env python3
"""Copy the screenshots out of XCUITest result bundles as plain PNGs.

    export-screenshots.py OUTPUT_DIR BUNDLE.xcresult [BUNDLE.xcresult ...]

Each file is named "<bundle> - <the name the test gave it>.png". Best effort: a
bundle that cannot be exported is a warning, not a failure, because a missing
picture should never fail a run whose tests passed.

Used by .github/workflows/ci.yml on a Mac runner.
"""

import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile


def export(bundle: pathlib.Path, output: pathlib.Path) -> None:
    device = bundle.stem
    with tempfile.TemporaryDirectory() as scratch:
        exported = pathlib.Path(scratch)
        result = subprocess.run(
            ["xcrun", "xcresulttool", "export", "attachments",
             "--path", str(bundle), "--output-path", str(exported)],
        )
        if result.returncode != 0:
            print(f"::warning::Could not export the attachments of {bundle}.")
            return
        # The files are exported under generated names; manifest.json says which
        # is which.
        for test in json.loads((exported / "manifest.json").read_text()):
            for attachment in test.get("attachments", []):
                source = exported / attachment["exportedFileName"]
                name = attachment.get("suggestedHumanReadableName") or source.stem
                name = re.sub(r"[^A-Za-z0-9 ._-]", "", name).strip() or source.stem
                target = output / f"{device} - {name}{source.suffix or '.png'}"
                shutil.copyfile(source, target)
                print(target)


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    output = pathlib.Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    for path in sys.argv[2:]:
        bundle = pathlib.Path(path)
        if bundle.is_dir():
            export(bundle, output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
