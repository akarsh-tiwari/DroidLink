#!/bin/bash
# fetch_engine.sh — Downloads official Apple Silicon scrcpy + Google SDK Platform-Tools adb,
# verifying pinned SHA-256 checksums and Google's Developer ID signature (EQHXZ8M8AV) before unpacking.

set -euo pipefail
cd "$(dirname "$0")/.."

SCRCPY_VERSION="5.0.1"
SCRCPY_SHA256="33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b"
ADB_VERSION="37.0.3"
ADB_SHA256="df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6"
ADB_SOURCE="${ADB_SOURCE:-google}"
GOOGLE_TEAM="EQHXZ8M8AV"

NAME="scrcpy-macos-aarch64-v${SCRCPY_VERSION}"
SCRCPY_URL="https://github.com/Genymobile/scrcpy/releases/download/v${SCRCPY_VERSION}/${NAME}.tar.gz"
ADB_URL="https://dl.google.com/android/repository/platform-tools_r${ADB_VERSION}-darwin.zip"
DEST="Vendor/engine"

if [ "$ADB_SOURCE" = "google" ]; then
    WANTED="scrcpy ${SCRCPY_VERSION}, adb ${ADB_VERSION}"
elif [ "$ADB_SOURCE" = "scrcpy" ]; then
    WANTED="scrcpy ${SCRCPY_VERSION}, adb from the scrcpy release"
else
    echo "ADB_SOURCE must be \"google\" or \"scrcpy\"." >&2
    exit 1
fi

if [ "$(uname -m)" != "arm64" ]; then
    echo "fetch_engine.sh fetches the Apple Silicon (arm64) release of scrcpy." >&2
    exit 1
fi

if [ -f "$DEST/VERSION" ] && [ "$(cat "$DEST/VERSION")" = "$WANTED" ] \
   && [ -x "$DEST/scrcpy" ] && [ -x "$DEST/adb" ] && [ -f "$DEST/scrcpy-server" ]; then
    echo "    Engine already cached & verified: ${WANTED}"
    exit 0
fi

download_checked() {
    local url="$1" file="$2" expected="$3" actual
    curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 -o "$file" "$url"
    actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    if [ "$actual" != "$expected" ]; then
        echo "SHA-256 mismatch for $url — archive deleted." >&2
        echo "  expected: $expected" >&2
        echo "  got:      $actual" >&2
        rm -f "$file"
        exit 1
    fi
}

mkdir -p Vendor
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "    Downloading scrcpy ${SCRCPY_VERSION} (Apache-2.0) from github.com/Genymobile/scrcpy…"
download_checked "$SCRCPY_URL" "$WORK/${NAME}.tar.gz" "$SCRCPY_SHA256"
tar -xzf "$WORK/${NAME}.tar.gz" -C "$WORK"

if [ "$ADB_SOURCE" = "google" ]; then
    echo "    Downloading adb ${ADB_VERSION} (Apache-2.0) from dl.google.com…"
    download_checked "$ADB_URL" "$WORK/platform-tools.zip" "$ADB_SHA256"
    unzip -q "$WORK/platform-tools.zip" platform-tools/adb platform-tools/NOTICE.txt -d "$WORK"
    ADB="$WORK/platform-tools/adb"
    codesign --verify --strict "$ADB"
    SIGNATURE="$(codesign -dv "$ADB" 2>&1)"
    if ! grep -qx "TeamIdentifier=${GOOGLE_TEAM}" <<< "$SIGNATURE"; then
        echo "Refused: adb binary is not signed by Google (${GOOGLE_TEAM})." >&2
        exit 1
    fi
    ADB_SAYS="$("$ADB" version)"
    if ! grep -q "Version ${ADB_VERSION}-" <<< "$ADB_SAYS"; then
        echo "Refused: adb version mismatch (${ADB_VERSION})." >&2
        exit 1
    fi
    mv -f "$ADB" "$WORK/${NAME}/adb"
    mv -f "$WORK/platform-tools/NOTICE.txt" "$WORK/${NAME}/NOTICE-adb.txt"
fi

rm -rf "$DEST"
mv "$WORK/${NAME}" "$DEST"
echo "$WANTED" > "$DEST/VERSION"
echo "    SHA-256 & Developer ID verified: ${WANTED}"
