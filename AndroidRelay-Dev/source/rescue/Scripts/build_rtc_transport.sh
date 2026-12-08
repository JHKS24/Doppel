#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
RELAY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_PLATFORM="${1:-macos}"
shift "$(( $# > 0 ? 1 : 0 ))"
RELAY_OUTPUT=""
RELAY_PREPARE_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir)
      [[ $# -ge 2 && -z "$RELAY_OUTPUT" ]] || { echo 'Missing or duplicate output directory.' >&2; exit 2; }
      RELAY_OUTPUT="$2"; shift 2 ;;
    --prepare-only) RELAY_PREPARE_ONLY=1; shift ;;
    *) echo 'Usage: build_rtc_transport.sh macos|android [--output-dir directory] [--prepare-only]' >&2; exit 2 ;;
  esac
done
RELAY_CMAKE="${RELAY_CMAKE:-/opt/homebrew/share/android-commandlinetools/cmake/3.22.1/bin/cmake}"
RELAY_NDK="${RELAY_NDK:-/opt/homebrew/share/android-commandlinetools/ndk/28.1.13356709}"
RELAY_SOURCE="$RELAY_ROOT/.deps/libdatachannel-0.24.4"
RELAY_TLS_SOURCE="$RELAY_ROOT/.deps/mbedtls-3.6.7"
case "$RELAY_PLATFORM" in
  macos) RELAY_BUILD="${RELAY_OUTPUT:-$RELAY_ROOT/.deps/build/rtc-macos-generated}" ;;
  android) RELAY_BUILD="${RELAY_OUTPUT:-$RELAY_ROOT/.deps/build/rtc-android-generated}" ;;
  *) echo 'Use macos or android.' >&2; exit 2 ;;
esac
RELAY_BUILD="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$RELAY_BUILD")"
RELAY_PINNED="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$RELAY_ROOT/.deps/build/rtc-$RELAY_PLATFORM")"
case "$RELAY_BUILD/" in
  "$RELAY_PINNED/"*) echo "$RELAY_PLATFORM RTC builds must not overwrite pinned release inputs." >&2; exit 2 ;;
esac
if [[ ! -d "$RELAY_SOURCE" ]]; then
  git clone --branch v0.24.4 --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/paullouisageneau/libdatachannel.git "$RELAY_SOURCE"
fi
if [[ ! -d "$RELAY_TLS_SOURCE" ]]; then
  git clone --branch mbedtls-3.6.7 --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/Mbed-TLS/mbedtls.git "$RELAY_TLS_SOURCE"
fi
[[ "$(git -C "$RELAY_SOURCE" rev-parse HEAD)" == 8e330edebfe766b44f59be427e0454fd18964d4e ]]
[[ "$(git -C "$RELAY_TLS_SOURCE" rev-parse HEAD)" == 068ff080b369adfac81509f9b57b2afabaf82dc5 ]]
python3 "$RELAY_ROOT/Scripts/verify_release_inputs.py" rtc "$RELAY_ROOT/.deps"
if [[ "$RELAY_PREPARE_ONLY" == 1 ]]; then
  printf 'Prepared verified RTC sources: %s\n' "$RELAY_SOURCE"
  exit 0
fi
[[ -x "$RELAY_CMAKE" ]]
RELAY_PREFIX="$RELAY_BUILD/prefix"
RELAY_MAPS=""
RELAY_DEPS_REAL="$(cd "$RELAY_ROOT/.deps" && pwd -P)"
for RELAY_MAPPING in "$RELAY_ROOT=." "$RELAY_ROOT/.deps=." "$RELAY_DEPS_REAL=." "$RELAY_BUILD=." "$RELAY_NDK=."; do
  RELAY_MAPPING="${RELAY_MAPPING//\\/\\\\}"
  RELAY_MAPPING="${RELAY_MAPPING//\"/\\\"}"
  RELAY_MAPS+=" \"-ffile-prefix-map=${RELAY_MAPPING}\""
