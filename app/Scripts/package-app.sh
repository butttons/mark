#!/bin/sh
# Signed + notarized Mark.app in a drag-to-Applications DMG.
# Needs: Developer ID Application cert, notarytool profile "mark",
#        Resources/Mark.icns (Scripts/make-icon.sh).
# Run: Scripts/package-app.sh [version]
set -e
cd "$(dirname "$0")/.."
VER="${1:-$(sed -n 's/^public let MARK_VERSION = "\(.*\)"/\1/p' Sources/MarkCore/Version.swift | tail -1)}"
IDENTITY="${CODESIGN_IDENTITY:-Developer ID Application: Yash Baheti (8LYRRJ8ZSA)}"
BUNDLE_ID="${BUNDLE_ID:-com.mark.app}"

echo "== smoke tests =="
swift test 2>&1 | tail -2
swift build -c release
BIN="$(swift build -c release --show-bin-path)"

rm -rf dist/Mark.app dist/dmg && mkdir -p dist/Mark.app/Contents/MacOS dist/Mark.app/Contents/Resources
cp "$BIN/markd" dist/Mark.app/Contents/MacOS/
cp "$BIN/mark" dist/Mark.app/Contents/MacOS/
cp Resources/Mark.icns dist/Mark.app/Contents/Resources/Mark.icns
cp Resources/MenuIcon.icns dist/Mark.app/Contents/Resources/MenuIcon.icns
# SPM resource bundles (MarkUI menu icon etc.) MUST ship with the app —
# a fresh install without them crashes at launch (Bundle.module
# assertion, see the 0.0.78 field report).
for b in "$BIN"/*.bundle; do
  [ -d "$b" ] && cp -R "$b" dist/Mark.app/Contents/Resources/
done
# The pi extension is NEVER bundled — it lives in .pi/ (auto-loaded for
# repo sessions) and installs from git everywhere else. Strip it in case a
# stale build artifact still carries one.
find dist/Mark.app/Contents/Resources -path "*.bundle/pi-package" -exec rm -rf {} +
sed "s/VERSION/$VER/g" Resources/Info.plist.template > dist/Mark.app/Contents/Info.plist

codesign --force --options runtime --timestamp \
  --entitlements Resources/mark.entitlements \
  --sign "$IDENTITY" --identifier "$BUNDLE_ID.cli" dist/Mark.app/Contents/MacOS/mark
codesign --force --options runtime --timestamp \
  --entitlements Resources/markd.entitlements \
  --sign "$IDENTITY" --identifier "$BUNDLE_ID" dist/Mark.app/Contents/MacOS/markd
codesign --force --options runtime --timestamp \
  --sign "$IDENTITY" --identifier "$BUNDLE_ID" dist/Mark.app
codesign --verify --deep --strict dist/Mark.app
codesign -dv dist/Mark.app 2>&1 | head -4

# DMG with /Applications symlink for drag-install + custom volume icon.
# The icns must sit in the source folder and the folder carries the
# custom-icon flag BEFORE hdiutil packs it — UDZO volumes are read-only.
mkdir -p dist/dmg
cp -R dist/Mark.app dist/dmg/
ln -s /Applications dist/dmg/Applications
cp Resources/Mark.icns dist/dmg/.VolumeIcon.icns
SetFile -a C dist/dmg
DMG="dist/mark-$VER-macos-arm64.dmg"
rm -f "$DMG"
hdiutil create -volname "Mark $VER" -srcfolder dist/dmg -ov -format UDZO "$DMG"

# The DMG itself must be Developer ID signed, or Gatekeeper's spctl
# check rejects the image ("no usable signature") even though the app
# inside is notarized.
codesign --force --sign "$IDENTITY" --timestamp "$DMG"

echo "== submitting for notarization =="
xcrun notarytool submit "$DMG" --keychain-profile mark --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"
# Publish to the website folder under a stable name - mark-site
# deploys it as a static asset, so the Download link is always current.
cp "$DMG" ../workers/mark-site/src/mark.dmg
echo "== done: $DMG (published to ../workers/mark-site/src/mark.dmg) == "
