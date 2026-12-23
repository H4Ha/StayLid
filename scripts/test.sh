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

SHELL_UNIT="$WORK/unit/StayLid.swift"
"$PROJECT_DIR/scripts/shell-unit.sh" "$SHELL_UNIT"

python3 - "$PROJECT_DIR" "$SHELL_UNIT" <<'EOF'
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

allowed_helper_imports = {"Darwin", "CoreFoundation", "IOKit", "IOKit.pwr_mgt"}
for rel_helper in ("Sources/WakeHelperShared.swift", "Sources/StayLidWakeHelper.swift"):
    h_src = (root / rel_helper).read_text(encoding="utf-8")
    h_imports = re.findall(
        r"(?:^|;)[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?|public|package|internal|fileprivate|private)[ \t]+)*"
        r"import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?([A-Za-z_][\w.]*)",
        h_src, re.MULTILINE)
    if not h_imports or not set(h_imports).issubset(allowed_helper_imports):
        sys.exit(f"{rel_helper} imports must be subset of {sorted(allowed_helper_imports)}; found: {h_imports}")

digest_default_src = (root / "Sources/WakeHelperDigestDefault.swift").read_text(encoding="utf-8")
if not re.search(r"static\s+let\s+expectedSHA256\s*:\s*String\?\s*=\s*nil\b", digest_default_src):
    sys.exit("Sources/WakeHelperDigestDefault.swift must declare `static let expectedSHA256: String? = nil`")

# MARKED EDIT (2026-12-23, shell split): the shell is Sources/Shell/*.swift, joined by scripts/shell-unit.sh.
# Every count below is unchanged and runs over the joined unit, so it covers every shell part at once.
shell_dir = root / "Sources/Shell"
order_text = (shell_dir / "ORDER").read_text(encoding="utf-8")
order = order_text.split("\n")[:-1]
if not order or not order_text.endswith("\n") or len(set(order)) != len(order) \
        or any(not re.fullmatch(r"[A-Z][A-Za-z0-9]*\.swift", n) for n in order):
    sys.exit("Sources/Shell/ORDER must list every shell part once, one Name.swift per line, ending with a newline")
if order[-1] != "AppDelegate.swift":
    sys.exit("Sources/Shell/ORDER must end with AppDelegate.swift (the only part left out of the shell test library)")
known_swift = {"Sources/StayLidCore.swift", "Sources/StayLidWakeHelper.swift", "Sources/WakeHelperDigestDefault.swift",
               "Sources/WakeHelperShared.swift", "tests/verify/main.swift", "tests/verify/shell_checks.swift"}
known_swift |= {f"Sources/Shell/{n}" for n in order}
found_swift = {p.relative_to(root).as_posix()
               for top in root.iterdir() if top.is_file() or (top.name != "build" and not top.name.startswith("."))
               for p in ([top] if top.is_file() else top.rglob("*")) if p.name.endswith(".swift")}
if found_swift != known_swift:
    sys.exit(f"Swift files that are unregistered (not in Sources/Shell/ORDER or the fixed list) or missing: {sorted(found_swift ^ known_swift)}")
parts = {}
for n in order:
    parts[n] = (shell_dir / n).read_bytes().decode("utf-8")
    if not parts[n].endswith("\n") or "#sourceLocation" in parts[n]:
        sys.exit(f"Sources/Shell/{n} must end with a newline and must not contain #sourceLocation")
app_src = "".join(f'#sourceLocation(file: "Sources/Shell/{n}", line: 1)\n{parts[n]}' for n in order)
if Path(sys.argv[2]).read_bytes() != app_src.encode("utf-8"):
    sys.exit("scripts/shell-unit.sh output differs from the parts listed in Sources/Shell/ORDER")
store_src = parts.get("AppStore.swift", "")

bat_wake_rx = r"\.setAllowScheduledWakeOnBattery\s*\("
bat_wake_dispatches = re.findall(bat_wake_rx, app_src)
if len(bat_wake_dispatches) != 1 or len(re.findall(bat_wake_rx, store_src)) != 1:
    sys.exit(f"Sources/Shell/*.swift must dispatch .setAllowScheduledWakeOnBattery(...) in exactly 1 place, in AppStore.swift; found {len(bat_wake_dispatches)}")
