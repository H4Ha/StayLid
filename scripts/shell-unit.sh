#!/bin/bash
# ============================================================
#  StayLid — macOS shell compilation unit
#
#  Sources/Shell/*.swift are ONE Swift file kept in parts. This script joins
#  them, in the order listed in Sources/Shell/ORDER, into <dir>/StayLid.swift.
#  build.sh, test.sh and bench.sh compile only that joined file, so:
#    - file-scope `private` is shared by every part, as in the old single file;
#    - each part holds only whole top-level declarations;
#    - the joined file is always named StayLid.swift (private symbol names use it).
#  The #sourceLocation line before each part makes compiler messages name the part.
#
#  Usage: ./scripts/shell-unit.sh <dir>/StayLid.swift
# ============================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: shell-unit.sh <dir>/StayLid.swift}"
if [ "$(basename "$OUT")" != "StayLid.swift" ]; then
    echo "The shell unit must be named StayLid.swift (private symbol names depend on it)" >&2
    exit 1
fi
SHELL_DIR="$PROJECT_DIR/Sources/Shell"
mkdir -p "$(dirname "$OUT")"
: > "$OUT"
while IFS= read -r NAME; do
    if [[ ! "$NAME" =~ ^[A-Z][A-Za-z0-9]*\.swift$ ]] || [ ! -f "$SHELL_DIR/$NAME" ]; then
        echo "Sources/Shell/ORDER lists a missing or badly named part: '$NAME'" >&2
        exit 1
    fi
    printf '#sourceLocation(file: "Sources/Shell/%s", line: 1)\n' "$NAME" >> "$OUT"
    cat "$SHELL_DIR/$NAME" >> "$OUT"
done < "$SHELL_DIR/ORDER"
if [ -n "${NAME:-}" ]; then
    echo "Sources/Shell/ORDER must end with a newline" >&2
    exit 1
fi
