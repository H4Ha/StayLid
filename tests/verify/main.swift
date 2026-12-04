// ============================================================
//  StayLid Verification Engine (Compiled directly with StayLidCore.swift)
//
//  1. Deterministic regression scenarios (virtual clock)
//  2. Step invariants checked over 10,000 seeded random traces
//  3. BFS model check over an abstraction of the reducer state (same step
//     invariants plus two one-step recovery checks), reporting the shortest
//     counterexample trace it finds. Automated testing, not a proof:
//     see docs/VERIFICATION.md for what each engine does and does not reach.
// ============================================================

import Foundation

// MARK: - Helpers & Virtual Harness

struct Harness {
    var s = StayLidState()
    var now: TimeInterval = 1_700_000_000
    var sleepDisabled: Bool = false
    var sleepReadingKnown: Bool = true
    var backlightPanel: Float = 0.8
    var failNextPmset = 0
    var failNextRestore = 0
    var failNextDim = 0
    var failNextAssertion = 0
    var ruleAvailable = true
    var log: [String] = []
    var pendingSleepEffects: [Bool] = []

    @discardableResult
    mutating func send(_ event: StayLidEvent, autoCompleteAsync: Bool = true) -> [StayLidEffect] {
        let fx = StayLidCore.reduce(&s, event: event, now: now)
        for e in fx { applyEffect(e, autoCompleteAsync: autoCompleteAsync) }
        return fx
    }

    mutating func applyEffect(_ e: StayLidEffect, autoCompleteAsync: Bool) {
        switch e {
        case .setSleepDisabled(let on):
            if autoCompleteAsync {
                completeSleepOp(on: on)
            } else {
                pendingSleepEffects.append(on)
            }
        case .syncDisableSleepOnExit(let interactive):
            if failNextPmset > 0 {
                failNextPmset -= 1
                log.append("syncDisable FAIL")
                if interactive {
                    sleepDisabled = false
                    log.append("admin disablesleep 0")
                }
            } else {
                sleepDisabled = false
                log.append("syncDisable 0")
            }
        case .sleepNow:
            log.append("sleepNow(panel=\(backlightPanel))")
        case .acquireIdleAssertion:
            if failNextAssertion > 0 {
                failNextAssertion -= 1
                log.append("assertion FAIL")
                _ = send(.assertionResult(held: false))
            } else {
                log.append("assertion +")
                _ = send(.assertionResult(held: true))
            }
        case .releaseIdleAssertion:
            log.append("assertion -")
        case .dimBacklight:
            if failNextDim > 0 {
                failNextDim -= 1
                log.append("dim FAIL")
                _ = send(.backlightDimResult(ok: false))
            } else {
                backlightPanel = 0
                log.append("dim")
                _ = send(.backlightDimResult(ok: true))
            }
        case .restoreBacklight(let wake):
            if failNextRestore > 0 {
                failNextRestore -= 1
                log.append("restore FAIL wake=\(wake)")
                _ = send(.backlightRestoreResult(ok: false))
            } else {
                backlightPanel = 0.8
                log.append("restore wake=\(wake)")
                _ = send(.backlightRestoreResult(ok: true))
            }
        case .reassertBacklightSoon:
            log.append("reassert")
        case .notify(let n):
            log.append("notify:\(n)")
        case .alert(let a):
            log.append("alert:\(a)")
        case .schedulePowerOffGrace(let tok):
            log.append("powerOffGrace:\(tok)")
        case .persistState:
            break
        }
    }

    mutating func completeSleepOp(on: Bool) {
        if failNextPmset > 0 {
            failNextPmset -= 1
            log.append("pmset \(on ? 1 : 0) FAIL")
            if on { _ = send(.enableCompleted(ok: false)) }
            else { _ = send(.disableCompleted(ok: false, sleepConfirmedEnabled: sleepReadingKnown && !sleepDisabled)) }
        } else {
            sleepDisabled = on
            log.append("pmset \(on ? 1 : 0)")
            if on { _ = send(.enableCompleted(ok: true)) }
            else { _ = send(.disableCompleted(ok: true, sleepConfirmedEnabled: true)) }
        }
    }

    mutating func flushPendingAsync() {
        while !pendingSleepEffects.isEmpty {
            let on = pendingSleepEffects.removeFirst()
            completeSleepOp(on: on)
        }
    }

    mutating func relaunch(lid: Bool? = false, sleep: Bool = false, battery: BatteryReading? = BatteryReading(onBattery: false, percent: 100), causesSleep: Bool = true) {
        var persisted = StayLidState()
        persisted.shouldRestoreOnLaunch = s.shouldRestoreOnLaunch
        persisted.pausedForLowBattery = s.pausedForLowBattery
        persisted.deadline = s.deadline
        persisted.timerTotalDuration = s.timerTotalDuration
        persisted.batteryThreshold = s.batteryThreshold
        let wasDimmed = s.backlightDimmed
        s = persisted
        sleepDisabled = sleep
        pendingSleepEffects = []
        log = []
        _ = send(.launch(sleepDisabled: sleep, backlightDimmed: wasDimmed, lidClosed: lid, clamshellCausesSleep: causesSleep, battery: battery, ruleAvailable: ruleAvailable))
    }

    mutating func advance(_ dt: TimeInterval) {
        now += dt
        if let due = s.pendingDimAt, now >= due { _ = send(.lidDebounceFired) }
        if let due = s.pendingRestore?.at, now >= due { _ = send(.restoreRetryFired(ruleAvailable: ruleAvailable)) }
        if s.deadline != nil { _ = send(.timerTick) }
        if s.lidWatcherActive { _ = send(.lidTick(lidClosed: s.lidClosed, clamshellCausesSleep: s.clamshellCausesSleep)) }
    }
}

