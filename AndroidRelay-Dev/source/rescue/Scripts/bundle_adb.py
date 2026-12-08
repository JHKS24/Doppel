#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
from verify_release_inputs import pins, verify_platform_tools
from release_snapshot import bundle_snapshot, copy_regular


def platform_tools():
    explicit = os.environ.get("ANDROID_RELAY_PLATFORM_TOOLS")
    if explicit:
        return Path(explicit).resolve()
    candidates = [Path(os.environ[key]) / "platform-tools" for key in
                  ("ANDROID_HOME", "ANDROID_SDK_ROOT") if os.environ.get(key)]
    adb = shutil.which("adb")
    if adb:
        candidates.append(Path(adb).resolve().parent)
    for candidate in candidates:
        if all((candidate / name).is_file() for name in ("adb", "NOTICE.txt", "source.properties")):
            return candidate
    raise SystemExit("Build requires platform-tools with NOTICE.txt; set ANDROID_RELAY_PLATFORM_TOOLS.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    source = platform_tools()
    for name in ("adb", "NOTICE.txt", "source.properties"):
        if not (source / name).is_file():
            raise SystemExit(f"Missing platform-tools build input: {name}")
    with bundle_snapshot(args.output) as snapshot:
        for name in ("adb", "NOTICE.txt", "source.properties"):
            copy_regular(source / name, snapshot / name, mode=0o755 if name == "adb" else 0o644)
        verify_platform_tools(snapshot)
        version = pins()["platformTools"]["version"]
        linked = subprocess.check_output(["/usr/bin/otool", "-L", str(snapshot / "adb")], text=True, timeout=10)
        for line in linked.splitlines():
            if line.startswith("\t") and not line.strip().startswith(("/usr/lib/", "/System/Library/")):
                raise SystemExit("ADB has an unbundled dynamic library dependency")
        manifest = {
            "source": "https://developer.android.com/tools/releases/platform-tools",
            "version": version,
            "upstreamSHA256": hashlib.sha256((snapshot / "adb").read_bytes()).hexdigest(),
            "noticeSHA256": hashlib.sha256((snapshot / "NOTICE.txt").read_bytes()).hexdigest(),
            "note": "Executable is signed with the containing app during packaging.",
        }
        (snapshot / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Bundled ADB {manifest['version']} with source notices")


if __name__ == "__main__":
    main()
