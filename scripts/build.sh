#!/bin/bash
# Builds build/Assistant.app with SwiftPM (Xcode is not required).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Assistant"

APP="build/Assistant.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Assistant"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# An ad-hoc signature's default requirement is its exact hash, so every rebuild would lose the
# macOS permissions. Naming the identifier keeps them. Distribution needs a real Developer ID.
codesign --force --sign - --identifier local.assistant.app \
    --requirements '=designated => identifier "local.assistant.app"' "$APP"
echo "Built $PWD/$APP"
