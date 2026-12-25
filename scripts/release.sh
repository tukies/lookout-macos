#!/usr/bin/env bash
# Builds a release: universal Lookout.app signed with a Developer ID and the hardened runtime,
# in a drag-to-Applications disk image, notarized and stapled.
#
#   LOOKOUT_SIGN_ID="Developer ID Application: Name (TEAMID)" \
#   LOOKOUT_NOTARY_PROFILE=lookout-notary \
#   scripts/release.sh 0.6.0
#
# LOOKOUT_NOTARY_PROFILE is a profile made once with `xcrun notarytool store-credentials`.
# Without it the image is signed but not notarized (fine for testing, not for publishing).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
SIGN_ID="${LOOKOUT_SIGN_ID:?set LOOKOUT_SIGN_ID to a Developer ID Application identity}"
PROFILE="${LOOKOUT_NOTARY_PROFILE:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "version must look like 0.6.0"; exit 1; }

PLIST_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
[[ "$PLIST_VERSION" == "$VERSION" ]] || { echo "Resources/Info.plist says $PLIST_VERSION, not $VERSION"; exit 1; }

echo "== Tests"
swift test 2>&1 | grep -E "Executed .* tests" | tail -1

echo "== Universal build"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

DIST=dist
STAGE="$DIST/stage"
APP="$STAGE/Lookout.app"
DMG="$DIST/Lookout-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Lookout" "$APP/Contents/MacOS/Lookout"
cp "$BIN/lookout-fanctl" "$APP/Contents/Resources/lookout-fanctl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The layered icon (Assets.car, macOS 26+) and an .icns for older systems. Absolute paths:
# actool hands the work to a shared process that may be running in another project's folder.
xcrun actool --compile "$PWD/$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$(mktemp)" "$PWD/Resources/AppIcon.icon" >/dev/null
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
lipo -info "$APP/Contents/MacOS/Lookout"

echo "== Sign"
# Inside out: the helper first, then the app. Hardened runtime and a secure timestamp are
# what notarization requires.
codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP/Contents/Resources/lookout-fanctl"
codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"

echo "== Disk image"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Lookout $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

if [[ -n "$PROFILE" ]]; then
    echo "== Notarize (a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
else
    echo "!! LOOKOUT_NOTARY_PROFILE not set: not notarized. Gatekeeper will block this image on other Macs."
fi

(cd "$DIST" && shasum -a 256 "Lookout-$VERSION.dmg" > "Lookout-$VERSION.dmg.sha256")
rm -rf "$STAGE"
echo "== Done: $DMG ($(du -h "$DMG" | cut -f1))"
cat "$DMG.sha256"
