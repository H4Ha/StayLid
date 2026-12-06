#!/bin/bash
set -euo pipefail

# Render a Homebrew Cask formula for StayLid from a built DMG + .sha256 file.
# Usage: ./scripts/render-cask.sh [path/to/StayLid_vX.Y.Z.dmg.sha256] [output.rb]

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")
SHA_FILE="${1:-$ROOT/build/StayLid_v${VERSION}.dmg.sha256}"
OUT_FILE="${2:-$ROOT/packaging/homebrew/staylid.rb}"

if [ ! -f "$SHA_FILE" ]; then
    echo "Error: SHA-256 file not found: $SHA_FILE" >&2
    exit 1
fi

SHA=$(awk '{print $1}' "$SHA_FILE")
echo "$SHA" | grep -Eq '^[0-9a-f]{64}$' || { echo "Error: invalid SHA-256 in $SHA_FILE" >&2; exit 1; }

cat > "$OUT_FILE" <<EOF
cask "staylid" do
  version "${VERSION}"
  sha256 "${SHA}"

  url "https://github.com/H4Ha/StayLid/releases/download/v#{version}/StayLid_v#{version}.dmg"
  name "StayLid"
  desc "Keep your MacBook running safely with the lid closed and the display off"
  homepage "https://github.com/H4Ha/StayLid"

  depends_on macos: ">= :big_sur"

  app "StayLid.app"
  binary "#{appdir}/StayLid.app/Contents/MacOS/StayLid", target: "staylid"

  zap trash: [
    "~/Library/Application Support/StayLid",
    "~/Library/Logs/StayLid.log",
    "~/Library/Logs/StayLid.log.old",
    "~/Library/Preferences/io.github.h4ha.staylid.plist",
  ]
end
EOF

echo "✅ Rendered Homebrew Cask: $OUT_FILE (v${VERSION}, sha256=${SHA})"
