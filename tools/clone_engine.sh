#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/clone_environment.sh"
dependency_root="${ANDROID_RELAY_CLONE_NATIVE_CACHE:-$KIT/work/native-cache}"
export PATH="$dependency_root/venv/bin:$PATH"
export LDFLAGS='-framework Security -Wl,-no_adhoc_codesign'
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
[[ -d "$dependency_root/engine/app/deps/work/sources" && -x "$dependency_root/venv/bin/meson" ]] || {
    echo 'The explicit native dependency cache is unavailable.' >&2; exit 1;
}
source_tree="$KIT/source/screen-engine"
build="$KIT/work/build/clone-engine"
native_prefix="$build/native"
resources="$KIT/source/app/clients/macos/Resources/ScreenEngine"
screen_plist="$KIT/source/app/clients/macos/Resources/Screen-Info.plist"
export MACOSX_DEPLOYMENT_TARGET="$(plutil -extract LSMinimumSystemVersion raw "$screen_plist")"
bash "$KIT/tools/clone_sdl.sh"
bash "$KIT/tools/clone_native.sh"
unset PKG_CONFIG_PATH
bash "$KIT/tools/clone_ffmpeg.sh"
export PKG_CONFIG_LIBDIR="$build/sdl/lib/pkgconfig:$build/ffmpeg/lib/pkgconfig:$native_prefix/lib/pkgconfig"
python3 "$KIT/source/app/Scripts/engine_snapshot.py" verify "$source_tree"
python3 "$KIT/source/app/Scripts/verify_screen_server.py" --build-inputs --source "$source_tree"
setup_args=(setup)
[[ ! -f "$build/build.ninja" ]] || setup_args+=(--reconfigure)
export ANDROID_RELAY_LOCAL_SIGN_BUILD="$build"
export ANDROID_RELAY_TEST_SIGN_IDENTITY="${ANDROID_RELAY_TEST_SIGN_IDENTITY:--}"
export CC="python3 $KIT/tools/local_signed_cc.py"
export OBJC="$CC"
meson "${setup_args[@]}" --clearcache "$build" "$source_tree" --buildtype=release \
    -Dcompile_server=false -Dportable=true \
    "-Dc_args=['-DANDROID_RELAY_CLONE', '-Werror=unguarded-availability-new', '-ffile-prefix-map=$KIT=.']" \
    "-Dobjc_args=['-DANDROID_RELAY_CLONE', '-Werror=unguarded-availability-new', '-ffile-prefix-map=$KIT=.']"
meson compile -C "$build" -j 4 scrcpy
mkdir -p "$build/bundle"
for name in Libraries LibraryNotices; do
    [[ ! -e "$build/bundle/$name" ]] || rm -rf "$build/bundle/$name"
done
ANDROID_RELAY_PERSONAL_BUILD=0 python3 "$KIT/source/app/Scripts/bundle_screen_libraries.py" \
    --engine "$build/app/scrcpy" --output "$build/bundle/scrcpy" \
    --manifest "$resources/DEPENDENCIES.json"
python3 "$KIT/tools/check_min_macos.py" --plist "$screen_plist" "$build/bundle" \
    "$build/sdl/lib/libSDL3.a" "$build/ffmpeg/lib" "$native_prefix/lib"
for name in scrcpy-server SOURCE.txt LICENSE SDL-LICENSE.txt; do
    cp "$resources/$name" "$build/bundle/$name"
done
cp "$build/ffmpeg-source/COPYING.LGPLv2.1" "$build/bundle/LibraryNotices/FFmpeg-LGPL-2.1.txt"
cp "$build/native-build/dav1d/COPYING" "$build/bundle/LibraryNotices/dav1d-BSD-2-Clause.txt"
cp "$build/native-build/libusb/COPYING" "$build/bundle/LibraryNotices/libusb-LGPL-2.1.txt"
python3 "$KIT/source/app/Scripts/verify_screen_server.py" --build-inputs --server "$build/bundle/scrcpy-server"
python3 - "$build" "$resources" <<'PY'
import hashlib, json, os, sys
from pathlib import Path
build, resources = map(Path, sys.argv[1:])
manifest = build / 'bundle/DEPENDENCIES.json'
value = json.loads(manifest.read_text())
sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
value['artifacts'] = {name: sha(build / 'bundle' / name) for name in ['scrcpy', 'scrcpy-server']}
value['ffmpeg'] = {'version': '8.1.2',
    'sourceArchiveSHA256': '464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c',
    'hardwareDecoders': ['h264_videotoolbox', 'hevc_videotoolbox'],
    'gatewayDecoder': 'rawvideo',
    'archives': {name: sha(build / 'ffmpeg/lib' / name)
                 for name in ['libavcodec.a', 'libavformat.a', 'libavutil.a', 'libswresample.a']}}
value['sdl'] = {'version': '3.4.12', 'staticArchiveSHA256': sha(build / 'sdl/lib/libSDL3.a'),
    'sourceArchiveSHA256': 'b68381f06a7580e63400b3b6eb547ec57d8c3ebde70f9f40e0aba530ba05da27',
    'mouseButtonsPatchSHA256': sha(resources.parent.parent / 'Scripts/sdl-cocoa-mouse-buttons.patch')}
manifest.write_text(json.dumps(value, indent=2) + '\n')
source = build / 'bundle/SOURCE.txt'
source.write_text('Current Doppel native renderer (clone_engine.sh):\n'
    + 'SDL 3.4.12 source archive SHA-256: ' + value['sdl']['sourceArchiveSHA256'] + '\n'
    + 'SDL mouse button patch SHA-256: ' + value['sdl']['mouseButtonsPatchSHA256'] + '\n'
    + 'Native SHA-256: ' + value['artifacts']['scrcpy'] + '\n'
    + 'Server SHA-256: ' + value['artifacts']['scrcpy-server'] + '\n\n'
    + 'Source and license:\n\n' + source.read_text())
PY
