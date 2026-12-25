#!/bin/bash
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ANDROID_RELAY_DEV_ROOT="$KIT"
export ANDROID_RELAY_PERSONAL_BUILD=1
export PYTHONDONTWRITEBYTECODE=1
export GRADLE_USER_HOME="$KIT/work/cache/gradle"
export CLANG_MODULE_CACHE_PATH="$KIT/work/cache/clang-module"
export SWIFTPM_MODULECACHE_OVERRIDE="$KIT/work/cache/swift-module"
export UV_CACHE_DIR="$KIT/work/cache/uv"
export XDG_CACHE_HOME="$KIT/work/cache/xdg"
export TMPDIR="$KIT/work/tmp/"
export ANDROID_RELAY_WEBRTC_INPUTS="$KIT/work/webrtc"
export ANDROID_RELAY_ENGINE_SNAPSHOT="$KIT/source/screen-engine"
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_USER_HOME="$KIT/work/android-user"
if [[ -z "${JAVA_HOME:-}" ]]; then
    if [[ -x /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java ]]; then
        export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
    elif /usr/libexec/java_home -v 17 >/dev/null 2>&1; then
        export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
    fi
fi
mkdir -p "$TMPDIR" "$KIT/work/cache" "$GRADLE_USER_HOME" "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE" "$UV_CACHE_DIR" "$XDG_CACHE_HOME"
