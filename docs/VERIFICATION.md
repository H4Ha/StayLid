# StayLid Verification: Model Checking & Property-Based Testing

StayLid keeps its sleep, backlight, timer, low-battery, power-off recovery and uninstall decisions in a pure, zero-IO reducer (`Sources/StayLidCore.swift`). The shipping Universal Binary and the test suite (`./scripts/test.sh`) compile the **same `StayLidCore.swift`**, so the reducer that is tested is the reducer that ships.

**What this is, and what it is not.** Everything below is automated testing: 57 deterministic checks (53 across regression scenarios S1–S68, plus 4 pure UI-helper checks `S-UI1`–`S-UI4`), seeded random traces, and a breadth-first search (BFS) over a simplified model of the reducer's state. It is strong evidence, not a mathematical proof. It covers the reducer and pure UI helpers only. The shell in `Sources/StayLid.swift` (reading the lid, battery and `pmset` state, running `sudo`, timers, the non-activating panel, and the quit and uninstall flows) is not exercised, apart from the 13 script, icon, localization, `ManualEnableGate`, macOS 11.0 CoreGlyphs SF Symbol catalog, and read-only IOKit checks in `tests/verify/shell_checks.swift`.

---

## 1. Step Invariants

Each invariant is evaluated after every single transition by two engines in `tests/verify/main.swift`:

- **Fuzz**: 10,000 seeded random traces (**369,984 transitions**) exercising all 26 reducer event variants (`launch` starts each trace; the other 25, including `wake`, `displayWake`, and out-of-range thresholds `-5` / `95`, are drawn at random), with random success/failure results and time steps. Neither engine sends absolute timer deadlines (`requestEnable(timerDeadline:)`, `setTimer(deadline:)`); regression S63 covers them.
- **BFS**: a breadth-first search over a canonicalized abstraction of `StayLidState`. Timestamps are rebased relative to event time as none / future / due; the threshold is reduced to `0` or `20`; `lidClosed` is normalized to closed / not-closed; the power-off token is reduced to "latest" (`1` while terminating, `0` otherwise); display-only fields (`sessionStartedAt`, `timerTotalDuration`) are dropped; `batteryArmed` is reset while off (every path back on overwrites it); `dimFailures` is capped at `0...5` and zeroed while off, terminating or dimmed; dead fields are normalized on terminal `uninstalled` states; and battery readings are limited to five classes: AC, 15%, 22%, 25%, unreadable. Starting from 8 fresh-launch states, the BFS runs to completion (`head == queue.count`, failing if the 500,000-state limit were ever reached): **295,986 abstract states, 8,470,034 transitions**.

The BFS uses a smaller, hand-picked set of events than the fuzzer. For example, it does not send `extendTimer`, a non-interactive `exitCleanup`, an unreadable `systemSync(nil)`, an out-of-range threshold, a stale power-off token, a power-off grace event reporting that sleep is still disabled or unreadable, or an absolute timer deadline; `wake` and `powerOffRequested` carry only the current readings and `displayWake` only an unreadable lid; and every launch starts from a clean saved state. The "Checked by" column states which engines check each invariant.