var passCount = 0
var failMessages: [String] = []
func check(_ name: String, _ ok: Bool) {
    if ok { passCount += 1 }
    else { failMessages.append(name) }
}

// MARK: - Part 1: Regression Scenarios (Virtual Clock)

let tStart = CFAbsoluteTimeGetCurrent()

func runRegressionScenarios() {
    // 1-3: Enable, lid debounce 0.5s dim, open instant restore
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        check("S1 enable sets SleepDisabled & assertion", h.s.isOn && h.sleepDisabled && h.s.idleAssertionHeld && h.s.lidWatcherActive && h.backlightPanel == 0.8)
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
        check("S2 lid close waits 0.5s debounce", h.backlightPanel == 0.8 && h.s.pendingDimAt != nil)
        h.advance(0.5)
        check("S2 dims after 0.5s", h.backlightPanel == 0 && h.s.backlightDimmed)
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S3 lid open restores immediately with wake", h.backlightPanel == 0.8 && !h.s.backlightDimmed && h.log.contains("restore wake=true"))
    }

    // 4: Lid flutter < 0.5s never dims
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
        h.advance(0.2)
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        h.advance(1.0)
        check("S4 flutter < 0.5s never dims", !h.log.contains("dim") && h.backlightPanel == 0.8)
    }

    // 5: Restore retry when display not ready
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        h.failNextRestore = 2
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S5 keeps dimmed flag after first restore fail", h.s.backlightDimmed && h.s.lidWatcherActive)
        h.advance(1.0); h.advance(1.0)
        check("S5 succeeds on 3rd tick", !h.s.backlightDimmed && h.backlightPanel == 0.8)
    }

    // 6-8: Timer expiry with lid closed, sudo retry, lid open
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.setTimer(duration: 1800))
        check("S22 setTimer while off auto-enables", h.s.isOn && h.s.deadline != nil)
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        h.advance(1800)
        let rIdx = h.log.firstIndex(of: "restore wake=false") ?? 999
        let sIdx = h.log.firstIndex(where: { $0.hasPrefix("sleepNow") }) ?? -1
        check("S6 closed-lid timer restores before sleep without wake", !h.s.isOn && !h.sleepDisabled && rIdx < sIdx && !h.log.contains("restore wake=true") && h.log.contains("notify:timerEnded"))

        var h7 = Harness()
        _ = h7.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h7.send(.setTimer(duration: 60))
        h7.failNextPmset = 1
        h7.advance(60)
        check("S7 timer fail preserves deadline & schedules retry", h7.s.isOn && h7.s.deadline != nil && h7.s.timerRetryAt != nil)
        h7.advance(30)
        check("S7 retry after 30s turns off", !h7.s.isOn && !h7.sleepDisabled && !h7.log.contains(where: { $0.hasPrefix("sleepNow") }))
    }

    // 9: External display mode then unplug while lid remains closed
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: false, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: false)); h.advance(1.0)
        check("S9 external display mode skips dim", h.backlightPanel == 0.8 && !h.s.backlightDimmed)
        _ = h.send(.lidTick(lidClosed: true, clamshellCausesSleep: true))
        check("S9 exiting external display while lid closed dims", h.backlightPanel == 0 && h.s.backlightDimmed)
        _ = h.send(.lidTick(lidClosed: true, clamshellCausesSleep: false))
        _ = h.send(.setTimer(duration: 10)); h.advance(10)
        check("S9 timer expiry in external display mode never forces sleep", !h.log.contains(where: { $0.hasPrefix("sleepNow") }))
    }

    // 10-12 & 37-58: Low-battery pause, +5% hysteresis, fail-closed nil, AC immediate resume, in-flight recovery, expired timer
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: 600))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 20), ruleAvailable: true))
        check("S10 pauses at <= threshold and restores before sleep", !h.s.isOn && h.s.pausedForLowBattery && h.s.shouldRestoreOnLaunch && h.backlightPanel == 0.8 && h.log.contains("sleepNow(panel=0.8)"))
        // Hysteresis 21%..24% stays paused
        for p in [21, 22, 23, 24] {
            _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: p), ruleAvailable: true))
        }
        check("S51 hysteresis 21-24% stays paused", !h.s.isOn && h.s.pausedForLowBattery)
        // Fail-closed on nil battery
        _ = h.send(.batteryChanged(nil, ruleAvailable: true))
        check("S52 nil battery fails closed while paused", !h.s.isOn && h.s.pausedForLowBattery)
        // 25% resumes automatically
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 25), ruleAvailable: true))
        check("S51 battery 25% (+5%) auto-resumes", h.s.isOn && !h.s.pausedForLowBattery && h.s.deadline != nil)
        // In-flight power recovery cancels sleepnow and resumes
        h.log = []
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 18), ruleAvailable: true), autoCompleteAsync: false)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 18), ruleAvailable: true), autoCompleteAsync: false)
        h.flushPendingAsync()
        check("S53 in-flight AC recovery cancels sleepnow & resumes", h.s.isOn && !h.s.pausedForLowBattery && !h.log.contains(where: { $0.hasPrefix("sleepNow") }))
        // Timer expires during low-battery pause -> never resumes
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        h.advance(700)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
        check("S43 expired timer during pause clears state and stays off", !h.s.isOn && !h.s.pausedForLowBattery && !h.s.shouldRestoreOnLaunch && h.s.deadline == nil)
    }

    // S44: Three failed auto-resume attempts clear intent, notify, and stop power watcher
    do {
        var h = Harness()
        let ac = BatteryReading(onBattery: false, percent: 18), low = BatteryReading(onBattery: true, percent: 18)
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.batteryChanged(low, ruleAvailable: true))
        h.log = []; h.failNextPmset = 3
        _ = h.send(.batteryChanged(ac, ruleAvailable: true))
        h.advance(2); h.advance(2)
        check("S44 three failed restores clear intent and stop watching",
              h.log.filter { $0 == "pmset 1 FAIL" }.count == 3
              && h.log.contains { $0.hasPrefix("notify:autoResumeFailed") }
              && !h.s.isOn && !h.s.isPaused && !h.s.shouldRestoreOnLaunch && !h.s.powerWatcherActive && h.s.pendingRestore == nil)
    }

    // 13-18 & 24-36: Crash adopt, reboot auto-restore, manual quit, retries, external sync, assertion heal
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: true, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        h.advance(0.5)
        check("S13 crash adopt with closed lid dims", h.s.isOn && h.backlightPanel == 0)

        h.relaunch(lid: false, sleep: false)
        check("S24 non-manual reboot auto-restores", h.s.isOn && h.sleepDisabled && h.s.idleAssertionHeld)

        _ = h.send(.exitCleanup(interactive: true, beforeCleanupSleepDisabled: true))
        h.relaunch(lid: false, sleep: false)
        check("S25 manual quit stays off on relaunch", !h.s.isOn && !h.s.shouldRestoreOnLaunch)

        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        h.failNextAssertion = 1
        _ = h.send(.assertionResult(held: false))
        _ = h.send(.systemSync(sleepDisabled: true, ruleAvailable: true))
        // Retry once more cleanly
        _ = h.send(.systemSync(sleepDisabled: true, ruleAvailable: true))
        check("S32 sync heals missing idle assertion", h.s.idleAssertionHeld)

        // External disable while lid closed keeps screen dark until lid opens
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        _ = h.send(.systemSync(sleepDisabled: false, ruleAvailable: true))
        check("S17 external disable keeps closed lid dark", !h.s.isOn && h.backlightPanel == 0 && !h.log.contains("restore wake=true"))
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S17 opening lid restores brightness", h.backlightPanel == 0.8)
    }

    // 62: Canceled logout/restart + repeated powerOff + manual quit during grace
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: true))
        let tok1 = h.s.powerOffToken
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: false))
        let tok2 = h.s.powerOffToken
        _ = h.send(.powerOffGraceElapsed(token: tok1, sleepDisabled: false, ruleAvailable: true))
        check("S62 stale powerOff token ignored", !h.s.isOn && h.s.terminating)
        _ = h.send(.powerOffGraceElapsed(token: tok2, sleepDisabled: false, ruleAvailable: true))
        check("S62 latest powerOff token recovers active state", h.s.isOn && !h.s.terminating && h.sleepDisabled)
        // Manual quit during failed-poweroff grace
        h.failNextPmset = 2
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: true))
        check("S62 failed sync powerOff leaves sleepDisabled true", h.sleepDisabled && h.s.terminating)
        _ = h.send(.exitCleanup(interactive: true, beforeCleanupSleepDisabled: h.sleepDisabled))
        check("S62 manual quit during grace runs admin fallback & clears restore", !h.sleepDisabled && h.log.contains("admin disablesleep 0") && !h.s.shouldRestoreOnLaunch)
    }

    // 63-64: New v1.0.1 features (Custom Timer duration/clock-time + Quick Extend + Custom Battery Threshold + Uninstall Safety)
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let nowDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let sameDay = StayLidCore.deadlineForClockTime(hour: 23, minute: 30, now: nowDate, calendar: cal)
        check("S63 clock time later today stays same day", sameDay.timeIntervalSince(nowDate) > 4000 && sameDay.timeIntervalSince(nowDate) < 5000)
        let nextDay = StayLidCore.deadlineForClockTime(hour: 6, minute: 30, now: nowDate, calendar: cal)
        check("S63 earlier clock time wraps cleanly to tomorrow", nextDay.timeIntervalSince(nowDate) > 8 * 3600 && nextDay.timeIntervalSince(nowDate) < 9 * 3600)
        let near = cal.date(bySettingHour: 23, minute: 29, second: 30, of: nowDate)!
        let nearEnd = StayLidCore.deadlineForClockTime(hour: 23, minute: 30, now: near, calendar: cal)
        check("S63 clock target 30 seconds ahead stays today", nearEnd.timeIntervalSince(near) == 30)
        var delayed = Harness(); let target = delayed.now + 60
        _ = delayed.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil, timerDeadline: target), autoCompleteAsync: false)
        delayed.advance(10); delayed.flushPendingAsync()
        check("S63 enable latency preserves absolute timer target", delayed.s.deadline == target)
        check("S63 custom duration clamps 1m..24h", StayLidCore.clampedCustomDuration(hours: 0, minutes: 0) == 60 && StayLidCore.clampedCustomDuration(hours: 99, minutes: 99) == 86400)
        check("S63 compact badge formats cleanly", StayLidCore.formatCompactBadge(5400) == "1h30m" && StayLidCore.formatCompactBadge(300) == "5m" && StayLidCore.formatCompactBadge(45) == "45s")

        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.setTimer(duration: 900))
        _ = h.send(.extendTimer(seconds: 900))
        check("S64 extendTimer adds 15m cleanly", abs((h.s.deadline! - h.now) - 1800) < 0.01)
        _ = h.send(.setBatteryThreshold(35))
        check("S64 custom battery threshold 35% accepted & hysteresis=40%", h.s.batteryThreshold == 35 && h.s.batteryResumePercent == 40)
        _ = h.send(.uninstallCommit(sleepConfirmedEnabled: false, ruleRemoved: true))
        check("S64 uninstall refuses commit if sleep not confirmed", !h.s.uninstalled && h.log.contains("alert:uninstallFailedSleep"))
        _ = h.send(.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true))
        check("S64 uninstall commits cleanly when sleep confirmed & rule removed", h.s.uninstalled && !h.s.isOn && !h.s.shouldRestoreOnLaunch)
    }

    // 65: Saved timer expiring while a reboot auto-restore is retrying or in flight must never leave StayLid on without a timer
    do {
        var h = Harness()
        h.s.shouldRestoreOnLaunch = true; h.s.deadline = h.now + 3; h.s.timerTotalDuration = 600
        h.failNextPmset = 1
        h.relaunch(lid: false, sleep: false)
        check("S65 first restore attempt failed and a retry is pending", !h.s.isOn && h.s.pendingRestore != nil && h.s.deadline != nil)
        h.now += 3.5; _ = h.send(.timerTick)
        check("S65 timer expiring in the retry gap cancels the restore", !h.s.isOn && h.s.pendingRestore == nil && !h.s.shouldRestoreOnLaunch && h.s.deadline == nil)
        _ = h.send(.restoreRetryFired(ruleAvailable: true)); h.advance(5)
        check("S65 stays off afterwards", !h.s.isOn && !h.sleepDisabled)

        var g = Harness()
        g.s.shouldRestoreOnLaunch = true; g.s.deadline = g.now + 1; g.s.timerTotalDuration = 600
        _ = g.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true), autoCompleteAsync: false)
        g.now += 1.5; _ = g.send(.timerTick)
        check("S65 timer expiring during an in-flight restore keeps the deadline", g.s.isBusy && g.s.deadline != nil)
        g.flushPendingAsync()
        check("S65 in-flight restore that lands after expiry turns straight off", !g.s.isOn && !g.sleepDisabled && g.s.deadline == nil && g.log.contains("notify:timerEnded"))

        var r = Harness()
        r.s.shouldRestoreOnLaunch = true; r.s.deadline = r.now - 1; r.s.timerTotalDuration = 600
        r.relaunch(lid: false, sleep: false)
        check("S65 reboot with an already-expired saved timer never restores", !r.s.isOn && !r.sleepDisabled && !r.s.shouldRestoreOnLaunch && r.s.deadline == nil)

        var m = Harness()
        m.s.shouldRestoreOnLaunch = true; m.s.deadline = m.now + 600; m.s.timerTotalDuration = 3600
        m.failNextPmset = 1
        m.relaunch(lid: false, sleep: false)
        m.failNextPmset = 1
        _ = m.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        m.now += 700; _ = m.send(.timerTick)
        m.relaunch(lid: false, sleep: false)
        check("S65 failed manual enable during the retry gap, then expiry, never restores at next launch", !m.s.isOn && !m.s.isBusy && !m.sleepDisabled && !m.s.shouldRestoreOnLaunch && m.s.deadline == nil)
    }

    // 66: Out-of-range battery thresholds are clamped to 0...80
    do {
        var h = Harness()
        _ = h.send(.setBatteryThreshold(95)); let high = h.s.batteryThreshold
        _ = h.send(.setBatteryThreshold(-5))
        check("S66 battery threshold clamps to 0...80", high == 80 && h.s.batteryThreshold == 0)
    }

    // 67: Waking from sleep while paused re-reads the battery and auto-resumes
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: false, timerDuration: nil))
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        check("S67 paused for low battery before sleep", !h.s.isOn && h.s.pausedForLowBattery && !h.sleepDisabled)
        _ = h.send(.wake(sleepDisabled: false, battery: BatteryReading(onBattery: false, percent: 15), lidClosed: false, ruleAvailable: true))
        check("S67 wake on AC auto-resumes", h.s.isOn && h.sleepDisabled && !h.s.pausedForLowBattery && h.log.contains("notify:autoResumed"))
    }

    // 68: "Enable Anyway" consent holds when battery is refreshed before enable completes
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 100), ruleAvailable: true))
        _ = h.send(.requestEnable(lowBatteryConsent: true, timerDuration: nil), autoCompleteAsync: false)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        h.flushPendingAsync()
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 14), ruleAvailable: true))
        check("S68 Enable Anyway keeps StayLid on at 14%", h.s.isOn && !h.s.batteryArmed && h.sleepDisabled)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 14), ruleAvailable: true))
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 14), ruleAvailable: true))
        check("S68 protection re-arms after plugging in and unplugging", !h.s.isOn && h.s.pausedForLowBattery)
    }

    // S-UI1: stepCustomMinutes adaptive & fine stepping
    check("S-UI1 stepCustomMinutes adaptive & fine",
          StayLidCore.stepCustomMinutes(7, up: true) == 10
          && StayLidCore.stepCustomMinutes(55, up: true) == 60
          && StayLidCore.stepCustomMinutes(60, up: true) == 75
          && StayLidCore.stepCustomMinutes(235, up: true) == 240
          && StayLidCore.stepCustomMinutes(240, up: true) == 270
          && StayLidCore.stepCustomMinutes(1440, up: true) == 1440
          && StayLidCore.stepCustomMinutes(60, up: false) == 55
          && StayLidCore.stepCustomMinutes(62, up: false) == 60
          && StayLidCore.stepCustomMinutes(75, up: false) == 60
          && StayLidCore.stepCustomMinutes(240, up: false) == 225
          && StayLidCore.stepCustomMinutes(245, up: false) == 240
          && StayLidCore.stepCustomMinutes(5, up: false) == 5
          && StayLidCore.stepCustomMinutes(3, up: false) == 3
          && StayLidCore.stepCustomMinutes(1, up: false, fine: true) == 1
          && StayLidCore.stepCustomMinutes(1440, up: true, fine: true) == 1440
          && StayLidCore.stepCustomMinutes(90, up: true, fine: true) == 91)

    // S-UI2: stepClockMinute quarter-hour snap, midnight wrap & fine
    check("S-UI2 stepClockMinute quarter-hour & wrap",
          StayLidCore.stepClockMinute(242, up: true) == 255
          && StayLidCore.stepClockMinute(242, up: false) == 240
          && StayLidCore.stepClockMinute(1425, up: true) == 0
          && StayLidCore.stepClockMinute(0, up: false) == 1425
          && StayLidCore.stepClockMinute(240, up: false) == 225
          && StayLidCore.stepClockMinute(0, up: false, fine: true) == 1439)

    // S-UI3: displayPhase
    do {
        var s = StayLidState()
        let pOff = s.displayPhase == .off
        s.pausedForLowBattery = true; let pPaused = s.displayPhase == .paused
        s.op = .enabling(lowBatteryConsent: false, fromBatteryPause: true, attempt: 1, allowImmediateResume: false)
        let pTurnOnFromPause = s.displayPhase == .turningOn
        s.op = nil; s.pausedForLowBattery = false; s.isOn = true; let pOn = s.displayPhase == .on
        s.op = .disabling(reason: .user, thresholdAtStart: 20); let pTurnOff = s.displayPhase == .turningOff
        check("S-UI3 displayPhase covers all 5 phases", pOff && pPaused && pTurnOnFromPause && pOn && pTurnOff)
    }

    // S-UI4: timerFractionRemaining
    do {
        var s = StayLidState()
        let nilCheck = s.timerFractionRemaining(now: 100) == nil
        s.deadline = 200; s.timerTotalDuration = 100
        let f1 = s.timerFractionRemaining(now: 100) == 1.0
        let fHalf = s.timerFractionRemaining(now: 150) == 0.5
        let f0 = s.timerFractionRemaining(now: 250) == 0.0
        s.timerTotalDuration = 0
        let fZeroTotal = s.timerFractionRemaining(now: 150) == 1.0
        s.deadline = 100.25; s.timerTotalDuration = 0.25
        let fSub1 = s.timerFractionRemaining(now: 100) == 1.0
        let fSubHalf = s.timerFractionRemaining(now: 100.125) == 0.5
        check("S-UI4 timerFractionRemaining handles nil/start/half/expired/zeroTotal/subsecond",
              nilCheck && f1 && fHalf && f0 && fZeroTotal && fSub1 && fSubHalf)
    }
}

