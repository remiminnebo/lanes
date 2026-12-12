#!/bin/zsh
# Builds a signed, notarized and stapled Lanes.dmg, the way the Flock app ships:
# Developer ID signature with the hardened runtime, the app notarized and stapled, then a DMG
# around it that is signed, notarized and stapled too, and Gatekeeper checks on both.
#
#   scripts/release.sh            build build/release/Lanes-<version>.dmg
#   scripts/release.sh --publish  also create the GitHub release v<version> with the DMG
#
# Needs, once per Mac:
#   - the Developer ID Application certificate in the login keychain
#   - notary credentials saved with:
#       xcrun notarytool store-credentials minnebo-notary --apple-id <apple id> --team-id PVCW4PP6LW
# Override with LANES_SIGNING_IDENTITY and LANES_NOTARY_PROFILE.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY=${LANES_SIGNING_IDENTITY:-"Developer ID Application: Remi Jan Minnebo (PVCW4PP6LW)"}
TEAM_ID=${IDENTITY##*\(}; TEAM_ID=${TEAM_ID%\)}
PROFILE=${LANES_NOTARY_PROFILE:-minnebo-notary}
PUBLISH=false; [[ ${1:-} == --publish ]] && PUBLISH=true

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
OUT=build/release
APP=build/Lanes.app
DMG=$OUT/Lanes-$VERSION.dmg
step() { print -P "\n%B==> $1%b" }

step "Checks"
security find-identity -v -p codesigning | grep -qF "$IDENTITY" \
  || { echo "No signing identity \"$IDENTITY\" in the keychain."; exit 1; }
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null \
  || { echo "Notary profile \"$PROFILE\" is missing or its login fails (see the top of this script)."; exit 1; }
if $PUBLISH; then
  [[ -z $(git status --porcelain) ]] || { echo "Commit your changes before publishing."; exit 1; }
  ! gh release view "v$VERSION" >/dev/null 2>&1 || { echo "Release v$VERSION already exists; bump the version in Resources/Info.plist."; exit 1; }
fi
echo "Lanes $VERSION, signed as $IDENTITY, notarized with profile $PROFILE"

step "Build"
./build.sh
rm -rf "$OUT"; mkdir -p "$OUT"

step "Sign the app (Developer ID, hardened runtime)"
# The default designated requirement (bundle ID + this team) replaces build.sh's local-only
# requirement, so the audio permission belongs to builds from this team alone.
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
[[ $(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p') == "$TEAM_ID" ]] || { echo "Wrong team in signature."; exit 1; }

notarize() {   # notarize <file>: submit, wait, and stop with Apple's log if it isn't accepted
  local result id status
  result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)
  id=$(print -r -- "$result" | /usr/bin/python3 -c 'import sys, json; print(json.load(sys.stdin)["id"])')
  status=$(print -r -- "$result" | /usr/bin/python3 -c 'import sys, json; print(json.load(sys.stdin)["status"])')
  echo "Notarization $id: $status"
  if [[ $status != Accepted ]]; then
    xcrun notarytool log "$id" --keychain-profile "$PROFILE"
    exit 1
  fi
}

step "Notarize and staple the app"
ditto -c -k --keepParent "$APP" "$OUT/Lanes-notarize.zip"
notarize "$OUT/Lanes-notarize.zip"
rm "$OUT/Lanes-notarize.zip"
xcrun stapler staple "$APP"

step "Make the DMG"
scripts/dmg/make-dmg.sh "$APP" "$DMG" "Lanes"

step "Sign, notarize and staple the DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

step "Gatekeeper checks"
spctl --assess --type execute --verbose=2 "$APP" 2>&1 | tee /dev/stderr | grep -q "source=Notarized Developer ID"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG" 2>&1 | tee /dev/stderr | grep -q "source=Notarized Developer ID"
xcrun stapler validate "$DMG"

cp "$DMG" "$OUT/Lanes.dmg"
( cd "$OUT" && shasum -a 256 "Lanes-$VERSION.dmg" Lanes.dmg > SHA256SUMS )
echo; cat "$OUT/SHA256SUMS"

if $PUBLISH; then
  step "Publish v$VERSION on GitHub"
  git tag "v$VERSION" && git push origin "v$VERSION"
  gh release create "v$VERSION" "$OUT/Lanes.dmg" "$OUT/Lanes-$VERSION.dmg" "$OUT/SHA256SUMS" \
    --title "Lanes $VERSION" --notes-file "${LANES_RELEASE_NOTES:-/dev/null}"
fi
print -P "\n%BDone:%b $DMG"