setter_refs = re.findall(r"\bsetScheduledWakeOnlyWhilePluggedIn\s*\(", app_src)
setter_ui_calls = re.findall(r"set:\s*\{\s*store\.setScheduledWakeOnlyWhilePluggedIn\(\$0\)\s*\}", app_src)
if len(setter_refs) != 3 or len(setter_ui_calls) != 2:
    sys.exit(f"Sources/Shell/*.swift must reference setScheduledWakeOnlyWhilePluggedIn exactly 3 times (1 definition + 2 switch bindings); found {len(setter_refs)} refs / {len(setter_ui_calls)} switch bindings")
min_bat_rx = r"(?<!\w)\.setScheduledWakeMinBattery\s*\("
min_bat_dispatches = re.findall(min_bat_rx, app_src)
if len(min_bat_dispatches) != 1 or len(re.findall(min_bat_rx, store_src)) != 1:
    sys.exit(f"Sources/Shell/*.swift must dispatch .setScheduledWakeMinBattery(...) in exactly 1 place, in AppStore.swift; found {len(min_bat_dispatches)}")
min_bat_refs = re.findall(r"\bsetScheduledWakeMinBattery\s*\(", app_src)
min_bat_ui_calls = re.findall(r"store\.setScheduledWakeMinBattery\(\$0\)", app_src)
if len(min_bat_refs) != 4 or len(min_bat_ui_calls) != 2:
    sys.exit(f"Sources/Shell/*.swift must reference setScheduledWakeMinBattery exactly 4 times (1 enum dispatch + 1 definition + 2 UI bindings); found {len(min_bat_refs)} refs / {len(min_bat_ui_calls)} UI bindings")
therm_cut_rx = r"(?<!\w)\.setScheduledWakeStopOnSeriousThermal\s*\("
therm_cut_dispatches = re.findall(therm_cut_rx, app_src)
if len(therm_cut_dispatches) != 1 or len(re.findall(therm_cut_rx, store_src)) != 1:
    sys.exit(f"Sources/Shell/*.swift must dispatch .setScheduledWakeStopOnSeriousThermal(...) in exactly 1 place, in AppStore.swift; found {len(therm_cut_dispatches)}")
therm_cut_refs = re.findall(r"\bsetScheduledWakeStopOnSeriousThermal\s*\(", app_src)
therm_cut_ui_calls = re.findall(r"store\.setScheduledWakeStopOnSeriousThermal\(\$0\)", app_src)
if len(therm_cut_refs) != 4 or len(therm_cut_ui_calls) != 2:
    sys.exit(f"Sources/Shell/*.swift must reference setScheduledWakeStopOnSeriousThermal exactly 4 times (1 enum dispatch + 1 definition + 2 UI bindings); found {len(therm_cut_refs)} refs / {len(therm_cut_ui_calls)} UI bindings")
for src_file in sorted((root / "Sources").rglob("*.swift")):
    txt = src_file.read_text(encoding="utf-8")
    for forbidden in ("maxBatteryHoldSeconds", "effectiveHoldSeconds", "clampActiveHoldForBatteryIfNeeded"):
        if forbidden in txt:
            sys.exit(f"{src_file.name} must not contain removed battery hold cap symbol `{forbidden}`")

print(f"0. Static Guards (Info.plist v{version}, en/zh parity, README sync, pure-core & helper imports, nil digest default, single battery-wake dispatch): PASS")
EOF

# Layer 0b: Compile host-arch wake helper, enforce otool/nm stakes & unprivileged exit 77 check (v1.5.0 spec B12.5-B12.6)
swiftc -O -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos11.0" \
    -o "$WORK/staylid-wake-helper" \
    "$PROJECT_DIR/Sources/WakeHelperShared.swift" \
    "$PROJECT_DIR/Sources/StayLidWakeHelper.swift" \
    -framework CoreFoundation -framework IOKit
