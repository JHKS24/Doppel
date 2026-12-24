#!/bin/bash
set -euo pipefail
RELAY_VIDEO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RELAY_VIDEO_NDK="${RELAY_NDK:-/opt/homebrew/share/android-commandlinetools/ndk/28.1.13356709}"
RELAY_VIDEO_CC="$RELAY_VIDEO_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android29-clang"
RELAY_VIDEO_OUTPUT="$RELAY_VIDEO_ROOT/clients/android/app/build/generated/independent-video/jniLibs/arm64-v8a"
test -x "$RELAY_VIDEO_CC"
mkdir -p "$RELAY_VIDEO_OUTPUT"
"$RELAY_VIDEO_CC" -shared -fPIC -O2 -std=c11 -Wall -Wextra -Werror -Wconversion -Wshadow \
  -Wl,-z,max-page-size=16384 -I"$RELAY_VIDEO_ROOT/packages/video/include" \
  "$RELAY_VIDEO_ROOT/packages/video/relay_video.c" \
  "$RELAY_VIDEO_ROOT/clients/android/app/src/main/cpp/independent_video_jni.c" \
  -o "$RELAY_VIDEO_OUTPUT/libindependent_video.so"
