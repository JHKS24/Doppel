#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

SYSTEM = ("/usr/lib/", "/System/Library/")
LICENSES = {"LGPL-2.1-only", "LGPL-2.1-or-later", "MIT", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib", "Apache-2.0"}
PERSONAL_NOTICE = "personal use, contains GPL components, not for redistribution"


def personal_build():
    value = os.environ.get("ANDROID_RELAY_PERSONAL_BUILD", "0")
    if value not in ("", "0", "1"):
        raise ValueError("ANDROID_RELAY_PERSONAL_BUILD must be 0 or 1")
    return value == "1"


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def tool(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)


def dependencies(path):
    lines = tool("otool", "-L", str(path)).splitlines()[1:]
    result = [line.strip().split(" (compatibility version", 1)[0] for line in lines if line.startswith("\t")]
    ids = tool("otool", "-D", str(path)).splitlines()[1:]
    return [value for value in result if value not in ids]


def rpaths(path):
    lines = tool("otool", "-l", str(path)).splitlines()
    return [lines[i + 2].strip().split("path ", 1)[1].split(" (offset", 1)[0]
            for i, line in enumerate(lines) if line.strip() == "cmd LC_RPATH"]


def resolve(value, owner, executable):
    if value.startswith("@loader_path/"):
        return (owner.parent / value[len("@loader_path/"):]).resolve()
    if value.startswith("@executable_path/"):
        return (executable.parent / value[len("@executable_path/"):]).resolve()
    if value.startswith("@rpath/"):
        for base in rpaths(owner) + rpaths(executable):
            candidate = resolve(base + "/" + value[len("@rpath/"):], owner, executable)
            if candidate.is_file():
                return candidate
        raise ValueError("Unresolved run-path dependency")
    if value.startswith("/"):
        return Path(value).resolve()
    raise ValueError("Unsupported relative dependency")


def reviewed_records(manifest):
    if manifest is None or not manifest.is_file():
        return {}
    value = json.loads(manifest.read_text())
    if value.get("version") != 1:
        raise ValueError("Unsupported dependency manifest")
    if value.get("buildMode") == "personal":
        raise ValueError("Personal dependency inventory is not a distribution review")
    result = {}
    for item in value["libraries"]:
        source = (manifest.parent / item["path"]).resolve()
        if source in result or item["license"] not in LICENSES or sha(source) != item["sha256"]:
            raise ValueError("Unreviewed library or changed library checksum")
        notice = (manifest.parent / item["notice"]).resolve()
        if sha(notice) != item["noticeSHA256"]:
            raise ValueError("Changed license notice")
        if item["license"].startswith("LGPL"):
            archive = (manifest.parent / item["sourceArchive"]).resolve()
            if sha(archive) != item["sourceArchiveSHA256"]:
                raise ValueError("Changed corresponding source archive")
        if source.name.startswith(("libav", "libsw")):
            raw = source.read_bytes()
            if b"--enable-gpl" in raw or b"--enable-nonfree" in raw or b"--enable-version3" in raw:
                raise ValueError("GPL, nonfree or unreviewed version3 FFmpeg build is not permitted")
        result[source] = item
    return result


def personal_record(source):
    keg = next((p for p in source.parents if p.parent.parent.name == "Cellar"
                and (p / "INSTALL_RECEIPT.json").is_file()), None)
    if keg is None:
        raise ValueError("Personal dependency is not in an installed Homebrew keg: " + source.name)
    sbom = keg / "sbom.spdx.json"
    value = json.loads(sbom.read_text())
    matches = [p for p in value["packages"]
               if p.get("name") == keg.parent.name and p.get("versionInfo") == keg.name]
    licenses = {p.get("licenseConcluded") for p in matches}
    if len(licenses) != 1 or not all(isinstance(s, str) and s not in ("", "NONE", "NOASSERTION") for s in licenses):
        raise ValueError("Missing or ambiguous installed package license: " + source.name)
    license_name = licenses.pop()
    version = re.search(r"current version ([0-9.]+)", tool("otool", "-L", str(source)))
    if version is None:
        raise ValueError("Missing dylib version: " + source.name)
    if source.name.startswith(("libav", "libsw")):
        raw = source.read_bytes()
        if b"--enable-gpl" in raw and not re.search(r"\bGPL-", license_name):
            raise ValueError("FFmpeg GPL configuration conflicts with package license")
    return {"path": str(source), "sha256": sha(source), "formula": keg.parent.name,
            "version": keg.name, "binaryVersion": version.group(1), "license": license_name,
            "licenseScope": "Homebrew package", "licenseSource": "installed SPDX SBOM",
            "licenseEvidenceSHA256": sha(sbom)}


def bundle(engine, output, manifest=None, *, personal=False):
    engine = engine.resolve()
    output = output.absolute()
    records = {} if personal else reviewed_records(manifest)
    closure = {}
    links = {}
    pending = [engine]
    while pending:
        current = pending.pop()
        if current in links:
            continue
        links[current] = []
        for value in dependencies(current):
            if value.startswith(SYSTEM):
                continue
            source = resolve(value, current, engine)
            if personal and source not in records:
                records[source] = personal_record(source)
            if source not in records:
                raise ValueError("Non-system dependency lacks a reviewed license/source/checksum record: " + source.name)
            previous = closure.get(source.name)
            if previous is not None and previous != source:
                raise ValueError("Dependency basename collision")
            closure[source.name] = source
            links[current].append((value, source))
            pending.append(source)
    library_dir = output.parent / "Libraries"
    notice_dir = output.parent / "LibraryNotices"
    targets = {engine: output, **{path: library_dir / name for name, path in closure.items()}}
    if (any(src == dest.resolve() or src.is_relative_to(library_dir.resolve()) for src, dest in targets.items())
            or library_dir.is_symlink() or notice_dir.is_symlink()):
        raise ValueError("Bundle into a separate staging directory")
    for directory in (library_dir, notice_dir):
        if directory.exists():
            shutil.rmtree(directory)
        directory.mkdir(parents=True)
    for source, target in targets.items():
        shutil.copy2(source, target)
        if source != engine and sha(target) != records[source]["sha256"]:
            raise ValueError("Dependency changed while packaging: " + source.name)
        target.chmod(0o755)
        for old, dependency in links[source]:
            prefix = "@loader_path/Libraries/" if source == engine else "@loader_path/"
            tool("install_name_tool", "-change", old, prefix + dependency.name, str(target))
        if source != engine:
            tool("install_name_tool", "-id", "@loader_path/" + source.name, str(target))
        for value in set(rpaths(target)):
            tool("install_name_tool", "-delete_rpath", value, str(target))
    output_records = []
    for source in closure.values():
        item = records[source].copy()
        item["inputSHA256"] = item["sha256"]
        item["path"] = "Libraries/" + source.name
        item["sha256"] = sha(library_dir / source.name)
        for key in ("notice", "sourceArchive"):
            if key in item:
                origin = (manifest.parent / item[key]).resolve()
                destination = notice_dir / (sha(origin) + "-" + origin.name)
                shutil.copyfile(origin, destination)
                item[key] = "LibraryNotices/" + destination.name
        output_records.append(item)
    inventory = {"version": 1, "buildMode": "personal" if personal else "distribution", "libraries": output_records}
    source_manifest = manifest or engine.parent / "DEPENDENCIES.json"
    if source_manifest.is_file():
        metadata = json.loads(source_manifest.read_text())
        for key in ("inputTraceServerSHA256", "videoSuspensionServerSHA256"):
            capability_hash = metadata.get(key)
            if capability_hash is not None:
                if not isinstance(capability_hash, str) or not re.fullmatch(r"[0-9a-f]{64}", capability_hash) or sha(source_manifest.parent / "scrcpy-server") != capability_hash:
                    raise ValueError(f"{key} capability does not match the selected input server")
                inventory[key] = capability_hash
    if personal:
        inventory["usage"] = PERSONAL_NOTICE
    (output.parent / "DEPENDENCIES.json").write_text(json.dumps(inventory, indent=2) + "\n")
    verify(output, output.parent)


def verify(engine, root):
    root = root.resolve()
    pending, seen = [engine.resolve()], set()
    while pending:
        current = pending.pop()
        if current in seen:
            continue
        seen.add(current)
        if not current.is_relative_to(root) or not current.is_file():
            raise ValueError("Dependency escapes bundle")
        if rpaths(current):
            raise ValueError("Unexpected run-path search in screen engine")
        ids = tool("otool", "-D", str(current)).splitlines()[1:]
        if ids and ids != ["@loader_path/" + current.name]:
            raise ValueError("External library install name remains")
        for value in dependencies(current):
            if value.startswith(SYSTEM):
                continue
            if not value.startswith("@loader_path/"):
                raise ValueError("External screen dependency remains")
            pending.append(resolve(value, current, engine))
    return seen


def bundle_now_playing(app):
    frameworks = app / "Contents/Frameworks"
    if frameworks.is_symlink():
        raise ValueError("Expected a local Frameworks directory")
    frameworks.mkdir(parents=True, exist_ok=True)
    source = Path(__file__).resolve().parents[1] / "clients/macos/NowPlaying"
    library = frameworks / "DoppelNowPlaying.dylib"
    with tempfile.TemporaryDirectory(dir=frameworks, prefix="playing-") as staging:
        output = Path(staging) / library.name
        subprocess.run(["xcrun", "clang", "-Os", "-fobjc-arc", "-fvisibility=hidden", "-dynamiclib",
                        "-arch", "arm64", "-arch", "x86_64", "-mmacosx-version-min=14.0",
                        "-framework", "AppKit", "-framework", "Foundation", "-framework", "ImageIO",
                        "-framework", "CoreGraphics", "-framework", "CoreMedia", "-framework", "CoreVideo",
                        "-framework", "VideoToolbox", "-Wl,-no_adhoc_codesign", "-install_name", "@rpath/" + library.name,
                        str(source / "DoppelNowPlaying.m"), str(source / "DoppelArtwork.m"), "-o", str(output)], check=True)
        output.replace(library)


def nest(engine_dir, nested):
    source = engine_dir / "scrcpy"
    verify(source, engine_dir)
    target = nested / "Contents/MacOS/scrcpy"
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)
    frameworks = nested / "Contents/Frameworks"
    if frameworks.exists():
        shutil.rmtree(frameworks)
    shutil.copytree(engine_dir / "Libraries", frameworks)
    for value in dependencies(target):
        if value.startswith("@loader_path/Libraries/"):
            tool("install_name_tool", "-change", value, value.replace("@loader_path/Libraries/", "@loader_path/../Frameworks/"), str(target))
    verify(target, nested)
    inventory_path = engine_dir / "DEPENDENCIES.json"
    inventory = json.loads(inventory_path.read_text())
    resources = nested / "Contents/Resources"
    resources.mkdir(parents=True, exist_ok=True)
    capability = {"version": 1}
    for key in ("inputTraceServerSHA256", "videoSuspensionServerSHA256"):
        if key in inventory:
            capability[key] = inventory[key]
    (resources / "DEPENDENCIES.json").write_text(json.dumps(capability, indent=2) + "\n")
    if inventory.get("buildMode") == "personal":
        for item in inventory["libraries"]:
            library = frameworks / Path(item["path"]).name
            item["nestedPath"] = str(library.relative_to(engine_dir))
            item["nestedSHA256"] = sha(library)
        inventory_path.write_text(json.dumps(inventory, indent=2) + "\n")
    if engine_dir.parts[-3:] == ("Contents", "Resources", "ScreenEngine") and nested == engine_dir / "Doppel Screen.app":
        app = engine_dir.parent.parent.parent
        if app.suffix == ".app":
            bundle_now_playing(app)


