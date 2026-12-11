# Changelog

All notable changes to StayLid are documented in this file.

## [1.5.0] - 2026-12-10

### Added
- **Standalone Root Wake Helper & Dual-Mode Authorization (`[Experimental]`)**:
  - Added Foundation-free Universal standalone root helper (`Sources/WakeHelperShared.swift` + `Sources/StayLidWakeHelper.swift`, installed at `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` with `root:wheel 0555`, hard 20s lifetime bound, root-only transaction lock, strict UTF-8 argument parsing, `SUDO_UID` binding, pure CoreFoundation `CFArray?` snapshot decoding, postcondition-verified cancel, and a 14-code one-to-one exit table).
  - Replaced legacy `--wake-helper` app-binary invocation with `DualModeWakeSchedulerBackend` and `WakeHelperVerifier` (verifying directory chain, symlink safety, ownership/mode, and live `CC_SHA256` digest on every wake call, with D3 compatible-digest support).
  - **Mode 1 (default)** keeps `/etc/sudoers.d/staylid-<uid>` unchanged (`pmset -a disablesleep 0/1` only) and runs `/usr/bin/env -i <helper>` via interactive administrator prompt; **Mode 2 (explicit opt-in)** appends `NOSETENV: sha256:<digest>` rules pinned to exact 10-digit epoch globs and literal UID, failing closed without modal fallback if the rule or helper digest is outdated.
  - Upgraded `Privileged.RuleState` (`absent`, `pmsetOnly`, `pmsetPlusWake(digest:)`, `unrecognized`) behind the existing `kqueue` vnode cache so Mode 2 users never lose their core sleep toggle across app updates.
  - Hardened root install and uninstall scripts with `umask 077`, explicit `PATH`, bounded root-owned copy (`/usr/bin/head -c 16777216`), clean-environment SHA-256 verification, `okdir` chain checks, and uninstall helper recovery when owned wakes exist.
  - Updated `scripts/build.sh` to sign the standalone helper with `-o runtime`, pin its SHA-256 into the app at compile time, sign the outer `.app` without `--deep`, and enforce final digest, `otool -L` (no Foundation/AppKit), and `nm -u` (no `exec*`/`posix_spawn*`/`fork`/`system`/`popen`/`dlopen`) stakes.
- **3-Step First-Run Setup Guide & Existing-User Upgrade Card**:
  - Added a 100% lazy native macOS 11+ wide-split 3-step onboarding window (`700×472pt`, `256pt` static-gradient brand stage + `444pt` content pane, deallocated on close, Light/Dark adaptive, Reduce Motion respectful, bilingual EN/ZH): Step 1 unified setup card (sleep-toggle rule, Wake Helper, opt-in passwordless wake switch defaulting OFF, plus clickable Alerts / Open at Login / Command Line capsules with Homebrew detection & AI prompt copy), Step 2 interactive 4-mode switcher with live stage previews, and Step 3 low-battery / display / lock / Scheduled Wake **Only while plugged in** preferences.
  - Added a minimalist, dismissible 1-step Wake Helper upgrade card in the `336pt` menu bar panel for existing users, plus Wake Helper status/Install/Update, rule-backed Mode 2, and **Only while plugged in** controls in **Settings → Automation** and a **Setup Guide** entry in **Settings → General** and **About**.
- **Opt-In Battery-Allowed Scheduled Wake (`[Experimental]`)**:
  - Kept scheduled wakes plugged-in by default (**Only while plugged in** on, matching Daily Schedule), while allowing opt-in battery wakes when turned off in **Settings → Automation** (strictly above `max(batteryThreshold, 20%)` with Low-Battery Pause not set to Plugged-in Only, normal/fair thermal pressure, unknown power sources still fail-closed, and battery holds capped at 30 minutes).
  - Exposed read-only `scheduled_wake_allow_battery` in `staylid status --json` (`schema_version: 1`; cannot be mutated via CLI, socket, or `staylid://` URL).
- **Expanded Verification & Graduation Matrix**:
  - Added Layer 0 single-dispatch guard for `setAllowScheduledWakeOnBattery`, Layer 0b host-arch helper stakes, deterministic regressions `S135`–`S145` (146 total), invariants `I80`–`I85` (85 total), 55-bit Layer 3D BFS (`581,080` states / `18,461,144` transitions with non-vacuous battery hold/lease/linger counts and L1/L2/L3 liveness; `2,940,936` states / `174,123,816` transitions across 3A–3D), and Shell Checks 54–61 (61 total offline shell/security checks).
  - Added the 4 battery RTC hardware cases (`10`–`13`) and 9 live root wake-helper checks alongside the original 9 Apple Silicon RTC hardware cases in `docs/VERIFICATION.md` §4 (`staylid wake` remains `[Experimental]` until live hardware evidence is recorded).

