#!/bin/bash
set -euo pipefail
kit="$(cd "$(dirname "$0")/.." && pwd)"
cache="${ANDROID_RELAY_CLONE_NATIVE_CACHE:-$kit/work/native-cache}"
recipes="$cache/engine/app/deps"
mkdir -p "$recipes/work/sources"
if [[ ! -x "$cache/venv/bin/meson" ]]; then
    python3 -m venv "$cache/venv"
    "$cache/venv/bin/python" -m pip install meson==1.12.1 ninja==1.13.2 cmake==4.4.4 pkgconf==3.0.7.post0
fi
export PATH="$cache/venv/bin:$PATH"
for row in \
    'dav1d-1.5.3.tar.gz cbe212b02faf8c6eed5b6d55ef8a6e363aaab83f15112e960701a9c3df813686 https://code.videolan.org/videolan/dav1d/-/archive/1.5.3/dav1d-1.5.3.tar.gz' \
    'lu.tar.bz2 fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2' \
    'ffmpeg-8.1.2.tar.xz 464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c https://ffmpeg.org/releases/ffmpeg-8.1.2.tar.xz' \
    'sdl-3.4.12.tar.gz b68381f06a7580e63400b3b6eb547ec57d8c3ebde70f9f40e0aba530ba05da27 https://github.com/libsdl-org/SDL/archive/refs/tags/release-3.4.12.tar.gz'; do
    read -r name hash url <<< "$row"
    archive="$recipes/work/sources/$name"
    [[ -f "$archive" ]] || curl -fL "$url" -o "$archive"
    printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
done
