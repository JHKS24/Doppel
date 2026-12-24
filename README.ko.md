<img src="https://jhks24.github.io/doppel/assets/icon-256.png" width="96" alt="">

# Doppel

[English](README.md)

Mac에서 쓰는 갤럭시. 폰을 들지 않고 Mac에서 폰 앱을 열고, 문자와 알림에 답하고, 사진과 파일을 옮겨요. 전화를 받고, 폰으로 Mac을 조작할 수도 있어요.

<img src="https://jhks24.github.io/doppel/assets/card.jpg" width="840" alt="Mac에서 글을 쓰다가 그 앞에 열린 갤럭시 화면 창에서 문자에 답하는 모습">

[받기](https://jhks24.github.io/doppel/#download), [사용법](https://jhks24.github.io/doppel/guide/), [1.0.1에 들어 있는 것](https://jhks24.github.io/doppel/releases.html)

## 필요한 것

- Mac: macOS 14 이상, Apple Silicon(M1 이후)
- 폰: Android 10 이상. 갤럭시에서 가장 많이 써 봤어요
- 처음 연결할 때 USB 케이블이나 무선 디버깅(Android 11 이상)

## 설치

1. [Doppel-1.0.1.dmg](https://github.com/JHKS24/doppel-releases/releases/download/v1.0.1/Doppel-1.0.1.dmg)를 열고 Doppel을 응용 프로그램 폴더로 옮겨요. 처음 열 때 막히면 시스템 설정 > 개인정보 보호 및 보안에서 **그래도 열기**를 눌러요.
2. Doppel에서 폰을 연결해요. 폰 앱은 Mac이 넣어 줘요. 폰에서 직접 받으려면 [Doppel-1.0.1.apk](https://github.com/JHKS24/doppel-releases/releases/download/v1.0.1/Doppel-1.0.1.apk)를 써요.

나머지는 [사용법](https://jhks24.github.io/doppel/guide/)에 순서대로 있어요.

전화와 Dopp는 베타예요. Dopp가 알림을 읽으려면 macOS 26 이상과 Apple Intelligence가 필요해요.

## 소스와 이용 조건

이 저장소는 Doppel 1.0.1의 소스예요. Mac 앱과 폰 앱을 짓는 법, 코드를 관리하는 린트와 오류 코드는 [BUILDING.ko.md](BUILDING.ko.md)에 있어요.

- 앱: `AndroidRelay-Dev/source/rescue/clients`
- 집 밖에서 연결할 때 쓰는 릴레이: [`AndroidRelay-Dev/source/rescue/services/relay`](AndroidRelay-Dev/source/rescue/services/relay/README.md)
- scrcpy를 바탕으로 한 화면 엔진: `AndroidRelay-Dev/source/screen-engine`
- 빌드 스크립트: `AndroidRelay-Dev/tools`

GPL-3.0-or-later로 공개해요. [LICENSE](LICENSE)와 [제3자 고지](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md)를 봐 주세요. 문제는 [Issues](https://github.com/JHKS24/doppel-releases/issues)에 남겨 주세요.
