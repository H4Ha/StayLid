#!/bin/bash
# ============================================================
#  StayLid — Read-Only Resource & Hot-Path Microbenchmark
#
#  1. Production hot-path microbenchmarks (--micro or default):
#     Compiles StayLidCore.swift + the shell parts before AppStore (-O) in a temp
#     directory and measures ISO-8601 formatting/parsing, JSON
#     status encoding, duration parsing, wire KV parsing, and
#     scratch-reusing libproc PID listing.
#  2. Live resource benchmark (default, or --live [samples] [interval]):
#     Measures live Memory, CPU %, Idle Wakeups, and Energy Impact
#     for a running StayLid instance and its active --watchdog child.
#
#  Strictly read-only: never spawns recovery helpers or mutates
#  host power settings.
# ============================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="all"
SAMPLES="4"
INTERVAL="5"

case "${1:-}" in
    --micro) MODE="micro" ;;
    --live)  MODE="live"; SAMPLES="${2:-4}"; INTERVAL="${3:-5}" ;;
    *)       SAMPLES="${1:-4}"; INTERVAL="${2:-5}" ;;
esac

echo "=== StayLid Benchmark ==="
echo "Machine: $(sysctl -n machdep.cpu.brand_string)"
echo "macOS:   $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo ""

if [ "$MODE" = "all" ] || [ "$MODE" = "micro" ]; then
    echo "--- Production Hot-Path Microbenchmarks (-O, zero host mutations) ---"
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    "$ROOT/scripts/shell-unit.sh" "$TMP_DIR/unit/StayLid.swift"
    awk '/^\/\/ MARK: - AppStore$/{exit} {print}' "$TMP_DIR/unit/StayLid.swift" > "$TMP_DIR/shell_lib.swift"
    cat > "$TMP_DIR/main.swift" <<'EOF'
import Foundation

func measure(_ name: String, iters: Int, _ body: () -> Int) {
    var acc = 0
    for _ in 0..<min(1000, max(10, iters / 10)) { acc &+= body() }
    let t0 = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<iters { acc &+= body() }
    let t1 = DispatchTime.now().uptimeNanoseconds
    let totalMs = Double(t1 - t0) / 1_000_000.0
    let nsPerOp = Double(t1 - t0) / Double(iters)
    let padded = name.padding(toLength: 42, withPad: " ", startingAt: 0)
    print("  \(padded) " + String(format: "%10.1f ns/op  (%7.2f ms / %d iters)", nsPerOp, totalMs, iters))
    print("  \(name) checksum=\(acc)")
}

let requestedSeed = Int(ProcessInfo.processInfo.environment["STAYLID_BENCH_SEED"] ?? "17") ?? 17
let pidMod = (requestedSeed % 59 + 59) % 59
print("  fixture_seed=\(pidMod)")
let epoch = 1_796_900_000 + Int64(pidMod)
measure("ScheduledWakeStore.formatISO8601UTC", iters: 100_000) {
    Int(ScheduledWakeStore.formatISO8601UTC(epoch).utf8.dropFirst(17).first ?? 0)
}

let isoSample = String(ScheduledWakeStore.formatISO8601UTC(epoch).dropLast()) + "+08:00"
measure("ScheduledWakeStore.parseStrictISO8601", iters: 100_000) {
    Int(ScheduledWakeStore.parseStrictISO8601(isoSample) ?? 0)
}

var st = StayLidState()
st.isOn = true; st.userHeld = true; st.wakeHoldActive = true; st.confirmedAC = true
st.battery = BatteryReading(onBattery: false, percent: 87, isCharging: true, minutesRemaining: 42)
let wallEpoch = Double(epoch)
let intEpoch = Int(epoch)
let leases: [CLIServer.LeaseSnapshot] = (0..<32).map { (i: Int) -> CLIServer.LeaseSnapshot in
    CLIServer.LeaseSnapshot(kind: "keyed", key: "lease-bench-\(i)", incarnation: "0123456789abcdef0123456789abcdef",
                            label: "build-job-\(i)", pid: pid_t(1000 + i), slidingRemainingSec: 300, hardRemainingSec: 3600,
                            lingerSec: 60, acquiredAtWall: intEpoch, coverageIncomplete: false, acScoped: i % 2 == 0)
}
let wakeRecords: [(record: ScheduledWakeRecord, osPresent: Bool?)] = (0..<73).map { (i: Int) -> (record: ScheduledWakeRecord, osPresent: Bool?) in
    let active = i < 9
    let r = ScheduledWakeRecord(id: String(format: "wake-%012x", i), targetEpochSec: epoch + Int64(i * 600),
                                holdSec: 300, label: "nightly-job-\(i)", owner: "io.github.h4ha.staylid.uid.501",
                                status: active ? .scheduled : .fired, reason: active ? nil : "completed",
                                createdAt: epoch - 100_000, resolvedAt: active ? nil : epoch - 50_000)
    return (r, active)
}

