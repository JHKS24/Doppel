# Doppel 1.0.1 빌드

[English](BUILDING.md)

Apple Silicon Mac, macOS 14 이상, Xcode와 Swift tools 6.2 이상, Python 3,
Git, curl, wget, autoconf, automake, GNU libtool, nasm과 릴레이 서비스용
Rust(cargo)가 필요합니다.
JDK 17과 Android SDK의 `platforms;android-35`, `build-tools;35.0.0`,
`ndk;28.1.13356709`, `cmake;3.22.1`, `platform-tools` 37.0.1을 설치합니다.
동봉된 화면 서버를 다시 빌드할 때는 Android 36을 씁니다.

저장소 최상위에서 Bash로 실행합니다. 설치한 도구 경로를 지정합니다.

```bash
export ANDROID_HOME=/path/to/android-sdk
export JAVA_HOME=/path/to/jdk-17/Contents/Home
export ANDROID_RELAY_JDK17="$JAVA_HOME"
KIT="$PWD/AndroidRelay-Dev"
RES="$KIT/source/rescue"
source "$KIT/tools/clone_environment.sh"
```

## 입력 준비

다운로드와 고정된 외부 소스는 `source/rescue/.deps`에 둡니다.
준비된 입력을 재사용하려면 `DOPPEL_DEPS`에 해당 폴더의 절대 경로를 넣고,
아래 명령 전에 `ln -s "$DOPPEL_DEPS" "$RES/.deps"`를 실행합니다.
생성되는 빌드는 이 체크아웃의 출력 폴더에 둡니다.

```bash
bash "$RES/Scripts/fetch_google_webrtc.sh"
bash "$RES/Scripts/build_rtc_transport.sh" macos --output-dir "$KIT/work/build/rtc-macos"
export ANDROID_RELAY_RTC_LIBRARY_PATH="$KIT/work/build/rtc-macos/combined"
python3 "$RES/Scripts/prepare_webrtc_release.py" --output "$ANDROID_RELAY_WEBRTC_INPUTS"
python3 "$RES/Scripts/prepare_webrtc_release.py" --verify --output "$ANDROID_RELAY_WEBRTC_INPUTS"
```

다운로드 스크립트는 WebRTC 145.17.0 아카이브와 고지의 해시를 확인합니다.
RTC 빌더는 libdatachannel v0.24.4, Mbed TLS 3.6.7과 재귀 소스 고정을
확인한 뒤 컴파일합니다. 준비된 출시 라이브러리를 쓸 때는 다음도 실행합니다.

```bash
python3 "$RES/Scripts/verify_release_inputs.py" rtc "$RES/.deps"
python3 "$RES/Scripts/verify_release_inputs.py" artifacts "$RES"
```

화면 엔진 의존성을 한 번 준비합니다.

```bash
bash "$KIT/tools/fetch_native_inputs.sh"
```

dav1d 1.5.3과 libusb 1.0.30을 빌드하고 SDL 3.4.12와 FFmpeg 8.1.2를
`AndroidRelay-Dev/work/native-cache`에 받습니다. 다운로드 해시를 확인합니다.
준비된 캐시가 있으면 `ANDROID_RELAY_CLONE_NATIVE_CACHE`에 경로를 지정하고
이 명령을 건너뜁니다. 캐시에는 `venv/bin`, `engine/app/deps/work/install/macos-native-static`,
그리고 `engine/app/deps/work/sources`에 SDL과 FFmpeg 아카이브, 풀어 둔
`dav1d-1.5.3`과 `libusb-1.0.30` 폴더가 있어야 합니다.
앱 빌드는 캐시를 읽고, 패치된 SDL과 FFmpeg를 이 체크아웃에서 빌드합니다.

## 앱 빌드

```bash
bash "$KIT/tools/clone_android.sh" :app:assembleCloneDebug -PrelayCloneUseDebugKey=true
bash "$KIT/tools/clone_mac.sh" "$RES/clients/android/app/build/outputs/apk/clone/debug/app-clone-debug.apk"
```

