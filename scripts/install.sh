#!/bin/bash
# Builds, tests and installs the app. Keys, permissions and saved data are left as they are.
# ASSISTANT_INSTALL_DIR changes where it's installed, and skips quitting and opening the app.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh
build/Assistant.app/Contents/MacOS/Assistant --selftest

DIR="${ASSISTANT_INSTALL_DIR:-/Applications}"
if [ -z "${ASSISTANT_INSTALL_DIR:-}" ]; then
    osascript -e 'quit app "Assistant"' 2>/dev/null || true
    sleep 2
    pkill -x Assistant || true
fi
rm -rf "$DIR/Assistant.app"
cp -R build/Assistant.app "$DIR/Assistant.app"
echo "Installed $DIR/Assistant.app"
[ -n "${ASSISTANT_INSTALL_DIR:-}" ] || open "$DIR/Assistant.app"