measure("StatusJSONBuilder.encode(32L+73W, typed)", iters: 2_000) {
    let encoded = StatusJSONBuilder.encode(state: st, leases: leases, admissionGeneration: 42, confirmedAC: true,
                                           scheduledWakeRecords: wakeRecords, now: wallEpoch + 100)
    return encoded.utf8.count &+ Int(encoded.utf8.last ?? 0)
}

let durSample = "2h30m\(10 + (pidMod % 49))s"
measure("StayLidCore.parseDurationSeconds", iters: 200_000) {
    StayLidCore.parseDurationSeconds(durSample) ?? 0
}

var scratch = [pid_t](repeating: 0, count: 256)
measure("ProcessScopeWatcher.listPIDs(128, scratch)", iters: 50_000) {
    let res = ProcessScopeWatcher.listPIDs(target: 42, scratch: &scratch, initialCapacity: 256) { _, buf, bytes in
        let n = min(128, Int(bytes) / MemoryLayout<pid_t>.stride)
        if let p = buf?.assumingMemoryBound(to: pid_t.self) {
            for i in 0..<n { p[i] = pid_t(1000 + i) }
        }
        return Int32(n)
    }
    if case .pids(let list) = res { return list.count &+ Int(list.last ?? 0) }
    return 0
}

let wireSample = "key=build-\(pidMod) ttl=600 max_ttl=3600 linger=60 json=1 -- compile-all"[...]
measure("CLIProtocol.parseWireKV(5 pairs+label)", iters: 200_000) {
    var hits = 0
    let res = CLIProtocol.parseWireKV(wireSample, allowLabel: true, rejectDuplicates: true) { k, v in
        hits &+= k.utf8.count &+ v.utf8.count
        return nil
    }
    return hits &+ res.label.utf8.count
}
EOF
    swiftc -O -swift-version 5 -warnings-as-errors \
        -framework Cocoa -framework IOKit -framework Carbon -framework ServiceManagement -framework UserNotifications \
        "$ROOT/Sources/StayLidCore.swift" "$ROOT/Sources/WakeHelperShared.swift" "$ROOT/Sources/WakeHelperDigestDefault.swift" "$TMP_DIR/shell_lib.swift" "$TMP_DIR/main.swift" \
        -o "$TMP_DIR/bench-micro"
    "$TMP_DIR/bench-micro"
    echo ""
fi

if [ "$MODE" = "all" ] || [ "$MODE" = "live" ]; then
    MAIN_PID=""
    for p in $(pgrep -x StayLid || true); do
        case "$(ps -o args= -p "$p" 2>/dev/null || true)" in
            *" --watchdog"*) ;;
            *) MAIN_PID="$p"; break ;;
        esac
    done

    if [ -n "$MAIN_PID" ]; then
        echo "--- Running StayLid (PID $MAIN_PID) ---"
        ps -o pid,rss,pcpu,time,command -p "$MAIN_PID"
        echo ""
        echo "Sampling top ($SAMPLES samples x ${INTERVAL}s):"
        top -l "$SAMPLES" -s "$INTERVAL" -pid "$MAIN_PID" -stats pid,cpu,mem,idlew,power | grep -E "PID|$MAIN_PID" || true

        WD_PID="$(pgrep -P "$MAIN_PID" -x StayLid | head -n 1 || true)"
        echo ""
        if [ -n "$WD_PID" ]; then
            echo "--- Active Watchdog Child (PID $WD_PID) ---"
            ps -o pid,rss,pcpu,time,command -p "$WD_PID"
            top -l 3 -s 2 -pid "$WD_PID" -stats pid,cpu,mem,idlew,power | grep -E "PID|$WD_PID" || true
        else
            echo "--- Watchdog Child ---"
            echo "No active --watchdog child (StayLid is currently Off or Paused; enable StayLid to observe the on-demand helper)."
        fi
    else
        echo "No running StayLid process found. Launch StayLid first to measure live resource footprint."
    fi
fi
