#!/bin/bash
# Builds the Chrome Web Store zip: Chrome/store/dist/lightspeed-helper-<version>.zip
# The source manifest keeps "key" (it pins the unpacked extension ID); the zip must not have it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../extension"
VERSION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$SRC/manifest.json")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp -R "$SRC" "$TMP/extension"
find "$TMP/extension" -name '.DS_Store' -delete
python3 -I - "$TMP/extension/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]
m = json.load(open(p))
m.pop("key", None)
with open(p, "w") as f:
    json.dump(m, f, indent=2)
    f.write("\n")
PY
mkdir -p "$HERE/dist"
OUT="$HERE/dist/lightspeed-helper-$VERSION.zip"
rm -f "$OUT"
(cd "$TMP/extension" && zip -qr -X "$OUT" .)
echo "$OUT"
