# Doppel 1.0.0

[English](README.md)

Doppel은 Android 휴대폰을 Apple Silicon Mac에 연결합니다. 휴대폰 알림,
메시지, 통화, 클립보드 공유, 파일과 화면 제어 기능을 제공합니다.

macOS 14 이상과 64비트 ARM(`arm64-v8a`) Android 10 이상이 필요합니다. Mac 앱, Android APK 빌드와
출시 서명 방법은 [BUILDING.ko.md](BUILDING.ko.md)에 있습니다.

앱 소스는 `AndroidRelay-Dev/source/rescue/clients`, 화면 엔진 소스는
`AndroidRelay-Dev/source/screen-engine`, 빌드와 패키징 스크립트는
`AndroidRelay-Dev/tools`에 있습니다. 외부 입력은 Git에서 제외한
`source/rescue/.deps`에 둡니다. 생성 결과는 `AndroidRelay-Dev/work`와
Android 빌드 폴더에 둡니다.

GPL-3.0-or-later. [LICENSE](LICENSE)와
[제3자 고지](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md)를 참고하세요.
