#!/bin/zsh
# Builds Lanes.app into ./build. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release 2>&1 | grep -v "^\[" || true
BIN=$(swift build -c release --show-bin-path)/Lanes

APP=build/Lanes.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lanes"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Ad-hoc signature with an explicit designated requirement. macOS ties the audio permission to
# that requirement; an ad-hoc default would be the build's hash, and every rebuild would ask
# again. Naming only the bundle ID keeps the permission across rebuilds. Trade-off: any app
# signed with this identifier would match, which is fine for a build that lives on your Mac.
codesign --force --sign - --identifier app.lanes.Lanes -r '=designated => identifier "app.lanes.Lanes"' "$APP"
echo "Built $APP"
