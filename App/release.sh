#!/bin/zsh
# Build a notarized, stapled Lightspeed DMG and an update entry for Sparkle.
#
#   ./release.sh            -> dist/Lightspeed-<version>.dmg and dist/appcast.xml
#
# Needs, once per Mac:
#   1. A "Developer ID Application" certificate in the login keychain (the Apple Developer
#      team's Account Holder creates it: Xcode > Settings > Accounts > Manage Certificates).
#   2. A notarytool keychain profile named as in release.env:
#        xcrun notarytool store-credentials lightspeed-notary --apple-id <id> --team-id <team>
#      (it asks for an app-specific password from account.apple.com).
#   3. Sparkle's update-signing key in the login keychain (generate_keys; already done).
#
# Bump VERSION before each release; Sparkle compares CFBundleVersion, which build.sh stamps
# with the build time.
set -euo pipefail
cd "${0:A:h}"
source ./release.env
VERSION="$(cat VERSION)"
DIST="dist"
DMG="$DIST/Lightspeed-$VERSION.dmg"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"

xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || {
  echo "error: no notarytool profile \"$NOTARY_PROFILE\". See the top of this script." >&2
  exit 1
}

./build.sh --release
APP="build/Lightspeed.app"
codesign --verify --deep --strict "$APP"

echo "==> making $DMG"
rm -rf "$DIST/stage" "$DMG"
mkdir -p "$DIST/stage"
ditto "$APP" "$DIST/stage/Lightspeed.app"
ln -s /Applications "$DIST/stage/Applications"
hdiutil create -volname "Lightspeed" -srcfolder "$DIST/stage" -fs APFS -format UDZO -ov "$DMG" >/dev/null
rm -rf "$DIST/stage"
IDENTITY="$(security find-identity -v -p codesigning | awk '/"Developer ID Application/ { print $2; exit }')"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"

echo "==> notarizing (a few minutes)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

echo "==> appcast"
# generate_appcast signs each archive with the keychain key and writes appcast.xml beside it.
"$SPARKLE_BIN/generate_appcast" --download-url-prefix "${SPARKLE_FEED_URL%/*}/" "$DIST"
echo "==> done: $DMG"
echo "    Upload the DMG and appcast.xml so they're served from ${SPARKLE_FEED_URL%/*}/"
