# Changelog

All notable changes to StayLid are documented in this file.

## [1.4.0] - 2026-12-10

### Added
- **CLI Linger Cooldown & Ownerless Disable Recovery (v1.3.0 foundation)**:
  - Pure state-machine 60-second default CLI linger window (capped at `maxCliLingerSeconds`, monotonic-clock anchored) keeps the Mac awake seamlessly between sequential shell tool calls from coding agents without re-toggling `pmset`.
  - Bounded exponential-backoff ownerless disable recovery (`maxOwnerlessDisableRetries`) prevents phantom sleep-disabled states after transient failures or unconfirmed rollbacks.
  - Atomic `ownershipGeneration` boundaries for `disable`, `sleep`, and `off --if-idle` prevent concurrent lease revocations.
- **Session Leases, JSON Status & Hook Support**:
  - Incarnation-scoped, dual-expiry (`--ttl` sliding + `--max-ttl` hard) `staylid lease acquire|renew|release|list` backed by a generation-bound `SharedPIDWatcher` (`kqueue EVFILT_PROC` + `proc_pidinfo` live identity checks).
  - `staylid status --json` (schema v1) for machine-readable state, active leases, linger countdowns, and scheduled wake visibility.
  - Ready-to-use agent hook templates and workflows in `docs/AGENTS.md`.
- **Process Tree & Process Group Watching (`staylid watch --tree` / `--pgid`)**:
  - Tracks dynamically forked child trees and POSIX process groups via `kqueue` `NOTE_EXIT|NOTE_FORK` plus non-truncating `libproc` enumeration with same-UID and live `ProcessIdentity` checks, 256-PID cap, and explicit `coverage_incomplete` reporting.
- **Experimental Closed-Lid Hardware RTC Scheduled Wake (`staylid wake`, `[Experimental]`)**:
  - `staylid wake add|list|cancel` schedules typed absolute UTC `kIOPMAutoWakeOrPowerOn` events with strict interactive admin authorization (zero sudoers expansion beyond `disablesleep 0/1`), per-UID cap (8 active), horizon/hold validation, narrow `[-5s, +90s]` admission window, fail-closed positive AC (`kIOPSACPowerValue`) + thermal + watchdog arming gates, 10s OS-bounded `kIOPMAssertNetworkClientActive` DarkWake bridge, and continuous AC-scoped revocation across inherited CLI leases.
  - Remains labeled `[Experimental]` until a root-controlled privileged helper is installed, wired into production, and validated across all 9 Apple Silicon graduation cases in `docs/VERIFICATION.md`.
- **4-Pillar Quality & Performance Engineering**:
  - Added `FastJSONWriter`, fixed-width UTF-8 `formatISO8601UTC`, zero-copy UTF-8 `parseStrictISO8601`, direct UTF-8 `CLIProtocol.parseWireKV`, and unified `bench.sh --micro` / `--live` modes (exploratory hot-path gains up to `28.0×` on `formatISO8601UTC` and `25.2×` on typed `StatusJSONBuilder.encode`).
  - Reduced production Swift codebase by `2,552` lines (`-22.0%`, `11,596 → 9,044`) while preserving 100% of features, bilingual EN/ZH copy, and zero-IO `Foundation`-only `StayLidCore.swift`.
  - Expanded automated verification to **135 deterministic regressions (`S1`–`S134`)**, **63 property/fuzz suites (`B1`–`B63`)**, **79 step invariants (`I1`–`I79`)**, **4-layer multi-core BFS (`2,647,204` states / `164,500,672` transitions in `4.57s`)**, and **53 offline shell/security checks**.
  - Added `docs/QUALITY_CHALLENGE.md` and light/dark benchmark charts (`docs/benchmarks-v1.4.0-{light,dark}.svg`).

### Fixed
- Resolved a real `I76` counterexample discovered by Layer 3D exhaustive BFS (`576` illegal states) where `wakeHoldStarted` could bypass an active user `pendingRestore` retry while `userHeld` remained true.
- Fixed journal temporary file-descriptor leak on write/fsync failure, NaN-safe RTC admission window bounds, Unicode edge-whitespace compatibility in ISO-8601/wire parsing, and `JSONSerialization.isValidJSONObject` validation on legacy dictionary status callers.

## [1.2.3] - 2026-12-06
- Added CLI automation (`staylid on|off|status|run|watch`), private Unix domain socket with `getpeereid` UID verification, crash-recovery `--watchdog`, Daily Schedule, Thermal Guard, Low-Battery/AC-Only protection, Lock on Lid Close, Keep Display Awake, bilingual EN/ZH Control Center UI, and Universal Binary (`arm64` + `x86_64`) DMG packaging.
