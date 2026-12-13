#!/bin/bash
# Builds Twofold and wraps it into build/Twofold.app.
#
# Signing: with a "Developer ID Application" certificate in the keychain the app is signed
# with it, ready for scripts/notarize.sh and for other people's Macs. Without one it gets an
# ad-hoc signature, which is enough to run on this Mac.
#   TWOFOLD_SIGN_IDENTITY="Developer ID Application: Company (TEAMID)"   pick a certificate
#   TWOFOLD_SIGN_IDENTITY=-                                              force ad-hoc
#
# The app normally lands in build/. To keep a copy that is there (one you are running, say),
# build somewhere else; scripts/notarize.sh and scripts/release.sh take the same setting:
#   TWOFOLD_BUILD_DIR=build/next
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

OUT="${TWOFOLD_BUILD_DIR:-build}"
APP="$OUT/Twofold.app"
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
    # The entitlements name the one thing the hardened runtime would otherwise forbid: asking iTerm to open a window.
    codesign --force --options runtime --timestamp --entitlements Resources/Twofold.entitlements --sign "$IDENTITY" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    echo "Built $APP (signed: $IDENTITY)"
    if [ "$OUT" = build ]; then
        echo "Next: scripts/notarize.sh"
    else
        echo "Next: TWOFOLD_BUILD_DIR=$OUT scripts/notarize.sh"
    fi
fi
