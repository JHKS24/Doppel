# Doppel 1.0.0

[한국어](README.ko.md)

Doppel connects an Android phone to an Apple Silicon Mac. It provides phone
notifications, messages, calls, clipboard sharing, files and screen control.

Requires macOS 14 or later and Android 10 or later on 64-bit ARM (`arm64-v8a`). See [BUILDING.md](BUILDING.md)
to build the Mac app and Android APK, and to sign a release.

The application source is in `AndroidRelay-Dev/source/rescue/clients`.
Native screen sources are in `AndroidRelay-Dev/source/screen-engine`.
Build and packaging scripts are in `AndroidRelay-Dev/tools`.
Downloaded inputs use the ignored `.deps` directory under `source/rescue`;
generated output uses `AndroidRelay-Dev/work` and the Android build directory.

GPL-3.0-or-later. See [LICENSE](LICENSE) and
[third-party notices](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md).
