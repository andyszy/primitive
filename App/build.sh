#!/bin/zsh
# Build Primitive.app and install it to ~/Applications.
#
#   ./build.sh                 build, sign, install
#   ./build.sh --run           ...then quit any running copy and launch the new one
#   ./build.sh --run --show-once   extra arguments after the flags are passed to the app
#   ./build.sh --release       Developer ID signature + hardened runtime + update feed, no install
#                              (release.sh calls this, then notarizes and makes the DMG)
#
# Signing uses the first "Apple Development" identity in the keychain so that permission
# grants (Accessibility, Automation) survive rebuilds. Without one it signs ad hoc, and
# macOS will forget those grants every build.
set -euo pipefail
cd "${0:A:h}"

RUN=0
RELEASE=0
APP_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --run) RUN=1 ;;
    --release) RELEASE=1 ;;
    *) APP_ARGS+=("$arg") ;;
  esac
done

BUNDLE_ID="com.useprimitive.app"
APP="build/Primitive.app"
DEST="$HOME/Applications/Primitive.app"
VERSION="$(cat VERSION)"
source ./release.env

echo "==> swift build -c release"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/Lightspeed"  # the SwiftPM target is still named Lightspeed
echo "==> swift build -c release --product primitive-chrome-host"
swift build -c release --product primitive-chrome-host
HOST_BIN="$BIN_DIR/primitive-chrome-host"
# Where the unpacked Chrome extension lives (the app's "Install helper extension" window reveals it).
EXTENSION_DIR="${0:A:h:h}/Chrome/extension"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
# Sparkle (auto-updates). The binary finds it through @executable_path/../Frameworks.
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for f in Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png; do [[ -f "$f" ]] && cp "$f" "$APP/Contents/Resources/"; done
cp "$BIN" "$APP/Contents/MacOS/Primitive"
# Chrome's native messaging host. Chrome starts it from the path in the manifest the app writes.
cp "$HOST_BIN" "$APP/Contents/MacOS/primitive-chrome-host"
# Debug CLI for the running app: Contents/MacOS/primitive-ctl chrome versions
cp "$BIN_DIR/primitive-ctl" "$APP/Contents/MacOS/primitive-ctl"
printf 'APPL????' > "$APP/Contents/PkgInfo"
if [[ $RELEASE -eq 1 ]]; then
  # Release: an update feed, and no path into this checkout.
  EXTRA_PLIST="  <key>SUFeedURL</key><string>${SPARKLE_FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>"
else
  # Developer build: the helper window can point at the unpacked extension; no update checks.
  # PrimitiveDevBuild turns on experimental settings (BuildInfo.isDev).
  EXTRA_PLIST="  <key>PrimitiveChromeExtensionPath</key><string>${EXTENSION_DIR}</string>
  <key>PrimitiveDevBuild</key><true/>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Primitive</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Primitive</string>
  <key>CFBundleDisplayName</key><string>Primitive</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
${EXTRA_PLIST}  <key>NSAppleEventsUsageDescription</key>
  <string>Primitive asks Google Chrome and System Events for your open tabs and windows so it can switch to the one you pick.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

echo "==> signing"
sign_all() {  # identity, extra codesign flags...
  local id="$1"; shift
  # Inside out: Sparkle's helpers, the framework, our helpers, then the bundle (which seals it).
  local fw="$APP/Contents/Frameworks/Sparkle.framework"
  for x in "$fw"/Versions/B/XPCServices/*.xpc "$fw"/Versions/B/Autoupdate "$fw"/Versions/B/Updater.app "$fw"; do
    [[ -e "$x" ]] && codesign --force --sign "$id" "$@" "$x"
  done
  codesign --force --sign "$id" "$@" --identifier "com.useprimitive.chrome-host" "$APP/Contents/MacOS/primitive-chrome-host"
  codesign --force --sign "$id" "$@" --identifier "com.useprimitive.ctl" "$APP/Contents/MacOS/primitive-ctl"
  codesign --force --sign "$id" "$@" --identifier "$BUNDLE_ID" --entitlements Primitive.entitlements "$APP"
}
if [[ $RELEASE -eq 1 ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application/ { print $2; exit }')"
  if [[ -z "$IDENTITY" ]]; then
    echo "error: no Developer ID Application certificate in the keychain." >&2
    echo "       The Apple Developer team's Account Holder has to create one (Xcode > Settings > Accounts > Manage Certificates)." >&2
    exit 1
  fi
  sign_all "$IDENTITY" --options runtime --timestamp 2>/dev/null
  echo "    signed with Developer ID, hardened runtime"
else
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ { print $2; exit }')"
if [[ -n "$IDENTITY" ]]; then
  sign_all "$IDENTITY" 2>/dev/null
  echo "    signed with an Apple Development identity"
else
  echo ""
  echo "    !! WARNING: no Apple Development identity found. Signing AD HOC: macOS will forget"
  echo "    !! Accessibility and Automation grants on every build."
  echo ""
  sign_all -
fi
fi
codesign --verify --strict "$APP"

stop_running() {
  if pgrep -f "Primitive.app/Contents/MacOS/Primitive" >/dev/null; then
    echo "==> quitting the running Primitive"
    pkill -f "Primitive.app/Contents/MacOS/Primitive" || true
    for _ in {1..50}; do
      pgrep -f "Primitive.app/Contents/MacOS/Primitive" >/dev/null || break
      sleep 0.1
    done
  fi
}

if [[ $RELEASE -eq 1 ]]; then
  echo "==> release build ready at $APP (not installed)"
  exit 0
fi

[[ $RUN -eq 1 ]] && stop_running

echo "==> installing to $DEST"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto "$APP" "$DEST"
# The app was called Lightspeed before it was renamed; don't leave the old copy behind.
OLD_APP="$HOME/Applications/Lightspeed.app"
if [[ -d "$OLD_APP" ]]; then
  echo "==> removing the old $OLD_APP"
  pkill -f "Lightspeed.app/Contents/MacOS/Lightspeed" || true
  rm -rf "$OLD_APP"
fi

if [[ $RUN -eq 1 ]]; then
  echo "==> launching"
  if (( ${#APP_ARGS[@]} )); then
    open -n "$DEST" --args "${APP_ARGS[@]}"
  else
    open "$DEST"
  fi
fi
echo "==> done"
