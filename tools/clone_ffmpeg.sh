#!/bin/bash
set -euo pipefail
kit="$(cd "$(dirname "$0")/.." && pwd)"
cache="${ANDROID_RELAY_CLONE_NATIVE_CACHE:-$kit/work/native-cache}"
build="$kit/work/build/clone-engine"
source="$build/ffmpeg-source"
prefix="$build/ffmpeg"
native="$build/native"
archive="$cache/engine/app/deps/work/sources/ffmpeg-8.1.2.tar.xz"
export PATH="$cache/venv/bin:$PATH"
printf '%s  %s\n' 464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c "$archive" | shasum -a 256 -c -
if [[ ! -d "$source" ]]; then
    mkdir -p "$source"
    tar xf "$archive" -C "$source" --strip-components=1
fi
mkdir -p "$build/ffmpeg-build"
cd "$build/ffmpeg-build"
export ANDROID_RELAY_LOCAL_SIGN_BUILD="$build"
export ANDROID_RELAY_TEST_SIGN_IDENTITY="${ANDROID_RELAY_TEST_SIGN_IDENTITY:--}"
export TMPDIR="$build"
unset PKG_CONFIG_PATH
export PKG_CONFIG_LIBDIR="$native/lib/pkgconfig"
cache_status=0
python3 "$kit/tools/clone_ffmpeg_cache.py" check "$kit" "$native" || cache_status=$?
if [[ "$cache_status" == 0 ]]; then
    echo 'Reusing verified worktree-local FFmpeg (H.264/HEVC VideoToolbox and I420).'
    exit 0
elif [[ "$cache_status" != 1 ]]; then
    exit "$cache_status"
fi
echo 'Rebuilding worktree-local FFmpeg: inputs or verified cache changed.'
cd "$build"
rm -rf "$build/ffmpeg-build"
mkdir "$build/ffmpeg-build"
cd "$build/ffmpeg-build"
"$source/configure" --prefix="$prefix" --cc="python3 $kit/tools/local_signed_cc.py" \
    --pkg-config-flags=--static --extra-cflags="-O2 -fPIC -Werror=unguarded-availability-new -ffile-prefix-map=$build=. -ffile-prefix-map=$cache=." \
    --extra-ldflags='-Wl,-no_adhoc_codesign' \
    --disable-programs --disable-doc --disable-swscale --disable-avfilter \
    --disable-network --disable-everything --disable-vulkan --disable-vaapi --disable-vdpau \
    --enable-swresample --enable-libdav1d \
    --enable-decoder=h264,hevc,av1,vp8,vp9,libdav1d,rawvideo,pcm_s16le,opus,aac,flac,png \
    --enable-protocol=file --enable-demuxer=image2 --enable-parser=png --enable-zlib \
    --enable-muxer=matroska,mp4,opus,flac,wav --disable-avdevice --enable-static --disable-shared \
    --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox
python3 - "$kit" "$cache" <<'PY'
from pathlib import Path
import sys
path = Path('config.h')
lines = path.read_text().splitlines(keepends=True)
for i, line in enumerate(lines):
    if line.startswith('#define FFMPEG_CONFIGURATION '):
        lines[i] = line.replace(sys.argv[1], 'Doppel').replace(sys.argv[2], '.deps/native-cache')
path.write_text(''.join(lines))
PY
make -j4
make install
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig:$native/lib/pkgconfig"
clang -Wall -Wextra -Werror -Wl,-no_adhoc_codesign \
    "$kit/tools/check_native_hwdecode.c" $(pkg-config --cflags --libs --static libavcodec libavutil) \
    -o "$build/check_native_hwdecode"
codesign --force --sign "$ANDROID_RELAY_TEST_SIGN_IDENTITY" "$build/check_native_hwdecode"
"$build/check_native_hwdecode"
python3 "$kit/tools/clone_ffmpeg_cache.py" record "$kit" "$native"
