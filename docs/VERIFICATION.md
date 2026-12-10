# StayLid Verification: Model Checking & Property-Based Testing

StayLid keeps its sleep, backlight, timer, low-battery/AC-Only, thermal-guard, power-off recovery, manual blackout, unplug reminder, lock-on-lid-close, one-shot "Until Lid Reopens", daily schedule, CLI lease ownership, session summary, URL command parsing, shortcut validation, and uninstall decisions in a pure, zero-IO reducer (`Sources/StayLidCore.swift`). Both the shipping Universal Binary and `./scripts/test.sh` compile the **same `StayLidCore.swift`**, so the logic that is verified is the logic that ships.

**What this is, and what it is not.** Everything below is automated testing: **117 deterministic regression checks** (`S1`–`S117`), **25,000 seeded random traces** (**951,132 transitions**) plus **131,125 pure-helper & bug-regression property checks** (`B1`–`B50`), and a three-layer multi-core bit-packed breadth-first search (BFS) over canonicalized finite abstractions of the core reducer state (**2,384,880 abstract states / 167,269,692 transitions** total in **~12.9 s**). This is strong automated evidence — **not** a mathematical proof. It covers the pure reducer and helpers; the system-facing shell in `Sources/StayLid.swift` is covered by the **41 offline checks** in `tests/verify/shell_checks.swift` (sudoers scripts, AppleScript quoting, `CrashWatchdog.classify`, `CrashWatchdog.runLoop` over real pipes with an injected recovery callback, `WatchdogController` clean-disarm delivery against a `/bin/sh` stand-in, `Privileged.waitForSleepDisabled` with injected clock/reader, vnode-cached rule check benchmark, static OwlIcon cache, bilingual switching, `ManualEnableGate` reentry, macOS 11.0 CoreGlyphs SF Symbol catalog across all 33 symbols, `Power.thermalLevel`, IOKit vs `pmset -g` benchmark, real Unix domain socket `CLIServer`/`CLIClient` permissions/peer-UID/generation-guarded deferred-ack/EOF-release/cancellation, `CLIProtocol.readLine` `MSG_PEEK` pipelining/UTF-8/Pipe fallback fuzzing, pipe-gated `CLIClient.PIDWatcher` kqueue exit detection, fail-closed Homebrew Cask template validation, `CLIInstaller` managed/external symlink/wrapper detection, POSIX shebang/CRLF wrapper fuzzing, recreated-symlink inode/birthtime protection & bilingual AI Agent prompt checks, `HeroModel` truthfulness, `PanelUI` navigation/reopen state invariants, `Notifications` sound policy/status mapping/lock-screen preview category checks, and v1.3.0 Checks 19–22 covering atomic `ownershipGeneration` disable/sleep/`OFF IF_IDLE` admission gates, unified `CLILeaseRegistry` dual-expiry/incarnation/rollback/grace-floor/crash-bypass/legacy-EOF-cap semantics, generation-bound `SharedPIDWatcher` (`kqueue EVFILT_PROC` + `proc_pidinfo` identity + `EV_DELETE` cleanup + 32-slot validation + pending expiry reap), and `STATUS JSON` schema v1 / `disable_recovery` / zero sudoers expansion).

---

## 1. Step Invariants (`I1`–`I63`)

The randomized traces evaluate all 63 invariants. The BFS layers evaluate the invariant function within their documented state and event abstractions:

- **Property-Based Fuzzing (`B1`–`B50`, `I1`–`I63`)**: 25,000 seeded random traces (**951,132 transitions**) exercising all 45 reducer event variants (including persisted pre-launch states via `persistedPauseReason`, mid-trace relaunches, absolute deadlines, `extendTimer`, `setThermalGuard`, `thermalChanged`, AC-Only threshold `100`, non-interactive exits, stale power-off tokens, separate battery/thermal consents, manual blackout, open-lid `Keep Display Awake` / `displayAssertionResult`, one-shot until-lid-reopens, lock-on-lid-close, unplug reminder, `setSchedule`, `scheduleTick`, `cliLeaseChanged` with clean/linger parameters, `cliLingerTick`, `cancelCliLinger`, `disableRetryFired`, `disableSkippedDueToAdmission`, `claimManualHold`, and randomized `wake` schedule windows), plus **131,125 randomized property checks** covering every fixed v1.2.x & v1.3.0 bug (`B23`–`B50`) and differential oracles for `DailySchedule.activeWindowID`/`nextBoundaryDelay`, `deadlineForClockTime` (DST/non-DST/leap-day/pre-1970/fractional seconds/fixed-offset GMT aliasing), `parseDurationMinutes`, `parseDurationSeconds`, `sanitizeLeaseLabel`, `formatCompactBadge`, `URLCommand.parse` (including relative URLs and bracketed hosts), and `formatRemaining` (including `NaN`/`±Inf`).
- **Multi-Core Bit-Packed BFS (Layers 3A, 3B, 3C)**: Zero-allocation `StayLidEffectSink`, `FlatUInt64Set`, 4-slot register recent-key filter, and sharded level-synchronous parallel BFS across all CPU cores:
  - **3A (v1.0.2-domain speed benchmark)**: **82,050 abstract states / 2,293,618 transitions** in **~0.12 s** (~47× faster than v1.0.2's `5.80 s`), plus bounded SafeOff reachability in **~0.002 s**.
  - **3B (v1.1 core domain — Thermal Guard + AC-Only + Persisted Launch Seeds + Timer Expiry / Wake Matrix / Relaunch)**: **1,894,306 abstract states / 153,252,506 transitions** in **~11.4 s**, plus bounded SafeOff reachability in **~0.05 s** (`recovery=0`, `stuck=0`, `0` counterexamples).
  - **3C (v1.3.0 composition domain — Daily Schedule + CLI Leases + CLI Linger Cooldown + Ownerless Disable Recovery + Until Lid Reopens + Manual Blackout + Wake + Timers + Retry Exhaustion)**: 59-bit `packV130` key (encoding distinct `.user` vs `.cli`/`.lingering`, `cliLingerDeadline`, `lidClosedSeenDuringLinger`, and ownerless disable recovery state) exploring **408,524 abstract states** (**492** linger states, **58,032** recovery states) / **11,723,568 transitions** in **~0.84 s**, plus SafeOff & autonomous linger-expiry reachability (`stuck=0`, `lingerAutoOffStuck=0`, `0` counterexamples).

Because `packCanonical` and `packV130` abstract continuous timestamps into `{none, due, future}` and battery readings into discrete buckets, these are finite abstractions rather than formal bisimulations over arbitrary wall clocks or macOS frameworks.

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
| **I30** | `uninstalled == true` clears all v1.2+ and v1.3+ state (`cliLeaseCount == 0`, `cliLingerDeadline == nil`, `!lidClosedSeenDuringLinger`, `ownerlessDisableFailedReason == nil`, `disableRetryAt == nil`, `disableRetryAttempt == 0`, `!manualDimActive`, `!autoOffOnLidOpen`, `!schedule.enabled`, `!keepDisplayAwakeWhileOpen`, `!displayAssertionHeld`, `lastSession == nil`, `unownedEnableReason == nil`, pending enable/timer flags cleared) | Consistency |
| **I31** | `lockScreen` is emitted only on an explicit open-to-closed `lidChanged(closed: true, openToClosed: true)` transition while `lockOnLidClose && isOn && !terminating` | Safety |
| **I32** | `unplugReminder` is emitted only on an AC-to-battery transition (`batteryChanged` or `wake`) while `unplugReminderEnabled && isOn && !isAcOnly && !isBusy` | Consistency |
| **I33** | No dangling `cliLeaseCount > 0` remains when completely off, idle, not retrying restore, and unpaused | Consistency |
| **I34** | Pending enable flags (`pendingManualDimOnEnable`, `pendingAutoOffOnEnable`) are `true` only while `op` is `.enabling` | Consistency |
| **I35** | `unownedEnableReason` is non-nil only while `op` is `.enabling` | Consistency |
| **I36** | One-shot mode (`autoOffOnLidOpen`) never coexists with `shouldRestoreOnLaunch == true` | Safety |
| **I37** | `scheduleHeldWindowID` is never simultaneously equal to `suppressedScheduleWindowID` | Consistency |
| **I38** | Any held `scheduleHeldWindowID` (while not terminating) requires a valid schedule, matching `currentScheduleWindowID`, and AC power if `acOnly` | Consistency |
| **I39** | Any active, non-busy, non-terminating state must either have at least one awake owner (`wantsAwake`) or be explicitly tracked in ownerless disable recovery (`ownerlessDisableFailedReason != nil`, updated in v1.3.0 so failed automatic disables never synthesize `userHeld = true`) | Safety |
| **I40** | Any paused, non-busy, non-terminating state must have an owner (`wantsAwake`) or `shouldRestoreOnLaunch` | Consistency |
| **I41** | `cliLeaseCount` stays within `0...maxCliLeases` and is `0` while `terminating` | Bounds |
| **I42** | A valid `DailySchedule` keeps `powerWatcherActive == true` while running | Liveness |
| **I43** | Waking from a schedule-only pause after the window ended or while AC-blocked never emits `setSleepDisabled(true)` | Safety |
| **I44** | No dangling awake owner (`wantsAwake`) remains when completely off, unpaused, idle, not retrying restore, and not terminating | Safety |
| **I45** | `lidClosedSeenWhileArmed` is `true` only while `autoOffOnLidOpen` or `pendingAutoOffOnEnable` is active | Consistency |
| **I46** | `pendingTimerDurationOnEnable` and `pendingTimerDeadlineOnEnable` are non-nil only while `op` is `.enabling` | Consistency |
| **I47** | `timerRetryAt` is non-nil only while `isOn && deadline != nil && !terminating` | Consistency |
| **I48** | `pendingRestore` never coexists with `isOn`, `isBusy`, or `terminating` | Consistency |
| **I49** | `pendingDimAt` is non-nil only while `canDimNow` is `true` | Safety |
| **I50** | `sessionStartedAt` is never non-nil when `!isOn || terminating`, and `autoOffOnLidOpen` never exists without `userHeld` | Consistency |
| **I51** | `displayAssertionHeld` is `true` only while `shouldHoldDisplayAssertion` (`isOn && !terminating && !uninstalled && keepDisplayAwakeWhileOpen && lidClosed != true && !manualDimActive && !backlightDimmed`) is `true`, and any stale `displayAssertionResult(true)` immediately emits `releaseDisplayAssertion` | Safety |
| **I52** | A single reducer step never emits contradictory effect pairs (`setSleepDisabled(true/false)`, `acquire/releaseIdleAssertion`, `acquire/releaseDisplayAssertion`, or `dimBacklight` + `restoreBacklight`) | Consistency |
| **I53** | While `terminating == true`, `!isOn`, `!isBusy`, `!idleAssertionHeld`, `!displayAssertionHeld`, `!powerWatcherActive`, `!lidWatcherActive`, `pendingDimAt == nil`, `pendingRestore == nil`, `timerRetryAt == nil`, `cliLingerDeadline == nil`, `!lidClosedSeenDuringLinger`, `ownerlessDisableFailedReason == nil`, `disableRetryAt == nil`, and `disableRetryAttempt == 0` (a persisted `deadline` may remain after a non-interactive exit) | Safety |
| **I54** | `timerTotalDuration` is never negative and is `0` whenever `deadline == nil` | Consistency |
| **I55** | `scheduleHeldWindowID` is never non-nil while `terminating == true` | Consistency |
| **I56** | `dimFailures` stays within `0...maxDimFailures` and is `0` whenever `!isOn || terminating` | Bounds |
| **I57** | `lastSession.durationSeconds` is never negative | Bounds |
| **I58** | While already `terminating` and remaining `terminating`, no `setSleepDisabled(true)`, assertion acquisition, dim, sleep-now, or lock effects (`setSleepDisabled(true)`, `acquireIdleAssertion`, `acquireDisplayAssertion`, `dimBacklight`, `sleepNow`, `lockScreen`) are emitted | Safety |
| **I59** | `cliLingerDeadline` is non-nil only while `isOn && !terminating && !uninstalled && !userHeld && cliLeaseCount == 0 && scheduleHeldWindowID == nil && ownerlessDisableFailedReason == nil` (never created from `!isOn`, never coexists with real owners or recovery) | Consistency |
| **I60** | `lidClosedSeenDuringLinger` is `true` only while `cliLingerDeadline != nil` | Consistency |
| **I61** | Whenever `ownerlessDisableFailedReason != nil`, `isOn && !terminating && !uninstalled && !wantsAwake`, and `disableRetryAttempt` lies in `1...maxOwnerlessDisableRetries` (never synthesizes `userHeld = true` or `shouldRestoreOnLaunch = true`; `disableRetryAt == nil` whenever `isBusy || disableRetryAttempt >= maxOwnerlessDisableRetries`) | Safety |
| **I62** | When `!isOn || terminating || uninstalled || wantsAwake`, all ownerless disable recovery fields (`ownerlessDisableFailedReason`, `disableRetryAt`, `disableRetryAttempt`) are cleared | Consistency |
| **I63** | Manual `requestDisable` during active linger or automatic `.disabling` clears linger immediately and never emits `sleepNow` on completion | Safety |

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
13. **Eight implicit-invariant, property-fuzz & review defects caught & fixed in v1.2.2 (`I45`–`I50`, `B35`–`B40`, Shell 17)**:
    - Failed attempt-0 one-shot enable while paused with `shouldRestoreOnLaunch == true` leaked `lidClosedSeenWhileArmed = true` after `pendingAutoOffOnEnable` cleared (`I45`, `B38`);
    - Canceling a timer (or reopening the lid in one-shot mode) while `.disabling(.timer)` was in flight still set a zombie `timerRetryAt` and emitted a spurious `.notify(.timerOffFailed)` when `disableCompleted(ok: false)` arrived (`I47`, `B39`);
    - Three `pendingDimAt` leaks (`lidChanged(closed: true, clamshellCausesSleep: false)` arming debounce with an external monitor connected, `lidTick`/`wake`/`displayWake` failing to clear stale `pendingDimAt` when `!canDimNow`, and `backlightDimResult(true)` leaving `pendingDimAt` armed) (`I49`, `B40`);
    - `CLIInstaller.parseWrapperTarget` split scripts using Swift `Character`-level `split(separator: "\n")` and trimmed Unicode `.whitespaces` (allowing NBSP before `exec`), while `isVerifiedStayLidWrapper` did not reject CRLF scripts on disk (where `/bin/sh` forwards a literal `\r`) — fixed by splitting on `unicodeScalars`, trimming only ASCII space/tab blanks, and rejecting `\r` in on-disk wrapper verification (Shell 17).
    - `DailySchedule.DSTBracketCache.lookup` keyed only by `tz.identifier`, which collides on `TimeZone(secondsFromGMT: 0)` vs `TimeZone(secondsFromGMT: 20)` (both identify as `"GMT"`) — fixed by checking `offset == off` on cache hit (`B36`).
    - `AppStore.dispatch` out-of-band hardware sampling could leave `pendingDimAt` non-nil when `canDimNow` became false during non-lid events (e.g. failed disable after external monitor connect) — fixed by clearing `pendingDimAt` whenever `!next.canDimNow` after `reduce`.
14. **Three additional shutdown & backlight-counter defects caught & fixed in v1.2.3 (`I52`–`I58`, `B42`–`B46`)**:
    - `resetIntent` set `powerWatcherActive = schedule.isValid` unconditionally, so clicking **Quit** (`exitCleanup(interactive: true)`) while already `terminating` with a valid schedule restarted `powerWatcher` during shutdown — fixed to `!terminating && schedule.isValid` (`I53`, `B45`);
    - `doExit` did not clear `dimFailures = 0`, and late `backlightDimResult(ok: false)` while off or terminating still incremented `dimFailures` without bounds — fixed to reset `dimFailures = 0` in `doExit` and cap/guard increments to `isOn && !terminating` (`I56`, `B46`);
    - Hardened `Keep Display Awake` against synchronous open-lid watcher callbacks during `staylid dim`, safety-triggered disables, duplicate wake acquires, and blocking exit prompts (`S102`, `B42`–`B44`).
15. **Three real defects caught & fixed during v1.3.0 formal verification & shell integration testing (`I6`, `I61`, Shell 21)**:
    - `requestDisable` during in-flight `.enabling(fromPause: .battery)` cleared `userHeld`/`shouldRestoreOnLaunch` without clearing `pauseReason`, leaving a paused state with no owner (`I61`) — fixed to clear `pauseReason = nil` on manual cancel during `.enabling`;
    - Layer 3C (`packV130`) caught an `I6` counterexample where waking from a battery pause with an expired timer and a held schedule window into a *suppressed* schedule window did not evaluate the suppressed window before `systemSync`/`checkSafety` called `attemptRestore` — fixed in `.wake` to pre-evaluate `evaluateSchedule` whenever `wakeWindowID == suppressedScheduleWindowID`;
    - Shell Check 21 caught `SharedPIDWatcher.ensureKqueue()` calling `fcntl(fd, F_SETFL, O_NONBLOCK)` on a macOS `kqueue()` descriptor (which fails with `ENOTTY`, preventing `EVFILT_PROC` attachment) — fixed to set `FD_CLOEXEC` only and rely on zero-timeout `kevent` polling.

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
- **v1.2 (`S85`–`S102`, `B23`–`B46`, `I29`–`I58`, Layer 3C, Shell 11–18)**: Manual screen blackout & wake (`S85`, `I29`), open-lid `Keep Display Awake` assertion lifecycle, synchronous-open dim, busy/wake/exit ordering & stale-callback release (`S102`, `B41`–`B44`, `I51`, Shell 18), shutdown watcher & `dimFailures` cleanliness (`B45`, `B46`, `I53`, `I56`), single-step non-contradiction & terminating side-effect isolation (`I52`, `I54`, `I55`, `I57`, `I58`), unplug reminder & wake unplug (`S86`, `S98`, `I32`), lock on lid close edge (`S87`, `I31`), one-shot until lid reopens including pause/enabling/wake adoption (`S88`, `S95`, `B23`, `B24`, `B38`, `I45`), daily schedule DST/year-end/weekday-mask/suppression & O(1) differential oracles (`S89`, `S97`, `S99`, `B31`, `B35`, `B36`), CLI lease handoff, ownership, silent refusal & unreadable-battery fail-closed (`S90`, `S93`, `S94`, `S96`, `S101`, `B25`–`B28`, `I33`, `I39`, `I40`), canceled-shutdown schedule & timer cleanup (`B30`, `B34`, `B39`, `I28`, `I38`, `I42`, `I44`, `I47`), `pendingDimAt` external-display/wake/dim-result cleanup (`B40`, `I49`), URL, duration, lease-label, compact-badge & remaining-time differential oracles (`B32`, `B33`, `B37`), session summary & UTF-8 label clamping (`S91`, `S92`, `S100`), Unix socket lifecycle, `MSG_PEEK`/Pipe `readLine` fuzzing, generation-guarded deferred ack & `PIDWatcher` (Shell 11–13 & 18), fail-closed Cask template (Shell 14), CLI detection, shebang/CRLF wrapper fuzzing & recreated-symlink inode protection (Shell 15 & 17), notifications sound/preview/status mapping & `PanelUI` overlay reset (Shell 16 & 17).
- **v1.3.0 (`S103`–`S117`, `B47`–`B50`, `I59`–`I63`, Layer 3C `packV130`, Shell 19–22)**: Pure state-machine CLI linger cooldown creation (steady `.on` only), clean-vs-crash distinction, immediate cancellation on manual Off / close-to-open lid / safety trip, owner-claim consumption without cancelling on ignored `requestEnable` (`S103`–`S108`, `S111`, `S116`, `B47`, `I59`, `I60`, `I63`), explicit bounded-backoff ownerless disable recovery never synthesizing `userHeld = true` (`S109`, `S110`, `S112`, `S113`, `B48`, `I39`, `I61`, `I62`), skipped-disable admission completion & manual cancel during low-battery enable (`S114`, `S117`), duration-seconds / lease-key / incarnation-token validation differential oracle (`S115`, `B49`, `B50`), atomic `ownershipGeneration` disable/sleep/`OFF IF_IDLE` admission gates (Shell 19), unified `CLILeaseRegistry` dual sliding+hard expiry, incarnation-scoped release/renew, response-loss rollback, monotonic grace floor, crash bypass & legacy `HOLD` EOF compatibility cap (Shell 20), generation-bound `SharedPIDWatcher` (`kqueue EVFILT_PROC`, `EV_DELETE` cleanup, stale-exit rejection, 32-slot validate-before-mutate replacement, pending expiry reap) (Shell 21), and `STATUS JSON` schema v1, `disable_recovery` visibility & zero sudoers expansion (Shell 22).

---

## 4. Not Covered

- **Live system mutation & AppKit runtime**: `pmset` mutations, `DisplayServices` private API calls, `SACLockScreenImmediate` screen lock, `CGEventSource.secondsSinceLastEventType` manual-dim input wake, IOKit lid notifications, administrator dialogs, interactive `UNUserNotificationCenter` actions, and real macOS window/URL launch delivery are not driven by the offline suite.
- **AppStore CLI glue & foreground `run` path**: `AppStore`'s CLI command glue (`handleCLICommand`, `cliEnableError`, and the `resolvePendingLeases` acknowledgement policy inside `AppStore.dispatch`) and the `staylid run` `execvp` / `--lease-parent` companion flow are not executed offline; shell check 12 drives `CLIServer` with a stand-in callback.
- **BFS coverage boundary**: As noted in Section 1, CLI lease counts, CLI linger cooldown, ownerless disable recovery, daily schedules, one-shot Until-Open (`autoOffOnLidOpen`, `lidClosedSeenWhileArmed`, `pendingAutoOffOnEnable`), `unownedEnableReason`, manual blackout, open-lid `Keep Display Awake` (`keepDisplayAwakeWhileOpen`, `displayAssertionHeld`), lock-on-lid-close, and unplug reminder are not encoded in the BFS 3A/3B abstract state; CLI leases, CLI linger cooldown, ownerless disable recovery, daily schedules, Until-Open, and manual blackout are explored by Layer 3C (`packV130`), while `keepDisplayAwakeWhileOpen`, `displayAssertionHeld`, `lockOnLidClose`, and `unplugReminderEnabled` are toggled and verified by deterministic regressions (`S86`, `S87`, `S98`, `S102`), property tests (`B41`–`B44`), and randomized property traces (`I31`, `I32`, `I51`, `I1`–`I63`).
- **Crash-recovery watchdog end to end**: The real `--watchdog` child (`CrashWatchdog.runChild`), its `sudo -n pmset -a disablesleep 0` and brightness restoration after a crash or `kill -9`, and the `AppStore` code that arms/disarms it and schedules `DispatchSourceTimer` wakeups are not executed by the offline suite (running them would mutate host power settings). They require manual live testing.
- **Note on `staylid://` registration**: Because `CFBundleURLTypes` registers the `staylid` URL scheme in `Info.plist`, opening any `staylid://` link launches StayLid even when URL Automation is turned off (no URL command executes while it is off, though normal launch behavior still applies).
