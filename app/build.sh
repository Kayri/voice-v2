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

mkdir -p build
if ! swift build -c release > build/swift-build.log 2>&1; then
  grep -E "error:" build/swift-build.log || tail -20 build/swift-build.log
  echo "build failed: nothing installed"
  exit 1
fi
grep -E "warning: .*Sources" build/swift-build.log || true
BIN="$(swift build -c release --show-bin-path)/Voice"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Voice"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# Speech worker: script, its own Python environment, and the Kokoro model (once, ~350 MB).
SUPPORT="$HOME/Library/Application Support/Voice"
mkdir -p "$SUPPORT/tts" "$SUPPORT/models"
cp ../tts/worker.py "$SUPPORT/tts/worker.py"
UV_PROJECT_ENVIRONMENT="$SUPPORT/tts/venv" uv sync -q --frozen --project ../tts
for f in kokoro-v1.0.onnx voices-v1.0.bin; do
  [ -f "$SUPPORT/models/$f" ] || curl -sSL --fail -o "$SUPPORT/models/$f" \
    "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/$f"
done

pkill -x Voice 2>/dev/null && sleep 0.5 || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "installed $DEST"

[ "${1:-}" = "--no-run" ] || open "$DEST"
