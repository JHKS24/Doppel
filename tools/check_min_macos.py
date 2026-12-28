#!/usr/bin/env python3
import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import sys

MACHO = (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")


def version(text):
    return tuple(int(part) for part in (text + ".0").split(".")[:2])


def native_files(paths):
    for path in paths:
        for file in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if file.is_symlink() or not file.is_file():
                continue
            with file.open("rb") as stream:
                if stream.read(4) in MACHO or file.suffix == ".a":
                    yield file


def newest_required(file):
    listing = subprocess.run(["otool", "-arch", "all", "-l", str(file)], check=True, capture_output=True, text=True).stdout
    found = re.findall(r"^\s+minos ([\d.]+)$", listing, re.M)
    found += re.findall(r"cmd LC_VERSION_MIN_MACOSX\n\s+cmdsize \d+\n\s+version ([\d.]+)$", listing, re.M)
    if not found:
        raise ValueError(f"No macOS version recorded: {file}")
    return max(found, key=version)


def too_new(paths, limit, skipped=()):
    return [(file, required) for file in native_files(paths) if file.name not in skipped
            for required in [newest_required(file)] if version(required) > version(limit)]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--plist", required=True, type=Path)
    parser.add_argument("--skip", action="append", default=[])
    parser.add_argument("paths", nargs="+", type=Path)
    options = parser.parse_args()
    limit = plistlib.loads(options.plist.read_bytes())["LSMinimumSystemVersion"]
    failures = too_new(options.paths, limit, options.skip)
    for file, required in failures:
        print(f"{file} needs macOS {required}, but the app promises {limit}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
