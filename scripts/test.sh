#!/bin/bash
# ============================================================
#  StayLid — Fast Offline Verification Suite
#
#  Runs four verification layers with zero host mutations:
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

# Compile core & shell verification binaries in parallel
swiftc -O -whole-module-optimization -swift-version 5 -o "$WORK/verify-core" \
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

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos11.0" -o "$WORK/verify-shell" \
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
