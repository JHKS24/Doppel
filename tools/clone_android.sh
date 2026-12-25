#!/bin/bash
set -euo pipefail
set +x
source "$(dirname "$0")/clone_environment.sh"
cd "$KIT/source/app/clients/android"
exec ./gradlew --no-daemon --max-workers=4 "$@"
