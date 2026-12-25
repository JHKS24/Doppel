#!/usr/bin/env python3
import argparse
import hashlib
import os
import stat
import subprocess
from pathlib import Path

from verify_release_inputs import pins, verify_native_artifacts, verify_rtc_sources


def validate_output(root: Path, output: Path):
    root = Path(os.path.abspath(root))
    output = Path(os.path.abspath(output))
    boundary = root / "clients/android/app/build"
    if not output.is_relative_to(boundary):
        raise ValueError("RTC snapshot output escapes the task-owned Android build directory")
    path = root
    for component in (None, *output.relative_to(root).parts):
        if component is not None:
            path = path / component
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            continue
        if not stat.S_ISDIR(mode):
            raise ValueError(f"Linked or non-directory RTC snapshot output root/parent: {path}")
    return output


def stage(root: Path, output: Path):
    output = validate_output(root, output)
    verify_rtc_sources(root / ".deps")
    verify_native_artifacts(root, "android")
    expected = pins()["nativeArtifacts"]
    relative = ".deps/build/rtc-android/jniLibs/arm64-v8a/libandroid_relay_rtc.so"
    source = root / relative
    data = source.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected[relative]:
        raise ValueError("Android RTC input changed while taking its release snapshot")
    notice_source = root / ".deps/build/rtc-android/notices"
    notice_output = output / ".deps/build/rtc-android/notices"
    required = (
        "libdatachannel-MPL-2.0.txt", "libjuice-MPL-2.0.txt", "usrsctp-BSD-3-Clause.txt",
        "libsrtp-BSD-3-Clause.txt", "plog-MIT.txt", "mbedtls-Apache-2.0-or-GPL-2.0.txt",
        "RTC-SOURCE-AND-BUILD.md",
    )
    allowed = {relative} | {str((notice_output / name).relative_to(output)) for name in required}
    for path in output.rglob("*"):
        if path.is_symlink() or (path.is_file() and str(path.relative_to(output)) not in allowed):
            raise ValueError(f"Unexpected or linked RTC release snapshot input: {path}")
    notice_data = {}
    for name in required:
        path = root / "packages/rtc/README.md" if name == "RTC-SOURCE-AND-BUILD.md" else notice_source / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Missing or linked RTC release notice: {name}")
        notice_data[name] = path.read_bytes()
    destination = output / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(data)
    notice_output.mkdir(parents=True, exist_ok=True)
    for name, contents in notice_data.items():
        (notice_output / name).write_bytes(contents)
    verify_native_artifacts(output, "android")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        stage(args.root, args.output)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, str(error) + "\n")


if __name__ == "__main__":
    main()
