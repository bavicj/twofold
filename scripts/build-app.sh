#!/bin/bash
# Builds Twofold and wraps it into build/Twofold.app.
#
# Signing: with a "Developer ID Application" certificate in the keychain the app is signed
# with it, ready for scripts/notarize.sh and for other people's Macs. Without one it gets an
# ad-hoc signature, which is enough to run on this Mac.
#   TWOFOLD_SIGN_IDENTITY="Developer ID Application: Company (TEAMID)"   pick a certificate
#   TWOFOLD_SIGN_IDENTITY=-                                              force ad-hoc
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/Twofold.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Twofold "$APP/Contents/MacOS/Twofold"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="${TWOFOLD_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    # The first Developer ID certificate, if there is one.
    IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)"
fi

if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
    codesign --force --sign - "$APP"
    echo "Built $APP (ad-hoc signature: runs on this Mac only)"
else
    # The hardened runtime and a timestamp are what Apple's notary service asks for.
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    echo "Built $APP (signed: $IDENTITY)"
    echo "Next: scripts/notarize.sh"
fi
