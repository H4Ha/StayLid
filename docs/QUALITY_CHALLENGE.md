# StayLid v1.4.0 — 4-Pillar Quality Challenge Report

Baseline commit: `ed94a51` (StayLid v1.4.0) on Apple M1 (8 cores, macOS 27.2.1).
All measurements below are reproducible locally via `./scripts/test.sh`, `./scripts/bench.sh --micro`, and `./scripts/build.sh` with zero host mutations and `-warnings-as-errors`.

---

## Pillar 1 — Make This Faster (Production Hot Paths + Formal Verification)

### 1A. Production Hot-Path Microbenchmarks (`./scripts/bench.sh --micro`, `-O`)

| Hot Path | Baseline (`ed94a51`) | Post-Challenge | Speedup | Root-Cause Optimization |
|---|---:|---:|---:|---|
| `ScheduledWakeStore.formatISO8601UTC` (100k iters) | `9,971.4 ns/op` | `144.2 ns/op` | **69.2×** | Replaced `ISO8601DateFormatter` ObjC bridge with Howard Hinnant civil-from-days stack-buffer UTF-8 formatter (`withISO8601UTCBytes`) |
| `StatusJSONBuilder.encode(32L+73W)` (2k iters) | `2,225,877.6 ns/op` | `48,341.7 ns/op` | **46.0×** | Replaced `[String: Any]` + `JSONSerialization` with zero-ObjC-bridge `FastJSONWriter`, slice-memcpy escaping, and direct typed `scheduledWakeRecords` encoding |
| `ScheduledWakeStore.parseStrictISO8601` (100k iters) | `553.2 ns/op` | `18.2 ns/op` | **30.4×** | Zero-copy contiguous UTF-8 byte parser + leap-year calendar validation + civil-to-days arithmetic |
| `ProcessScopeWatcher.listPIDs(128)` (50k iters) | `1,013.1 ns/op` | `92.5 ns/op` | **11.0×** | Reusable scratch buffer (`scratch: inout [pid_t]` / lock-guarded `sharedScratch`) eliminating repeated heap allocation & doubling on every poll |
| `CLIProtocol.parseWireKV` (5 pairs + label, 200k iters) | `3,036.6 ns/op` | `503.4 ns/op` | **6.0×** | Direct UTF-8 index scanning replacing Foundation `range(of:)` + `[Substring]` split allocations |
| `StayLidCore.parseDurationSeconds` (200k iters) | `54.3 ns/op` | `20.2 ns/op` | **2.7×** | Unified `@inline(__always) parseDurationASCII` contiguous UTF-8 fast path |

### 1B. Exhaustive 4-Layer BFS Model Checker & Property Suite (`./scripts/test.sh`, `-O -whole-module-optimization`)

Zero weakened checks and **expanded** state-space coverage (`+145,664` states, `+4,624,764` transitions, `+12` step invariants `I68`–`I79`, `+10` property suites `B54`–`B63`):

| Verification Layer | Baseline (`ed94a51`) | Post-Challenge | Delta / Speedup |
|---|---:|---:|---|
| Layer 3A (v1.0.2 domain: `73,074` states / `2,050,306` trans) | `0.0632 s` | `0.0540 s` | **1.17×** vs `ed94a51` (**107.4×** vs v1.0.2 `5.80 s`) |
| Layer 3B (v1.1 thermal+AC: `1,601,986` states / `129,643,562` trans) | `6.5706 s` | `3.5522 s` | **1.85× faster** while enforcing `I1`–`I79` (+12 invariants) |
| Layer 3C (v1.3.0 composition: `684,796` states / `23,968,804` trans) | `1.1150 s` | `0.6977 s` | **1.60× faster** while enforcing `I1`–`I79` (+12 invariants) |
| Layer 3D (v1.4.0 wake-hold: `141,684` → **`287,348`** states / `4.21M` → **`8.84M`** trans) | `0.1838 s` (4.21M trans) | `0.2444 s` (**8.84M** trans) | **1.58× faster/transition** at **2.03× larger** 54-bit state space |
| Combined 4-Layer BFS total | `7.9326 s` (159.88M trans) | `4.5483 s` (**164.50M** trans) | **1.74× faster** wall time (**1.79×** throughput: `36.2M` trans/s) |
| Full `verify-core` wall time (Layers 1 + 2 + 3A–3D) | `8.2632 s` | `5.6236 s` | **1.47× faster** including 5,000-sample DST oracle `B63` & `I68`–`I79` |

