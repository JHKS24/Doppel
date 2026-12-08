#!/bin/bash
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export RELAY_CMAKE="$ANDROID_HOME/cmake/3.22.1/bin/cmake"
export RELAY_NDK="$ANDROID_HOME/ndk/28.1.13356709"
export JAVA_HOME="${ANDROID_RELAY_JDK17:-${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}}"
source "$KIT/tools/environment.sh"
export ANDROID_RELAY_IDENTITY=clone
export ANDROID_RELAY_RTC_LIBRARY_PATH="${ANDROID_RELAY_RTC_LIBRARY_PATH:-$KIT/source/rescue/.deps/build/rtc-macos/combined}"