def check_inventory(engine, nested=None, *, refresh=False):
    root = engine.parent.resolve()
    path = root / "DEPENDENCIES.json"
    inventory = json.loads(path.read_text())
    if inventory.get("buildMode") != "personal":
        if refresh:
            raise ValueError("Hash refresh requires a personal inventory")
        return
    if inventory.get("usage") != PERSONAL_NOTICE:
        raise ValueError("Missing personal usage stamp")
    seen = verify(engine, root) - {engine.resolve()}
    nested_seen = verify(nested / "Contents/MacOS/scrcpy", nested) - {(nested / "Contents/MacOS/scrcpy").resolve()} if nested else set()
    expected, nested_expected = set(), set()
    for item in inventory["libraries"]:
        for location, checksum, entries in (("path", "sha256", expected), ("nestedPath", "nestedSHA256", nested_expected)):
            if location not in item and location == "nestedPath" and nested is None:
                continue
            library = (root / item[location]).resolve()
            if not library.is_relative_to(root) or not library.is_file() or library in entries:
                raise ValueError("Invalid personal library inventory")
            entries.add(library)
            actual = sha(library)
            if refresh:
                item[checksum] = actual
            elif item[checksum] != actual:
                raise ValueError("Packaged library hash mismatch: " + library.name)
    if (seen != expected or nested_seen != nested_expected
            or {p.resolve() for p in (root / "Libraries").iterdir()} != expected
            or (nested and {p.resolve() for p in (nested / "Contents/Frameworks").iterdir()} != nested_expected)):
        raise ValueError("Personal inventory differs from the exact dependency closure")
    if refresh:
        path.write_text(json.dumps(inventory, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--engine", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--nested", type=Path)
    parser.add_argument("--verify", action="store_true")
    parser.add_argument("--refresh-personal-hashes", action="store_true")
    args = parser.parse_args()
    personal = personal_build()
    if args.refresh_personal_hashes:
        if not personal:
            parser.error("Hash refresh requires ANDROID_RELAY_PERSONAL_BUILD=1")
        check_inventory(args.engine, args.nested, refresh=True)
    elif args.verify:
        verify(args.engine, args.engine.parent)
        if args.nested:
            verify(args.nested / "Contents/MacOS/scrcpy", args.nested)
        check_inventory(args.engine, args.nested)
    elif args.output:
        bundle(args.engine, args.output, args.manifest, personal=personal)
        if args.nested:
            nest(args.output.parent, args.nested)
    else:
        parser.error("--output or --verify is required")


if __name__ == "__main__":
    main()
