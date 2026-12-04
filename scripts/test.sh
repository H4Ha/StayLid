#!/bin/bash
# ============================================================
#  StayLid — Offline Sandbox Scenario Test Suite
#
#  Compiles the real app logic from Sources/StayLid.swift with
#  in-memory fakes for the system layer (pmset, sudo, backlight,
#  sleep, alerts, notifications, preferences) and runs 60+
#  scenarios covering lid debounce, restore retries, timers,
#  low-battery pause/auto-resume, reboot restore, localization,
#  quit, and uninstall. Changes nothing on the host Mac.
#
#  Usage: ./scripts/test.sh
# ============================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
python3 "$PROJECT_DIR/tests/sim/make_sim.py" "$PROJECT_DIR/Sources/StayLid.swift" "$WORK/app_sim.swift" "$WORK" >/dev/null
swiftc -swift-version 5 -o "$WORK/staylid-sim" "$WORK/app_sim.swift" \
    "$PROJECT_DIR/tests/sim/fakes.swift" "$PROJECT_DIR/tests/sim/main.swift" \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications
"$WORK/staylid-sim" "$WORK"