## [1.4.0] - 2026-12-10

### Added
- **CLI Linger Cooldown & Ownerless Disable Recovery (v1.3.0 foundation)**:
  - Pure state-machine 60-second default CLI linger window (capped at `maxCliLingerSeconds`, monotonic-clock anchored) keeps the Mac awake seamlessly between sequential shell tool calls from coding agents without re-toggling `pmset`.
  - Ownerless-disable recovery tracks failed disables and unconfirmed rollbacks and retries normal sleep on a bounded 2, 5, 15, and 30 second schedule.
  - Atomic `ownershipGeneration` boundaries for `disable`, `sleep`, and `off --if-idle` recheck ownership at the automatic disable or sleep commit and during idle-only Off.
- **Session Leases, JSON Status & Hook Support**:
  - Incarnation-scoped, dual-expiry (`--ttl` sliding + `--max-ttl` hard) `staylid lease acquire|renew|release|list` with optional PID anchoring through a generation-bound `SharedPIDWatcher` (`kqueue EVFILT_PROC` + `proc_pidinfo` live identity checks).
  - `staylid status --json` (schema v1) for machine-readable state, active leases, linger countdowns, and scheduled wake visibility.
  - Ready-to-use agent hook templates and workflows in `docs/AGENTS.md`.
- **Process Tree & Process Group Watching (`staylid watch --tree` / `--pgid`)**:
  - Tracks dynamically forked child trees and POSIX process groups via `kqueue` `NOTE_EXIT|NOTE_FORK` plus non-truncating `libproc` enumeration with same-UID and live `ProcessIdentity` checks, 256-PID cap, and explicit `coverage_incomplete` reporting.
- **Experimental Closed-Lid Hardware RTC Scheduled Wake (`staylid wake`, `[Experimental]`)**:
  - Added experimental `staylid wake --at <ISO8601>` and `staylid wake --in <duration>` syntax, plus `staylid wake list` and `staylid wake cancel`. The default backend refuses hardware scheduling until a separate root-controlled helper is wired into production. The implementation checks positive AC, thermal state, watchdog readiness, an OS-bounded DarkWake bridge, and a `[-5s, +90s]` admission window before a hold, and revokes inherited AC-scoped leases when the scope ends.
  - Graduation requires a verified privileged backend and recorded evidence for all nine Apple Silicon cases in `docs/VERIFICATION.md`.
- **4-Pillar Quality & Performance Engineering**:
  - Added `FastJSONWriter`, fixed-width UTF-8 `formatISO8601UTC`, zero-copy UTF-8 `parseStrictISO8601`, direct UTF-8 `CLIProtocol.parseWireKV`, and unified `bench.sh --micro` / `--live` modes (exploratory hot-path gains up to `28.0×` on `formatISO8601UTC` and `25.2×` on typed `StatusJSONBuilder.encode`).
  - Reduced production Swift codebase by `2,552` lines (`-22.0%`, `11,596 → 9,044`) while preserving 100% of features, bilingual EN/ZH copy, and zero-IO `Foundation`-only `StayLidCore.swift`.
  - Expanded automated verification to **135 deterministic regressions (`S1`–`S134`)**, **63 property/fuzz suites (`B1`–`B63`)**, **79 step invariants (`I1`–`I79`)**, **4-layer multi-core BFS (`2,647,204` states / `164,500,672` transitions in `4.57s`)**, and **53 offline shell/security checks**.
  - Added `docs/QUALITY_CHALLENGE.md` and light/dark benchmark charts (`docs/benchmarks-v1.4.0-{light,dark}.svg`).

### Fixed
- Resolved a real `I76` counterexample discovered by Layer 3D exhaustive BFS (`576` illegal states) where `wakeHoldStarted` could bypass an active user `pendingRestore` retry while `userHeld` remained true.
- Fixed journal temporary file-descriptor leak on write/fsync failure, late RTC admission checks that reject unordered clock samples, Unicode edge-whitespace compatibility in ISO-8601/wire parsing, and `JSONSerialization.isValidJSONObject` validation on legacy dictionary status callers.

## [1.2.3] - 2026-12-06
- Added Keep Display Awake while open and a Lock Screen shortcut. Organized Settings into Power, Automation, and General tabs, and hardened display-assertion cleanup.
