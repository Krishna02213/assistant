#!/bin/bash
# Build a separate development bundle. Never installs or replaces Assistant.app.
set -euo pipefail
cd "$(dirname "$0")/.."
# Some CLT installations contain an old private PackageDescription interface next
# to a newer public interface/library. Use a workspace-only copy in that specific
# case; never alter the user's installed developer tools or original build output.
if [ -z "${SWIFTPM_CUSTOM_LIBS_DIR:-}" ]; then
  PREVIEW_MANIFEST_LIBS="$(python3 - <<'PY'
from pathlib import Path
import platform, shutil, subprocess
compiler = Path(subprocess.check_output(['xcrun', '--find', 'swift'], text=True).strip())
source = compiler.parent.parent / 'lib/swift/pm/ManifestAPI'
module = source / 'PackageDescription.swiftmodule'
arch = platform.machine()
private = module / f'{arch}-apple-macos.private.swiftinterface'
public = module / f'{arch}-apple-macos.swiftinterface'
if private.exists() and public.exists() and 'public enum SwiftVersion' in private.read_text() and 'typealias SwiftVersion = PackageDescription.SwiftLanguageMode' in public.read_text():
    target = Path('.build/account-toolchain/ManifestAPI')
    shutil.copytree(source, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns('*.private.swiftinterface'))
    print(target.parent.resolve())
PY
)"
  if [ -n "$PREVIEW_MANIFEST_LIBS" ]; then
    export SWIFTPM_CUSTOM_LIBS_DIR="$PREVIEW_MANIFEST_LIBS"
    echo "Using workspace-local public manifest interfaces for this CLT installation."
  fi
fi
swift build --manifest-cache none --scratch-path .build/account-preview -c debug
BIN="$(swift build --scratch-path .build/account-preview -c debug --show-bin-path)/Assistant"
APP="build/account-preview/Assistant Account Preview.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AssistantPreview"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.assistant.accountpreview</string>
<key>CFBundleName</key><string>Assistant Account Preview</string>
<key>CFBundleExecutable</key><string>AssistantPreview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>AssistantAccountPreview</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Assistant Sign In</string><key>CFBundleURLSchemes</key><array><string>assistant-account-preview</string></array></dict></array>
<key>NSMicrophoneUsageDescription</key><string>Capture microphone audio only for explicitly started local checks: one sample or up to 60 seconds continuous. Audio is not saved.</string>
<key>NSAudioCaptureUsageDescription</key><string>Capture system audio only for explicitly started local checks: one sample or up to 60 seconds continuous. Audio is not saved.</string>
</dict></plist>
PLIST
codesign --force --sign - --identifier local.assistant.accountpreview "$APP"
echo "Built $PWD/$APP"
