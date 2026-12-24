#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import stat
import subprocess
import zipfile

PINS = Path(__file__).with_name("release-inputs.json")


def pins():
    return json.loads(PINS.read_text())


def digest(stream):
    value = hashlib.sha256()
    while block := stream.read(1024 * 1024):
        value.update(block)
    return value.hexdigest()


def verify_platform_tools(source, expected=None):
    expected = expected or pins()["platformTools"]["files"]
    for name, sha in expected.items():
        path = source / name
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"Missing or linked platform-tools input: {name}")
        with path.open("rb") as stream:
            if digest(stream) != sha:
                raise ValueError(f"Unapproved platform-tools input: {name}")


def verify_archive_tree(archive_path, root, prefix=""):
    info = Path(archive_path).lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError("Linked or non-regular archive")
    cache = Path(archive_path).absolute().parent
    relative_root = Path(root).absolute().relative_to(cache)
    cache = cache.resolve()
    root = cache
    for part in relative_root.parts:
        if part == "..":
            raise ValueError("Archive root escapes cache")
        root = root / part
        if root.is_symlink() or not root.is_dir():
            raise ValueError("Linked or missing archive root/parent")
    wanted = set()
    directories = set()

    def check_mode(target, expected):
        actual = stat.S_IMODE(target.lstat().st_mode)
        if actual & 0o7022 or actual != expected:
            raise ValueError(f"Archive permission mode changed: {target.name}")

    with zipfile.ZipFile(archive_path) as archive:
        for entry in archive.infolist():
            name = entry.filename
            if prefix and not name.startswith(prefix):
                continue
            relative = PurePosixPath(name[len(prefix):] if prefix else name)
            if relative.is_absolute() or ".." in relative.parts:
                raise ValueError("Invalid archive member path")
            if not relative.parts:
                if entry.is_dir():
                    check_mode(root, stat.S_IMODE(entry.external_attr >> 16) or 0o755)
                continue
            target = root.joinpath(*relative.parts)
            mode = entry.external_attr >> 16
            for parent in relative.parents:
                if str(parent) != ".":
                    directories.add(str(parent))
            if entry.is_dir():
                if not target.is_dir() or target.is_symlink():
                    raise ValueError(f"Missing or linked archive directory: {relative}")
                directories.add(str(relative))
                check_mode(target, stat.S_IMODE(mode) or 0o755)
                continue
            if str(relative) in wanted:
                raise ValueError("Duplicate archive member")
            wanted.add(str(relative))
            parent = target.parent
            while parent != root:
                if parent.is_symlink():
                    raise ValueError(f"Linked archive member parent: {relative}")
                parent = parent.parent
            with archive.open(entry) as stream:
                expected = digest(stream)
            if stat.S_ISLNK(mode):
                if not target.is_symlink():
                    raise ValueError(f"Archive link changed: {relative}")
                actual = hashlib.sha256(os.readlink(target).encode()).hexdigest()
                if not target.resolve().is_relative_to(root):
                    raise ValueError(f"Archive link escapes tree: {relative}")
            else:
                if target.is_symlink() or not target.is_file() or target.stat().st_nlink != 1:
                    raise ValueError(f"Archive file missing or linked: {relative}")
                with target.open("rb") as stream:
                    actual = digest(stream)
                check_mode(target, stat.S_IMODE(mode) or 0o644)
            if actual != expected:
                raise ValueError(f"Extracted archive input changed: {relative}")
    present = set()
    present_directories = set()
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in list(dirs):
            item = Path(directory) / name
            if item.is_symlink():
                present.add(item.relative_to(root).as_posix())
                dirs.remove(name)
            else:
                present_directories.add(item.relative_to(root).as_posix())
                if stat.S_IMODE(item.stat().st_mode) & 0o7022:
                    raise ValueError("Unsafe archive directory mode")
        for name in files:
            present.add((Path(directory) / name).relative_to(root).as_posix())
    if present != wanted or present_directories != directories:
        raise ValueError("Extracted archive contains unexpected or missing files")


def git(root, *arguments):
    return subprocess.check_output(["/usr/bin/git", "-C", str(root), *arguments], text=True).strip()


def verify_git_tree(root, expected):
    if git(root, "rev-parse", "HEAD") != expected:
        raise ValueError(f"Unapproved native source revision: {root.name}")
    if git(root, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError(f"Native source has unapproved working-tree changes: {root.name}")
    if git(root, "ls-files", "--others", "--ignored", "--exclude-standard"):
        raise ValueError(f"Native source has ignored build inputs: {root.name}")
    for line in git(root, "submodule", "status", "--recursive").splitlines():
        if line.startswith(("-", "+", "U")):
            raise ValueError(f"Native submodule revision mismatch: {root.name}")
        parts = line.split()
        if len(parts) < 2:
            raise ValueError("Malformed native submodule status")
        child = root / parts[1]
        if git(child, "status", "--porcelain", "--untracked-files=all"):
            raise ValueError(f"Native submodule has unapproved changes: {parts[1]}")
        if git(child, "ls-files", "--others", "--ignored", "--exclude-standard"):
            raise ValueError(f"Native submodule has ignored build inputs: {parts[1]}")


def verify_rtc_sources(deps):
    for name, revision in pins()["rtcSources"].items():
        verify_git_tree(deps / name, revision)
        if name.startswith("libdatachannel-"):
            verify_mbedtls_receive_length(deps / name)


def verify_mbedtls_receive_length(source):
    text = (source / "src/impl/dtlstransport.cpp").read_text()
    signature = "int DtlsTransport::ReadCallback(void *ctx, unsigned char *buf, size_t len)"
    try:
        callback = text.split(signature, 1)[1].split("\nvoid DtlsTransport::SetTimerCallback", 1)[0]
    except IndexError as error:
        raise ValueError("Missing pinned MbedTLS datagram receive callback") from error
    if "std::memcpy(buf, message->data(), bufMin);" not in callback or "return int(bufMin);" not in callback or "return int(len);" in callback:
        raise ValueError("Pinned MbedTLS callback must return actual datagram bytes, not buffer capacity")


def verify_native_artifacts(root, platform="all"):
    configured = pins()
    if "nativeArtifactRTCSources" not in configured or configured["nativeArtifactRTCSources"] != configured["rtcSources"]:
        raise ValueError("Native artifacts belong to different RTC source pins; rebuild, review and repin before release")
    result = {}
    for relative, expected in configured["nativeArtifacts"].items():
        if platform != "all" and f"rtc-{platform}/" not in relative:
            continue
        path = root / relative
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"Native artifact missing or linked: {relative}")
        with path.open("rb") as stream:
            actual = digest(stream)
        if actual != expected:
            raise ValueError(f"Native artifact changed; review and update its release pin: {relative}")
        result[relative] = actual
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    archive = commands.add_parser("archive")
    archive.add_argument("archive", type=Path)
    archive.add_argument("root", type=Path)
    archive.add_argument("--prefix", default="")
    rtc = commands.add_parser("rtc")
    rtc.add_argument("deps", type=Path)
    artifacts = commands.add_parser("artifacts")
    artifacts.add_argument("root", type=Path)
    artifacts.add_argument("--platform", choices=("all", "macos", "android"), default="all")
    args = parser.parse_args()
    try:
        if args.command == "archive":
            verify_archive_tree(args.archive, args.root, args.prefix)
        elif args.command == "rtc":
            verify_rtc_sources(args.deps)
        elif args.command == "artifacts":
            verify_native_artifacts(args.root, args.platform)
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        parser.exit(1, str(error) + "\n")


if __name__ == "__main__":
    main()
