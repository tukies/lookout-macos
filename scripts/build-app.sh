#!/usr/bin/env bash
# Builds Lookout.app into build/ (release, ad-hoc signed). Pass --install to copy it to
# ~/Applications and open it.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN=.build/release
APP=build/Lookout.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Lookout" "$APP/Contents/MacOS/Lookout"
cp "$BIN/lookout-fanctl" "$APP/Contents/Resources/lookout-fanctl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The layered icon (Assets.car, macOS 26+) and an .icns for older systems. Absolute paths:
# actool hands the work to a shared process that may be running in another project's folder.
xcrun actool --compile "$PWD/$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$(mktemp)" "$PWD/Resources/AppIcon.icon" >/dev/null
codesign --force --sign - "$APP/Contents/Resources/lookout-fanctl"
codesign --force --sign - "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
if [[ "${1:-}" == "--install" ]]; then
    pkill -x Lookout 2>/dev/null || true
    mkdir -p ~/Applications
    rm -rf ~/Applications/Lookout.app
    ditto "$APP" ~/Applications/Lookout.app
    open ~/Applications/Lookout.app
fi