// MARK: - Part 2: 16 Historical-Bug Property-Based Tests (10,000 randomized traces)

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func bool() -> Bool { (next() & 1) == 1 }
}

func checkStepInvariants(before: StayLidState, event: StayLidEvent, after: StayLidState, fx: [StayLidEffect], now: TimeInterval) -> String? {
    // I1 (B4): Never restore(wakeDisplay: true) while lidClosed == true
    if after.lidClosed == true && fx.contains(.restoreBacklight(wakeDisplay: true)) {
        return "I1 VIOLATED: restoreBacklight(wakeDisplay: true) while lidClosed == true"
    }
    // I2 (B3): Whenever sleepNow is emitted while lid is closed & dimmed, restoreBacklight(false) strictly precedes sleepNow
    if let sIdx = fx.firstIndex(of: .sleepNow), before.backlightDimmed && after.lidClosed == true {
        guard let rIdx = fx.firstIndex(of: .restoreBacklight(wakeDisplay: false)), rIdx < sIdx else {
            return "I2 VIOLATED: sleepNow while dimmed without prior restoreBacklight(false)"
        }
    }
    // I3 (B2): Lid debounce never dims before due time (lidDebounceFired, or the lidTick the app sends when its debounce timer fires)
    if let due = before.pendingDimAt, now < due, fx.contains(.dimBacklight) {
        switch event { case .lidDebounceFired, .lidTick: return "I3 VIOLATED: dimmed before debounce elapsed"; default: break }
    }
    // I4 (B7): External display mode never dims or sleeps
    if after.clamshellCausesSleep == false && (fx.contains(.dimBacklight) || fx.contains(.sleepNow)) {
        return "I4 VIOLATED: dim or sleepNow emitted while clamshellCausesSleep == false"
    }
    // I5 (B9): Interactive exit always clears restore/pause/deadline
    if case .exitCleanup(let interactive, _) = event, interactive, !before.uninstalled {
        if after.shouldRestoreOnLaunch || after.pausedForLowBattery || after.deadline != nil {
            return "I5 VIOLATED: interactive exit left restore/pause/deadline set"
        }
    }
    // I6 (B13): Expired timer never auto-resumes via battery/restore
    if let d = before.deadline, d <= now, !before.isOn {
        if case .batteryChanged = event, fx.contains(.setSleepDisabled(true)) {
            return "I6 VIOLATED: auto-resumed with expired timer on batteryChanged"
        }
        if case .restoreRetryFired = event, fx.contains(.setSleepDisabled(true)) {
            return "I6 VIOLATED: auto-resumed with expired timer on restoreRetryFired"
        }
    }
    // I7 (B11): Hysteresis anti-oscillation on batteryChanged (non-threshold-lowering)
    if case .batteryChanged(let reading, _) = event, before.pausedForLowBattery, !before.isOn,
       before.batteryThreshold > 0, let b = reading, b.onBattery, b.percent < before.batteryResumePercent {
        if fx.contains(.setSleepDisabled(true)) {
            return "I7 VIOLATED: auto-resumed inside hysteresis band (\(b.percent)% < \(before.batteryResumePercent)%)"
        }
    }
    // I8 (B11): Fail-closed when battery == nil while paused & threshold > 0
    if case .batteryChanged(nil, _) = event, before.pausedForLowBattery, !before.isOn, before.batteryThreshold > 0 {
        if fx.contains(.setSleepDisabled(true)) {
            return "I8 VIOLATED: auto-resumed with nil battery while threshold > 0"
        }
    }
    // I11 (B15): Uninstall only transitions false -> true if sleepConfirmedEnabled && ruleRemoved
    if case .uninstallCommit(let confirmed, let removed) = event, !before.uninstalled, !(confirmed && removed), after.uninstalled {
        return "I11 VIOLATED: uninstalled without sleep confirmation & rule removal"
    }
    // I14: State-mode exclusivity (never simultaneously isOn and pausedForLowBattery)
    if after.isOn && after.pausedForLowBattery {
        return "I14 VIOLATED: isOn && pausedForLowBattery simultaneously true"
    }
    // I9: When !isOn and !uninstalled, idleAssertionHeld must be false
    if !after.isOn && after.idleAssertionHeld {
        return "I9 VIOLATED: idleAssertionHeld while !isOn"
    }
    // I13: No orphan dimmed display when not terminating/uninstalled:
    // if backlightDimmed is true while !terminating && !uninstalled, lidWatcherActive MUST be true
    if after.backlightDimmed && !after.terminating && !after.uninstalled && !after.lidWatcherActive {
        return "I13 VIOLATED: backlightDimmed == true while lidWatcherActive == false (orphan black screen)"
    }
    // I15: Never dim an already-dimmed display (would overwrite saved brightness with 0!)
    if before.backlightDimmed && fx.contains(.dimBacklight) {
        return "I15 VIOLATED: emitted dimBacklight while already dimmed"
    }
    // I16: Threshold bounds always 0...80
    if after.batteryThreshold < 0 || after.batteryThreshold > 80 {
        return "I16 VIOLATED: batteryThreshold out of [0, 80]"
    }
    // I17: Uninstalled is an absorbing terminal state (never turns back on, never starts watchers, never emits pmset/dim/sleepNow)
    if before.uninstalled {
        if after.isOn || after.isBusy || after.lidWatcherActive || after.powerWatcherActive || after.idleAssertionHeld
            || fx.contains(.setSleepDisabled(true)) || fx.contains(.dimBacklight) || fx.contains(.sleepNow) {
            return "I17 VIOLATED: uninstalled state was not absorbing on \(event)"
        }
    }
    return nil
}

