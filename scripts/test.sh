#!/bin/bash
# ============================================================
#  StayLid — Fast Offline Verification Suite
#
#  Runs five verification layers with zero host mutations:
#    0. Static Metadata, Bilingual Parity & Pure-Core Boundary Guards
#    1. Deterministic Regression Scenarios (virtual clock)
#    2. Step invariants over 25,000 seeded random traces
#    3. BFS model check over an abstraction of the reducer state
#    4. Shell, Sudoers Script, Owl Icon & Bilingual Integration Checks
#
#  Usage: ./scripts/test.sh
# ============================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Layer 0: Fast static metadata, localization parity & pure-core boundary checks
/usr/bin/plutil -lint "$PROJECT_DIR/Resources/Info.plist" >/dev/null
/usr/bin/plutil -lint "$PROJECT_DIR/Resources/en.lproj/InfoPlist.strings" >/dev/null
/usr/bin/plutil -lint "$PROJECT_DIR/Resources/zh-Hans.lproj/InfoPlist.strings" >/dev/null

python3 - "$PROJECT_DIR" <<'EOF'
import json, re, subprocess, sys
from pathlib import Path

root = Path(sys.argv[1])

def load_plist(rel: str) -> dict:
    raw = subprocess.check_output(
        ["/usr/bin/plutil", "-convert", "json", "-o", "-", str(root / rel)]
    )
    return json.loads(raw)

info = load_plist("Resources/Info.plist")
version = info["CFBundleShortVersionString"]

en_keys = sorted(load_plist("Resources/en.lproj/InfoPlist.strings").keys())
zh_keys = sorted(load_plist("Resources/zh-Hans.lproj/InfoPlist.strings").keys())
if en_keys != zh_keys:
    sys.exit(f"Localization key mismatch: en={en_keys} vs zh-Hans={zh_keys}")

for doc_name in ("README.md", "README_zh.md"):
    text = (root / doc_name).read_text(encoding="utf-8")
    for label, pattern in (
        ("version badge", r"version-v(\d+\.\d+\.\d+)-"),
        ("DMG filename", r"StayLid_v(\d+\.\d+\.\d+)\.dmg"),
    ):
        found = sorted(set(re.findall(pattern, text)))
        if found != [version]:
            sys.exit(f"{doc_name} {label} versions {found} must all match Info.plist ({version})")

core_src = (root / "Sources/StayLidCore.swift").read_text(encoding="utf-8")
imports = re.findall(
    r"(?:^|;)[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?|public|package|internal|fileprivate|private)[ \t]+)*"
    r"import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?([A-Za-z_][\w.]*)",
    core_src, re.MULTILINE)
if imports != ["Foundation"]:
    sys.exit(f"Sources/StayLidCore.swift must remain pure (import Foundation only); found: {imports}")

print(f"0. Static Guards (Info.plist v{version}, en/zh parity, README sync, pure-core imports): PASS")
EOF

# Compile core & shell verification binaries in parallel (zero warnings enforced)
swiftc -O -whole-module-optimization -swift-version 5 -warnings-as-errors -o "$WORK/verify-core" \
    "$PROJECT_DIR/Sources/StayLidCore.swift" \
    "$PROJECT_DIR/tests/verify/main.swift" &
PID_CORE=$!

# Prepare isolated shell library (strip @main AppDelegate, swap UserDefaults.standard -> MemDefaults)
python3 - "$PROJECT_DIR/Sources/StayLid.swift" "$WORK/shell_lib.swift" <<'EOF'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
s = s[:s.index("// MARK: - AppDelegate")]
s = s.replace("UserDefaults.standard", "ShellMemDefaults.d")
prefix = """
final class _MemDefaults: UserDefaults {
    var store: [String: Any] = [:]
    override func object(forKey k: String) -> Any? { store[k] }
    override func set(_ v: Any?, forKey k: String) { store[k] = v }
    override func removeObject(forKey k: String) { store[k] = nil }
    override func string(forKey k: String) -> String? { store[k] as? String }
}
enum ShellMemDefaults { static let d: UserDefaults = _MemDefaults(suiteName: nil)! }
"""
open(sys.argv[2], "w", encoding="utf-8").write(prefix + s)
EOF

swiftc -O -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos11.0" -o "$WORK/verify-shell" \
    "$PROJECT_DIR/Sources/StayLidCore.swift" \
    "$WORK/shell_lib.swift" \
    "$PROJECT_DIR/tests/verify/shell_checks.swift" \
    -framework Cocoa -framework SwiftUI -framework Carbon -framework IOKit -framework ServiceManagement -framework UserNotifications &
PID_SHELL=$!

CORE_COMPILE=0
SHELL_COMPILE=0
wait "$PID_CORE" || CORE_COMPILE=$?
wait "$PID_SHELL" || SHELL_COMPILE=$?

RESULT=0
if [ "$CORE_COMPILE" -eq 0 ]; then
    "$WORK/verify-core" || RESULT=1
else
    echo "Core verifier compilation failed (status $CORE_COMPILE)" >&2
    RESULT=1
fi
if [ "$SHELL_COMPILE" -eq 0 ]; then
    STAYLID_SRC="$PROJECT_DIR/Sources/StayLid.swift" "$WORK/verify-shell" || RESULT=1
else
    echo "Shell verifier compilation failed (status $SHELL_COMPILE)" >&2
    RESULT=1
fi
exit "$RESULT"
