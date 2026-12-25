#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys


def digest_files(paths):
    digest = hashlib.sha256()
    for path in sorted(paths):
        digest.update(str(path).encode() + b"\0")
        with path.open("rb") as stream:
            while block := stream.read(1024 * 1024):
                digest.update(block)
        digest.update(b"\0")
    return digest.hexdigest()


def tree_files(root):
    return [p for p in root.rglob("*") if p.is_file()]


def input_digest(kit, native, build):
    files = [kit / "tools" / name for name in (
        "clone_ffmpeg.sh", "clone_ffmpeg_cache.py", "local_signed_cc.py", "check_native_hwdecode.c")]
    files += [kit / "source/screen-engine/app/deps/ffmpeg.sh",
              native / "lib/libdav1d.a", native / "lib/pkgconfig/dav1d.pc"]
    files += tree_files(build / "ffmpeg-source") + tree_files(native / "include/dav1d")
    settings = {name: os.environ.get(name, "") for name in (
        "SDKROOT", "DEVELOPER_DIR", "MACOSX_DEPLOYMENT_TARGET", "CFLAGS", "CPPFLAGS",
        "LDFLAGS", "ARCHFLAGS", "ANDROID_RELAY_TEST_SIGN_IDENTITY")}
    versions = [subprocess.check_output(command, text=True).strip() for command in (
        ["clang", "--version"], ["/usr/bin/clang", "--version"],
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
        ["xcrun", "--sdk", "macosx", "--show-sdk-version"], ["pkg-config", "--version"])]
    value = [digest_files(files), settings, versions, platform.machine()]
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def output_digest(build):
    config = build / "ffmpeg-build"
    prefix = build / "ffmpeg"
    components = (config / "config_components.h").read_text()
    for codec in ("H264", "HEVC"):
        if not re.search(r"^#define CONFIG_" + codec + r"_VIDEOTOOLBOX_HWACCEL 1$", components, re.M):
            raise ValueError("Both VideoToolbox accelerators must be configured")
    if not re.search(r"^#define CONFIG_RAWVIDEO_DECODER 1$", components, re.M):
        raise ValueError("The gateway I420 decoder must be configured")
    files = [config / "config.h", config / "config_components.h", config / "ffbuild/config.mak",
             build / "check_native_hwdecode"]
    for library in ("avcodec", "avformat", "avutil", "swresample"):
        for path in (prefix / "lib" / ("lib" + library + ".a"),
                     prefix / "lib/pkgconfig" / ("lib" + library + ".pc")):
            if not path.is_file() or not path.stat().st_size:
                raise ValueError("Installed FFmpeg library/package is missing")
    if not (prefix / "include/libavutil/frame.h").is_file():
        raise ValueError("Installed FFmpeg headers are missing")
    return digest_files(files + tree_files(prefix))


def main():
    mode, kit, native = sys.argv[1:]
    if mode not in ("check", "record"):
        raise ValueError("Expected check or record")
    kit, native = Path(kit), Path(native)
    build = kit / "work/build/clone-engine"
    receipt = build / "ffmpeg-build/verified-cache.json"
    inputs = input_digest(kit, native, build)
    try:
        value = {"version": 1, "inputs": inputs, "outputs": output_digest(build)}
        if mode == "check":
            return 0 if json.loads(receipt.read_text()) == value else 1
    except (FileNotFoundError, ValueError):
        if mode == "check":
            return 1
        raise
    receipt.write_text(json.dumps(value, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