var propertyTraces = 0
var propertyTransitions = 0
var propertyFailure: String? = nil

func runPropertyTests(traceCount: Int = 10_000) {
    var rng = SplitMix64(state: 0x57A1_11D0_2026_1204)
    for t in 0..<traceCount {
        var s = StayLidState()
        var now: TimeInterval = 1_000_000
        let initSleep = rng.bool()
        let initLid = rng.bool()
        let initCauses = rng.bool()
        let initBat: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: [10, 15, 20, 22, 24, 25, 50, 90][rng.int(8)])
        _ = StayLidCore.reduce(&s, event: .launch(sleepDisabled: initSleep, backlightDimmed: rng.bool(), lidClosed: initLid, clamshellCausesSleep: initCauses, battery: initBat, ruleAvailable: rng.int(5) != 0), now: now)
        propertyTraces += 1

        let steps = 25 + rng.int(25)
        for step in 0..<steps {
            let before = s
            let dt: TimeInterval = [0.0, 0.2, 0.5, 1.0, 5.0, 30.0, 120.0][rng.int(7)]
            now += dt

            let ev: StayLidEvent
            switch rng.int(24) {
            case 0: ev = .requestEnable(lowBatteryConsent: rng.bool(), timerDuration: rng.bool() ? 60 : nil)
            case 1: ev = .requestDisable
            case 2: ev = .cancelLowBatteryPause
            case 3: ev = .setTimer(duration: [30, 60, 1800][rng.int(3)])
            case 4: ev = .extendTimer(seconds: 900)
            case 5: ev = .cancelTimer
            case 6: ev = .setBatteryThreshold([-5, 0, 10, 20, 30, 40, 95][rng.int(7)])
            case 7: ev = .lidChanged(closed: rng.bool(), clamshellCausesSleep: rng.bool())
            case 8: ev = .lidDebounceFired
            case 9: ev = .lidTick(lidClosed: s.lidClosed, clamshellCausesSleep: rng.bool())
            case 10: ev = .backlightDimResult(ok: rng.bool())
            case 11: ev = .backlightRestoreResult(ok: rng.bool())
            case 12: ev = .assertionResult(held: rng.bool())
            case 13:
                let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: [5, 15, 20, 22, 24, 25, 35, 80][rng.int(8)])
                ev = .batteryChanged(b, ruleAvailable: rng.int(5) != 0)
            case 14:
                let reading: Bool? = [nil, false, true][rng.int(3)]
                ev = .systemSync(sleepDisabled: reading, ruleAvailable: rng.int(5) != 0)
            case 15: ev = .timerTick
            case 16: ev = .restoreRetryFired(ruleAvailable: rng.int(4) != 0)
            case 17: ev = .enableCompleted(ok: rng.bool())
            case 18: ev = .disableCompleted(ok: rng.bool(), sleepConfirmedEnabled: rng.bool())
            case 19: ev = .powerOffRequested(beforeCleanupSleepDisabled: [nil, false, true][rng.int(3)])
            case 20: ev = .powerOffGraceElapsed(token: rng.bool() ? s.powerOffToken : max(0, s.powerOffToken - 1), sleepDisabled: [nil, false, true][rng.int(3)], ruleAvailable: rng.bool())
            case 21:
                let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: [15, 22, 25, 80][rng.int(4)])
                ev = .wake(sleepDisabled: [nil, false, true][rng.int(3)], battery: b, lidClosed: [nil, false, true][rng.int(3)], ruleAvailable: rng.int(5) != 0)
            case 22: ev = .displayWake(lidClosed: [nil, false, true][rng.int(3)])
            default:
                if rng.bool() { ev = .exitCleanup(interactive: rng.bool(), beforeCleanupSleepDisabled: [nil, false, true][rng.int(3)]) }
                else { ev = .uninstallCommit(sleepConfirmedEnabled: rng.bool(), ruleRemoved: rng.bool()) }
            }

            let fx = StayLidCore.reduce(&s, event: ev, now: now)
            propertyTransitions += 1
            if let err = checkStepInvariants(before: before, event: ev, after: s, fx: fx, now: now) {
                propertyFailure = "Trace #\(t) step \(step) (\(ev)): \(err)"
                return
            }
        }
    }
}

