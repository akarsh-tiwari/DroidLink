#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

./gradlew testDebugUnitTest assembleRelease \
    -Pandroid.aapt2FromMavenOverride=/data/user/0/ai.antigem/files/usr/bin/aapt2 \
    --no-daemon

mkdir -p ../dist
cp app/build/outputs/apk/release/Mac-connect-release.apk ../dist/Mac-connect.apk
echo "Built R8-obfuscated release artifact: ../dist/Mac-connect.apk"