done
RELAY_FLAGS=("-DCMAKE_C_FLAGS=$RELAY_MAPS" "-DCMAKE_CXX_FLAGS=$RELAY_MAPS")
case "$RELAY_PLATFORM" in
  macos) RELAY_FLAGS+=(-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0) ;;
  android)
    export SOURCE_DATE_EPOCH=0 LC_ALL=C TZ=UTC
    RELAY_FLAGS+=(-DCMAKE_TOOLCHAIN_FILE="$RELAY_NDK/build/cmake/android.toolchain.cmake" -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-29 -DANDROID_STL=c++_static
      -DCMAKE_C_FLAGS_RELEASE=-O3\ -DNDEBUG -DCMAKE_CXX_FLAGS_RELEASE=-O3\ -DNDEBUG)
    ;;
  *) echo 'Use macos or android.' >&2; exit 2 ;;
esac
"$RELAY_CMAKE" -S "$RELAY_TLS_SOURCE" -B "$RELAY_BUILD/mbedtls" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$RELAY_PREFIX" \
  -DENABLE_TESTING=OFF -DENABLE_PROGRAMS=OFF -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DMBEDTLS_USER_CONFIG_FILE="$RELAY_ROOT/packages/rtc/mbedtls_user_config.h" "${RELAY_FLAGS[@]}"
"$RELAY_CMAKE" --build "$RELAY_BUILD/mbedtls" --parallel 8
"$RELAY_CMAKE" --install "$RELAY_BUILD/mbedtls"
"$RELAY_CMAKE" -S "$RELAY_ROOT/packages/rtc" -B "$RELAY_BUILD/native" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$RELAY_PREFIX" -DRELAY_RTC_SOURCE="$RELAY_SOURCE" \
  -DMbedTLS_INCLUDE_DIR="$RELAY_PREFIX/include" \
  -DMbedTLS_LIBRARY="$RELAY_PREFIX/lib/libmbedtls.a" \
  -DMbedCrypto_LIBRARY="$RELAY_PREFIX/lib/libmbedcrypto.a" \
  -DMbedX509_LIBRARY="$RELAY_PREFIX/lib/libmbedx509.a" "${RELAY_FLAGS[@]}"
"$RELAY_CMAKE" --build "$RELAY_BUILD/native" --parallel 8
mkdir -p "$RELAY_BUILD/notices"
cp "$RELAY_SOURCE/LICENSE" "$RELAY_BUILD/notices/libdatachannel-MPL-2.0.txt"
cp "$RELAY_SOURCE/deps/libjuice/LICENSE" "$RELAY_BUILD/notices/libjuice-MPL-2.0.txt"
cp "$RELAY_SOURCE/deps/usrsctp/LICENSE.md" "$RELAY_BUILD/notices/usrsctp-BSD-3-Clause.txt"
cp "$RELAY_SOURCE/deps/libsrtp/LICENSE" "$RELAY_BUILD/notices/libsrtp-BSD-3-Clause.txt"
cp "$RELAY_SOURCE/deps/plog/LICENSE" "$RELAY_BUILD/notices/plog-MIT.txt"
cp "$RELAY_TLS_SOURCE/LICENSE" "$RELAY_BUILD/notices/mbedtls-Apache-2.0-or-GPL-2.0.txt"
cp "$RELAY_ROOT/packages/rtc/README.md" "$RELAY_BUILD/notices/RTC-SOURCE-AND-BUILD.md"
if [[ "$RELAY_PLATFORM" == macos ]]; then
  mkdir -p "$RELAY_BUILD/combined"
  /usr/bin/libtool -static -o "$RELAY_BUILD/combined/libRelayRTC.a" \
    "$RELAY_BUILD/native/libRelayRTC.a" "$RELAY_BUILD/native/datachannel/libdatachannel.a" \
    "$RELAY_BUILD/native/datachannel/deps/usrsctp/usrsctplib/libusrsctp.a" \
    "$RELAY_BUILD/native/datachannel/deps/libsrtp/libsrtp2.a" \
    "$RELAY_PREFIX/lib/libmbedtls.a" "$RELAY_PREFIX/lib/libmbedcrypto.a" "$RELAY_PREFIX/lib/libmbedx509.a" \
    "$RELAY_BUILD/native/datachannel/deps/libjuice/libjuice.a"
else
  mkdir -p "$RELAY_BUILD/jniLibs/arm64-v8a"
  cp "$RELAY_BUILD/native/libandroid_relay_rtc.so" "$RELAY_BUILD/jniLibs/arm64-v8a/"
  "$RELAY_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-strip" --strip-unneeded \
    "$RELAY_BUILD/jniLibs/arm64-v8a/libandroid_relay_rtc.so"
fi