// MARK: - Part 3: BFS Model Checker over StayLidCore

typealias AbstractKey = StayLidState

func canonicalize(_ state: StayLidState, at eventTime: TimeInterval, origin: TimeInterval) -> (AbstractKey, StayLidState) {
    func rebase(_ t: TimeInterval?, nominal: TimeInterval) -> TimeInterval? {
        guard let t = t else { return nil }
        return t <= eventTime ? origin : origin + nominal
    }
    var s = state
    if s.uninstalled {
        let dimmed = s.backlightDimmed
        s = StayLidState(); s.uninstalled = true; s.terminating = true; s.backlightDimmed = dimmed
        return (s, s)
    }
    s.powerOffToken = s.terminating ? 1 : 0
    s.sessionStartedAt = nil
    s.timerTotalDuration = 0
    s.batteryThreshold = s.batteryThreshold == 0 ? 0 : 20
    s.lidClosed = s.lidClosed == true
    if !s.isOn { s.batteryArmed = true }
    s.dimFailures = (!s.isOn || s.terminating || s.backlightDimmed) ? 0 : min(s.dimFailures, StayLidState.maxDimFailures)
    s.deadline = rebase(s.deadline, nominal: 100)
    s.pendingDimAt = rebase(s.pendingDimAt, nominal: 0.5)
    s.timerRetryAt = rebase(s.timerRetryAt, nominal: 30)
    s.pendingTimerDeadlineOnEnable = rebase(s.pendingTimerDeadlineOnEnable, nominal: 100)
    if var r = s.pendingRestore {
        r.at = r.at <= eventTime ? origin : origin + 2
        s.pendingRestore = r
    }
    return (s, s)
}

