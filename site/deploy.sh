#!/bin/zsh
# Build site/public (the Primitive landing page) and deploy it to Vercel.
#   ./deploy.sh          -> preview deploy
#   ./deploy.sh --prod   -> production
set -euo pipefail
cd "${0:A:h}"
python3 src/build.py >/dev/null
mkdir -p public && find public -mindepth 1 -maxdepth 1 ! -name .vercel -exec rm -rf {} +
cp primitive.html public/index.html
cp privacy.html aleph-mark-64.png aleph-mark-256.png public/
cat > public/vercel.json <<'JSON'
{
  "cleanUrls": true,
  "trailingSlash": false,
  "redirects": [
    { "source": "/(.*)", "has": [{ "type": "host", "value": "www.useprimitive.com" }], "destination": "https://useprimitive.com/$1", "permanent": true },
    { "source": "/(.*)", "has": [{ "type": "host", "value": "useprimitive.app" }], "destination": "https://useprimitive.com/$1", "permanent": true },
    { "source": "/(.*)", "has": [{ "type": "host", "value": "www.useprimitive.app" }], "destination": "https://useprimitive.com/$1", "permanent": true }
  ]
}
JSON
cd public
[[ -d .vercel ]] || vercel link --yes --project primitive --scope "${VERCEL_SCOPE:-andyszybalski}"
vercel deploy --yes --scope "${VERCEL_SCOPE:-andyszybalski}" "$@"