Key formal-verifier optimizations:
- Eliminated heap `[OffReason]` array allocations in `unpackCanonical`, `unpackV130`, and `unpackV140` via `@inline(__always) decodeOffReason`.
- Unified single-pass SplitMix64 mixing (`FlatUInt64Set.mix`) shared between shard selection (`mixed >> 61`) and open-addressed table lookup (`mixed & mask`), eliminating redundant hashing per transition.
- Expanded 3A/3B register neighbor dedup from 4 slots (`r0`–`r3`) to 8 slots (`r0`–`r7`) and added 4-slot register dedup to 3C/3D.
- Split `checkStepInvariantsCode` into an effect-bitmask-guarded, single-`switch` `checkEventAndEffectInvariants` and a lifecycle-branching (`uninstalled` / `terminating` / hot running) `checkAfterStateInvariants`.
- Short-circuited `StayLidCore.reduceInto` `defer` guard (`s.displayAssertionHeld && !s.shouldHoldDisplayAssertion`) and parallelized the 25,000-trace property fuzzer across CPU cores.

---

## Pillar 2 — Structural Codebase Reduction (Zero Dropped Features, Idiomatic Swift)

| File | Baseline (`ed94a51`) | Post-Challenge | Net Delta | % Change |
|---|---:|---:|---:|---:|
| `Sources/StayLid.swift` | `9,958` lines | `7,459` lines | **`-2,499` lines** | **-25.1%** |
| `Sources/StayLidCore.swift` | `1,638` lines | `1,557` lines | **`-81` lines** | **-4.9%** |
| **Total Production Swift** | **`11,596` lines** | **`9,016` lines** | **`-2,580` lines** | **-22.2%** |

Major structural deduplications (strictly idiomatic Swift — zero unreadable minification, zero dropped features, 100% en/zh localization parity, 100% CLI flag/output compatibility, `import Foundation`-only core preserved):
- **Moved test-only `MockWakeSchedulerBackend`** (`71` lines) out of production `Sources/StayLid.swift` into `tests/verify/shell_checks.swift`.
- **Unified wire parsing & JSON serialization**: replaced duplicated token-splitting loops and `[String: Any]` + `JSONSerialization` dictionaries across `CLIServer`, `ScheduledWakeCoordinator`, `StatusJSONBuilder`, and `AppStore.handleWakeWireCommand` with shared `CLIProtocol.parseWireKV` and `FastJSONWriter`.
- **Unified `ProcessScopeWatcher` & `CLIClient`**: merged duplicate tree/PGID attach & reconcile paths (`attachCandidate`, `reconcileTracked`), unified `runWatch` `.tree`/`.pgid` branches, shared `CLIProtocol` POSIX helpers (`setCloexec`, `setNonblock`, `keventEINTR`, `randomHex`), unified `runLeaseSubcommand` option/duration parsing, and extracted `runWakeOneShot` / `runLeaseMutation` / `moveFDAboveStdio`.
- **Unified `ScheduledWakeStore` & `ScheduledWakeCoordinator`**: extracted transactional rollback wrapper `transactLocked`, `validateAddLocked`, `insertRecord`, `updateSingleRecord`, `osPresence`, `partialOrDirectError`, `checkPreEnableGates`, and `InteractiveWakeSchedulerBackend.runAdminOp`.
- **Unified `AppStore` & SwiftUI views**: extracted `setWatchdogDisarmGate`, `checkWakeAdmissionWindow`, `resolvePendingWake`, `syncServerOwnership`, `rescheduleWork`, `abortWake`, shared `SwitchPill`, `HomePage.warningBanner`, and `SettingsPage.scheduleStepper`; removed legacy design-doc attribution comments.
- **Unified `StayLidCore.swift` helpers**: merged `parseDurationMinutes`/`parseDurationSeconds` ASCII fast paths into `parseDurationASCII`, merged key/incarnation validators into `isValidASCIIToken`, and extracted `dropAllCliLeases` / `admitCliLeasesIfNeeded`.

