#!/bin/bash
set -euo pipefail
kit="$(cd "$(dirname "$0")/.." && pwd)"
cache="${ANDROID_RELAY_CLONE_NATIVE_CACHE:-$kit/work/native-cache}"
build="$kit/work/build/clone-engine"
source="$build/sdl-source"
archive="$cache/engine/app/deps/work/sources/sdl-3.4.12.tar.gz"
patch="$kit/source/app/clients/macos/Scripts/sdl-cocoa-mouse-buttons.patch"
export PATH="$cache/venv/bin:$PATH"
printf '%s  %s\n' b68381f06a7580e63400b3b6eb547ec57d8c3ebde70f9f40e0aba530ba05da27 "$archive" | shasum -a 256 -c -
if [[ ! -d "$source" ]]; then
    mkdir -p "$source"
    tar xf "$archive" -C "$source" --strip-components=1
fi
if patch -d "$source" -p1 --forward --batch --dry-run < "$patch" >/dev/null 2>&1; then
    patch -d "$source" -p1 --forward --batch < "$patch"
else
    patch -d "$source" -p1 --reverse --batch --dry-run < "$patch"
fi
cmake -S "$source" -B "$build/sdl-build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$build/sdl" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:?}" -DSDL_SHARED=OFF -DSDL_STATIC=ON \
    -DCMAKE_C_FLAGS="-Werror=unguarded-availability-new -ffile-prefix-map=$build=. -ffile-prefix-map=$cache=." \
    -DCMAKE_OBJC_FLAGS="-Werror=unguarded-availability-new -ffile-prefix-map=$build=. -ffile-prefix-map=$cache=." \
    -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
    -DSDL_INSTALL=ON -DCMAKE_INSTALL_MESSAGE=LAZY
cmake --build "$build/sdl-build" --parallel 4
cmake --install "$build/sdl-build"
