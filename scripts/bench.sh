#!/bin/bash
# ============================================================
#  StayLid — Read-Only Live Resource Benchmark
#
#  Measures live Memory, CPU %, Idle Wakeups, and Energy Impact
#  for a running StayLid instance and its active --watchdog child
#  (if any). Strictly read-only: never spawns recovery helpers
#  or mutates host power settings.
# ============================================================
set -euo pipefail

SAMPLES="${1:-4}"
INTERVAL="${2:-5}"

echo "=== StayLid Live Resource Benchmark ==="
echo "Machine: $(sysctl -n machdep.cpu.brand_string)"
echo "macOS:   $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo ""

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