*(Note on deletion ceiling: StayLid is already a dense, zero-dependency single-app codebase containing 33 SF Symbols, complete bilingual EN/ZH UI copy, full AppKit/SwiftUI panel management, Unix-socket IPC, kqueue process watchers, and a 2-phase scheduled-wake coordinator. Cutting further toward 35%–50% would require either dropping user features or obfuscating code via semicolon minification, which is explicitly rejected.)*

---

## Pillar 3 — Every Historical Bug Class Encoded as a Permanent Property Test

All existing deterministic regressions (`S1`–`S134`), property suites (`B1`–`B53`), and shell checks (`Checks 1–50`) remain 100% intact. Ten new randomized core property suites (`B54`–`B63`, `+20,045` helper checks → `153,676` total) and three new randomized shell/protocol/store provers (`Checks 51–53`) permanently encode every historical defect class from `v1.0` through `v1.4.0`:

| Historical Bug Class (v1.0 → v1.4.0) | Permanent Property Test / Fuzzer | Coverage |
|---|---|---|
| Timer expiry disabling sleep despite concurrent CLI / schedule / wake owner | `B54` (`tests/verify/main.swift`) | 500 random owner combinations |
| Idle-only `OFF IF_IDLE` (`cancelCliLinger`) disabling active owners or failing on recovery | `B55` (`tests/verify/main.swift`) | 500 random owner/linger/recovery states |
| `disableSkippedDueToAdmission` leaving phantom ownerless `isOn` or dropping user Off | `B56` (`tests/verify/main.swift`) | 500 random `.disabling` + admission combos |
| Wall-clock NTP/DST jumps corrupting CLI linger cooldown expiry | `B57` (`tests/verify/main.swift`) | 500 random `±24h` wall jumps vs monotonic clock |
| Ownerless disable failure backoff monotonicity, retry cap & zero `userHeld` synthesis | `B58` (`tests/verify/main.swift`) | 500 full failure-to-exhaustion chains |
| Unconfirmed enable rollback adopting `userHeld` instead of ownerless recovery | `B59` (`tests/verify/main.swift`) | 500 user & wake-scoped rollback-failure trials |
| `hardwareSampled` / `batteryChanged` non-fail-closed `confirmedAC` resolution | `B60` (`tests/verify/main.swift`) | 1,000 random `(explicit, battery)` pairs |
| AC-loss / critical thermal / unreadable battery evicting regular non-AC owners | `B61` (`tests/verify/main.swift`) | 500 mixed regular + AC-scoped ownership states |
| Open-lid `Keep Display Awake` assertion leaking across lid close / dim / exit / stale callbacks | `B62` (`tests/verify/main.swift`) | 500 multi-event mutual-exclusion trials |
| DST spring-forward / fall-back schedule windows, clock deadlines, duration & label edge cases | `B63` (`tests/verify/main.swift`) | 5,000 multi-TZ DST + 1,000 parser/sanitizer differential checks |
| 512B/1024B CRLF wire framing overflow, embedded CR, JSON escaping, 64 KiB reply ceiling, ISO-8601 leap/TZ bugs | `Check 51` (`tests/verify/shell_checks.swift`) | 18 socketpair framing boundaries, 500 JSON strings, worst-case 32L+73W bound, 2,000 ISO-8601 round-trips |
| `CLIServer` ownership-generation monotonicity, `listPIDs` scratch-reuse / zero-with-errno / `EOVERFLOW`, self-watch exclusion | `Check 52` (`tests/verify/shell_checks.swift`) | 100 ownership transitions + 40 randomized PID lists + error injections |
| `ScheduledWakeStore` journal bijectivity, 9-record writer/loader active-cap equivalence & off-main AppKit-free `adminRunner` | `Check 53` (`tests/verify/shell_checks.swift`) | 300-step randomized journal state machine + background-thread backend check |

---

## Pillar 4 — Implicit Invariants Discovered, Formally Checked & Counterexample Resolved

Twelve newly identified implicit invariants (`I68`–`I79`) were encoded directly into `checkStepInvariantsCode` and verified across **25,000 random traces (`949,719` transitions)** and **all 4 exhaustive BFS layers (`2,647,204` states / `164,500,672` transitions)**:

