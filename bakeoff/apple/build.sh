#!/bin/sh
# Build apple-stt with the Command Line Tools (no Xcode needed).
# The Info.plist is embedded in the binary so macOS has usage strings if it asks for consent.
set -eu
cd "$(dirname "$0")"
mkdir -p build
swiftc -O -parse-as-library apple_stt.swift -o build/apple-stt \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
codesign --force --sign - --identifier local.voice.apple-stt build/apple-stt
echo "built $(pwd)/build/apple-stt"
