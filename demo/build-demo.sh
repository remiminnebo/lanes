#!/bin/zsh
# Builds two tiny player apps, "MacBook Voice" and "Speaker Voice", into ../build/demo.
set -euo pipefail
cd "$(dirname "$0")"
OUT=../build/demo
rm -rf "$OUT" && mkdir -p "$OUT/clips"
python3 dialogue.py "$OUT/clips"
swiftc -O Player.swift -o "$OUT/Player" 2>&1 | grep -v warning || true

make_app() {  # name, bundle id, clip
  local app="$OUT/$1.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$OUT/Player" "$app/Contents/MacOS/Player"
  cp "$OUT/clips/$3.wav" "$app/Contents/Resources/clip.wav"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleExecutable</key><string>Player</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  codesign --force --sign - "$app" >/dev/null
}
make_app "MacBook Voice" app.lanes.demo.laptop laptop
make_app "Speaker Voice" app.lanes.demo.speaker speaker
echo "Built $OUT"
