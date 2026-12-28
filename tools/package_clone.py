#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys

KIT = Path(__file__).resolve().parent.parent
ROOT = KIT / "source/app"
MAC = ROOT / "clients/macos"
NOW_PLAYING = "Contents/Frameworks/DoppelNowPlaying.dylib"
IDENTITY = os.environ.get("ANDROID_RELAY_SIGN_IDENTITY", "-")
TEAM = os.environ.get("ANDROID_RELAY_SIGN_TEAM", "")


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def signing_entitlements(values):
    allowed = {"com.apple.security.device.audio-input", "com.apple.security.automation.apple-events"}
    if set(values) - allowed:
        raise ValueError("Unreviewed clone entitlement: stop and check whether a provisioning profile is required.")
    return dict(values)


def sign_code(path, entitlements):
    arguments = ["codesign", "--force", "--sign", IDENTITY,
        "--timestamp=none", "--options", "runtime" if IDENTITY != "-" else "0", "--entitlements", entitlements]
    if path.suffix == ".app":
        identifier = plistlib.loads((path / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
        if not identifier.endswith(".clone"):
            raise ValueError("Refusing to sign a non-clone app.")
        requirement = ('=designated => identifier ' + json.dumps(identifier)
            + ' and anchor apple generic and certificate leaf[subject.OU] = ' + json.dumps(TEAM))
        if IDENTITY != "-" and TEAM:
            arguments += ["--requirements", requirement]
    run(*arguments, path)


def copy(source, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if source.is_dir():
        shutil.copytree(source, dest, symlinks=True)
    else:
        shutil.copy2(source, dest)


def package(binaries: Path, apk: Path, engine_source: Path, relay_source: Path):
    entitlements = signing_entitlements(plistlib.loads((MAC / "Resources/Entitlements/AudioInput.plist").read_bytes()))
    if IDENTITY != "-" and not TEAM:
        entitlements["com.apple.security.cs.disable-library-validation"] = True
    app = KIT / "work/build/clone-package/Doppel.app"
    if app.exists():
        raise ValueError("Doppel package already exists; remove the previous build output before packaging again.")
    sdk = Path(os.environ["ANDROID_HOME"])
    tools = sorted((sdk / "build-tools").glob("*/aapt2"))[-1].parent
    run(tools / "apksigner", "verify", apk, stdout=subprocess.DEVNULL)
    badging = run(tools / "aapt2", "dump", "badging", apk, capture_output=True, text=True).stdout
    match = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not match or match[1] != "local.androidrelay.companion.clone":
        raise ValueError("Only a clone APK may enter the clone Mac bundle.")
    revision = run("git", "-C", KIT, "rev-parse", "HEAD", capture_output=True, text=True).stdout.strip()
    dirty = bool(run("git", "-C", KIT, "status", "--porcelain", capture_output=True, text=True).stdout.strip())
    phone = app / "Contents/Helpers/전화.app"
    login = app / "Contents/Library/LoginItems/Doppel Background Sync.app"
    screen = app / "Contents/Resources/ScreenEngine/Doppel Screen.app"
    for bundle, executable, plist, name in [
        (app, "AndroidRelay", "Info.plist", "Doppel"),
        (phone, "AndroidRelayPhone", "Phone-Info.plist", "Doppel Phone"),
        (login, "AndroidRelayLoginItem", "LoginItem-Info.plist", "Doppel Background Sync"),
        (screen, "scrcpy", "Screen-Info.plist", "Doppel Screen"),
    ]:
        source = engine_source / "scrcpy" if executable == "scrcpy" else binaries / executable
        copy(source, bundle / "Contents/MacOS" / executable)
        copy(MAC / "Resources/AppIcon.icns", bundle / "Contents/Resources/AppIcon.icns")
        info = plistlib.loads((MAC / "Resources" / plist).read_bytes())
        info.update(CFBundleIdentifier=info["CFBundleIdentifier"] + ".clone", CFBundleName=name,
            CFBundleDisplayName=name, AndroidRelayIdentity="clone", AndroidRelaySourceRevision=revision,
            AndroidRelaySourceDirty=dirty, AndroidRelayPersonalBuild=True)
        if "NSBonjourServices" in info:
            info["NSBonjourServices"] = ["_arclone._tcp", "_adb-tls-connect._tcp", "_adb-tls-pairing._tcp"]
        if "CFBundleURLTypes" in info:
            info["CFBundleURLTypes"] = [{"CFBundleTypeRole": "Viewer", "CFBundleURLName": name,
                "CFBundleURLSchemes": ["androidrelay-clone-phone" if bundle == phone else "androidrelay-clone"]}]
        (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    framework = Path(os.environ["ANDROID_RELAY_WEBRTC_INPUTS"]) / "framework/WebRTC.xcframework/macos-arm64_x86_64/WebRTC.framework"
    copy(framework, app / "Contents/Frameworks/WebRTC.framework")
    copy(Path(os.environ["ANDROID_RELAY_WEBRTC_INPUTS"]) / "notices", app / "Contents/Resources/GoogleWebRTC-Notices")
    rtc_sources = ROOT / ".deps/libdatachannel-0.24.4"
    notices = {"libdatachannel-MPL-2.0.txt": rtc_sources / "LICENSE",
        "libjuice-MPL-2.0.txt": rtc_sources / "deps/libjuice/LICENSE",
        "usrsctp-BSD-3-Clause.txt": rtc_sources / "deps/usrsctp/LICENSE.md",
        "libsrtp-BSD-3-Clause.txt": rtc_sources / "deps/libsrtp/LICENSE",
        "plog-MIT.txt": rtc_sources / "deps/plog/LICENSE",
        "mbedtls-Apache-2.0-or-GPL-2.0.txt": ROOT / ".deps/mbedtls-3.6.7/LICENSE",
        "RTC-SOURCE-AND-BUILD.md": ROOT / "packages/rtc/README.md"}
    for name, source in notices.items():
        copy(source, app / "Contents/Resources/RTC-Notices" / name)
    for name in ("android-relay-service", "cloudflared"):
        copy(relay_source / name, app / "Contents/Resources/HostServices" / name)
    copy(MAC / "Resources/cloudflared-LICENSE.txt", app / "Contents/Resources/HostServices-Notices/cloudflared-Apache-2.0.txt")
    for bundle in (app, phone):
        for language in ("ko", "en"):
            copy(MAC / "Sources/AndroidRelayCore/Resources" / (language + ".lproj"), bundle / "Contents/Resources" / (language + ".lproj"))
        resource = binaries / "AndroidRelay_AndroidRelayCore.bundle"
        copy(resource, bundle / "Contents/Resources" / resource.name)
    for name in ("GoogleWebRTC-SOURCE.txt", "ScrcpyIcons"):
        copy(MAC / "Resources" / name, app / "Contents/Resources" / name)
    copy(KIT / "LICENSE", app / "Contents/Resources/Doppel-LICENSE.txt")
    copy(ROOT / "THIRD_PARTY_NOTICES.md", app / "Contents/Resources/THIRD_PARTY_NOTICES.md")
    copy(ROOT / "packages/video/LICENSE", app / "Contents/Resources/RelayVideo-MIT.txt")
    engine = app / "Contents/Resources/ScreenEngine"
    for source in engine_source.iterdir():
        copy(source, engine / source.name)
    copy(engine_source / "scrcpy-server", screen / "Contents/Resources/scrcpy-server")
    copy(ROOT / "Scripts/screen-server-inputs.json", engine / "ScreenServerInputs.json")
    sys.path.insert(0, str(ROOT / "Scripts"))
    from bundle_screen_libraries import nest
    nest(engine, screen)
    playing = app / NOW_PLAYING
    if not playing.is_file() or playing.is_symlink():
        raise ValueError("Missing bundled Now Playing library.")
    run("python3", ROOT / "Scripts/bundle_adb.py", "--output", app / "Contents/Resources/PlatformTools")
    companion = app / "Contents/Resources/Companion"
    copy(apk, companion / "DoppelCompanion.apk")
    manifest = dict(format="android-relay-companion-update-v1", packageName=match[1], versionCode=int(match[2]),
        versionName=match[3], sha256=hashlib.sha256(apk.read_bytes()).hexdigest(), byteCount=apk.stat().st_size,
        edition="personal", apkFileName="DoppelCompanion.apk")
    (companion / "companion-update.json").write_text(json.dumps(manifest, indent=2) + "\n")
    run("install_name_tool", "-add_rpath", "@executable_path/../Frameworks", app / "Contents/MacOS/AndroidRelay")
    run("install_name_tool", "-add_rpath", "@executable_path/../../../../Frameworks", phone / "Contents/MacOS/AndroidRelayPhone")
    ent = app.parent / "clone-entitlements.plist"
    ent.write_bytes(plistlib.dumps(entitlements))
    sign_code(playing, MAC / "Resources/Entitlements/Default.plist")
    paths = sorted(app.rglob("*"), key=lambda p: len(p.parts), reverse=True)
    for path in paths:
        if path.is_symlink() or path == playing:
            continue
        macho = False
        if path.is_file():
            with path.open("rb") as stream:
                macho = stream.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")
        if macho or (path.is_dir() and path.suffix in (".app", ".framework", ".bundle")):
            sign_code(path, ent)
    sign_code(app, ent)
    run("python3", ROOT / "Scripts/bundle_screen_libraries.py", "--engine", engine / "scrcpy", "--nested", screen, "--verify")
    for bundle in (screen, app):
        sign_code(bundle, ent)
    run("codesign", "--verify", "--strict", playing)
    run("codesign", "--verify", "--deep", "--strict", app)
    run("python3", KIT / "tools/check_min_macos.py", "--plist", app / "Contents/Info.plist", "--skip", "cloudflared", app)
    env = dict(os.environ)
    actual = json.loads(run(app / "Contents/MacOS/AndroidRelay", "--installation-identity", env=env,
        capture_output=True, text=True).stdout)
    if actual["bundleIdentifier"] != "local.androidrelay.app.clone" or actual["adbPort"] != "5037":
        raise ValueError("The compiled executable does not have the clone identity.")
    print(app)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binaries", required=True, type=Path)
    parser.add_argument("--apk", required=True, type=Path)
    parser.add_argument("--engine", required=True, type=Path)
    parser.add_argument("--relay", required=True, type=Path)
    args = parser.parse_args()
    package(args.binaries, args.apk, args.engine, args.relay)
