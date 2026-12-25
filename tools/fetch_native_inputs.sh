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
for name in _init dav1d.sh libusb.sh; do
    cp "$kit/source/screen-engine/app/deps/$name" "$recipes/$name"
done
bash "$recipes/dav1d.sh" macos native static
bash "$recipes/libusb.sh" macos native static
for row in \
    'ffmpeg-8.1.2.tar.xz 464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c https://ffmpeg.org/releases/ffmpeg-8.1.2.tar.xz' \
    'sdl-3.4.12.tar.gz b68381f06a7580e63400b3b6eb547ec57d8c3ebde70f9f40e0aba530ba05da27 https://github.com/libsdl-org/SDL/archive/refs/tags/release-3.4.12.tar.gz'; do
    read -r name hash url <<< "$row"
    archive="$recipes/work/sources/$name"
    [[ -f "$archive" ]] || curl -fL "$url" -o "$archive"
    printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
done