HELPER_LINKS="$(otool -L "$WORK/staylid-wake-helper")"
if grep -E '/Foundation\.framework|/AppKit\.framework|/Cocoa\.framework|/SwiftUI\.framework|libswiftFoundation' <<< "$HELPER_LINKS" >&2; then
    echo "Wake helper links a forbidden framework" >&2
    exit 1
fi

HELPER_IMPORTS="$(nm -u "$WORK/staylid-wake-helper")"
if grep -E '(^|[^A-Za-z0-9_])_?(exec[a-z]*|posix_spawn[a-z]*|fork|vfork|system|popen|dlopen)([^A-Za-z0-9_]|$)' <<< "$HELPER_IMPORTS" >&2; then
    echo "Wake helper imports a forbidden process-spawning or dlopen symbol" >&2
    exit 1
fi
if [ "$(id -u)" -ne 0 ]; then
    HELPER_STDERR="$WORK/helper.stderr"
    HELPER_STDOUT="$WORK/helper.stdout"
    set +e
    "$WORK/staylid-wake-helper" >"$HELPER_STDOUT" 2>"$HELPER_STDERR"
    HELPER_RC=$?
    set -e
    if [ "$HELPER_RC" -ne 77 ] || [ -s "$HELPER_STDOUT" ] || [ "$(cat "$HELPER_STDERR")" != "helper_not_root" ] || [ "$(wc -c < "$HELPER_STDERR" | tr -d ' ')" -ne 16 ]; then
        echo "Unprivileged wake helper check failed: rc=$HELPER_RC stdout=$(cat "$HELPER_STDOUT") stderr=$(cat "$HELPER_STDERR")" >&2
        exit 1
    fi
    echo "0b. Wake Helper Stakes (no Foundation/AppKit, no exec/spawn/dlopen, unprivileged exit 77 + helper_not_root): PASS"
else
    echo "0b. Wake Helper Stakes (no Foundation/AppKit, no exec/spawn/dlopen; unprivileged exit 77 skipped because running as root): PASS"
fi

# Layer 0c: every shell part must hold only whole top-level declarations (parse only, no type check)
SHELL_PARTS=()
while IFS= read -r PART; do SHELL_PARTS+=("$PROJECT_DIR/Sources/Shell/$PART"); done < "$PROJECT_DIR/Sources/Shell/ORDER"
swiftc -parse -parse-as-library "${SHELL_PARTS[@]}"
echo "0c. Shell Parts (${#SHELL_PARTS[@]} files, each parses on its own): PASS"

# Compile core & shell verification binaries in parallel (zero warnings enforced)
swiftc -O -whole-module-optimization -swift-version 5 -warnings-as-errors -o "$WORK/verify-core" \
    "$PROJECT_DIR/Sources/StayLidCore.swift" \
    "$PROJECT_DIR/tests/verify/main.swift" &
PID_CORE=$!

# Prepare isolated shell library (strip @main AppDelegate, swap UserDefaults.standard -> MemDefaults)
python3 - "$SHELL_UNIT" "$WORK/shell_lib.swift" <<'EOF'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
# MARKED EDIT (2026-12-23, shell split): the part left out must be exactly AppDelegate.swift, the last part.
marker = "// MARK: - AppDelegate"
last_part = '#sourceLocation(file: "Sources/Shell/AppDelegate.swift", line: 1)\n'
if s.count(marker) != 1 or s.count(last_part) != 1 or s.index(marker) != s.index(last_part) + len(last_part):
    sys.exit("`// MARK: - AppDelegate` must appear once, as the first line of Sources/Shell/AppDelegate.swift")
s = s[:s.index(marker)]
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
    "$PROJECT_DIR/Sources/WakeHelperShared.swift" \
    "$PROJECT_DIR/Sources/WakeHelperDigestDefault.swift" \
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
    STAYLID_ROOT="$PROJECT_DIR" STAYLID_SRC="$SHELL_UNIT" "$WORK/verify-shell" || RESULT=1
else
    echo "Shell verifier compilation failed (status $SHELL_COMPILE)" >&2
    RESULT=1
fi
exit "$RESULT"
