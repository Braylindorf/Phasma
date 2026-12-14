#!/usr/bin/env python3
"""Assemble the public source release from the current files, without Git history."""

import hashlib
import json
import os
import plistlib
import re
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
# Include only the shipping icon, source, tests and public developer tools. Never
# recursively copy a checkout, benchmark cache, signing directory or local projects.
PUBLIC = """
.github/workflows/macos.yml
.github/ISSUE_TEMPLATE/bug.yml
.gitignore
CHANGELOG.md
CONTRIBUTING.md
LICENSE
NOTICE
Package.swift
Package.resolved
README.md
SECURITY.md
docs/color.md
docs/images/workspace-dark.png
docs/images/workspace-light.png
Resources/Info.plist
Design/AppIcon/final/Phasma.icon/icon.json
Design/AppIcon/final/Phasma.icon/Assets/starburst.png
Benchmarks/README.md
Benchmarks/budgets.json
scripts/bench.sh
scripts/bench-report.py
scripts/bundle.sh
scripts/release.sh
scripts/verify-release.sh
scripts/source-release.py
""".split()


def sources():
    tracked = None
    if (ROOT / ".git").exists():
        tracked = set(subprocess.check_output(
            ["git", "ls-files", "-z", "--", "Sources", "Tests"], cwd=ROOT
        ).decode().split("\0"))
    for folder in ("Sources", "Tests"):
        paths = sorted((ROOT / folder).rglob("*.swift"))
        if not paths:
            raise SystemExit(f"Missing {folder}")
        for path in paths:
            relative = path.relative_to(ROOT).as_posix()
            if tracked is not None and relative not in tracked:
                raise SystemExit(f"Review untracked source: {relative}")
            if any(part.startswith(".") for part in path.relative_to(ROOT).parts):
                raise SystemExit(f"Review hidden source: {relative}")
            yield relative


def main():
    with (ROOT / "Resources/Info.plist").open("rb") as stream:
        version = plistlib.load(stream)["CFBundleShortVersionString"]
    pins = json.loads((ROOT / "Package.resolved").read_bytes())["pins"]
    if len(pins) != 1 or pins[0]["location"] != "https://github.com/Braylindorf/PrismColor":
        raise SystemExit("Review the release dependencies.")
    if pins[0]["state"] != {"version": "1.0.0", "revision": "a7c954cfa66f91972356b49979e6a1c6bef2ce46"}:
        raise SystemExit("Review the PrismColor revision and update its attribution before packaging.")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise SystemExit("Invalid bundle version")
    name = f"Phasma-{version}"
    folder = ROOT / "build"
    if len(sys.argv) > 1:
        folder = Path(sys.argv[1]).resolve()
        if len(sys.argv) != 2 or folder.parent != ROOT / "build" or not folder.name.startswith(".release."):
            raise SystemExit("Expected the temporary release folder inside build.")
    output = folder / f"{name}-source.zip"
    output.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        staged = Path(work) / output.name
        with ZipFile(staged, "w") as archive:
            for relative in sorted(PUBLIC + list(sources())):
                path = ROOT / relative
                if path.resolve() != path or not path.is_file():
                    raise SystemExit(f"Missing or symlinked source: {relative}")
                entry = ZipInfo(f"{name}/{relative}")
                entry.create_system = 3
                entry.external_attr = (0o100755 if os.access(path, os.X_OK) else 0o100644) << 16
                data = path.read_bytes()
                if re.search(
                    rb"/(Users|Volumes)/[^\x00\r\n/]+/|-----BEGIN [A-Z ]*PRIVATE KEY-----"
                    rb"|collection://[a-f0-9-]{36}|gh[pousr]_[A-Za-z0-9]{36}|AKIA[A-Z0-9]{16}", data
                ):
                    raise SystemExit(f"Review private data in {relative}")
                archive.writestr(entry, data, compress_type=ZIP_DEFLATED)
        with ZipFile(staged) as archive:
            if archive.testzip():
                raise SystemExit("Source archive failed verification")
        digest = hashlib.sha256(staged.read_bytes()).hexdigest()
        checksum = staged.with_suffix(".zip.sha256")
        checksum.write_text(f"{digest}  {output.name}\n", encoding="ascii")
        staged.replace(output)
        checksum.replace(output.parent / checksum.name)
    print(f"Built {output.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
