#!/bin/zsh
# Packs an app into a drag-to-install DMG: the app on the left, Applications on the right,
# the background from draw-background.swift, and the app's icon as the volume icon.
# The window is laid out through Finder (as Tauri's bundler does for the Flock app), so the
# first run asks for permission to control Finder.
#
#   scripts/dmg/make-dmg.sh build/Lanes.app build/release/Lanes.dmg Lanes
set -euo pipefail
APP=${1:A}; DMG=${2:A}; VOL=${3:-Lanes}
HERE=${0:A:h}
NAME=${APP:t}

[[ -d /Volumes/$VOL ]] && { echo "A volume named $VOL is already mounted; eject it first."; exit 1; }

work=$(mktemp -d)
trap 'hdiutil detach "/Volumes/$VOL" -quiet 2>/dev/null || true; rm -rf "$work"' EXIT
src=$work/src; mkdir -p "$src/.background"

ditto "$APP" "$src/$NAME"
ln -s /Applications "$src/Applications"

# Background at 1x and 2x, combined into one TIFF that Finder picks from by screen.
swiftc -O "$HERE/draw-background.swift" -o "$work/draw"
"$work/draw" "$work/bg.png" 1
"$work/draw" "$work/bg@2x.png" 2
tiffutil -cathidpicheck "$work/bg.png" "$work/bg@2x.png" -out "$src/.background/background.tiff" 2>/dev/null

size=$(( $(du -sm "$src" | cut -f1) + 20 ))
hdiutil create -quiet -srcfolder "$src" -volname "$VOL" -fs HFS+ -format UDRW -size ${size}m "$work/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$work/rw.dmg"

# 640×400 content area; Finder's bounds include its 32-point title bar.
osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 552}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "$NAME" of container window to {180, 180}
    set position of item "Applications" of container window to {460, 180}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF

# Give Finder time to write .DS_Store, then seal the image.
for i in {1..20}; do [[ -f "/Volumes/$VOL/.DS_Store" ]] && break; sleep 0.5; done
# The disk icon goes in last: hdiutil leaves .VolumeIcon.icns out of -srcfolder, and Finder
# drops it (and the custom-icon flag) while it lays out the window.
cp "$APP/Contents/Resources/AppIcon.icns" "/Volumes/$VOL/.VolumeIcon.icns"
SetFile -a C "/Volumes/$VOL"
rm -rf "/Volumes/$VOL/.fseventsd"
chmod -Rf go-w "/Volumes/$VOL" 2>/dev/null || true
sync
for i in {1..5}; do hdiutil detach -quiet "/Volumes/$VOL" && break; sleep 2; done
mkdir -p "${DMG:h}"; rm -f "$DMG"
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$DMG"
echo "Made $DMG ($(du -h "$DMG" | cut -f1))"
