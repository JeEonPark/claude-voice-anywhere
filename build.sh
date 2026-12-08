#!/bin/bash
# Builds "Claude Voice Anywhere.app" and installs it to /Applications.
#
# The bundle is assembled in build/stage.noindex/, which Spotlight skips
# (".noindex" folder plus .metadata_never_index), and the staging copy is
# unregistered from LaunchServices and removed after installing. Only the
# /Applications copy ends up in Launchpad / the app library.
#
# Usage:
#   ./build.sh               build, quit the running app, install, relaunch
#   ./build.sh --no-install  build the staging copy only (left unregistered)
#
# No network, no packages: only the installed Swift toolchain and Xcode tools.
set -euo pipefail

cd "$(dirname "$0")"

INSTALL=1
case "${1:-}" in
    "") ;;
    --no-install) INSTALL=0 ;;
    *)
        echo "usage: $0 [--no-install]" >&2
        exit 2
        ;;
esac

APP_NAME="Claude Voice Anywhere"
EXECUTABLE="ClaudeVoiceAnywhere"
BUNDLE_ID="local.ClaudeVoiceAnywhere"
STAGE_DIR="$(pwd)/build/stage.noindex"
STAGE_APP="$STAGE_DIR/$APP_NAME.app"
TMP="$STAGE_DIR/tmp"
DEST="/Applications/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos14.0"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

# Unregisters a bundle from LaunchServices (ignored if it was never registered).
unregister() {
    "$LSREGISTER" -u "$1" >/dev/null 2>&1 || true
}

# Remove earlier staging output, plus the pre-staging location used by older
# versions of this script, so no stray .app stays registered.
for old in "$STAGE_APP" "$(pwd)/build/$APP_NAME.app"; do
    if [ -e "$old" ]; then
        unregister "$old"
        rm -rf "$old"
    fi
done
rm -rf "$TMP"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources" "$TMP"
touch "$STAGE_DIR/.metadata_never_index"

echo "==> Rendering app icon"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" \
    -o "$TMP/icon-renderer" Tools/IconRenderer/main.swift
"$TMP/icon-renderer" "$TMP/AppIcon.iconset"
iconutil -c icns -o "$STAGE_APP/Contents/Resources/AppIcon.icns" "$TMP/AppIcon.iconset"

echo "==> Compiling app"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -sdk "$SDK" \
    -framework AppKit -framework SwiftUI -framework UserNotifications \
    -o "$STAGE_APP/Contents/MacOS/$EXECUTABLE" Sources/*.swift

cp Resources/Info.plist "$STAGE_APP/Contents/Info.plist"
plutil -lint "$STAGE_APP/Contents/Info.plist" >/dev/null

echo "==> Ad-hoc signing"
codesign --force --sign - --timestamp=none "$STAGE_APP"
codesign --verify --strict --verbose=1 "$STAGE_APP"
unregister "$STAGE_APP"

if [ "$INSTALL" -eq 0 ]; then
    echo "==> Staged only (not installed, not registered): $STAGE_APP"
    exit 0
fi

echo "==> Quitting the running app"
# SIGTERM goes through the app's normal quit path, which sends a pending stop
# Space first. Never force-kill: if it does not exit, stop here.
if pgrep -x "$EXECUTABLE" >/dev/null; then
    pkill -TERM -x "$EXECUTABLE" || true
    for _ in $(seq 1 50); do
        pgrep -x "$EXECUTABLE" >/dev/null || break
        sleep 0.2
    done
    if pgrep -x "$EXECUTABLE" >/dev/null; then
        echo "error: $APP_NAME did not quit; not replacing it" >&2
        exit 1
    fi
fi

echo "==> Installing to $DEST"
if [ -e "$DEST" ]; then
    # Only ever replace our own bundle.
    existing_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$DEST/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$existing_id" != "$BUNDLE_ID" ]; then
        echo "error: $DEST exists but is not $BUNDLE_ID (found '$existing_id'); not touching it" >&2
        exit 1
    fi
    rm -rf "$DEST"
fi
ditto "$STAGE_APP" "$DEST"
codesign --verify --strict "$DEST"
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

# Drop the staging copy so only /Applications has the app.
unregister "$STAGE_APP"
rm -rf "$STAGE_APP"

echo "==> Launching $DEST"
open "$DEST"

echo "==> Installed: $DEST"
echo "    New ad-hoc signature: re-grant Input Monitoring / Accessibility for it"
echo "    (System Settings > Privacy & Security; remove the old entry with - first)."