`clone_mac.sh`는 cargo로 릴레이 서비스도 빌드하고 고정된 `cloudflared`
2026.12.0 실행 파일을 넣습니다. cloudflared 압축 파일은
`AndroidRelay-Dev/work/cache`에 한 번 내려받고 SHA-256을 확인합니다. cargo는
처음 한 번 `Cargo.lock`에 고정된 crate를 받으려고 네트워크를 씁니다.

APK는 `clients/android/app/build/outputs/apk/clone/debug`, Mac 앱은
`AndroidRelay-Dev/work/build/clone-package/Doppel.app`에 생깁니다.
Mac 앱은 기본적으로 임시 서명하며 APK, 화면 엔진, 릴레이 서비스, cloudflared,
제품 리소스와 `DoppelNowPlaying.dylib`를 담습니다. 이 라이브러리는 Mac에서 재생
중인 것을 읽으며, 묶을 때 `clients/macos/NowPlaying`의 소스로 짓습니다.
이 명령은 앱을 설치하지 않습니다.

## 린트와 오류 코드

코드는 주석이 아니라 린트 규칙과 오류 코드로 관리합니다. Doppel이 쓴 파일에 남은
주석은 라이선스, 출처, 도구 지시문뿐입니다.

```bash
xcrun swift-format lint --strict --recursive --parallel --configuration .swift-format "$RES/clients/macos"
(cd "$RES/clients/android" && ./gradlew :app:lintCloneDebug -PrelayCloneUseDebugKey=true)
cargo clippy --release --locked --manifest-path "$RES/services/relay/Cargo.toml"
python3 "$RES/Scripts/stage_helper_rules.py" --verify
```

Swift 규칙은 `.swift-format`, Android 예외는 `clients/android/lint.xml`에 있습니다.
두 앱은 실패를 번호로 남깁니다. `docs/helper/codes.json`이 그 번호를 모두 적은 표
하나이며, 뜻과 그 번호를 내는 파일이 함께 있습니다. 마지막 명령은 Android
빌드 뒤에 표와 두 앱에 든 사본을 검사합니다. 표를 고친 뒤에는 `--verify` 없이 실행합니다.

## 출시 서명

기존 Android 출시 키와 `Scripts/release-inputs.json`의 해시에 맞는 RTC
출시 입력을 사용합니다. 위의 출시 입력 검증 명령 두 개를 실행한 뒤,
기존 서명 인증서와 키 경로를 지정합니다.

```bash
export ANDROID_RELAY_RTC_LIBRARY_PATH="$RES/.deps/build/rtc-macos/combined"
export ANDROID_RELAY_SIGN_IDENTITY='Your existing signing identity'
export ANDROID_RELAY_SIGN_TEAM='Your Apple team ID'
export ANDROID_RELAY_CLONE_SIGNING_STORE=/path/to/doppel-clone.p12
```

비밀번호는 환경 변수 `ANDROID_RELAY_CLONE_SIGNING_PASSWORD`로 전달합니다.
키 별칭은 `android-relay-clone`입니다. 네이티브 컴파일러 확인에는
`ANDROID_RELAY_TEST_SIGN_IDENTITY`가 있으면 쓰고, 없으면 임시 서명합니다.

자체 서명한 코드 서명 인증서도 쓸 수 있습니다. `ANDROID_RELAY_SIGN_IDENTITY`에 그 인증서를 넣고
`ANDROID_RELAY_SIGN_TEAM`은 비워 둡니다. 그러면 강화된 런타임과 인증서에서 나온 기본 지정 요구 사항으로
서명하고, 팀 ID 없이도 묶인 라이브러리를 불러오도록 라이브러리 검증을 끕니다. 이런 앱은 처음 열 때
시스템 설정에서 한 번 허용해야 합니다.

```bash
bash "$KIT/tools/clone_android.sh" :app:assembleCloneRelease
bash "$KIT/tools/clone_mac.sh"
codesign --verify --deep --strict "$KIT/work/build/clone-package/Doppel.app"
```

서명된 APK는 `clients/android/app/build/outputs/apk/clone/release`에 생깁니다.
버전은 1.0.1, Mac 빌드는 376, Android versionCode는 296입니다.
업데이트를 배포하기 전에는 사용하지 않은 더 높은 빌드 번호를 지정합니다.
