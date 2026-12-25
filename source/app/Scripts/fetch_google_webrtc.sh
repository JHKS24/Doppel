#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
sdk_root="$project_root/.deps/google-webrtc-145.17.0"
mkdir -p "$sdk_root"

fetch_verified() {
  local name="$1" expected="$2" asset_url="$3"
  mkdir -p "$(dirname "$sdk_root/$name")"
  if [[ ! -f "$sdk_root/$name" ]]; then
    curl --fail --location --retry 2 --connect-timeout 15 --max-time 300 \
      "$asset_url" --output "$sdk_root/$name.download"
    local actual
    actual="$(shasum -a 256 "$sdk_root/$name.download" | awk '{print $1}')"
    [[ "$actual" == "$expected" ]] || { printf 'Checksum mismatch: %s\n' "$name" >&2; exit 1; }
    mv "$sdk_root/$name.download" "$sdk_root/$name"
  fi
  local actual
  actual="$(shasum -a 256 "$sdk_root/$name" | awk '{print $1}')"
  [[ "$actual" == "$expected" ]] || { printf 'Checksum mismatch: %s\n' "$name" >&2; exit 1; }
  printf '%s %s\n' "$actual" "$name"
}

fetch_verified libwebrtc.aar \
  18c462cd44ece0d4cea249062b726257c91a94bda3e4609120a72d295020c3e8 \
  https://github.com/GetStream/webrtc/releases/download/145.17.0/libwebrtc.aar
fetch_verified WebRTC.xcframework.zip \
  46c44a4eea7173cafbc6d3bae06dc3793eab4649d13530af029570ce30b524d8 \
  https://github.com/GetStream/webrtc/releases/download/145.17.0/WebRTC.xcframework.zip

source_root=https://raw.githubusercontent.com/GetStream/webrtc/eeff9252f32a40d1671974c31c096ce9fa776130
fetch_verified notices/LICENSE \
  ab00a482b6a3902e40211b43c5d0441962ea99b6cc7c25c0f243fa270b78d482 \
  "$source_root/LICENSE"
fetch_verified notices/PATENTS \
  01462e2068d1a04c2274f3389773014c14ed9bc3446b28303543bd3e3c064145 \
  "$source_root/PATENTS"
fetch_verified notices/NOTICE \
  e00ec4edd5966821115deb6c73e0e158524b310250fbda3a50e8d542b2a501c2 \
  "$source_root/NOTICE"
fetch_verified notices/Apache-2.0.txt \
  cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 \
  https://www.apache.org/licenses/LICENSE-2.0.txt

if [[ ! -f "$sdk_root/WebRTC.xcframework/Info.plist" ]]; then
  unzip -q "$sdk_root/WebRTC.xcframework.zip" -d "$sdk_root"
fi
if [[ ! -f "$sdk_root/android/classes.jar" ]]; then
  mkdir -p "$sdk_root/android"
  unzip -q "$sdk_root/libwebrtc.aar" -d "$sdk_root/android"
fi
python3 "$project_root/Scripts/verify_release_inputs.py" archive \
  "$sdk_root/WebRTC.xcframework.zip" "$sdk_root/WebRTC.xcframework" --prefix WebRTC.xcframework/
python3 "$project_root/Scripts/verify_release_inputs.py" archive \
  "$sdk_root/libwebrtc.aar" "$sdk_root/android"
