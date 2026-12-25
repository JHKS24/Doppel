#!/usr/bin/env python3
import argparse
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import zipfile
from release_snapshot import bundle_snapshot, copy_regular
from verify_release_inputs import digest, verify_archive_tree

FILES = {
    "notices/THIRD_PARTY_LICENSES.txt": "6c26b3802b4cdbc4ba731e506a825bf7608aaa6b5e685da338c186927a24bf4e",
    "libwebrtc.aar": "18c462cd44ece0d4cea249062b726257c91a94bda3e4609120a72d295020c3e8",
    "WebRTC.xcframework.zip": "46c44a4eea7173cafbc6d3bae06dc3793eab4649d13530af029570ce30b524d8",
    "notices/LICENSE": "ab00a482b6a3902e40211b43c5d0441962ea99b6cc7c25c0f243fa270b78d482",
    "notices/PATENTS": "01462e2068d1a04c2274f3389773014c14ed9bc3446b28303543bd3e3c064145",
    "notices/NOTICE": "e00ec4edd5966821115deb6c73e0e158524b310250fbda3a50e8d542b2a501c2",
    "notices/Apache-2.0.txt": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
}


def verify_files(root, expected=FILES):
    for name, sha in expected.items():
        path = root / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("Linked WebRTC release input")
        with path.open("rb") as stream:
            if digest(stream) != sha:
                raise ValueError("Unapproved WebRTC release input: " + name)


def extract(archive, root):
    root.mkdir(mode=0o755)
    links = []
    seen = set()
    with zipfile.ZipFile(archive) as source:
        for entry in source.infolist():
            relative = PurePosixPath(entry.filename)
            if relative.is_absolute() or ".." in relative.parts or not relative.parts or str(relative) in seen:
                raise ValueError("Invalid or duplicate archive path")
            seen.add(str(relative))
            target = root.joinpath(*relative.parts)
            mode = entry.external_attr >> 16
            target.parent.mkdir(parents=True, exist_ok=True)
            if entry.is_dir():
                target.mkdir(exist_ok=True)
                target.chmod(stat.S_IMODE(mode) or 0o755)
            elif stat.S_ISLNK(mode):
                links.append((target, source.read(entry).decode()))
            elif stat.S_IFMT(mode) in (0, stat.S_IFREG):
                with source.open(entry) as src, target.open("xb") as dst:
                    shutil.copyfileobj(src, dst, 1024 * 1024)
                target.chmod(stat.S_IMODE(mode) or 0o644)
            else:
                raise ValueError("Unsupported archive member")
    for target, value in links:
        if os.path.isabs(value) or not (target.parent / value).resolve().is_relative_to(root.resolve()):
            raise ValueError("Archive link escapes private input")
        target.symlink_to(value)


def prepare(source, output, expected=FILES):
    with bundle_snapshot(output) as stage:
        for name in expected:
            target = stage / name
            target.parent.mkdir(parents=True, exist_ok=True)
            copy_regular(Path(__file__).with_name("google-webrtc-licenses.txt")
                         if name == "notices/THIRD_PARTY_LICENSES.txt" else source / name, target)
        verify_files(stage, expected)
        extract(stage / "WebRTC.xcframework.zip", stage / "framework")
        verify_archive_tree(stage / "WebRTC.xcframework.zip", stage / "framework/WebRTC.xcframework", "WebRTC.xcframework/")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path(__file__).resolve().parents[1] / ".deps/google-webrtc-145.17.0")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.verify:
        if args.output.is_symlink() or not args.output.is_dir():
            raise ValueError("Missing or linked private WebRTC input")
        verify_files(args.output)
        verify_archive_tree(args.output / "WebRTC.xcframework.zip", args.output / "framework/WebRTC.xcframework", "WebRTC.xcframework/")
    else:
        prepare(args.source, args.output)
    print(args.output.resolve())


if __name__ == "__main__":
    main()
