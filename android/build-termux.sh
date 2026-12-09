#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

./gradlew testDebugUnitTest assembleDebug \
    -Pandroid.aapt2FromMavenOverride=/data/user/0/ai.antigem/files/usr/bin/aapt2 \
    --no-daemon

mkdir -p ../dist
cp app/build/outputs/apk/debug/DroidLink-debug.apk ../dist/DroidLink-v2.0.0-debug.apk
echo "Built DroidLink v2.0.0 debug artifact: ../dist/DroidLink-v2.0.0-debug.apk"
