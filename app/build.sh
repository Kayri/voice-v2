#!/bin/sh
# Build Voice.app, sign it with the stable local identity, install to ~/Applications, restart.
#
#   ./build.sh            build, install, launch
#   ./build.sh --no-run   build and install only
#
# The signing identity must stay the same between builds: macOS keys the Microphone,
# Input Monitoring and Accessibility grants to it. A different one means granting again.
set -eu
cd "$(dirname "$0")"
IDENTITY="${VOICE_SIGN_IDENTITY:-Voice Local Signing}"
APP="build/Voice.app"
DEST="$HOME/Applications/Voice.app"

swift build -c release 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" || true
BIN="$(swift build -c release --show-bin-path)/Voice"
[ -x "$BIN" ] || { echo "build failed"; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Voice"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

pkill -x Voice 2>/dev/null && sleep 0.5 || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "installed $DEST"

[ "${1:-}" = "--no-run" ] || open "$DEST"
