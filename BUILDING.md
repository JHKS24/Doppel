# Building Doppel 1.0.1

[한국어](BUILDING.ko.md)

Use Bash on an Apple Silicon Mac with macOS 14+, Xcode and Swift tools 6.2+,
Python 3, Git, curl, wget, autoconf, automake, GNU libtool, nasm and
Rust (cargo) for the relay service.
Install JDK 17 and Android SDK packages `platforms;android-35`,
`build-tools;35.0.0`, `ndk;28.1.13356709`, `cmake;3.22.1` and
`platform-tools` 37.0.1. The bundled screen server uses Android 36 if rebuilt.

Run from the repository root. Set paths to your installed toolchains:

```bash
export ANDROID_HOME=/path/to/android-sdk
export JAVA_HOME=/path/to/jdk-17/Contents/Home
export ANDROID_RELAY_JDK17="$JAVA_HOME"
KIT="$PWD/AndroidRelay-Dev"
RES="$KIT/source/rescue"
source "$KIT/tools/clone_environment.sh"
```

## Inputs

Downloads and pinned source checkouts go into `source/rescue/.deps`.
To reuse prepared inputs, set `DOPPEL_DEPS` to their absolute directory and run
`ln -s "$DOPPEL_DEPS" "$RES/.deps"` before the following commands.
All generated builds below use this checkout's output directories.

```bash
bash "$RES/Scripts/fetch_google_webrtc.sh"
bash "$RES/Scripts/build_rtc_transport.sh" macos --output-dir "$KIT/work/build/rtc-macos"
export ANDROID_RELAY_RTC_LIBRARY_PATH="$KIT/work/build/rtc-macos/combined"
python3 "$RES/Scripts/prepare_webrtc_release.py" --output "$ANDROID_RELAY_WEBRTC_INPUTS"
python3 "$RES/Scripts/prepare_webrtc_release.py" --verify --output "$ANDROID_RELAY_WEBRTC_INPUTS"
```

The fetcher verifies the WebRTC 145.17.0 archives and notices. The RTC builder
verifies libdatachannel v0.24.4, Mbed TLS 3.6.7 and recursive source pins before
compiling. To use approved release libraries from prepared inputs, also run:

```bash
python3 "$RES/Scripts/verify_release_inputs.py" rtc "$RES/.deps"
python3 "$RES/Scripts/verify_release_inputs.py" artifacts "$RES"
```

Prepare native screen dependencies once:

```bash
bash "$KIT/tools/fetch_native_inputs.sh"
```

This builds dav1d 1.5.3 and libusb 1.0.30 and fetches SDL 3.4.12 and FFmpeg
8.1.2 into `AndroidRelay-Dev/work/native-cache`. Every download is hash checked.
Alternatively, set `ANDROID_RELAY_CLONE_NATIVE_CACHE` to a prepared cache
containing `venv/bin`, `engine/app/deps/work/install/macos-native-static`
and, in `engine/app/deps/work/sources`, the SDL and FFmpeg archives and the
unpacked `dav1d-1.5.3` and `libusb-1.0.30` folders, and skip that command.
The app build reads that cache and builds patched SDL and FFmpeg in this checkout.

## Apps

```bash
bash "$KIT/tools/clone_android.sh" :app:assembleCloneDebug -PrelayCloneUseDebugKey=true
bash "$KIT/tools/clone_mac.sh" "$RES/clients/android/app/build/outputs/apk/clone/debug/app-clone-debug.apk"
```

`clone_mac.sh` also builds the relay service with cargo and adds the pinned
`cloudflared` 2026.12.0 executable. It downloads the cloudflared archive into
`AndroidRelay-Dev/work/cache` once and checks its SHA-256. Cargo needs network
access the first time to fetch the crates pinned in `Cargo.lock`.

The APK is under `clients/android/app/build/outputs/apk/clone/debug`.
The Mac app is `AndroidRelay-Dev/work/build/clone-package/Doppel.app`.
The Mac bundle is signed ad hoc by default and contains the APK, the native
screen engine, the relay service, cloudflared, product resources and
`DoppelNowPlaying.dylib`, which reads what the Mac is playing. Packaging compiles
that library from `clients/macos/NowPlaying`. These commands do not install either app.

## Lint and error codes

The code is kept with lint rules and error codes, not comments. The comments left
in Doppel's own files are licences, origins and tool directives.

```bash
xcrun swift-format lint --strict --recursive --parallel --configuration .swift-format "$RES/clients/macos"
(cd "$RES/clients/android" && ./gradlew :app:lintCloneDebug -PrelayCloneUseDebugKey=true)
cargo clippy --release --locked --manifest-path "$RES/services/relay/Cargo.toml"
python3 "$RES/Scripts/stage_helper_rules.py" --verify
```

Swift rules are in `.swift-format`, Android exceptions in `clients/android/lint.xml`.
Both apps record failures as numbers. `docs/helper/codes.json` is the one table of
those codes, with their meaning and the file that emits each one. After
an Android build, the last command checks the table and the copy each app ships.
Run it without `--verify` after changing the table.

## Signed release

Use the existing Android release key and approved RTC input files matching
`Scripts/release-inputs.json`. Run the two release-input verification commands
above, then set the existing signing identities and key paths:

```bash
export ANDROID_RELAY_RTC_LIBRARY_PATH="$RES/.deps/build/rtc-macos/combined"
export ANDROID_RELAY_SIGN_IDENTITY='Your existing signing identity'
export ANDROID_RELAY_SIGN_TEAM='Your Apple team ID'
export ANDROID_RELAY_CLONE_SIGNING_STORE=/path/to/doppel-clone.p12
```

Supply its password as `ANDROID_RELAY_CLONE_SIGNING_PASSWORD` in the environment;
the key alias is `android-relay-clone`. Native compiler probes use
`ANDROID_RELAY_TEST_SIGN_IDENTITY` if set, otherwise ad hoc signing.

A self-signed code signing certificate also works: set `ANDROID_RELAY_SIGN_IDENTITY` to it and leave
`ANDROID_RELAY_SIGN_TEAM` empty. The app is then signed with the hardened runtime and the designated
requirement that codesign derives from the certificate, and library validation is turned off so the
bundled libraries load without a team ID. macOS asks the user to allow such an app once in System Settings.

```bash
bash "$KIT/tools/clone_android.sh" :app:assembleCloneRelease
bash "$KIT/tools/clone_mac.sh"
codesign --verify --deep --strict "$KIT/work/build/clone-package/Doppel.app"
```

The signed APK is under `clients/android/app/build/outputs/apk/clone/release`.
The version is 1.0.1, with Mac build 377 and Android versionCode
297. Use higher, unused build numbers before distributing an update.
