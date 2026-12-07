#!/bin/zsh
# Build Lightspeed.app and install it to ~/Applications.
#
#   ./build.sh                 build, sign, install
#   ./build.sh --run           ...then quit any running copy and launch the new one
#   ./build.sh --run --show-once   extra arguments after the flags are passed to the app
#
# Signing uses the first "Apple Development" identity in the keychain so that permission
# grants (Accessibility, Automation) survive rebuilds. Without one it signs ad hoc, and
# macOS will forget those grants every build.
set -euo pipefail
cd "${0:A:h}"

RUN=0
APP_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --run) RUN=1 ;;
    *) APP_ARGS+=("$arg") ;;
  esac
done

BUNDLE_ID="dev.lightspeed.app"
APP="build/Lightspeed.app"
DEST="$HOME/Applications/Lightspeed.app"

echo "==> swift build -c release"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/Lightspeed"
echo "==> swift build -c release --product lightspeed-chrome-host"
swift build -c release --product lightspeed-chrome-host
HOST_BIN="$BIN_DIR/lightspeed-chrome-host"
# Where the unpacked Chrome extension lives (the app's "Install helper extension" window reveals it).
EXTENSION_DIR="${0:A:h:h}/Chrome/extension"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lightspeed"
# Chrome's native messaging host. Chrome starts it from the path in the manifest the app writes.
cp "$HOST_BIN" "$APP/Contents/MacOS/lightspeed-chrome-host"
# Debug CLI for the running app: Contents/MacOS/lightspeed-ctl chrome versions
cp "$BIN_DIR/lightspeed-ctl" "$APP/Contents/MacOS/lightspeed-ctl"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Lightspeed</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Lightspeed</string>
  <key>CFBundleDisplayName</key><string>Lightspeed</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LightspeedChromeExtensionPath</key><string>${EXTENSION_DIR}</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Lightspeed asks Google Chrome and System Events for your open tabs and windows so it can switch to the one you pick.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

echo "==> signing"
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ { print $2; exit }')"
if [[ -n "$IDENTITY" ]]; then
  # Nested code first, then the bundle (which seals it).
  codesign --force --sign "$IDENTITY" --identifier "dev.lightspeed.chrome-host" "$APP/Contents/MacOS/lightspeed-chrome-host" 2>/dev/null
  codesign --force --sign "$IDENTITY" --identifier "dev.lightspeed.ctl" "$APP/Contents/MacOS/lightspeed-ctl" 2>/dev/null
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" 2>/dev/null
  echo "    signed with an Apple Development identity"
else
  echo ""
  echo "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
  echo "    !! WARNING: no Apple Development identity found. Signing AD HOC.        !!"
  echo "    !! macOS will treat every build as a new app: Accessibility and         !!"
  echo "    !! Automation grants will NOT survive rebuilds.                         !!"
  echo "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
  echo ""
  codesign --force --sign - --identifier "dev.lightspeed.chrome-host" "$APP/Contents/MacOS/lightspeed-chrome-host"
  codesign --force --sign - --identifier "dev.lightspeed.ctl" "$APP/Contents/MacOS/lightspeed-ctl"
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
codesign --verify --strict "$APP"

stop_running() {
  if pgrep -f "Lightspeed.app/Contents/MacOS/Lightspeed" >/dev/null; then
    echo "==> quitting the running Lightspeed"
    pkill -f "Lightspeed.app/Contents/MacOS/Lightspeed" || true
    for _ in {1..50}; do
      pgrep -f "Lightspeed.app/Contents/MacOS/Lightspeed" >/dev/null || break
      sleep 0.1
    done
  fi
}

[[ $RUN -eq 1 ]] && stop_running

echo "==> installing to $DEST"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto "$APP" "$DEST"

if [[ $RUN -eq 1 ]]; then
  echo "==> launching"
  if (( ${#APP_ARGS[@]} )); then
    open -n "$DEST" --args "${APP_ARGS[@]}"
  else
    open "$DEST"
  fi
fi
echo "==> done"
