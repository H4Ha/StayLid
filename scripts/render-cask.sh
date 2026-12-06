#!/bin/bash
set -euo pipefail

# Render a checksummed Homebrew Cask formula for StayLid from a built DMG + .sha256 file.
# Usage: ./scripts/render-cask.sh [path/to/StayLid_vX.Y.Z.dmg.sha256] [output.rb]

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export LC_ALL=C

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Error: invalid Info.plist version: $VERSION" >&2; exit 1; }

SHA_FILE="${1:-$ROOT/build/StayLid_v${VERSION}.dmg.sha256}"
OUT_FILE="${2:-$ROOT/build/staylid.rb}"
DMG="${SHA_FILE%.sha256}"

[[ $DMG != "$SHA_FILE" && -f $DMG && -f $SHA_FILE ]] || { echo "Error: DMG or SHA-256 file missing: $DMG / $SHA_FILE" >&2; exit 1; }

SHA=$(awk 'NR == 1 { print $1 } END { if (NR != 1) exit 1 }' "$SHA_FILE")
[[ $SHA =~ ^[0-9a-f]{64}$ ]] || { echo "Error: invalid single-line SHA-256 in $SHA_FILE" >&2; exit 1; }

ACTUAL=$(shasum -a 256 < "$DMG")
[[ ${ACTUAL%% *} == "$SHA" ]] || { echo "Error: DMG SHA-256 mismatch against $SHA_FILE" >&2; exit 1; }

mkdir -p "$(dirname "$OUT_FILE")"
TEMP=$(mktemp "${OUT_FILE}.XXXXXX")
trap 'rm -f "$TEMP"' EXIT
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHA256@/$SHA/g" \
    "$ROOT/packaging/homebrew/staylid.rb.in" > "$TEMP"
chmod 0644 "$TEMP"
python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$TEMP" "$OUT_FILE"

echo "✅ Rendered Homebrew Cask: $OUT_FILE (v${VERSION}, sha256=${SHA})"
