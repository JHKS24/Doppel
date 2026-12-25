# Third-party notices

Doppel's own source is GPL-3.0-or-later; see the root `LICENSE`.
The original C11 video module retains `packages/video/LICENSE` (MIT), copied into both apps.
Third-party headers, attributions and license texts retain their original terms.

- [scrcpy 4.1](https://github.com/Genymobile/scrcpy): Apache-2.0. Source and local changes are in `../screen-engine`. The engine's `LICENSE` and `SOURCE.txt` accompany the apps.
- [SDL 3.4.12](https://github.com/libsdl-org/SDL/tree/release-3.4.12): zlib. The Cocoa mouse-button patch is in `clients/macos/Scripts`; the license accompanies the Mac app.
- [FFmpeg 8.1.2](https://ffmpeg.org/releases/): LGPL configuration. [dav1d 1.5.3](https://code.videolan.org/videolan/dav1d) uses BSD-2-Clause; [libusb 1.0.30](https://github.com/libusb/libusb) uses LGPL-2.1-or-later. Source recipes pin their archive hashes. License texts accompany the statically linked Mac screen engine.
- [Android SDK Platform Tools / ADB](https://developer.android.com/tools/releases/platform-tools): Android SDK terms. The Mac app bundles the verified executable, `NOTICE.txt` and version metadata.
- [ShutterSoundZero transport](https://github.com/hoons1994/ShutterSoundZero/tree/27c27a9f35564491f5317564ae49cf188c2a7b5f): GPL-3.0-or-later. Java SPDX headers and the full license and adaptation notice in Android `assets/on-device-adb` are retained.
- [libadb-android 3.1.1](https://github.com/MuntashirAkon/libadb-android/tree/3.1.1): Apache-2.0 selected from the dual license; additional per-file terms, including the BSD attribution in `AdbConnection.java`, still apply. [spake2-android 2.2.1](https://github.com/MuntashirAkon/spake2-java/tree/2.2.1) is LGPLv3. Android assets include the LGPLv3 text, native component attributions and the SHA512 LGPL-2.1 text.
- [Conscrypt 2.7.0](https://github.com/google/conscrypt) and [Bouncy Castle 1.86](https://www.bouncycastle.org/): Apache-2.0 and bundled third-party terms, and MIT, respectively. Android assets include Conscrypt LICENSE, NOTICE, Netty, Harmony and pinned BoringSSL license texts.
- [OkHttp 4.12.0](https://github.com/square/okhttp) and Okio: Apache-2.0. Kotlin runtime, AndroidX and JetBrains annotations retain their packaged licenses. Resolved versions are locked in `clients/android/app/gradle.lockfile`.
- [Google libwebrtc / GetStream 145.17.0](https://github.com/GetStream/webrtc/tree/eeff9252f32a40d1671974c31c096ce9fa776130): BSD-style WebRTC license and third-party terms. The AAR, XCFramework, `LICENSE`, `PATENTS`, `NOTICE`, Apache-2.0 and `Scripts/google-webrtc-licenses.txt` are hash pinned. The latter includes libyuv, libvpx, Opus, BoringSSL, libaom, dav1d, libjpeg-turbo and the other dependency licenses identified by the pinned DEPS and upstream license generator; both apps carry these texts.
- [libdatachannel v0.24.4](https://github.com/paullouisageneau/libdatachannel/tree/v0.24.4) and libjuice: MPL-2.0. usrsctp and libsrtp use BSD-3-Clause; plog uses MIT. Mbed TLS 3.6.7 uses Apache-2.0 selected from its dual license. `packages/rtc/README.md` records source pins; full license texts accompany both apps.
- [AOSP MMS PDU codec](https://android.googlesource.com/platform/development/+/88f7870b2c652922dc2afb01c076737e8bc50130/samples/ApiDemos/src/com/example/android/mmslib/): Apache-2.0. The 24 source files remain verbatim in `clients/android/third_party/aosp-mms`; their license and attribution are bundled in Android assets.
- [cloudflared 2026.12.0](https://github.com/cloudflare/cloudflared/tree/2026.12.0): Apache-2.0. The Mac app bundles the executable for the optional Cloudflare Tunnel; its license is packaged as `HostServices-Notices/cloudflared-Apache-2.0.txt`.
- The Rust relay in `services/relay` uses axum, hyper, hyper-util, tokio, tower, serde, serde_json, sha2, base64, futures-util, tracing, tracing-subscriber and libc under MIT or Apache-2.0 terms. `services/relay/Cargo.lock` pins them and their dependencies.
- Tailscale is not bundled. Doppel can use a Tailscale app that the user installed separately, through its command line tool.

Keep corresponding native source archives and license files with distributions
that require corresponding source. Fetch recipes record immutable hashes.
