# StayLid Verification: Model Checking & Property-Based Testing

StayLid keeps its sleep, backlight, timer, low-battery/AC-Only, thermal-guard, power-off recovery, manual blackout, unplug reminder, lock-on-lid-close, one-shot "Until Lid Reopens", daily schedule, CLI lease ownership, session summary, URL command parsing, shortcut validation, and uninstall decisions in a pure, zero-IO reducer (`Sources/StayLidCore.swift`). Both the shipping Universal Binary and `./scripts/test.sh` compile the **same `StayLidCore.swift`**, so the logic that is verified is the logic that ships.

**What this is, and what it is not.** Everything below is automated testing: **101 deterministic regression checks** (`S1`–`S101`), **25,000 seeded random traces** (**950,089 transitions**) plus **112,507 pure-helper & bug-regression property checks** (`B1`–`B34`), and a three-layer multi-core bit-packed breadth-first search (BFS) over canonicalized finite abstractions of the core reducer state (**3,655,972 abstract states / 262,115,516 transitions** total in **~5.8 s**). This is strong automated evidence — **not** a mathematical proof. It covers the pure reducer and helpers; the system-facing shell in `Sources/StayLid.swift` is covered by the **32 offline checks** in `tests/verify/shell_checks.swift` (sudoers scripts, AppleScript quoting, `CrashWatchdog.classify`, `CrashWatchdog.runLoop` over real pipes with an injected recovery callback, `WatchdogController` clean-disarm delivery against a `/bin/sh` stand-in, `Privileged.waitForSleepDisabled` with injected clock/reader, vnode-cached rule check benchmark, static OwlIcon cache, bilingual switching, `ManualEnableGate` reentry, macOS 11.0 CoreGlyphs SF Symbol catalog across all 32 symbols, `Power.thermalLevel`, IOKit vs `pmset -g` benchmark, real Unix domain socket `CLIServer`/`CLIClient` permissions/peer-UID/generation-guarded deferred-ack/EOF-release/cancellation, pipe-gated `CLIClient.PIDWatcher` kqueue exit detection, fail-closed Homebrew Cask template validation, `CLIInstaller` managed/external symlink/wrapper detection & bilingual AI Agent prompt checks, and `Notifications` sound policy & lock-screen preview category checks).

---

## 1. Step Invariants (`I1`–`I44`)

Each step invariant is evaluated on every single transition by two engines in `tests/verify/main.swift`:

- **Property-Based Fuzzing (`B1`–`B34`, `I1`–`I44`)**: 25,000 seeded random traces (**950,089 transitions**) exercising all reducer event variants (including persisted pre-launch states via `persistedPauseReason`, mid-trace relaunches, absolute deadlines, `extendTimer`, `setThermalGuard`, `thermalChanged`, AC-Only threshold `100`, non-interactive exits, stale power-off tokens, separate battery/thermal consents, manual blackout, one-shot until-lid-reopens, lock-on-lid-close, unplug reminder, `setSchedule`, `scheduleTick`, `cliLeaseChanged`, `claimManualHold`, and randomized `wake` schedule windows), plus **112,507 randomized property checks** covering every fixed v1.2 bug (`B23`–`B34`) and differential oracles for `DailySchedule.activeWindowID`/`nextBoundaryDelay` (across 5 timezones including DST transitions, out-of-range minute normalization, and historical sub-minute offsets), `URLCommand.parse` (including relative URLs and bracketed hosts), and `formatRemaining` (including `NaN`/`±Inf`).
- **Multi-Core Bit-Packed BFS (Layers 3A, 3B, 3C)**: Zero-allocation `StayLidEffectSink`, `FlatUInt64Set`, 4-slot register recent-key filter, and sharded level-synchronous parallel BFS across all CPU cores:
  - **3A (v1.0.2-domain speed benchmark)**: **130,434 abstract states / 3,724,002 transitions** in **~0.08 s** (~70–78× faster than v1.0.2's `5.80 s`), plus bounded SafeOff reachability in **~0.002 s**.
  - **3B (v1.1 core domain — Thermal Guard + AC-Only + Persisted Launch Seeds + Timer Expiry / Wake Matrix / Relaunch)**: **2,992,322 abstract states / 243,729,930 transitions** in **~5.1 s**, plus bounded SafeOff reachability in **~0.03 s** (`recovery=0`, `stuck=0`, `0` counterexamples).
  - **3C (v1.2.0 composition domain — Daily Schedule + CLI Leases + Until Lid Reopens + Manual Blackout + Wake + Timers + Retry Exhaustion 0..3)**: 47-bit `packV120` key exploring **533,216 abstract states / 14,661,584 transitions** in **~0.3 s**, plus SafeOff reachability (`stuck=0`, `0` counterexamples).

Because `packCanonical` and `packV120` abstract continuous timestamps into `{none, due, future}` and battery readings into discrete buckets, these are finite abstractions rather than formal bisimulations over arbitrary wall clocks or macOS frameworks.

| ID | Invariant | Category |
|---|---|---|
| **I1** | `restoreBacklight(wakeDisplay: true)` is never emitted while `lidClosed == true` | Safety |
| **I2** | Whenever `sleepNow` is emitted while closed & dimmed, `restoreBacklight(wakeDisplay: false)` precedes it in the same step | Safety |
| **I3** | A debounce firing before `pendingDimAt` never emits `dimBacklight` | Safety |
| **I4** | While `clamshellCausesSleep == false` (external-display clamshell mode), clamshell `dimBacklight` (outside `manualDimActive`) and `sleepNow` are never emitted | Safety |
| **I5** | Interactive exit (`Quit`) always clears `shouldRestoreOnLaunch`, `pauseReason`, and `deadline` | Safety |
| **I6** | No non-manual path (`launch`, `wake`, `batteryChanged`, `thermalChanged`, `restoreRetryFired`, `powerOffGraceElapsed`, `cliLeaseChanged`, `setSchedule`, `scheduleTick`, etc.) ever emits `setSleepDisabled(true)` while `deadline <= now` unless the expired user hold & timer have been cleared and a CLI lease or schedule hold still wants awake | Safety |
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
| **I19** | Non-interactive exit while `.enabling` a restorable user session (`userHeld && !autoOffOnLidOpen && !pendingAutoOffOnEnable`) with a pending absolute deadline & `beforeCleanup == true` persists that deadline | Safety |
| **I20** | Non-interactive exit while `.disabling(.user)` or `.disabling(.timer)` is in flight clears `shouldRestoreOnLaunch` and `pauseReason` | Safety |
| **I21** | `requestEnable` with a non-positive `timerDuration` and `nil` deadline never emits `setSleepDisabled(true)` | Bounds |
| **I22** | Late `backlightDimResult(true)` arriving while `terminating` immediately emits `restoreBacklight` | Safety |
| **I23** | No non-manual path (including CLI lease and schedule events) auto-resumes from a thermal pause or in-flight thermal disable while `thermal == .serious` and `thermalGuardEnabled` is on | Stability |
| **I24** | No non-manual path emits `setSleepDisabled(true)` while `thermal == .critical` and `thermalGuardEnabled` is on | Safety |
| **I25** | Whenever `isOn && !terminating && !uninstalled`, `powerWatcherActive` and `lidWatcherActive` are `true`, and `shouldRestoreOnLaunch` is `true` only when `userHeld && !autoOffOnLidOpen && !isTransientDisabling` | Consistency |
| **I26** | Whenever `isOn && thermalGuardEnabled && thermal != .critical`, `thermalArmed` is `true` | Safety |
| **I27** | Whenever `isOn && batteryThreshold > 0` on AC power, `batteryArmed` is `true` | Safety |
| **I28** | Whenever `!isOn && !isBusy && !terminating && pauseReason == nil && !shouldRestoreOnLaunch`, `deadline` is `nil` | Consistency |
| **I29** | `manualDimActive` is never `true` when `!isOn`, `terminating`, or `lidClosed == true` | Safety |
| **I30** | `uninstalled == true` clears all v1.2 state (`cliLeaseCount == 0`, `!manualDimActive`, `!autoOffOnLidOpen`, `!schedule.enabled`, `lastSession == nil`, `unownedEnableReason == nil`, pending enable/timer flags cleared) | Consistency |
| **I31** | `lockScreen` is emitted only on an explicit open-to-closed `lidChanged(closed: true, openToClosed: true)` transition while `lockOnLidClose && isOn && !terminating` | Safety |
| **I32** | `unplugReminder` is emitted only on an AC-to-battery transition (`batteryChanged` or `wake`) while `unplugReminderEnabled && isOn && !isAcOnly && !isBusy` | Consistency |
| **I33** | No dangling `cliLeaseCount > 0` remains when completely off, idle, not retrying restore, and unpaused | Consistency |
| **I34** | Pending enable flags (`pendingManualDimOnEnable`, `pendingAutoOffOnEnable`) are `true` only while `op` is `.enabling` | Consistency |
| **I35** | `unownedEnableReason` is non-nil only while `op` is `.enabling` | Consistency |
| **I36** | One-shot mode (`autoOffOnLidOpen`) never coexists with `shouldRestoreOnLaunch == true` | Safety |
| **I37** | `scheduleHeldWindowID` is never simultaneously equal to `suppressedScheduleWindowID` | Consistency |
| **I38** | Any held `scheduleHeldWindowID` (while not terminating) requires a valid schedule, matching `currentScheduleWindowID`, and AC power if `acOnly` | Consistency |
| **I39** | Any active, non-busy, non-terminating state must have at least one awake owner (`wantsAwake`) | Safety |
| **I40** | Any paused, non-busy, non-terminating state must have an owner (`wantsAwake`) or `shouldRestoreOnLaunch` | Consistency |
| **I41** | `cliLeaseCount` stays within `0...maxCliLeases` and is `0` while `terminating` | Bounds |
| **I42** | A valid `DailySchedule` keeps `powerWatcherActive == true` while running | Liveness |
| **I43** | Waking from a schedule-only pause after the window ended or while AC-blocked never emits `setSleepDisabled(true)` | Safety |
| **I44** | No dangling awake owner (`wantsAwake`) remains when completely off, unpaused, idle, not retrying restore, and not terminating | Safety |

---

## 2. Real Defects Found & Fixed Across v1.1 & v1.2.0

In addition to the 5 defects caught in v1.0.1 and the 10 defects (`B17`–`B22` and safety/URL hardening) fixed in v1.1, independent dual-model reviews and property fuzzing on v1.2.0 caught and resolved the following real defects before release:

1. **CLIServer deallocation trap**: `CLIServer.deinit` called `queue.sync` when the accept source cancel handler dropped the last strong reference on `staylid.cli.server`; fixed with `onQueue` (`DispatchSpecificKey`), non-capturing cancel handler `{ close(fd) }`, and `deinit { stopLocked() }`.
2. **CLI lease dropped during automatic disable (`S93`)**: A new `HOLD` lease arriving during `.disabling(.cli/.timer/.schedule/.lidOpened)` was cleared by `resetIntent` on `disableCompleted`; fixed with `releaseLastOwner`, `unownedEnableReason`, and re-enabling on completion whenever `wantsAwake` is true.
3. **Automatic holds turning into permanent user holds on relaunch (`S94`)**: Schedule-only and CLI-only sessions persisted `restoreOnLaunch` / `pauseReason`; fixed so only restorable user holds (`userHeld && !autoOffOnLidOpen`) persist across relaunches (`persistedPauseReason`).
4. **Paused / busy Until-Open resuming after lid open (`S95`)**: Opening the lid while paused, enabling, or thermally disabling failed to cancel one-shot mode; fixed with unified `observeOneShotLid` across `lidChanged`, `lidTick`, `wake`, and `displayWake`.
5. **Timer expiring during pause revoking CLI leases (`S96`)**: Expired timers during safety pause called `resetIntent` unconditionally; fixed with `expireTimer` preserving active CLI/schedule holds.
6. **DST schedule membership vs timer deadline mismatch (`S97`)**: Unified `activeWindowID` and `nextBoundaryDelay` over shared `DailySchedule.occurrence(startingOn:calendar:)`, stopped canceling `scheduleTimer` on unrelated dispatches, added `.NSSystemTimeZoneDidChange`, and checked window transitions in `syncNow`.
7. **Unplug reminder vs AC-only schedule & wake (`S98`)**: Reordered `evaluateSchedule` ahead of unplug notifications in `batteryChanged`, and added unplug edge detection in `.wake`.
8. **Schedule retry storm & external-off fighting (`S99`)**: Suppressed the active schedule window on failed attempt-0 enable and on external `pmset disablesleep 0`, and added `claimManualHold` for CLI `ON` against automatic sessions.
9. **Lock-on-lid-close edge loss (`S87`)**: Computed `openToClosed` inside `LidWatcher` so prior `displayWake`/`wake` updates to `lidClosed` cannot swallow the lock trigger; hid the toggle when `SACLockScreenImmediate` is unavailable.
10. **CLI socket concurrency, security, deferred lease ack & foreground `run`**: Added non-blocking concurrent handshake readers with total-deadline `readLine`, `O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC` + `flock` + `fstatat`/`unlinkat` inode matching, client `peerMatchesCurrentUID`, deferred `OK LEASE` acknowledgement via `resolvePendingLeases` + `leaseGeneration`, safety/busy checks (`cliEnableError`), pipe-verified `PIDWatcher` (`proc_pidinfo` + `kqueue`), foreground `execvp` + `--lease-parent` companion for `staylid run`, fail-closed `Backlight.restore`, managed symlink tracking in `CLIInstaller`, and fail-closed `packaging/homebrew/staylid.rb.in`.
11. **External `systemSync(true)` over paused one-shot (`I25`, fuzzer trace #24,607)**: External enable while paused in one-shot mode set `shouldRestoreOnLaunch = true`; fixed to `!s.autoOffOnLidOpen`.
12. **Seven implicit-invariant counterexamples caught by Layer 3C (`I28`, `I34`–`I44`, `B27`–`B34`)**:
    - `uninstallCommit` left pending enable/timer flags & `unownedEnableReason` set (`I30`/`I34`/`I35`);
    - Failed attempt-0 enable while paused with a held schedule left `scheduleHeldWindowID == suppressedScheduleWindowID` (`I37`, `B29`);
    - Non-interactive shutdown + canceled grace recovery left a stale `scheduleHeldWindowID` and dropped `powerWatcherActive` / schedule re-evaluation (`I38`/`I42`, `B30`);
    - Failed safety disable after the last non-user owner left created an orphan active state, or persisted a non-user session across shutdown (`I39`/`I25`, `B27`);
    - Failed restore retry after the last owner left scheduled a zombie retry (`I40`, `B28`);
    - Non-restorable exit followed by canceled shutdown leaked a stale `deadline` and `userHeld` (`I28`/`I44`, `B34c`/`B34d`);
    - `clearTimer()` and `releaseLastOwner` left `pendingTimer*` / stale `deadline` behind so canceling a timer or reopening the lid during an in-flight enable could resurrect a timer, or a subsequent CLI session could inherit a failed manual timer (`I28`/`I44`, `B34a`/`B34b`/`B34e`).

---

## 3. Historical Bug to Automated Check Mapping (`B1`–`B22` + v1.2 `S85`–`S100`)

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
- **v1.2 (`S85`–`S101`, `B23`–`B34`, `I29`–`I44`, Layer 3C, Shell 11–14)**: Manual screen blackout & wake (`S85`, `I29`), unplug reminder & wake unplug (`S86`, `S98`, `I32`), lock on lid close edge (`S87`, `I31`), one-shot until lid reopens including pause/enabling/wake adoption (`S88`, `S95`, `B23`, `B24`), daily schedule DST/year-end/suppression & O(1) differential oracle (`S89`, `S97`, `S99`, `B31`), CLI lease handoff, ownership, silent refusal & unreadable-battery fail-closed (`S90`, `S93`, `S94`, `S96`, `S101`, `B25`–`B28`, `I33`, `I39`, `I40`), canceled-shutdown schedule & timer cleanup (`B30`, `B34`, `I28`, `I38`, `I42`, `I44`), URL & timer formatting differential oracles (`B32`, `B33`), session summary & UTF-8 label clamping (`S91`, `S92`, `S100`), Unix socket lifecycle, generation-guarded deferred ack & `PIDWatcher` (Shell 11–13), fail-closed Cask template (Shell 14).

---

## 4. Not Covered

- **Live system mutation & AppKit runtime**: `pmset` mutations, `DisplayServices` private API calls, `SACLockScreenImmediate` screen lock, `CGEventSource.secondsSinceLastEventType` manual-dim input wake, IOKit lid notifications, administrator dialogs, interactive `UNUserNotificationCenter` actions, and real macOS window/URL launch delivery are not driven by the offline suite.
- **AppStore CLI glue & foreground `run` path**: `AppStore`'s CLI command glue (`handleCLICommand`, `cliEnableError`, and the `resolvePendingLeases` acknowledgement policy inside `AppStore.dispatch`) and the `staylid run` `execvp` / `--lease-parent` companion flow are not executed offline; shell check 12 drives `CLIServer` with a stand-in callback.
- **BFS coverage boundary**: As noted in Section 1, CLI lease counts, daily schedules, one-shot Until-Open (`autoOffOnLidOpen`, `lidClosedSeenWhileArmed`, `pendingAutoOffOnEnable`), `unownedEnableReason`, manual blackout, lock-on-lid-close, and unplug reminder are not encoded in the BFS 3A/3B abstract state, and the BFS event list includes only v1.1 events (so `.lidOpened` and `.schedule` are never reached by BFS); they are covered by regression tests (`S85`–`S101`), randomized property tests (`I1`–`I33`), and shell checks rather than exhaustive BFS.
- **Crash-recovery watchdog end to end**: The real `--watchdog` child (`CrashWatchdog.runChild`), its `sudo -n pmset -a disablesleep 0` and brightness restoration after a crash or `kill -9`, and the `AppStore` code that arms/disarms it and schedules `DispatchSourceTimer` wakeups are not executed by the offline suite (running them would mutate host power settings). They require manual live testing.
- **Note on `staylid://` registration**: Because `CFBundleURLTypes` registers the `staylid` URL scheme in `Info.plist`, opening any `staylid://` link launches StayLid even when URL Automation is turned off (no URL command executes while it is off, though normal launch behavior still applies).
