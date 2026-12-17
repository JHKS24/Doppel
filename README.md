# Doppel 1.0.1

[한국어](README.ko.md)

Doppel connects an Android phone to an Apple Silicon Mac. It brings phone
notifications, messages, calls, clipboard sharing, files and screen control to
the Mac.

It needs macOS 14 or later, and Android 10 or later on 64-bit ARM
(`arm64-v8a`). The phone and Mac connect directly on the same network. To
connect from elsewhere, you can set up your own Cloudflare Tunnel or use a
Tailscale account you already have. Both are optional and described in
[the relay README](AndroidRelay-Dev/source/rescue/services/relay/README.md).

See [BUILDING.md](BUILDING.md) to build the Mac app and the Android APK.

- App sources: `AndroidRelay-Dev/source/rescue/clients`
- Relay service: `AndroidRelay-Dev/source/rescue/services/relay`
- Screen engine, based on scrcpy: `AndroidRelay-Dev/source/screen-engine`
- Build and packaging scripts: `AndroidRelay-Dev/tools`

Downloaded inputs go in the ignored `source/rescue/.deps` folder. Build output
goes in `AndroidRelay-Dev/work` and the Android build folder.

Licensed under GPL-3.0-or-later. See [LICENSE](LICENSE) and the
[third-party notices](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md).