| ID | Invariant | Category | Checked by |
|---|---|---|---|
| **I1** | `restoreBacklight(wakeDisplay: true)` is never emitted while `lidClosed == true` (never lights the screen inside a closed clamshell) | Safety | BFS + fuzz |
| **I2** | Whenever `sleepNow` is emitted while closed & dimmed, `restoreBacklight(wakeDisplay: false)` precedes it in the same step | Safety | BFS + fuzz |
| **I3** | A debounce firing before `pendingDimAt` (`lidDebounceFired`, or the `lidTick` the app sends when its debounce timer fires) never emits `dimBacklight` | Safety | BFS + fuzz |
| **I4** | While `clamshellCausesSleep == false` (external-display clamshell mode), `dimBacklight` and `sleepNow` are never emitted | Safety | BFS + fuzz |
| **I5** | Interactive exit (`Quit`) always clears `shouldRestoreOnLaunch`, `pausedForLowBattery`, and `deadline` | Safety | BFS + fuzz |
| **I6** | When `deadline <= now` and `!isOn`, a `batteryChanged` or `restoreRetryFired` event never re-enables StayLid | Safety | BFS + fuzz (plus regressions S43, S65) |
| **I7** | While paused with `threshold > 0`, a `batteryChanged` reading on battery below `threshold + 5` never auto-resumes. Lowering the threshold by hand resumes as soon as the battery is above the new threshold; that path is intentional and is not part of this invariant. | Stability | BFS + fuzz |
| **I8** | While paused with `threshold > 0`, an unreadable battery (`batteryChanged(nil)`) never auto-resumes (fails closed) | Safety | BFS + fuzz |
| **I9** | Whenever `!isOn`, `idleAssertionHeld` is `false` (no orphaned `PreventUserIdleSystemSleep` assertion) | Safety | BFS + fuzz |
| **I10** | From any `terminating` state left by a logout/restart request (without `userQuit` or `uninstalled`), the grace event carrying the latest token clears `terminating` | Recovery (one step) | BFS only |
| **I11** | `uninstalled` changes `false -> true` only when `sleepConfirmedEnabled && ruleRemoved` | Safety | BFS + fuzz |
| **I12** | From every busy state, a failed completion of the in-flight operation clears `op` (no stuck "Updating…"). A successful completion may start the documented follow-up operation (power returned while a low-battery pause was in flight). | Recovery (one step) | BFS only |
| **I13** | Whenever `backlightDimmed == true` while `!terminating && !uninstalled`, `lidWatcherActive` is `true` (no orphan black screen) | Safety | BFS + fuzz |
| **I14** | `isOn` and `pausedForLowBattery` are never both `true` | Consistency | BFS + fuzz |
| **I15** | `dimBacklight` is never emitted while `backlightDimmed == true` (never overwrites the saved brightness with `0`) | Safety | BFS + fuzz |
| **I16** | `batteryThreshold` stays within `0...80` | Bounds | Fuzz + Regression S66 (out-of-range input); re-checked on every BFS step |
| **I17** | `uninstalled == true` is absorbing: afterwards the reducer never turns on, starts a watcher, or emits `setSleepDisabled(true)`, `dimBacklight` or `sleepNow` | Safety | BFS + fuzz |

---

## 2. Defects Found

The fuzzer and the BFS caught three event-ordering defects in the first draft of `StayLidCore.swift`:

1. **I9: orphaned idle assertion** (found by the fuzzer)
   - *Trace*: `assertionResult(held: true)` arrives after `isOn` became `false`.
   - *Fix*: `StayLidCore.reduce` now immediately emits `.releaseIdleAssertion` and keeps `idleAssertionHeld = false` whenever a late assertion callback arrives while `!isOn || terminating`.
2. **I13: orphan black screen on late dim completion** (found by the BFS)
   - *Trace*: `backlightDimResult(ok: true)` arrives after `lidWatcherActive` stopped.
   - *Fix*: `backlightDimResult(ok: true)` now sets `lidWatcherActive = true` while `!terminating` and immediately emits `.restoreBacklight(wakeDisplay: true)` if the lid is already open.
3. **I17: uninstall leaving `lidWatcherActive` running** (found by the BFS)
   - *Trace*: `launch(on=true, lid=true)` → `backlightDimResult(ok: true)` → `uninstallCommit(true, true)`.
   - *Fix*: `uninstallCommit` now passes `restoreWhileClosed: true` to `stopProtection`, forces `lidWatcherActive = false`, and the top of `reduce` returns early once `uninstalled == true`.

Additional defects were found by independent review rather than by the automated tools:

