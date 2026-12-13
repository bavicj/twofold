#!/bin/bash
# Publishes the notarized zip as a GitHub release, which is where Twofold's
# "Check for Updates" looks. Run it after scripts/build-app.sh and scripts/notarize.sh.
#
#   scripts/release.sh                     notes written by GitHub from the commits
#   scripts/release.sh "What changed"      your own notes (shown in the update dialog)
#
# This makes the version public. Needs the GitHub CLI (`gh`), signed in.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
ZIP="${TWOFOLD_BUILD_DIR:-build}/Twofold-$VERSION.zip"
TAG="v$VERSION"

[ -f "$ZIP" ] || { echo "No $ZIP yet. Run scripts/build-app.sh and scripts/notarize.sh first." >&2; exit 1; }

# The zip must hold exactly this version, notarized: check a fresh unpacked copy.
CHECK="tmp/release-check.$$"
trap 'rm -rf "$CHECK"' EXIT
mkdir -p "$CHECK"
ditto -x -k "$ZIP" "$CHECK"
INSIDE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CHECK/Twofold.app/Contents/Info.plist")"
[ "$INSIDE" = "$VERSION" ] || { echo "$ZIP holds version $INSIDE, not $VERSION. Build and notarize again." >&2; exit 1; }
xcrun stapler validate "$CHECK/Twofold.app" >/dev/null 2>&1 \
    || { echo "The app in $ZIP is not notarized. Run scripts/notarize.sh." >&2; exit 1; }

# The release's tag marks a commit on GitHub, so the code that was built has to be there.
if [ -n "$(git status --porcelain)" ]; then
    echo "There are uncommitted changes. Commit and push them, so the release matches the code." >&2
    exit 1
fi
COMMIT="$(git rev-parse HEAD)"
git fetch --quiet origin
if [ -z "$(git branch -r --contains "$COMMIT")" ]; then
    echo "The current commit is not on GitHub yet. Push it first." >&2
    exit 1
fi

if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Release $TAG already exists. Raise the version in Resources/Info.plist for a new one." >&2
    exit 1
fi

if [ $# -ge 1 ]; then
    gh release create "$TAG" "$ZIP" --target "$COMMIT" --title "Twofold $VERSION" --notes "$1"
else
    gh release create "$TAG" "$ZIP" --target "$COMMIT" --title "Twofold $VERSION" --generate-notes
fi
echo "Published $TAG. Older copies of Twofold will offer it at their next update check."
