#!/bin/bash
# Builds Twofold and wraps it into build/Twofold.app.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/Twofold.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Twofold "$APP/Contents/MacOS/Twofold"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: enough to run on this Mac.
codesign --force --sign - "$APP"
echo "Built $APP"