4. **Saved timer expiring while a reboot auto-restore was retrying or in flight**
   - *Trace*: `launch` with a restore intent and a deadline a few seconds away → `enableCompleted(ok: false)` → `timerTick` after the deadline → `restoreRetryFired` → `enableCompleted(ok: true)`.
   - *Effect*: the tick cleared the expired deadline, so the retry turned StayLid on with no timer.
   - *Fix*: an expired `timerTick` while StayLid is off now always clears the restore intent, any low-battery pause and any pending restore together with the timer, and leaves the deadline alone while an enable is in flight so that `enableCompleted` turns straight off. Regression S65 covers four orders, including a manual enable that fails during the retry gap.
5. **Shell hardware/power sampling, consent reentry & absolute clock-time target**
   - `AppStore.dispatch` now samples fresh `Power.battery()`, `Power.lidClosed`, `Power.clamshellCausesSleep`, and `Privileged.anyRuleAvailable` before reduction, `.sleepNow` re-checks closed clamshell state before running `pmset sleepnow`, `ManualEnableGate` prevents Carbon hotkey reentry during modal alerts (tested by `S50` in `shell_checks.swift`), and "Until Time" preserves its absolute target across enable latency (tested by `S63`).

---

## 3. Historical Bug → Check Mapping

Each historical bug below (from `nosleep-mac` v1.5–v1.7 and StayLid v1.0.0–v1.0.2) is covered by at least one automated check in `tests/verify/main.swift` or `tests/verify/shell_checks.swift`: a step invariant from section 1, a deterministic regression scenario (`S…`), or both.

- **B1** Busy/disabled menu lockout (`I12`)
- **B2** Half-closed lid flicker (`I3` + Regression S4)
- **B3** Black screen on wake after closed-lid auto-off (`I2` + Regression S6)
- **B4** Waking screen inside a closed bag (`I1`)
- **B5** Timer disable failure losing deadline instead of retrying (Regression S7)
- **B6** Display not ready on lid open losing dimmed state (`I13` + Regression S5)
- **B7** External-display clamshell mode dimming or forcing sleep (`I4` + Regression S9)
- **B8** Crash relaunch leaving active sleep unguarded or screen dimmed (Regression S13)
- **B9** Reboot auto-restore vs manual quit intent clearing (`I5` + Regression S24/S25)
- **B10** Failed `IOPMAssertion` creation never healed on sync (Regression S32)
- **B11** Low-battery permanent disable, hysteresis bounce, unreadable battery & failed retries (`I7`, `I8`, `I14` + Regression S10/S44/S51/S52/S67/S68)
- **B12** Power recovery during in-flight low-battery pause & consent reentry (Regression S53 + Shell S50)
- **B13** Expired timer resurrecting after pause or reboot (`I6` + Regression S43/S65)
- **B14** Canceled logout/restart stuck in `terminating` / repeated power-off token (`I10` + Regression S62)
- **B15** Uninstall succeeding without confirmed sleep restoration (`I11` + Regression S64)
- **B16** External-display mode ending while lid stays closed (Regression S9)

---

## 4. Not Covered

- **Most of the shell (`Sources/StayLid.swift`)**: effect execution, reading live system state during transitions, the `sudo` and administrator dialogs, quit, uninstall, Carbon hotkey delivery during modals, and the SwiftUI panel have no behavioural tests (aside from `Privileged` script generation, `OwlIcon`, `AppLanguage`, `ManualEnableGate` S50, macOS 11.0 SF Symbol availability, and read-only IOKit checks in `tests/verify/shell_checks.swift`). The v1.0.0 simulator suite, which ran the app controller against in-memory fakes, was replaced by the reducer tests above.
- **Launches that start from saved state** (restore intent, low-battery pause, saved timer): regressions S24, S25 and S65 only; BFS launches from clean saved state.
- **Real hardware behaviour**: `DisplayServices`, IOKit lid notifications, and `pmset` mutations are not driven by the suite.
