#!/bin/bash
set -euo pipefail
RELAY_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RELAY_TOUCH_NDK="${RELAY_NDK:-/opt/homebrew/share/android-commandlinetools/ndk/28.1.13356709}"
RELAY_TOUCH_CC="$RELAY_TOUCH_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android29-clang"
RELAY_TOUCH_OUTPUT="$RELAY_ROOT/clients/android/app/build/generated/guard-touch/jniLibs/arm64-v8a"
test -x "$RELAY_TOUCH_CC"
mkdir -p "$RELAY_TOUCH_OUTPUT"
"$RELAY_TOUCH_CC" -shared -fPIC -O2 -Wall -Wextra -Werror -Wl,-z,max-page-size=16384 \
  "$RELAY_ROOT/clients/android/app/src/main/cpp/guard_touch_input.c" \
  -o "$RELAY_TOUCH_OUTPUT/libguard_touch_input.so"
