#!/bin/zsh
# Wrap the spike in a .app (1Password's "Add Browser" needs an app bundle) and sign it
# the same way Lightspeed's build.sh does: first "Apple Development" identity, else ad hoc.
set -euo pipefail
cd "${0:A:h}"
swift build -c release
APP=build/WebKitSpike.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/WebKitSpike "$APP/Contents/MacOS/WebKitSpike"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.lightspeed.webkit-spike</string>
  <key>CFBundleName</key><string>WebKit Spike</string>
  <key>CFBundleExecutable</key><string>WebKitSpike</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ { print $2; exit }')"
codesign --force --sign "${IDENTITY:--}" --identifier dev.lightspeed.webkit-spike "$APP"
codesign --verify --strict "$APP" && codesign -dv "$APP" 2>&1 | grep -E 'Authority|Signature|Identifier' | head -4
echo "built $PWD/$APP"
