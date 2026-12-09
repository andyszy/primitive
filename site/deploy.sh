#!/bin/zsh
# Build site/public (the Primitive landing page) and deploy it to Vercel.
#   ./deploy.sh          -> preview deploy
#   ./deploy.sh --prod   -> production
# Needs a notarized build in App/dist (run App/release.sh first).
set -euo pipefail
SITE="${0:A:h}"
cd "$SITE"
python3 src/build.py >/dev/null
mkdir -p public && find public -mindepth 1 -maxdepth 1 ! -name .vercel -exec rm -rf {} +
cp primitive.html public/index.html
cp privacy.html aleph-mark-64.png aleph-mark-256.png public/

# The notarized app and the Sparkle feed, from App/release.sh.
DIST=../App/dist
DMG=$(ls -t "$DIST"/Primitive-*.dmg 2>/dev/null | head -1 || true)
[[ -n "$DMG" && -f "$DIST/appcast.xml" ]] || { echo "No DMG or appcast.xml in App/dist; run App/release.sh first" >&2; exit 1; }
# Every DMG and delta the feed names, so Sparkle can use deltas and older links still work.
cp "$DIST"/Primitive-*.dmg "$DIST/appcast.xml" public/
setopt local_options null_glob; for f in "$DIST"/*.delta; do cp "$f" public/; done
DMG_NAME=${DMG:t}

# The Chrome helper as an unpacked folder, until the Web Store listing is live.
# Unlike the store zip, this keeps the manifest "key", so the extension ID matches
# the one the app's native host allows.
HELPER_TMP=$(mktemp -d)
cp -R ../Chrome/extension "$HELPER_TMP/Primitive Helper"
find "$HELPER_TMP" -name .DS_Store -delete
(cd "$HELPER_TMP" && zip -qr -X "$SITE/public/primitive-helper.zip" "Primitive Helper")
rm -rf "$HELPER_TMP"

cat > public/vercel.json <<JSON
{
  "cleanUrls": true,
  "trailingSlash": false,
  "headers": [
    { "source": "/appcast.xml", "headers": [{ "key": "Cache-Control", "value": "no-cache" }] }
  ],
  "redirects": [
    { "source": "/(.*)", "has": [{ "type": "host", "value": "www.useprimitive.com" }], "destination": "https://useprimitive.com/\$1", "permanent": true },
    { "source": "/(.*)", "has": [{ "type": "host", "value": "useprimitive.app" }], "destination": "https://useprimitive.com/\$1", "permanent": true },
    { "source": "/(.*)", "has": [{ "type": "host", "value": "www.useprimitive.app" }], "destination": "https://useprimitive.com/\$1", "permanent": true },
    { "source": "/download", "destination": "/$DMG_NAME", "permanent": false },
    { "source": "/chrome-helper", "destination": "https://chromewebstore.google.com/detail/primitive-helper/phailjnlfbomocbdadcihdkegapcnheg", "permanent": false }
  ]
}
JSON
cd public
[[ -d .vercel ]] || vercel link --yes --project primitive --scope "${VERCEL_SCOPE:-andyszybalski}"
vercel deploy --yes --scope "${VERCEL_SCOPE:-andyszybalski}" "$@"
