# StayLid v1.1.1 Verification: Model Checking & Property-Based Testing

StayLid keeps its sleep, backlight, timer, low-battery/AC-Only, thermal-guard, power-off recovery, URL command parsing, shortcut validation, and uninstall decisions in a pure, zero-IO reducer (`Sources/StayLidCore.swift`). Both the shipping Universal Binary and `./scripts/test.sh` compile the **same `StayLidCore.swift`**, so the logic that is verified is the logic that ships.

**What this is, and what it is not.** Everything below is automated testing: **84 deterministic regression checks** (`S1`–`S84` + `S-UI1`–`S-UI4`), **25,000 seeded random traces** (**950,622 transitions**) plus **50,000 pure-helper property checks**, and a multi-core bit-packed breadth-first search (BFS) over a canonicalized finite abstraction of the reducer state. This is strong automated evidence — **not** a mathematical proof. It covers the pure reducer and helpers; the system-facing shell in `Sources/StayLid.swift` is covered by the **22 offline checks** in `tests/verify/shell_checks.swift` (sudoers scripts, AppleScript quoting, `CrashWatchdog.classify`, `CrashWatchdog.runLoop` over real pipes with an injected recovery callback, `WatchdogController` clean-disarm delivery against a `/bin/sh` stand-in, `Privileged.waitForSleepDisabled` with injected clock/reader, vnode-cached rule check benchmark, static OwlIcon cache, bilingual switching, `ManualEnableGate` reentry, macOS 11.0 CoreGlyphs SF Symbol catalog, `Power.thermalLevel`, and IOKit vs `pmset -g` benchmark).

---

## 1. Step Invariants (`I1`–`I28`)

Each step invariant is evaluated on every single transition by two engines in `tests/verify/main.swift`:

- **Property-Based Fuzzing**: 25,000 seeded random traces (**950,622 transitions**) exercising all 28 reducer event variants (including persisted pre-launch states, mid-trace relaunches, absolute deadlines, `extendTimer`, `setThermalGuard`, `thermalChanged`, AC-Only threshold `100`, non-interactive exits, stale power-off tokens, and separate battery/thermal consents), plus **50,000 randomized property checks** over `stepCustomMinutes`, `stepClockMinute`, `clampBatteryThreshold`, `deadlineForClockTime`, and `nextTimerWakeDelay`.
- **Multi-Core Bit-Packed BFS**: Packs each canonicalized reducer state into a 50-bit `UInt64` key (`FlatUInt64Set`, zero-allocation `StayLidEffectSink`, sharded level-synchronous parallel BFS across all CPU cores):
  - **3A (v1.0.2-domain speed benchmark)**: **130,354 abstract states / 3,722,002 transitions** in **~0.057 s** (**>100× faster** than v1.0.2's 5.80 s single-threaded BFS), plus bounded SafeOff reachability in **~0.001 s**.
  - **3B (v1.1 domain — Thermal Guard + AC-Only + Persisted Launch Seeds + Timer Expiry / Wake Matrix / Relaunch)**: **3,038,498 abstract states / 276,757,206 transitions** in **~4.50 s**, plus bounded SafeOff reachability in **~0.024 s** (`recovery=0`, `stuck=0`, `0` counterexamples).

Because `packCanonical` abstracts continuous timestamps into `{none, due, future}`, battery thresholds into `{0, 20, AC-Only}`, and battery levels into `{AC, ≤20%, 21–24%, ≥25%, unreadable}`, this is a finite abstraction rather than a formal bisimulation over arbitrary clock schedules.

| ID | Invariant | Category |
|---|---|---|
| **I1** | `restoreBacklight(wakeDisplay: true)` is never emitted while `lidClosed == true` | Safety |
| **I2** | Whenever `sleepNow` is emitted while closed & dimmed, `restoreBacklight(wakeDisplay: false)` precedes it in the same step | Safety |
| **I3** | A debounce firing before `pendingDimAt` never emits `dimBacklight` | Safety |
| **I4** | While `clamshellCausesSleep == false` (external-display clamshell mode), `dimBacklight` and `sleepNow` are never emitted | Safety |
| **I5** | Interactive exit (`Quit`) always clears `shouldRestoreOnLaunch`, `pauseReason`, and `deadline` | Safety |
| **I6** | No non-manual path (`launch`, `wake`, `batteryChanged`, `thermalChanged`, `restoreRetryFired`, `powerOffGraceElapsed`, etc.) ever emits `setSleepDisabled(true)` when `deadline <= now` | Safety |
| **I7** | While paused for low battery (`threshold > 0`), a `batteryChanged` reading on battery below `batteryResumePercent` (or any on-battery reading in AC-Only mode) never auto-resumes | Stability |
| **I8** | While paused for low battery (`threshold > 0`), an unreadable battery (`batteryChanged(nil)`) never auto-resumes (fails closed) | Safety |
| **I9** | Whenever `!isOn`, `idleAssertionHeld` is `false` | Safety |
| **I10** | From any non-`userQuit`, non-`uninstalled` terminating state, `powerOffGraceElapsed` with the latest token clears `terminating` | Recovery |
| **I11** | `uninstalled` transitions `false → true` only when `sleepConfirmedEnabled && ruleRemoved` | Safety |
| **I12** | From every busy state, a failed completion clears `op` (no stuck busy lock) | Recovery |
| **I13** | Whenever `backlightDimmed == true` while `!terminating && !uninstalled`, `lidWatcherActive` is `true` | Safety |
| **I14** | `isOn` and `pauseReason != nil` are never simultaneously true | Consistency |
| **I15** | `dimBacklight` is never emitted while `backlightDimmed == true` | Safety |
| **I16** | `batteryThreshold` always lies in `(0...80) ∪ {100}` (`100` = AC-Only) | Bounds |
| **I17** | `uninstalled == true` is absorbing (never re-enables, starts watchers, dims, or sleeps) | Safety |
| **I18** | Manual resume (`enableCompleted(true)` with `attempt == 0`) from a safety pause preserves an unexpired `deadline` when no replacement timer was supplied | Safety |
| **I19** | Non-interactive exit while `.enabling` with a pending absolute deadline & `beforeCleanup == true` persists that deadline (including expired ones, so relaunch never restores indefinitely) | Safety |
| **I20** | Non-interactive exit while `.disabling(.user)` or `.disabling(.timer)` is in flight clears `shouldRestoreOnLaunch` and `pauseReason` | Safety |
| **I21** | `requestEnable` with a non-positive `timerDuration` and `nil` deadline never emits `setSleepDisabled(true)` | Bounds |
| **I22** | Late `backlightDimResult(true)` arriving while `terminating` immediately emits `restoreBacklight` | Safety |
| **I23** | No non-manual path auto-resumes from a thermal pause (or in-flight thermal disable) while `thermal == .serious` and `thermalGuardEnabled` is on | Stability |
| **I24** | No non-manual path emits `setSleepDisabled(true)` while `thermal == .critical` and `thermalGuardEnabled` is on | Safety |
| **I25** | Whenever `isOn && !terminating && !uninstalled`, `powerWatcherActive`, `lidWatcherActive`, and `shouldRestoreOnLaunch` are all `true` | Consistency |
| **I26** | Whenever `isOn && thermalGuardEnabled && thermal != .critical`, `thermalArmed` is `true` | Safety |
| **I27** | Whenever `isOn && batteryThreshold > 0` on AC power, `batteryArmed` is `true` | Safety |
| **I28** | Whenever `!isOn && !isBusy && !terminating && pauseReason == nil && !shouldRestoreOnLaunch`, `deadline` is `nil` | Consistency |

---

## 2. Real Defects Found & Fixed in v1.1

In addition to the 5 defects caught in v1.0.1, our v1.1 invariant audit and three-way cross-model review (Claude Fable 5.2, Codex GPT-6.2 Sol, Claude Sonnet 5.5) uncovered and fixed **10 real defects**:

1. **B17 (`I18`, S69)**: Clicking **Resume Now** while paused for low battery with an active timer cleared `deadline` (`attempt == 0`), turning a timed session into an indefinite one.
2. **B18 (`I19`, S70)**: Non-interactive exit (`SIGTERM`/logout) while `.enabling` with a pending timer dropped the pending deadline when persisting `shouldRestoreOnLaunch` (or dropped an already-expired deadline into an untimed restore).
3. **B19 (`I20`, S71)**: Non-interactive exit while `.disabling(.user)` or `.disabling(.timer)` was still in flight left `shouldRestoreOnLaunch = true`, resurrecting an intentionally turned-off session on next login.
4. **B20 (`I21`, S72)**: `requestEnable(timerDuration: <= 0)` was not rejected when `timerDeadline == nil`.
5. **B21 (`I22`, S73)**: Late `backlightDimResult(true)` arriving during `terminating` left the screen dark without emitting `restoreBacklight`.
6. **B22 (S74)**: In-flight safety recovery failures attributed the failure notification to a restart instead of the safety pause, and a canceled logout while already paused re-sent a duplicate pause notification.
7. **Separate battery & thermal consent (S78)**: A single shared consent flag allowed confirming the thermal critical warning to silently disarm Low-Battery / AC-Only protection; split into independent `safetyConsent` and `thermalConsent` flags.
8. **`cancelSafetyPause` while active (S79)**: Calling `cancelSafetyPause` while `isOn` cleared the active timer and stopped `powerWatcherActive`; guarded with `!s.isOn`.
9. **Wake re-arm with unknown sleep reading (S80)**: `wake(sleepDisabled: nil, thermal: .serious)` skipped `checkSafety`, leaving `thermalArmed = false`; now runs `checkSafety` whenever `systemSync` could not run.
10. **Manual enable during launch-restore retry (S81)** & **URL Automation hardening (S77)**: Manual enable during a 2-second launch-restore retry gap now preserves an unexpired saved timer; malformed `staylid://` query parameters fail closed (`nil`) instead of becoming an untimed enable; rapid URL commands queue cleanly while an operation or alert is active; cold-launch `kAEGetURL` events are buffered in `applicationWillFinishLaunching`.

---

## 3. Historical Bug → Automated Check Mapping (`B1`–`B22`)

- **B1** Busy/disabled menu lockout (`I12`)
- **B2** Half-closed lid flicker (`I3` + S4)
- **B3** Black screen on wake after closed-lid auto-off (`I2` + S6)
- **B4** Waking screen inside a closed bag (`I1`)
- **B5** Timer disable failure losing deadline instead of retrying (S7)
- **B6** Display not ready on lid open losing dimmed state (`I13` + S5)
- **B7** External-display clamshell mode dimming or forcing sleep (`I4` + S9)
- **B8** Crash relaunch leaving active sleep unguarded or screen dimmed (S13)
- **B9** Reboot auto-restore vs manual quit intent clearing (`I5` + S24/S25)
- **B10** Failed `IOPMAssertion` creation never healed on sync (`I9` + S32)
- **B11** Low-battery permanent disable, hysteresis bounce, unreadable battery & failed retries (`I7`, `I8`, `I14`, `I27` + S10/S44/S51/S52/S67/S68)
- **B12** Power recovery during in-flight pause & consent reentry (S53 + Shell S50)
- **B13** Expired timer resurrecting after pause or reboot (`I6`, `I28` + S43/S65)
- **B14** Canceled logout/restart stuck in `terminating` / repeated power-off token (`I10` + S62)
- **B15** Uninstall succeeding without confirmed sleep restoration (`I11` + S64)
- **B16** External-display mode ending while lid stays closed (S9)
- **B17** Manual Resume Now wiping active timer (`I18` + S69)
- **B18** Non-interactive exit dropping pending timer on enable (`I19` + S70)
- **B19** Non-interactive exit resurrecting in-flight user/timer disable (`I20` + S71)
- **B20** Non-positive duration accepted on `requestEnable` (`I21` + S72)
- **B21** Late backlight dim completing during termination (`I22` + S73)
- **B22** Misattributed in-flight recovery failure & duplicate logout-grace pause notification (S74)

---

## 4. Not Covered

- **Live system mutation & AppKit runtime**: `pmset` mutations, `DisplayServices` private API calls, IOKit lid notifications, administrator dialogs, and real macOS window/URL launch delivery are not driven by the offline suite.
- **Crash-recovery watchdog end to end**: the real `--watchdog` child (`CrashWatchdog.runChild`), its `sudo -n pmset -a disablesleep 0` recovery after a crash or `kill -9`, and the `AppStore` code that arms/disarms it and schedules `DispatchSourceTimer` wakeups are not executed by the offline suite (running them would change the host's sleep setting). They require manual live testing.
- **Note on `staylid://` registration**: Because `CFBundleURLTypes` registers the `staylid` URL scheme in `Info.plist`, opening any `staylid://` link launches StayLid even when URL Automation is turned off (no URL command executes while it is off, though normal launch behavior still applies).