| ID | Newly Discovered Implicit Invariant | Result Across 2.65M States / 164.5M Transitions |
|---|---|---|
| **I68** | Clean `enableCompleted(ok: false, rollbackConfirmed: true)` leaves no `wakeHoldActive`, `acScopedCliLeaseCount`, `cliLingerDeadline`, `cliLingerAcScoped`, or `ownerlessDisableFailedReason` | **0 counterexamples** (verified) |
| **I69** | Unconfirmed `enableCompleted(ok: false, rollbackConfirmed: false)` enters ownerless recovery (`isOn && isRecoveringOwnerlessDisable`), never synthesizes `userHeld`, and clears wake/CLI/schedule/restore intent | **0 counterexamples** (verified) |
| **I70** | `cliLingerAcScoped` requires active `cliLingerDeadline`, `confirmedAC`, steady `isOn && !isBusy`, and zero non-linger owners | **0 counterexamples** (verified) |
| **I71** | Any active AC-scoped wake ownership (`hasAcScopedWakeOwnership`) while running always keeps `powerWatcherActive == true` | **0 counterexamples** (verified) |
| **I72** | `thermal == .critical` while running never leaves `hasAcScopedWakeOwnership == true` (independent of `thermalGuardEnabled`) | **0 counterexamples** (verified) |
| **I73** | `batteryThreshold > 0 && battery == nil` while running never leaves `hasAcScopedWakeOwnership == true` | **0 counterexamples** (verified) |
| **I74** | `requestDisable` clears all AC-scoped wake ownership (`wakeHoldActive`, `acScopedCliLeaseCount`, `cliLingerAcScoped`) and never emits `sleepNow` | **0 counterexamples** (verified) |
| **I75** | Every reducer-initiated drop of `acScopedCliLeaseCount` (outside `cliLeaseChanged` / `disableSkippedDueToAdmission`) emits `.dropAcScopedWakeLeases` or `.dropCliLeases` | **0 counterexamples** (verified) |
| **I76** | `.enabling(..., wakeScoped: true)` never coexists with `userHeld`, `isPaused`, or `terminating` | **COUNTEREXAMPLE FOUND → FIXED → 0 counterexamples** (see below) |
| **I77** | `isPaused` never coexists with `hasAcScopedWakeOwnership` | **0 counterexamples** (verified) |
| **I78** | Confirmed `uninstallCommit(true, true)` zeroes all wake-hold, CLI lease, user, schedule, recovery, and busy state | **0 counterexamples** (verified) |
| **I79** | Fresh `cliLingerDeadline` never exceeds `now + maxCliLingerSeconds`; repeated ownerless `.disabling` failures advance `disableRetryAttempt` monotonically by `1` up to `maxOwnerlessDisableRetries` | **0 counterexamples** (verified) |

### Real Counterexample Found by Layer 3D (`I76`) & Root-Cause Fix

- **Counterexample trace:** From a reachable state where `isOn == false`, `op == nil`, `userHeld == true`, `shouldRestoreOnLaunch == true`, and `pendingRestore != nil` (an in-flight 2-second user restore retry after an earlier failed enable), receiving `.wakeHoldStarted(ruleAvailable: true, watchdogArmed: true)` bypassed the busy guard, cancelled `pendingRestore`, and launched `.enabling(..., attempt: 0, wakeScoped: true)` while `userHeld == true`. If that wake-scoped enable subsequently failed or lost AC, it could wipe the user's pending restore intent or roll back `SleepDisabled` despite active `userHeld`.
- **Root-cause fix:**
  1. `Sources/StayLidCore.swift` (`case .wakeHoldStarted`): added `s.pendingRestore == nil` to the fail-closed pre-enable guard.
  2. `Sources/StayLid.swift` (`AppStore.wakeCoordinator.isAppBusyOrPaused` & `onWakeHoldAdmitted`): added `s.state.pendingRestore == nil` so scheduled wakes cleanly decline (`app_busy_or_paused`) while a user restore retry is pending.
  3. `tests/verify/main.swift`: updated `I66` pre-enable gate oracle and expanded Layer 3D to a **54-bit** abstraction adding `batteryThreshold` (`0` vs `20`), verifying **287,348 states / 8,838,000 transitions** with **0 counterexamples** across all `I1`–`I79` (eliminating all 576 illegal `wakeScoped + userHeld` states).
