#!/bin/bash
set -euo pipefail
kit="$(cd "$(dirname "$0")/.." && pwd)"
cache="${ANDROID_RELAY_CLONE_NATIVE_CACHE:-$kit/work/native-cache}"
build="$kit/work/build/clone-engine"
work="$build/native-build"
prefix="$build/native"
sources="$cache/engine/app/deps/work/sources"
: "${MACOSX_DEPLOYMENT_TARGET:?}"
export PATH="$cache/venv/bin:$PATH"
printf '%s  %s\n' \
    fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf "$sources/lu.tar.bz2" \
    cbe212b02faf8c6eed5b6d55ef8a6e363aaab83f15112e960701a9c3df813686 "$sources/dav1d-1.5.3.tar.gz" \
    | shasum -a 256 -c -
inputs="$(shasum -a 256 < "$0") $MACOSX_DEPLOYMENT_TARGET $(xcrun --sdk macosx --show-sdk-version) $(clang --version | shasum -a 256)"
if [[ -f "$prefix/inputs.txt" && "$(< "$prefix/inputs.txt")" == "$inputs" ]]; then
    echo 'Reusing worktree-local libusb and dav1d.'
    exit 0
fi
rm -rf "$work" "$prefix"
mkdir -p "$work/libusb" "$work/dav1d" "$work/libusb-build" "$prefix"
tar xf "$sources/lu.tar.bz2" -C "$work/libusb" --strip-components=1
tar xf "$sources/dav1d-1.5.3.tar.gz" -C "$work/dav1d" --strip-components=1
export ANDROID_RELAY_LOCAL_SIGN_BUILD="$build"
export ANDROID_RELAY_TEST_SIGN_IDENTITY="${ANDROID_RELAY_TEST_SIGN_IDENTITY:--}"
export CC="python3 $kit/tools/local_signed_cc.py"
export CFLAGS="-O2 -Werror=unguarded-availability-new -ffile-prefix-map=$build=. -ffile-prefix-map=$cache=."
export LDFLAGS='-Wl,-no_adhoc_codesign'
cd "$work/libusb-build"
"$work/libusb/configure" --prefix="$prefix" --enable-static --disable-shared ac_cv_func_pipe2=no
make -j4
make install
meson setup "$work/dav1d-build" "$work/dav1d" --prefix="$prefix" --libdir=lib --buildtype=release \
    -Denable_tests=false -Denable_tools=false --default-library=static
meson compile -C "$work/dav1d-build" -j 4
meson install -C "$work/dav1d-build"
printf '%s' "$inputs" > "$prefix/inputs.txt"
