#!/usr/bin/env bash
#
# This script generates the scrcpy binary "manually" (without gradle).
#
# Adapt Android platform and build tools versions (via ANDROID_PLATFORM and
# ANDROID_BUILD_TOOLS environment variables).
#
# Then execute:
#
#     BUILD_DIR=my_build_dir ./build_without_gradle.sh

set -e

SCRCPY_DEBUG=false
SCRCPY_VERSION_NAME=4.1

PLATFORM=${ANDROID_PLATFORM:-36}
BUILD_TOOLS=${ANDROID_BUILD_TOOLS:-36.0.0}
PLATFORM_TOOLS="$ANDROID_HOME/platforms/android-$PLATFORM"
BUILD_TOOLS_DIR="$ANDROID_HOME/build-tools/$BUILD_TOOLS"

BUILD_DIR="${BUILD_DIR:-build_manual}"
mkdir -p -- "$BUILD_DIR"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd -P)"
[[ "$BUILD_DIR" != / ]] || { echo "Refusing root build directory" >&2; exit 1; }
CLASSES_DIR="$BUILD_DIR/classes"
GEN_DIR="$BUILD_DIR/gen"
SERVER_DIR=$(cd "$(dirname "$0")" && pwd)
SERVER_BINARY=scrcpy-server
ANDROID_JAR="$PLATFORM_TOOLS/android.jar"
ANDROID_AIDL="$PLATFORM_TOOLS/framework.aidl"
LAMBDA_JAR="$BUILD_TOOLS_DIR/core-lambda-stubs.jar"

echo "Platform: android-$PLATFORM"
echo "Build-tools: $BUILD_TOOLS"
echo "Build dir: $BUILD_DIR"

clean_generated() {
    # Only exact, direct children owned by this builder. No traversal, trailing
    # slash or arbitrary caller path; rm removes a symlink itself, not its target.
    [[ -n "$BUILD_DIR" && "$BUILD_DIR" != / && "$BUILD_DIR" = /* ]] || return 1
    case "$1" in
        "$BUILD_DIR/classes"|"$BUILD_DIR/gen"|"$BUILD_DIR/tests"|"$BUILD_DIR/classes.jar"|"$BUILD_DIR/classes.zip"|"$BUILD_DIR/scrcpy-server"|"$BUILD_DIR/classes.dex") ;;
        *) echo "Refusing cleanup outside owned build outputs" >&2; return 1 ;;
    esac
    if [[ -e "$1" || -L "$1" ]]; then rm -r -- "$1"; fi
}

for stale in "$CLASSES_DIR" "$GEN_DIR" "$BUILD_DIR/classes.jar" "$BUILD_DIR/classes.zip" "$BUILD_DIR/$SERVER_BINARY" "$BUILD_DIR/classes.dex"; do
    clean_generated "$stale"
done
mkdir -p "$CLASSES_DIR"
mkdir -p "$GEN_DIR/com/genymobile/scrcpy"

<< EOF cat > "$GEN_DIR/com/genymobile/scrcpy/BuildConfig.java"
package com.genymobile.scrcpy;

public final class BuildConfig {
  public static final boolean DEBUG = $SCRCPY_DEBUG;
  public static final String VERSION_NAME = "$SCRCPY_VERSION_NAME";
}
EOF

echo "Generating java from aidl..."
cd "$SERVER_DIR/src/main/aidl"
"$BUILD_TOOLS_DIR/aidl" -o"$GEN_DIR" -I. \
    android/content/IOnPrimaryClipChangedListener.aidl
"$BUILD_TOOLS_DIR/aidl" -o"$GEN_DIR" -I. -p "$ANDROID_AIDL" \
    android/view/IDisplayWindowListener.aidl

# Fake sources to expose hidden Android types to the project
FAKE_SRC=( \
    android/content/*java \
)

SRC=( \
    com/genymobile/scrcpy/*.java \
    com/genymobile/scrcpy/audio/*.java \
    com/genymobile/scrcpy/control/*.java \
    com/genymobile/scrcpy/device/*.java \
    com/genymobile/scrcpy/display/*.java \
    com/genymobile/scrcpy/model/*.java \
    com/genymobile/scrcpy/opengl/*.java \
    com/genymobile/scrcpy/util/*.java \
    com/genymobile/scrcpy/video/*.java \
    com/genymobile/scrcpy/wrappers/*.java \
)

echo "Compiling java sources..."
cd ../java
javac -encoding UTF-8 -bootclasspath "$ANDROID_JAR" \
    -cp "$LAMBDA_JAR:$GEN_DIR" \
    -d "$CLASSES_DIR" \
    -source 1.8 -target 1.8 \
    ${FAKE_SRC[@]} \
    ${SRC[@]}

# javac also generates anonymous, nested and AIDL proxy classes. Dex the full
# class tree, not just the top-level names derived from source filenames.
jar cf "$BUILD_DIR/classes.jar" -C "$CLASSES_DIR" .

echo "Dexing..."
cd "$CLASSES_DIR"

if [[ "${PLATFORM%%.*}" -lt 31 ]]
then
    # use dx
    "$BUILD_TOOLS_DIR/dx" --dex --output "$BUILD_DIR/classes.dex" \
        "$BUILD_DIR/classes.jar"

    echo "Archiving..."
    cd "$BUILD_DIR"
    jar cvf "$SERVER_BINARY" classes.dex
    clean_generated "$BUILD_DIR/classes.dex"
else
    # use d8
    "$BUILD_TOOLS_DIR/d8" --classpath "$ANDROID_JAR" \
        --output "$BUILD_DIR/classes.zip" \
        "$BUILD_DIR/classes.jar"

    cd "$BUILD_DIR"
    mv classes.zip "$SERVER_BINARY"
fi

for generated in "$GEN_DIR" "$CLASSES_DIR" "$BUILD_DIR/classes.jar"; do
    clean_generated "$generated"
done

echo "Server generated in $BUILD_DIR/$SERVER_BINARY"
