#!/bin/bash
# build.sh — Builds DroidLink.app + embedded DroidLinkShareExtension.appex for Apple Silicon macOS.
# Usage:
#   ./build.sh                 # Builds, bundles scrcpy+adb, signs ad-hoc, installs to /Applications
#   INSTALL=0 ./build.sh       # Builds & signs into build/DroidLink.app without installing
#   ENGINE=homebrew ./build.sh # Uses Homebrew scrcpy + adb instead of bundling inside .app

set -euo pipefail
cd "$(dirname "$0")"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    ACTIVE_DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
    if [[ "$ACTIVE_DEV_DIR" == "/Library/Developer/CommandLineTools"* ]]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
        echo "ℹ️  Using Xcode toolchain ($DEVELOPER_DIR) for SwiftUI macros."
    fi
elif [ -z "${SDKROOT:-}" ]; then
    ACTIVE_DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
    DEFAULT_SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    RESOLVED_SDK="$(cd -P "$DEFAULT_SDK" 2>/dev/null && pwd || echo "$DEFAULT_SDK")"
    if [[ "$ACTIVE_DEV_DIR" == "/Library/Developer/CommandLineTools"* ]] \
        && [[ "$(basename "$RESOLVED_SDK")" == MacOSX27* ]] \
        && [ ! -e "$ACTIVE_DEV_DIR/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ] \
        && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk" ]; then
        export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
        echo "ℹ️  Using MacOSX26.sdk ($SDKROOT) because CommandLineTools lacks SwiftUIMacros."
    fi
fi

APP_NAME="DroidLink"
EXECUTABLE="DroidLink"
EXT_NAME="DroidLinkShareExtension"
FP_EXT_NAME="DroidLinkFileProvider"
CAM_EXT_NAME="DroidLinkCameraExtension"
CAM_EXT_BUNDLE_ID="com.droidlink.macos.camera-extension"
AUDIO_DRIVER_NAME="DroidLinkAudio"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
APPEX="$APP/Contents/PlugIns/$EXT_NAME.appex"
FP_APPEX="$APP/Contents/PlugIns/$FP_EXT_NAME.appex"
SYSX="$APP/Contents/Library/SystemExtensions/$CAM_EXT_BUNDLE_ID.systemextension"
AUDIO_DRV="$APP/Contents/Library/Audio/$AUDIO_DRIVER_NAME.driver"
ENGINE="${ENGINE:-bundled}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
INSTALL="${INSTALL:-1}"

EXTRA_SWIFT_FLAGS=()
ACTIVE_DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
if [[ "$ACTIVE_DEV_DIR" == "/Library/Developer/CommandLineTools"* ]]; then
    echo "ℹ️  CommandLineTools detected (no Xcode) — building Quick Notes with JSON persistence fallback."
    EXTRA_SWIFT_FLAGS+=(-Xswiftc -DDROIDLINK_NO_SWIFTDATA)
fi

echo "==> 1/6 Compiling DroidLink v3.1.0 host application (swift build -c release)…"
swift build -c release ${EXTRA_SWIFT_FLAGS[@]+"${EXTRA_SWIFT_FLAGS[@]}"}
BIN_PATH="$(swift build -c release ${EXTRA_SWIFT_FLAGS[@]+"${EXTRA_SWIFT_FLAGS[@]}"} --show-bin-path)/$EXECUTABLE"

echo "==> 2/6 Assembling $APP_NAME.app bundle, Share Extension, Finder FileProvider, Camera System Extension & Virtual Mic HAL Driver…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS" "$FP_APPEX/Contents/MacOS" "$SYSX/Contents/MacOS" "$AUDIO_DRV/Contents/MacOS"
cp "$BIN_PATH" "$APP/Contents/MacOS/$EXECUTABLE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/THIRD-PARTY-NOTICES.txt "$APP/Contents/Resources/"
if [[ -f "../web-companion/index.html" ]]; then
    mkdir -p "$APP/Contents/Resources/web-companion"
    cp "../web-companion/index.html" "$APP/Contents/Resources/web-companion/index.html"
fi

echo "    Compiling native Finder Share Extension ($EXT_NAME.appex)…"
SDK_PATH="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
ARCH="$(uname -m)"
swiftc -O \
    -sdk "$SDK_PATH" \
    -target "${ARCH}-apple-macos14.0" \
    -application-extension \
    -Xlinker -e -Xlinker _NSExtensionMain \
    Sources/DroidLinkShareExtension/ShareViewController.swift \
    Sources/DroidLink/ShareExtensionIPC.swift \
    -o "$APPEX/Contents/MacOS/$EXT_NAME"
cp Resources/ShareExtension-Info.plist "$APPEX/Contents/Info.plist"

echo "    Compiling native Finder FileProvider Extension ($FP_EXT_NAME.appex)…"
swiftc -O \
    -sdk "$SDK_PATH" \
    -target "${ARCH}-apple-macos14.0" \
    -application-extension \
    -framework FileProvider \
    -framework UniformTypeIdentifiers \
    -framework Foundation \
    -Xlinker -e -Xlinker _NSExtensionMain \
    Sources/DroidLinkFileProvider/DroidLinkFileProviderExtension.swift \
    -o "$FP_APPEX/Contents/MacOS/$FP_EXT_NAME"
cp Resources/DroidLinkFileProvider-Info.plist "$FP_APPEX/Contents/Info.plist"