struct FormalResult {
    var visitedStates: Int = 0
    var transitionsChecked: Int = 0
    var completed: Bool = false
    var counterexample: (invariant: String, trace: [String])? = nil
    var livenessViolations: Int = 0
}

func runExhaustiveFormalVerifier(maxStates: Int = 500_000) -> FormalResult {
    let now: TimeInterval = 10_000
    var res = FormalResult()
    var visited: Set<AbstractKey> = []
    var queue: [(StayLidState, [String])] = []

    // Initial states: launched off/on, AC/low-battery, lid open/closed
    for initOn in [false, true] {
        for initLid in [false, true] {
            for initBat in [BatteryReading(onBattery: false, percent: 100), BatteryReading(onBattery: true, percent: 15)] {
                var s = StayLidState()
                _ = StayLidCore.reduce(&s, event: .launch(sleepDisabled: initOn, backlightDimmed: false, lidClosed: initLid, clamshellCausesSleep: true, battery: initBat, ruleAvailable: true), now: now)
                let (k, rep) = canonicalize(s, at: now, origin: now)
                if visited.insert(k).inserted {
                    queue.append((rep, ["launch(on=\(initOn),lid=\(initLid),bat=\(initBat.onBattery ? "\(initBat.percent)%" : "AC"))"]))
                }
            }
        }
    }

    // Representative battery abstraction covering all critical equivalence classes:
    // AC, onBattery low (15 <= 20), hysteresis band (22 in 21..24), recovered (25 >= 25), nil
    let batClasses: [BatteryReading?] = [
        BatteryReading(onBattery: false, percent: 100),
        BatteryReading(onBattery: true, percent: 15),
        BatteryReading(onBattery: true, percent: 22),
        BatteryReading(onBattery: true, percent: 25),
        nil
    ]

    var head = 0
    while head < queue.count && res.visitedStates < maxStates {
        let (state, trace) = queue[head]
        head += 1
        res.visitedStates += 1

        // One-step recovery check I12: every busy state clears op on failed completion
        if let op = state.op {
            var tmp = state
            switch op {
            case .enabling: _ = StayLidCore.reduce(&tmp, event: .enableCompleted(ok: false), now: now)
            case .disabling: _ = StayLidCore.reduce(&tmp, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: now)
            }
            if tmp.isBusy { res.livenessViolations += 1 }
        }

        // One-step recovery check I10: powerOff terminating state (without userQuit/uninstalled) clears terminating on latest grace token
        if state.terminating && !state.userQuit && !state.uninstalled {
            var tmp = state
            _ = StayLidCore.reduce(&tmp, event: .powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: state.ruleAvailable), now: now)
            if tmp.terminating { res.livenessViolations += 1 }
        }

        // Generate all relevant abstract transitions from `state`
        var events: [(StayLidEvent, TimeInterval)] = [
            (.requestEnable(lowBatteryConsent: false, timerDuration: nil), now),
            (.requestEnable(lowBatteryConsent: true, timerDuration: 60), now),
            (.requestDisable, now),
            (.cancelLowBatteryPause, now),
            (.setTimer(duration: 60), now),
            (.cancelTimer, now),
            (.setBatteryThreshold(0), now),
            (.setBatteryThreshold(20), now),
            (.lidChanged(closed: !((state.lidClosed == true)), clamshellCausesSleep: state.clamshellCausesSleep), now),
            (.lidTick(lidClosed: state.lidClosed, clamshellCausesSleep: !state.clamshellCausesSleep), now),
            (.systemSync(sleepDisabled: state.isOn, ruleAvailable: state.ruleAvailable), now),
            (.systemSync(sleepDisabled: !state.isOn, ruleAvailable: state.ruleAvailable), now),
            (.wake(sleepDisabled: state.isOn, battery: state.battery, lidClosed: state.lidClosed, ruleAvailable: state.ruleAvailable), now),
            (.displayWake(lidClosed: nil), now),
            (.powerOffRequested(beforeCleanupSleepDisabled: state.isOn), now),
            (.exitCleanup(interactive: true, beforeCleanupSleepDisabled: state.isOn), now),
            (.uninstallCommit(sleepConfirmedEnabled: false, ruleRemoved: true), now),
            (.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: false), now),
            (.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), now),
        ]
        if state.isOn && !state.idleAssertionHeld {
            events.append((.assertionResult(held: true), now))
            events.append((.assertionResult(held: false), now))
        }
        if state.pendingDimAt != nil { events.append((.lidDebounceFired, now + 1)) }
        if state.deadline != nil { events.append((.timerTick, now + 200)) }
        if state.pendingRestore != nil {
            events.append((.restoreRetryFired(ruleAvailable: state.ruleAvailable), now + 5))
            events.append((.restoreRetryFired(ruleAvailable: false), now + 5))
        }
        if state.terminating { events.append((.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: state.ruleAvailable), now + 25)) }
        if case .enabling = state.op {
            events.append((.enableCompleted(ok: true), now))
            events.append((.enableCompleted(ok: false), now))
        }
        if case .disabling = state.op {
            events.append((.disableCompleted(ok: true, sleepConfirmedEnabled: true), now))
            events.append((.disableCompleted(ok: false, sleepConfirmedEnabled: true), now))
            events.append((.disableCompleted(ok: false, sleepConfirmedEnabled: false), now))
        }
        if state.backlightDimmed {
            events.append((.backlightRestoreResult(ok: true), now))
            events.append((.backlightRestoreResult(ok: false), now))
        } else if state.isOn && state.lidClosed == true {
            events.append((.backlightDimResult(ok: true), now))
            events.append((.backlightDimResult(ok: false), now))
        }
        for b in batClasses where b != state.battery {
            events.append((.batteryChanged(b, ruleAvailable: state.ruleAvailable), now))
        }

        for (ev, tNow) in events {
            var next = state
            let fx = StayLidCore.reduce(&next, event: ev, now: tNow)
            res.transitionsChecked += 1
            if let violation = checkStepInvariants(before: state, event: ev, after: next, fx: fx, now: tNow) {
                res.counterexample = (violation, trace + ["\(ev)"])
                return res
            }
            let (k, rep) = canonicalize(next, at: tNow, origin: now)
            if visited.insert(k).inserted {
                queue.append((rep, trace + ["\(ev)"]))
            }
        }
    }
    res.completed = head == queue.count
    return res
}

