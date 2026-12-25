#!/usr/bin/env python3
import argparse
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
MAC_SERVER = Path("clients/macos/Resources/ScreenEngine/scrcpy-server")
ANDROID_SERVER = Path("clients/android/app/src/main/assets/screen-engine/scrcpy-server")
APK_SERVER = "assets/screen-engine/scrcpy-server"
APP_SERVERS = (
    "Contents/Resources/ScreenEngine/scrcpy-server",
    "Contents/Resources/ScreenEngine/Doppel Screen.app/Contents/Resources/scrcpy-server",
)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def verify_file(path, expected):
    if path.is_symlink() or not path.is_file() or sha(path.read_bytes()) != expected:
        raise ValueError(f"Unapproved screen server input: {path}")


def verify_source(source, pins):
    if (source / "CONTINUITY_SOURCE.json").exists():
        verify_file(source / "CONTINUITY_SOURCE.json", pins["snapshotSHA256"])
    for relative, expected in pins["sourceFiles"].items():
        verify_file(source / relative, expected)


def verify_project(root, pins):
    verify_file(root / MAC_SERVER, pins["serverSHA256"])
    verify_file(root / ANDROID_SERVER, pins["serverSHA256"])
    verify_file(root / pins["patch"], pins["patchSHA256"])
    for relative, expected in pins.get("supplementalPatches", {}).items():
        verify_file(root / relative, expected)
    manifest = json.loads((root / MAC_SERVER.parent / "DEPENDENCIES.json").read_text())
    if manifest["artifacts"]["scrcpy-server"] != pins["serverSHA256"]:
        raise ValueError("Screen dependency manifest has a stale server pin")


def verify_apk(apk, pins):
    with zipfile.ZipFile(apk) as archive:
        entries = [entry for entry in archive.infolist() if entry.filename == APK_SERVER]
        if len(entries) != 1 or sha(archive.read(entries[0])) != pins["serverSHA256"]:
            raise ValueError("Companion APK contains an unapproved or duplicate screen server")


def verify_app(app, pins):
    for relative in APP_SERVERS:
        verify_file(app / relative, pins["serverSHA256"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--server", type=Path)
    parser.add_argument("--apk", type=Path)
    parser.add_argument("--app", type=Path)
    parser.add_argument("--build-inputs", action="store_true",
                        help="Check source/server before regenerating shipped copies")
    args = parser.parse_args()
    if args.build_inputs and (not (args.source or args.server) or args.apk or args.app):
        parser.error("--build-inputs requires --source or --server and cannot check packages")
    pins = json.loads((args.root / "Scripts/screen-server-inputs.json").read_text())
    try:
        if not args.build_inputs:
            verify_project(args.root, pins)
        if args.source:
            verify_source(args.source, pins)
        if args.server:
            verify_file(args.server, pins["serverSHA256"])
        if args.apk:
            verify_apk(args.apk, pins)
        if args.app:
            verify_app(args.app, pins)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        parser.exit(1, str(error) + "\n")
    print("Verified reviewed screen server copies and requested build inputs")


if __name__ == "__main__":
    main()