echo "    Compiling CoreMediaIO Virtual Camera System Extension ($CAM_EXT_BUNDLE_ID.systemextension)…"
swiftc -O \
    -sdk "$SDK_PATH" \
    -target "${ARCH}-apple-macos14.0" \
    -framework CoreMediaIO \
    -framework CoreMedia \
    -framework CoreVideo \
    -framework Foundation \
    Sources/DroidLinkCameraExtension/SharedFrameIPC.swift \
    Sources/DroidLinkCameraExtension/DroidLinkCameraProvider.swift \
    Sources/DroidLinkCameraExtension/main.swift \
    -o "$SYSX/Contents/MacOS/$CAM_EXT_NAME"
cp Resources/DroidLinkCameraExtension-Info.plist "$SYSX/Contents/Info.plist"

echo "    Compiling CoreAudio HAL Virtual Microphone Driver ($AUDIO_DRIVER_NAME.driver)…"
clang -O2 -std=c11 -bundle \
    -isysroot "$SDK_PATH" \
    -arch "$ARCH" \
    -mmacosx-version-min=13.0 \
    -framework CoreAudio \
    -framework CoreFoundation \
    Sources/DroidLinkAudioDriver/DroidLinkAudioDriver.c \
    -o "$AUDIO_DRV/Contents/MacOS/$AUDIO_DRIVER_NAME"
cp Sources/DroidLinkAudioDriver/Info.plist "$AUDIO_DRV/Contents/Info.plist"

if [ "$ENGINE" = "bundled" ]; then
    echo "==> 3/6 Fetching & SHA-256 verifying scrcpy + adb engine…"
    Scripts/fetch_engine.sh
    mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/Engine"
    cp Vendor/engine/scrcpy Vendor/engine/adb "$APP/Contents/Helpers/"
    cp Vendor/engine/scrcpy-server Vendor/engine/scrcpy.png Vendor/engine/disconnected.png \
       "$APP/Contents/Resources/Engine/"
    cp Vendor/engine/LICENSE "$APP/Contents/Resources/Engine/LICENSE-scrcpy.txt"
    if [ -f Vendor/engine/NOTICE-adb.txt ]; then
        cp Vendor/engine/NOTICE-adb.txt "$APP/Contents/Resources/Engine/NOTICE-adb.txt"
    fi
    cp Vendor/engine/VERSION "$APP/Contents/Resources/Engine/VERSION"
else
    echo "==> 3/6 Skipping bundled engine (ENGINE=homebrew)…"
fi

echo "==> 4/6 Generating DroidLink AppIcon.icns…"
ICON_WORK="$BUILD_DIR/icon"
ICONSET="$ICON_WORK/AppIcon.iconset"
rm -rf "$ICON_WORK"
mkdir -p "$ICONSET"
swift Scripts/make_icon.swift "$ICON_WORK/icon_1024.png"
for SIZE in 16 32 128 256 512; do
    sips -z $SIZE $SIZE "$ICON_WORK/icon_1024.png" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
    DOUBLE=$((SIZE * 2))
    sips -z $DOUBLE $DOUBLE "$ICON_WORK/icon_1024.png" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> 5/6 Code signing inside-out (hardened runtime + entitlements)…"
if [ "$SIGN_IDENTITY" = "-" ]; then
    TIMESTAMP=""
    HOST_ENT_FLAGS=""
    CAM_ENT_FLAGS=""
    FP_ENT_FLAGS=""
else
    TIMESTAMP="--timestamp"
    HOST_ENT_FLAGS="--entitlements Resources/DroidLink.entitlements"
    CAM_ENT_FLAGS="--entitlements Resources/DroidLinkCameraExtension.entitlements"
    FP_ENT_FLAGS="--entitlements Resources/DroidLinkFileProvider.entitlements"
fi

codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP "$APPEX"
codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP $FP_ENT_FLAGS "$FP_APPEX"
codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP $CAM_ENT_FLAGS "$SYSX"
codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP "$AUDIO_DRV"
if [ "$ENGINE" = "bundled" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP "$APP/Contents/Helpers/scrcpy"
    codesign --verify --strict "$APP/Contents/Helpers/adb"
fi
codesign --force --sign "$SIGN_IDENTITY" --options runtime $TIMESTAMP $HOST_ENT_FLAGS "$APP"
codesign --verify --strict --deep --verbose=1 "$APP"

if [ "$INSTALL" != "1" ]; then
    echo ""
    echo "✅ Built: $APP"
    exit 0
fi

echo "==> 6/6 Installing DroidLink.app & registering Finder Share Extension…"
if [ -w /Applications ]; then
    DEST_DIR="/Applications"
else
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
fi
DEST="$DEST_DIR/$APP_NAME.app"

if pgrep -x "$EXECUTABLE" >/dev/null; then
    osascript -e 'quit app id "com.droidlink.macos"' >/dev/null 2>&1 || true
    sleep 1
    pkill -x "$EXECUTABLE" 2>/dev/null || true
fi

rm -rf "$DEST"
ditto "$APP" "$DEST"
pluginkit -a "$DEST/Contents/PlugIns/$EXT_NAME.appex" 2>/dev/null || true
pluginkit -a "$DEST/Contents/PlugIns/$FP_EXT_NAME.appex" 2>/dev/null || true
/System/Library/CoreServices/pbs -update 2>/dev/null || true

echo ""
echo "✅ Installed: $DEST"
echo "   Launch with: open \"$DEST\""
