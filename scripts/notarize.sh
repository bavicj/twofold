#!/bin/bash
# Sends build/Twofold.app to Apple's notary service, staples the result to the app and
# makes build/Twofold-<version>.zip, which opens on any Mac without a warning.
#
# Needs, once:
#   1. A "Developer ID Application" certificate in the keychain (scripts/build-app.sh uses it).
#   2. Notary credentials saved under a profile name:
#        xcrun notarytool store-credentials twofold-notary --apple-id <you> --team-id <TEAMID>
#      (asks for an app-specific password from account.apple.com; it is kept in the keychain).
#   TWOFOLD_NOTARY_PROFILE=<name>   use another profile name
#   TWOFOLD_BUILD_DIR=<folder>      where scripts/build-app.sh put the app, if not build/
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${TWOFOLD_BUILD_DIR:-build}"
APP="$OUT/Twofold.app"
PROFILE="${TWOFOLD_NOTARY_PROFILE:-twofold-notary}"

[ -d "$APP" ] || { echo "No $APP yet. Run scripts/build-app.sh first." >&2; exit 1; }
# Read the whole answer first: with pipefail, grep leaving early would look like a failure.
SIGNATURE="$(codesign -dvv "$APP" 2>&1 || true)"
if [[ "$SIGNATURE" != *"Authority=Developer ID Application"* ]]; then
    echo "$APP is not signed with a Developer ID certificate, so Apple will not notarize it." >&2
    echo "Install the certificate, then run scripts/build-app.sh again." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
UPLOAD="$OUT/Twofold-notarize.zip"
ZIP="$OUT/Twofold-$VERSION.zip"
trap 'rm -f "$UPLOAD"' EXIT

ditto -c -k --keepParent "$APP" "$UPLOAD"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Ready to send: $ZIP"
