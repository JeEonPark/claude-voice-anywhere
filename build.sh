#!/bin/bash
# Builds "build/Claude Voice Anywhere.app" with swiftc and ad-hoc signs it.
# No network, no packages: only the installed Swift toolchain and Xcode tools.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Claude Voice Anywhere"
EXECUTABLE="ClaudeVoiceAnywhere"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
TMP="$BUILD_DIR/tmp"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos14.0"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

rm -rf "$APP" "$TMP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$TMP"

echo "==> Rendering app icon"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" \
    -o "$TMP/icon-renderer" Tools/IconRenderer/main.swift
"$TMP/icon-renderer" "$TMP/AppIcon.iconset"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$TMP/AppIcon.iconset"

echo "==> Compiling app"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" \
    -framework AppKit -framework SwiftUI -framework UserNotifications \
    -o "$APP/Contents/MacOS/$EXECUTABLE" Sources/*.swift

cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Ad-hoc signing"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=1 "$APP"

echo "==> Built: $(pwd)/$APP"