runRegressionScenarios()
let tReg = CFAbsoluteTimeGetCurrent() - tStart

let tPropStart = CFAbsoluteTimeGetCurrent()
runPropertyTests(traceCount: 10_000)
let tProp = CFAbsoluteTimeGetCurrent() - tPropStart

let tBfsStart = CFAbsoluteTimeGetCurrent()
let formal = runExhaustiveFormalVerifier(maxStates: 500_000)
let tBfs = CFAbsoluteTimeGetCurrent() - tBfsStart

let totalTime = CFAbsoluteTimeGetCurrent() - tStart

print("=== StayLid Verification Report ===")
print(String(format: "1. Regression Scenarios: %d/%d passed (%.4fs)", passCount, passCount + failMessages.count, tReg))
for f in failMessages { print("   ❌ FAIL: \(f)") }
print(String(format: "2. Property-Based Tests: %d randomized traces / %d transitions -> %@ (%.4fs)",
             propertyTraces, propertyTransitions, propertyFailure == nil ? "PASS (0 failures)" : "FAIL: \(propertyFailure!)", tProp))
let bfsStatus: String
if formal.counterexample != nil || formal.livenessViolations > 0 { bfsStatus = "FAIL" }
else if !formal.completed { bfsStatus = "INCOMPLETE (state limit reached)" }
else { bfsStatus = "PASS (enumerated model, 0 counterexamples)" }
print(String(format: "3. BFS Model Check: %d abstract states / %d transitions / recoveryViolations=%d -> %@ (%.4fs)",
             formal.visitedStates, formal.transitionsChecked, formal.livenessViolations, bfsStatus, tBfs))
if let ce = formal.counterexample {
    print("   🔍 Counterexample: \(ce.invariant)")
    for (i, step) in ce.trace.enumerated() { print("      [\(i)] \(step)") }
}
print(String(format: "Total verification runtime: %.4fs", totalTime))

let allOK = failMessages.isEmpty && propertyFailure == nil && formal.completed && formal.counterexample == nil && formal.livenessViolations == 0
exit(allOK ? 0 : 1)
