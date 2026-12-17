# Doppel 1.0.1

[English](README.md)

Doppel은 Android 휴대폰을 Apple Silicon Mac에 연결합니다. 휴대폰 알림,
메시지, 통화, 클립보드 공유, 파일과 화면 제어를 Mac에서 쓸 수 있습니다.

macOS 14 이상과 64비트 ARM(`arm64-v8a`) Android 10 이상이 필요합니다.
휴대폰과 Mac은 같은 네트워크에서 바로 연결됩니다. 밖에서 연결하려면 직접
만든 Cloudflare 터널이나 이미 쓰는 Tailscale 계정을 쓸 수 있습니다. 둘 다
선택 사항이며 [릴레이 README](AndroidRelay-Dev/source/rescue/services/relay/README.md)에
설명이 있습니다.

Mac 앱과 Android APK 빌드 방법은 [BUILDING.ko.md](BUILDING.ko.md)에 있습니다.

- 앱 소스: `AndroidRelay-Dev/source/rescue/clients`
- 릴레이 서비스: `AndroidRelay-Dev/source/rescue/services/relay`
- scrcpy 기반 화면 엔진: `AndroidRelay-Dev/source/screen-engine`
- 빌드와 패키징 스크립트: `AndroidRelay-Dev/tools`

내려받은 입력은 Git에서 제외한 `source/rescue/.deps` 폴더에 둡니다. 빌드
결과는 `AndroidRelay-Dev/work`와 Android 빌드 폴더에 생깁니다.

라이선스는 GPL-3.0-or-later입니다. [LICENSE](LICENSE)와
[제3자 고지](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md)를 참고하세요.
