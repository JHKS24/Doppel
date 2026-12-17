#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/clone_environment.sh"
build="$KIT/work/build/clone-relay"
bundle="$build/bundle"
archive="$KIT/work/cache/cloudflared-2026.12.0-darwin-arm64.tgz"
mkdir -p "$bundle"
RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$KIT=/doppel --remap-path-prefix=$HOME=/home" \
    cargo build --release --locked --manifest-path "$KIT/source/rescue/services/relay/Cargo.toml" --target-dir "$build/target"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --output "$archive" https://github.com/cloudflare/cloudflared/releases/download/2026.12.0/cloudflared-darwin-arm64.tgz
fi
printf '%s  %s\n' 898c3fbb9660b56c1badc03e9cb978e9c503c206dc9ce611126da681de726d60 "$archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$bundle" cloudflared
install -m 755 "$build/target/release/android-relay-service" "$bundle/android-relay-service"
