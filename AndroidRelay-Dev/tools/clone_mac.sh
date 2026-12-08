#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/clone_environment.sh"
bash "$KIT/tools/clone_engine.sh"
scratch="$KIT/work/build/clone-swift"
for product in AndroidRelay AndroidRelayPhone AndroidRelayLoginItem; do
    swift build --package-path "$KIT/source/rescue/clients/macos" --scratch-path "$scratch" --cache-path "$KIT/work/cache/swiftpm" --config-path "$KIT/work/config/swiftpm" --security-path "$KIT/work/config/swiftpm-security" -c release --disable-get-task-allow-entitlement --jobs 4 --product "$product" \
        -Xswiftc -file-prefix-map -Xswiftc "$KIT/..=." -Xcc "-ffile-prefix-map=$KIT/..=."
done
binaries="$(swift build --package-path "$KIT/source/rescue/clients/macos" --scratch-path "$scratch" --cache-path "$KIT/work/cache/swiftpm" --config-path "$KIT/work/config/swiftpm" --security-path "$KIT/work/config/swiftpm-security" -c release --show-bin-path)"
if [[ -d "$KIT/work/build/clone-package" ]]; then
    rm -rf "$KIT/work/build/clone-package"
fi
python3 "$KIT/tools/package_clone.py" --binaries "$binaries" \
    --apk "${1:-$KIT/source/rescue/clients/android/app/build/outputs/apk/clone/release/app-clone-release.apk}" \
    --engine "$KIT/work/build/clone-engine/bundle"
