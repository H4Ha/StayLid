// ============================================================
//  StayLid v1.5.0 Model-Check & Property-Based Test Engine
//  (Compiled directly with Sources/StayLidCore.swift)
//
//  1. Deterministic regression scenarios S1–S129 (virtual clock)
//  2. Property-based tests covering all 53 historical & newly found bugs (B1–B53)
//     and 67 invariants (I1–I67) across 25,000 randomized traces + helper checks
//  3. Multi-core bit-packed BFS model check over a canonicalized abstraction of
//     the reducer state:
//     - 3A: v1.0.2-domain speed benchmark vs v1.0.2 (5.80s baseline)
//     - 3B: v1.1 domain (Thermal Guard + AC-Only + persisted-launch seeds) +
//           bounded SafeOff reachability check
//     - 3C: v1.3.0 composition domain (Schedule + CLI + Linger + Recovery + One-Shot + Manual Dim + Wake)
//     - 3D: v1.4.0 wake-hold domain (AC-Scoped Wake Hold + Inherited AC-Scoped Leases + Safety + CLI + Schedule)
// ============================================================

import Dispatch
import Foundation

// MARK: - Virtual Harness for Deterministic Scenarios

struct Harness {
    var s = StayLidState()
    var now: TimeInterval = 1_700_000_000
    var sleepDisabled = false, sleepReadingKnown = true
    var backlightPanel: Float = 0.8
    var failNextPmset = 0, failNextRestore = 0, failNextDim = 0, failNextAssertion = 0, failNextDisplayAssertion = 0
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
            if autoCompleteAsync { completeSleepOp(on: on, autoCompleteFollowup: true) } else { pendingSleepEffects.append(on) }
        case .syncDisableSleepOnExit(let interactive):
            if failNextPmset > 0 {
                failNextPmset -= 1; log.append("syncDisable FAIL")
                if interactive { sleepDisabled = false; log.append("admin disablesleep 0") }
            } else { sleepDisabled = false; log.append("syncDisable 0") }
        case .sleepNow: log.append("sleepNow(panel=\(backlightPanel))")
        case .acquireIdleAssertion:
            if failNextAssertion > 0 { failNextAssertion -= 1; log.append("assertion FAIL"); _ = send(.assertionResult(held: false)) }
            else { log.append("assertion +"); _ = send(.assertionResult(held: true)) }
        case .releaseIdleAssertion: log.append("assertion -")
        case .acquireDisplayAssertion:
            if failNextDisplayAssertion > 0 { failNextDisplayAssertion -= 1; log.append("displayAssertion FAIL"); _ = send(.displayAssertionResult(held: false)) }
            else { log.append("displayAssertion +"); _ = send(.displayAssertionResult(held: true)) }
        case .releaseDisplayAssertion: log.append("displayAssertion -")
        case .dimBacklight:
            if failNextDim > 0 { failNextDim -= 1; log.append("dim FAIL"); _ = send(.backlightDimResult(ok: false)) }
            else { backlightPanel = 0; log.append("dim"); _ = send(.backlightDimResult(ok: true)) }
        case .restoreBacklight(let wake):
            if failNextRestore > 0 { failNextRestore -= 1; log.append("restore FAIL wake=\(wake)"); _ = send(.backlightRestoreResult(ok: false)) }
            else { backlightPanel = 0.8; log.append("restore wake=\(wake)"); _ = send(.backlightRestoreResult(ok: true)) }
        case .reassertBacklightSoon: log.append("reassert")
        case .lockScreen: log.append("lockScreen")
        case .dropCliLeases: log.append("dropCliLeases")
        case .dropAcScopedWakeLeases: log.append("dropAcScopedWakeLeases")
        case .notify(let n): log.append("notify:\(n)")
        case .alert(let a): log.append("alert:\(a)")
        case .schedulePowerOffGrace(let tok): log.append("powerOffGrace:\(tok)")
        case .persistState: break
        }
    }

    mutating func completeSleepOp(on: Bool, autoCompleteFollowup: Bool = true) {
        if failNextPmset > 0 {
            failNextPmset -= 1; log.append("pmset \(on ? 1 : 0) FAIL")
            if on { _ = send(.enableCompleted(ok: false), autoCompleteAsync: autoCompleteFollowup) }
            else { _ = send(.disableCompleted(ok: false, sleepConfirmedEnabled: sleepReadingKnown && !sleepDisabled), autoCompleteAsync: autoCompleteFollowup) }
        } else {
            sleepDisabled = on; log.append("pmset \(on ? 1 : 0)")
            if on { _ = send(.enableCompleted(ok: true), autoCompleteAsync: autoCompleteFollowup) }
            else { _ = send(.disableCompleted(ok: true, sleepConfirmedEnabled: true), autoCompleteAsync: autoCompleteFollowup) }
        }
    }

    mutating func flushPendingAsync() {
        while !pendingSleepEffects.isEmpty { completeSleepOp(on: pendingSleepEffects.removeFirst(), autoCompleteFollowup: true) }
    }

    mutating func relaunch(lid: Bool? = false, sleep: Bool = false, battery: BatteryReading? = BatteryReading(onBattery: false, percent: 100), thermal: ThermalLevel = .nominal, causesSleep: Bool = true) {
        var persisted = StayLidState()
        persisted.shouldRestoreOnLaunch = s.shouldRestoreOnLaunch
        persisted.pauseReason = s.pauseReason
        persisted.deadline = s.deadline
        persisted.timerTotalDuration = s.timerTotalDuration
        persisted.batteryThreshold = s.batteryThreshold
        persisted.thermalGuardEnabled = s.thermalGuardEnabled
        persisted.keepDisplayAwakeWhileOpen = s.keepDisplayAwakeWhileOpen
        let wasDimmed = s.backlightDimmed
        s = persisted; sleepDisabled = sleep; pendingSleepEffects = []; log = []
        _ = send(.launch(sleepDisabled: sleep, backlightDimmed: wasDimmed, lidClosed: lid, clamshellCausesSleep: causesSleep, battery: battery, thermal: thermal, ruleAvailable: ruleAvailable))
    }

    mutating func advance(_ dt: TimeInterval) {
        now += dt
        if let due = s.pendingDimAt, now >= due { _ = send(.lidDebounceFired) }
        if let due = s.pendingRestore?.at, now >= due { _ = send(.restoreRetryFired(ruleAvailable: ruleAvailable)) }
        if let due = s.disableRetryAt, now >= due { _ = send(.disableRetryFired(ruleAvailable: ruleAvailable)) }
        if s.deadline != nil { _ = send(.timerTick) }
        if s.cliLingerDeadline != nil { _ = send(.cliLingerTick) }
        if s.lidWatcherActive { _ = send(.lidTick(lidClosed: s.lidClosed, clamshellCausesSleep: s.clamshellCausesSleep)) }
    }
}

var passCount = 0
var failMessages: [String] = []
func check(_ name: String, _ ok: Bool) {
    if ok { passCount += 1 } else { failMessages.append(name) }
}

// MARK: - Part 1: Deterministic Regression Scenarios (S1–S101)

let tStart = CFAbsoluteTimeGetCurrent()

func runRegressionScenarios() {
    let ac = BatteryReading(onBattery: false, percent: 100)

    // S1-S3
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        check("S1 enable sets SleepDisabled & assertion", h.s.isOn && h.sleepDisabled && h.s.idleAssertionHeld && h.s.lidWatcherActive && h.backlightPanel == 0.8)
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
        check("S2 lid close waits 0.5s debounce", h.backlightPanel == 0.8 && h.s.pendingDimAt != nil)
        h.advance(0.5)
        check("S2 dims after 0.5s", h.backlightPanel == 0 && h.s.backlightDimmed)
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S3 lid open restores immediately with wake", h.backlightPanel == 0.8 && !h.s.backlightDimmed && h.log.contains("restore wake=true"))
    }

    // S4
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.2)
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true)); h.advance(1.0)
        check("S4 flutter < 0.5s never dims", !h.log.contains("dim") && h.backlightPanel == 0.8)
    }

    // S5
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        h.failNextRestore = 2
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S5 keeps dimmed flag after first restore fail", h.s.backlightDimmed && h.s.lidWatcherActive)
        h.advance(1.0); h.advance(1.0)
        check("S5 succeeds on 3rd tick", !h.s.backlightDimmed && h.backlightPanel == 0.8)
    }

    // S6-S7, S22
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.setTimer(duration: 1800))
        check("S22 setTimer while off auto-enables", h.s.isOn && h.s.deadline != nil)
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5); h.advance(1800)
        let rIdx = h.log.firstIndex(of: "restore wake=false") ?? 999
        let sIdx = h.log.firstIndex(where: { $0.hasPrefix("sleepNow") }) ?? -1
        check("S6 closed-lid timer restores before sleep without wake", !h.s.isOn && !h.sleepDisabled && rIdx < sIdx && !h.log.contains("restore wake=true") && h.log.contains("notify:timerEnded"))

        var h7 = Harness()
        _ = h7.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h7.send(.setTimer(duration: 60)); h7.failNextPmset = 1; h7.advance(60)
        check("S7 timer fail preserves deadline & schedules retry", h7.s.isOn && h7.s.deadline != nil && h7.s.timerRetryAt != nil)
        h7.advance(30)
        check("S7 retry after 30s turns off", !h7.s.isOn && !h7.sleepDisabled && !h7.log.contains(where: { $0.hasPrefix("sleepNow") }))
    }

    // S9
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: false, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: false)); h.advance(1.0)
        check("S9 external display mode skips dim", h.backlightPanel == 0.8 && !h.s.backlightDimmed)
        _ = h.send(.lidTick(lidClosed: true, clamshellCausesSleep: true))
        check("S9 exiting external display while lid closed dims", h.backlightPanel == 0 && h.s.backlightDimmed)
        _ = h.send(.lidTick(lidClosed: true, clamshellCausesSleep: false))
        _ = h.send(.setTimer(duration: 10)); h.advance(10)
        check("S9 timer expiry in external display mode never forces sleep", !h.log.contains(where: { $0.hasPrefix("sleepNow") }))
    }

    // S10, S43, S51-S53
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: 600))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 20), ruleAvailable: true))
        check("S10 pauses at <= threshold and restores before sleep", !h.s.isOn && h.s.pausedForLowBattery && h.s.shouldRestoreOnLaunch && h.backlightPanel == 0.8 && h.log.contains("sleepNow(panel=0.8)"))
        for p in [21, 22, 23, 24] { _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: p), ruleAvailable: true)) }
        check("S51 hysteresis 21-24% stays paused", !h.s.isOn && h.s.pausedForLowBattery)
        _ = h.send(.batteryChanged(nil, ruleAvailable: true))
        check("S52 nil battery fails closed while paused", !h.s.isOn && h.s.pausedForLowBattery)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 25), ruleAvailable: true))
        check("S51 battery 25% (+5%) auto-resumes", h.s.isOn && !h.s.pausedForLowBattery && h.s.deadline != nil)
        h.log = []
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 18), ruleAvailable: true), autoCompleteAsync: false)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 18), ruleAvailable: true), autoCompleteAsync: false)
        h.flushPendingAsync()
        check("S53 in-flight AC recovery cancels sleepnow & resumes", h.s.isOn && !h.s.pausedForLowBattery && !h.log.contains(where: { $0.hasPrefix("sleepNow") }))
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        h.advance(700)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
        check("S43 expired timer during pause clears state and stays off", !h.s.isOn && !h.s.pausedForLowBattery && !h.s.shouldRestoreOnLaunch && h.s.deadline == nil)
    }

    // S44
    do {
        var h = Harness()
        let acLow = BatteryReading(onBattery: false, percent: 18), low = BatteryReading(onBattery: true, percent: 18)
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: acLow, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h.send(.batteryChanged(low, ruleAvailable: true))
        h.log = []; h.failNextPmset = 3
        _ = h.send(.batteryChanged(acLow, ruleAvailable: true))
        h.advance(2); h.advance(2)
        check("S44 three failed restores clear intent and stop watching",
              h.log.filter { $0 == "pmset 1 FAIL" }.count == 3
              && h.log.contains { $0.contains("autoResumeFailed(fromPause: Optional(") && $0.contains("battery") }
              && !h.s.isOn && !h.s.isPaused && !h.s.shouldRestoreOnLaunch && !h.s.powerWatcherActive && h.s.pendingRestore == nil)
    }

    // S13, S17, S24, S25, S32
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: true, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        h.advance(0.5)
        check("S13 crash adopt with closed lid dims", h.s.isOn && h.backlightPanel == 0)
        h.relaunch(lid: false, sleep: false)
        check("S24 non-manual reboot auto-restores", h.s.isOn && h.sleepDisabled && h.s.idleAssertionHeld)
        _ = h.send(.exitCleanup(interactive: true, beforeCleanupSleepDisabled: true))
        h.relaunch(lid: false, sleep: false)
        check("S25 manual quit stays off on relaunch", !h.s.isOn && !h.s.shouldRestoreOnLaunch)
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        h.failNextAssertion = 1
        _ = h.send(.assertionResult(held: false))
        _ = h.send(.systemSync(sleepDisabled: true, ruleAvailable: true))
        _ = h.send(.systemSync(sleepDisabled: true, ruleAvailable: true))
        check("S32 sync heals missing idle assertion", h.s.idleAssertionHeld)
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        _ = h.send(.systemSync(sleepDisabled: false, ruleAvailable: true))
        check("S17 external disable keeps closed lid dark", !h.s.isOn && h.backlightPanel == 0 && !h.log.contains("restore wake=true"))
        _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
        check("S17 opening lid restores brightness", h.backlightPanel == 0.8)
    }

    // S62
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: true)); let tok1 = h.s.powerOffToken
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: false)); let tok2 = h.s.powerOffToken
        _ = h.send(.powerOffGraceElapsed(token: tok1, sleepDisabled: false, ruleAvailable: true))
        check("S62 stale powerOff token ignored", !h.s.isOn && h.s.terminating)
        _ = h.send(.powerOffGraceElapsed(token: tok2, sleepDisabled: false, ruleAvailable: true))
        check("S62 latest powerOff token recovers active state", h.s.isOn && !h.s.terminating && h.sleepDisabled)
        h.failNextPmset = 2
        _ = h.send(.powerOffRequested(beforeCleanupSleepDisabled: true))
        check("S62 failed sync powerOff leaves sleepDisabled true", h.sleepDisabled && h.s.terminating)
        _ = h.send(.exitCleanup(interactive: true, beforeCleanupSleepDisabled: h.sleepDisabled))
        check("S62 manual quit during grace runs admin fallback & clears restore", !h.sleepDisabled && h.log.contains("admin disablesleep 0") && !h.s.shouldRestoreOnLaunch)
    }

    // S63-S64
    do {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let nowDate = Date(timeIntervalSince1970: 1_700_000_000)
        let sameDay = StayLidCore.deadlineForClockTime(hour: 23, minute: 30, now: nowDate, calendar: cal)
        check("S63 clock time later today stays same day", sameDay.timeIntervalSince(nowDate) > 4000 && sameDay.timeIntervalSince(nowDate) < 5000)
        let nextDay = StayLidCore.deadlineForClockTime(hour: 6, minute: 30, now: nowDate, calendar: cal)
        check("S63 earlier clock time wraps cleanly to tomorrow", nextDay.timeIntervalSince(nowDate) > 8 * 3600 && nextDay.timeIntervalSince(nowDate) < 9 * 3600)
        let near = cal.date(bySettingHour: 23, minute: 29, second: 30, of: nowDate)!
        check("S63 clock target 30s ahead stays today", StayLidCore.deadlineForClockTime(hour: 23, minute: 30, now: near, calendar: cal).timeIntervalSince(near) == 30)
        var delayed = Harness(); let target = delayed.now + 60
        _ = delayed.send(.requestEnable(safetyConsent: false, timerDuration: nil, timerDeadline: target), autoCompleteAsync: false)
        delayed.advance(10); delayed.flushPendingAsync()
        check("S63 enable latency preserves absolute timer target", delayed.s.deadline == target)
        check("S63 custom duration clamps 1m..24h", StayLidCore.clampedCustomDuration(hours: 0, minutes: 0) == 60 && StayLidCore.clampedCustomDuration(hours: 99, minutes: 99) == 86400)
        check("S63 compact badge formats cleanly", StayLidCore.formatCompactBadge(5400) == "1h30m" && StayLidCore.formatCompactBadge(300) == "5m" && StayLidCore.formatCompactBadge(45) == "45s")

        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.setTimer(duration: 900)); _ = h.send(.extendTimer(seconds: 900))
        check("S64 extendTimer adds 15m cleanly", abs((h.s.deadline! - h.now) - 1800) < 0.01)
        _ = h.send(.setBatteryThreshold(35))
        check("S64 custom battery threshold 35% accepted & hysteresis=40%", h.s.batteryThreshold == 35 && h.s.batteryResumePercent == 40)
        _ = h.send(.uninstallCommit(sleepConfirmedEnabled: false, ruleRemoved: true))
        check("S64 uninstall refuses commit if sleep not confirmed", !h.s.uninstalled && h.log.contains("alert:uninstallFailedSleep"))
        _ = h.send(.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true))
        check("S64 uninstall commits cleanly when confirmed & rule removed", h.s.uninstalled && !h.s.isOn && !h.s.shouldRestoreOnLaunch)
    }

    // S65
    do {
        var h = Harness()
        h.s.shouldRestoreOnLaunch = true; h.s.deadline = h.now + 3; h.s.timerTotalDuration = 600; h.failNextPmset = 1
        h.relaunch(lid: false, sleep: false)
        check("S65 first restore failed and retry pending", !h.s.isOn && h.s.pendingRestore != nil && h.s.deadline != nil)
        h.s.confirmedAC = true
        let priorRestore = h.s.pendingRestore
        let wakeEffects = StayLidCore.reduce(&h.s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: h.now)
        check("S65 scheduled wake cannot replace pending user restore",
              h.s.userHeld && h.s.pendingRestore == priorRestore && !h.s.isBusy
              && !h.s.wakeHoldActive && !wakeEffects.contains(.setSleepDisabled(true)))
        h.now += 3.5; _ = h.send(.timerTick)
        check("S65 timer expiring in retry gap cancels restore", !h.s.isOn && h.s.pendingRestore == nil && !h.s.shouldRestoreOnLaunch && h.s.deadline == nil)
        _ = h.send(.restoreRetryFired(ruleAvailable: true)); h.advance(5)
        check("S65 stays off afterwards", !h.s.isOn && !h.sleepDisabled)

        var g = Harness(); g.s.shouldRestoreOnLaunch = true; g.s.deadline = g.now + 1; g.s.timerTotalDuration = 600
        _ = g.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true), autoCompleteAsync: false)
        g.now += 1.5; _ = g.send(.timerTick)
        check("S65 timer expiring during in-flight restore keeps deadline", g.s.isBusy && g.s.deadline != nil)
        g.flushPendingAsync()
        check("S65 in-flight restore landing after expiry turns straight off", !g.s.isOn && !g.sleepDisabled && g.s.deadline == nil && g.log.contains("notify:timerEnded"))

        var r = Harness(); r.s.shouldRestoreOnLaunch = true; r.s.deadline = r.now - 1; r.s.timerTotalDuration = 600
        r.relaunch(lid: false, sleep: false)
        check("S65 reboot with expired saved timer never restores", !r.s.isOn && !r.sleepDisabled && !r.s.shouldRestoreOnLaunch && r.s.deadline == nil)

        var m = Harness(); m.s.shouldRestoreOnLaunch = true; m.s.deadline = m.now + 600; m.s.timerTotalDuration = 3600
        m.failNextPmset = 1; m.relaunch(lid: false, sleep: false); m.failNextPmset = 1
        _ = m.send(.requestEnable(safetyConsent: false, timerDuration: nil)); m.now += 700; _ = m.send(.timerTick)
        m.relaunch(lid: false, sleep: false)
        check("S65 failed manual enable + expiry never restores at next launch", !m.s.isOn && !m.s.isBusy && !m.sleepDisabled && !m.s.shouldRestoreOnLaunch && m.s.deadline == nil)
    }

    // S66-S68
    do {
        var h = Harness()
        _ = h.send(.setBatteryThreshold(95)); let high = h.s.batteryThreshold
        _ = h.send(.setBatteryThreshold(-5))
        check("S66 battery threshold clamps out-of-range to 0...80 (preserving 100=AC Only)", high == 80 && h.s.batteryThreshold == 0 && StayLidCore.clampBatteryThreshold(100) == 100)

        var w = Harness()
        _ = w.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = w.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = w.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        _ = w.send(.wake(sleepDisabled: false, battery: BatteryReading(onBattery: false, percent: 15), lidClosed: false, ruleAvailable: true))
        check("S67 wake on AC auto-resumes", w.s.isOn && w.sleepDisabled && !w.s.pausedForLowBattery && w.log.contains { $0.hasPrefix("notify:autoResumed(") })

        var c = Harness()
        _ = c.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = c.send(.requestEnable(safetyConsent: true, timerDuration: nil), autoCompleteAsync: false)
        _ = c.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        c.flushPendingAsync()
        _ = c.send(.batteryChanged(BatteryReading(onBattery: true, percent: 14), ruleAvailable: true))
        check("S68 Enable Anyway keeps StayLid on at 14%", c.s.isOn && !c.s.batteryArmed && c.sleepDisabled)
        _ = c.send(.batteryChanged(BatteryReading(onBattery: false, percent: 14), ruleAvailable: true))
        _ = c.send(.batteryChanged(BatteryReading(onBattery: true, percent: 14), ruleAvailable: true))
        check("S68 protection re-arms after plugging in and unplugging", !c.s.isOn && c.s.pausedForLowBattery)
    }

    // S69-S74: ALL 6 NEWLY DISCOVERED v1.0.2 COUNTEREXAMPLES (B17–B22)
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h.send(.setTimer(duration: 3600)); let expectedDeadline = h.s.deadline!
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        check("S69 paused with timer intact", h.s.pausedForLowBattery && h.s.deadline == expectedDeadline)
        _ = h.send(.requestEnable(safetyConsent: true, timerDuration: nil))
        check("S69 (B17) Resume Now preserves unexpired timer", h.s.isOn && h.s.deadline == expectedDeadline)

        var h2 = Harness()
        _ = h2.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        let targetDl = h2.now + 1800
        _ = h2.send(.requestEnable(safetyConsent: false, timerDuration: nil, timerDeadline: targetDl), autoCompleteAsync: false)
        _ = h2.send(.exitCleanup(interactive: false, beforeCleanupSleepDisabled: true))
        check("S70 (B18) non-interactive exit during enabling preserves pending deadline", h2.s.shouldRestoreOnLaunch && h2.s.deadline == targetDl)

        var h3 = Harness()
        _ = h3.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h3.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h3.send(.requestDisable, autoCompleteAsync: false)
        _ = h3.send(.exitCleanup(interactive: false, beforeCleanupSleepDisabled: true))
        check("S71 (B19) non-interactive exit during user disable clears shouldRestoreOnLaunch", !h3.s.shouldRestoreOnLaunch && h3.s.pauseReason == nil)

        var h4 = Harness()
        _ = h4.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h4.send(.requestEnable(safetyConsent: false, timerDuration: 0))
        _ = h4.send(.requestEnable(safetyConsent: false, timerDuration: -30))
        check("S72 (B20) non-positive timerDuration rejected", !h4.s.isOn && !h4.s.isBusy && h4.s.deadline == nil)

        var h5 = Harness()
        _ = h5.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h5.send(.powerOffRequested(beforeCleanupSleepDisabled: false)); h5.log = []
        _ = h5.send(.backlightDimResult(ok: true))
        check("S73 (B21) late dim during terminating immediately restores", !h5.s.backlightDimmed && h5.log.contains("restore wake=true"))

        var h6 = Harness()
        _ = h6.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h6.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h6.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true), autoCompleteAsync: false)
        _ = h6.send(.batteryChanged(ac, ruleAvailable: true), autoCompleteAsync: false)
        h6.completeSleepOp(on: h6.pendingSleepEffects.removeFirst(), autoCompleteFollowup: false) // disable completes; queues in-flight resume
        h6.failNextPmset = 3
        h6.flushPendingAsync(); h6.advance(2); h6.advance(2)
        check("S74 (B22) in-flight recovery failure attributes to battery pause, not restart",
              h6.log.contains { $0.contains("autoResumeFailed(fromPause: Optional(") && $0.contains("battery") })

        var h7 = Harness()
        _ = h7.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 50), ruleAvailable: true))
        _ = h7.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        _ = h7.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
        _ = h7.send(.powerOffRequested(beforeCleanupSleepDisabled: false)); let tok = h7.s.powerOffToken; h7.log = []
        _ = h7.send(.powerOffGraceElapsed(token: tok, sleepDisabled: false, ruleAvailable: true))
        check("S74 (B22) canceled logout while already paused does not spam duplicate notification", !h7.log.contains { $0.contains("lowBatteryPaused") } && h7.s.pausedForLowBattery)
    }

    // S75: Thermal Safety Guard
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, thermal: .nominal, ruleAvailable: true))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: 1200))
        _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true)); h.advance(0.5)
        _ = h.send(.thermalChanged(.serious, ruleAvailable: true))
        check("S75 serious thermal stays active", h.s.isOn && h.s.thermal == .serious)
        _ = h.send(.thermalChanged(.critical, ruleAvailable: true))
        check("S75 critical thermal auto-pauses, restores backlight & sleeps", !h.s.isOn && h.s.pausedForThermal && h.backlightPanel == 0.8 && h.log.contains("sleepNow(panel=0.8)") && h.log.contains("notify:thermalPaused"))
        _ = h.send(.thermalChanged(.serious, ruleAvailable: true))
        check("S75 thermal hysteresis keeps paused at serious", !h.s.isOn && h.s.pausedForThermal)
        _ = h.send(.thermalChanged(.fair, ruleAvailable: true))
        check("S75 cooling to fair auto-resumes with timer intact", h.s.isOn && !h.s.pausedForThermal && h.s.deadline != nil && h.log.contains { $0.hasPrefix("notify:autoResumed(") })

        _ = h.send(.thermalChanged(.critical, ruleAvailable: true))
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 12), ruleAvailable: true))
        _ = h.send(.thermalChanged(.nominal, ruleAvailable: true))
        check("S75 thermal-to-battery cross-handoff never turns on unsafely", !h.s.isOn && h.s.pausedForLowBattery)
        _ = h.send(.batteryChanged(ac, ruleAvailable: true))
        check("S75 resumes once both thermal & battery recover", h.s.isOn && h.s.pauseReason == nil)
    }

    // S76: AC-Only Mode
    do {
        var h = Harness()
        _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = h.send(.setBatteryThreshold(StayLidState.acOnlyThreshold))
        _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        check("S76 AC-Only stays active on AC", h.s.isOn && h.s.isAcOnly)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 100), ruleAvailable: true))
        check("S76 AC-Only pauses immediately on battery even at 100%", !h.s.isOn && h.s.pausedForLowBattery)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 100), ruleAvailable: true))
        check("S76 AC-Only never resumes on battery", !h.s.isOn && h.s.pausedForLowBattery)
        _ = h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 99), ruleAvailable: true))
        check("S76 AC-Only auto-resumes immediately on AC", h.s.isOn && !h.s.pausedForLowBattery)
    }

    // S77 & S-UI1–S-UI4
    do {
        check("S77 URLCommand parses valid & clamps/rejects invalid",
              URLCommand.parse(URL(string: "staylid://on")!) == .on(minutes: nil)
              && URLCommand.parse(URL(string: "staylid://on?minutes=90")!) == .on(minutes: 90)
              && URLCommand.parse(URL(string: "staylid://on?m=9999")!) == .on(minutes: 1440)
              && URLCommand.parse(URL(string: "staylid://off")!) == .off
              && URLCommand.parse(URL(string: "staylid://toggle")!) == .toggle
              && URLCommand.parse(URL(string: "staylid://timer?minutes=45")!) == .timer(minutes: 45)
              && URLCommand.parse(URL(string: "staylid://timer")!) == nil
              && URLCommand.parse(URL(string: "staylid://uninstall")!) == nil
              && URLCommand.parse(URL(string: "staylid://on?minutes=abc")!) == nil
              && URLCommand.parse(URL(string: "staylid://on?minutes=0")!) == nil
              && URLCommand.parse(URL(string: "staylid://on?minutes=-5")!) == nil
              && URLCommand.parse(URL(string: "staylid://on?min=60")!) == nil
              && URLCommand.parse(URL(string: "staylid://on?minutes=5&minutes=9")!) == nil
              && URLCommand.parse(URL(string: "https://example.com/on")!) == nil)

        // S78: Separate battery & thermal consent (confirming thermal never silently disarms battery)
        var s78 = Harness()
        _ = s78.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: true, percent: 10), thermal: .critical, ruleAvailable: true))
        _ = s78.send(.requestEnable(safetyConsent: false, timerDuration: nil, thermalConsent: true))
        check("S78a thermal-only consent still triggers pause when battery is low", !s78.s.isOn && s78.s.isPaused)
        var s78b = Harness()
        _ = s78b.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, thermal: .critical, ruleAvailable: true))
        _ = s78b.send(.requestEnable(safetyConsent: false, timerDuration: nil, thermalConsent: true))
        _ = s78b.send(.batteryChanged(BatteryReading(onBattery: true, percent: 10), ruleAvailable: true))
        check("S78b thermal-only consent keeps battery guard armed", !s78b.s.isOn && s78b.s.isPaused)

        // S79: cancelSafetyPause while ON is ignored (never wipes timer or watchers)
        var s79 = Harness()
        _ = s79.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
        _ = s79.send(.setTimer(duration: 3600)); let dl79 = s79.s.deadline
        _ = s79.send(.cancelSafetyPause)
        check("S79 cancelSafetyPause while ON is a no-op", s79.s.isOn && s79.s.deadline == dl79 && s79.s.powerWatcherActive && s79.s.shouldRestoreOnLaunch)

        // S80: wake(nil, .serious) re-arms thermal guard after thermal override
        var s80 = Harness()
        _ = s80.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, thermal: .critical, ruleAvailable: true))
        _ = s80.send(.requestEnable(safetyConsent: false, timerDuration: nil, thermalConsent: true))
        _ = s80.send(.wake(sleepDisabled: nil, battery: ac, thermal: .serious, lidClosed: false, ruleAvailable: true))
        _ = s80.send(.thermalChanged(.critical, ruleAvailable: true))
        check("S80 wake with nil SleepDisabled still re-arms thermal guard", !s80.s.isOn && s80.s.pausedForThermal)

        // S81: manual enable during launch-restore retry preserves unexpired timer
        var s81 = Harness()
        s81.s.shouldRestoreOnLaunch = true; s81.s.deadline = s81.now + 7200; s81.s.timerTotalDuration = 7200; let dl81 = s81.s.deadline
        s81.failNextPmset = 1; s81.relaunch(lid: false, sleep: false)
        _ = s81.send(.requestEnable(safetyConsent: false, timerDuration: nil))
        check("S81 manual enable during launch-restore retry preserves unexpired timer", s81.s.isOn && s81.s.deadline == dl81)

        check("S77 ShortcutSpec validates & formats",
              ShortcutSpec.defaultShortcut.isValid && ShortcutSpec.defaultShortcut.displayString == "⌃⌥⌘L"
              && !ShortcutSpec(keyCode: 37, modifiers: 0).isValid
              && !ShortcutSpec(keyCode: 37, modifiers: ShortcutSpec.shiftBit).isValid
              && ShortcutSpec(keyCode: 1, modifiers: ShortcutSpec.cmdBit | ShortcutSpec.optionBit).displayString == "⌥⌘S")

        check("S-UI1 stepCustomMinutes adaptive & fine",
              StayLidCore.stepCustomMinutes(7, up: true) == 10 && StayLidCore.stepCustomMinutes(55, up: true) == 60
              && StayLidCore.stepCustomMinutes(60, up: true) == 75 && StayLidCore.stepCustomMinutes(235, up: true) == 240
              && StayLidCore.stepCustomMinutes(240, up: true) == 270 && StayLidCore.stepCustomMinutes(1440, up: true) == 1440
              && StayLidCore.stepCustomMinutes(60, up: false) == 55 && StayLidCore.stepCustomMinutes(62, up: false) == 60
              && StayLidCore.stepCustomMinutes(75, up: false) == 60 && StayLidCore.stepCustomMinutes(240, up: false) == 225
              && StayLidCore.stepCustomMinutes(245, up: false) == 240 && StayLidCore.stepCustomMinutes(5, up: false) == 5
              && StayLidCore.stepCustomMinutes(3, up: false) == 3 && StayLidCore.stepCustomMinutes(1, up: false, fine: true) == 1
              && StayLidCore.stepCustomMinutes(1440, up: true, fine: true) == 1440 && StayLidCore.stepCustomMinutes(90, up: true, fine: true) == 91)

        check("S-UI2 stepClockMinute quarter-hour & wrap",
              StayLidCore.stepClockMinute(242, up: true) == 255 && StayLidCore.stepClockMinute(242, up: false) == 240
              && StayLidCore.stepClockMinute(1425, up: true) == 0 && StayLidCore.stepClockMinute(0, up: false) == 1425
              && StayLidCore.stepClockMinute(240, up: false) == 225 && StayLidCore.stepClockMinute(0, up: false, fine: true) == 1439)

        var s = StayLidState()
        let pOff = s.displayPhase == .off
        s.pauseReason = .battery; let pBat = s.displayPhase == .pausedBattery
        s.pauseReason = .thermal; let pTherm = s.displayPhase == .pausedThermal
        s.op = .enabling(safetyConsent: false, fromPause: .battery, silentResume: false, attempt: 1, allowImmediateResume: false)
        let pOnWait = s.displayPhase == .turningOn
        s.op = nil; s.pauseReason = nil; s.isOn = true; let pOn = s.displayPhase == .on
        s.op = .disabling(reason: .user, thresholdAtStart: 20); let pOffWait = s.displayPhase == .turningOff
        check("S-UI3 displayPhase covers all 6 phases", pOff && pBat && pTherm && pOnWait && pOn && pOffWait)

        var ts = StayLidState()
        let nilC = ts.timerFractionRemaining(now: 100) == nil
        ts.deadline = 200; ts.timerTotalDuration = 100
        let f1 = ts.timerFractionRemaining(now: 100) == 1.0, fHalf = ts.timerFractionRemaining(now: 150) == 0.5, f0 = ts.timerFractionRemaining(now: 250) == 0.0
        ts.timerTotalDuration = 0; let fZero = ts.timerFractionRemaining(now: 150) == 1.0
        check("S-UI4 timerFractionRemaining handles all edge cases", nilC && f1 && fHalf && f0 && fZero)

        // S82–S84: Adaptive background timer wake cadence
        check("S82 nextTimerWakeDelay panel open / badge off / retry",
              StayLidCore.nextTimerWakeDelay(remaining: 3600, panelVisible: true, showBadgeInMenuBar: true) == 1.0
              && StayLidCore.nextTimerWakeDelay(remaining: 28800, panelVisible: false, showBadgeInMenuBar: false) == 28800.0
              && StayLidCore.nextTimerWakeDelay(remaining: 0, retryRemaining: 24.5, panelVisible: false, showBadgeInMenuBar: true) == 24.5
              && StayLidCore.nextTimerWakeDelay(remaining: -5, retryRemaining: nil, panelVisible: false, showBadgeInMenuBar: false) == 0.05)

        check("S83 nextTimerWakeDelay minute & last-minute sub-second boundaries",
              abs(StayLidCore.nextTimerWakeDelay(remaining: 3600.0, panelVisible: false, showBadgeInMenuBar: true) - 1.0) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 3599.0, panelVisible: false, showBadgeInMenuBar: true) - 60.0) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 125.4, panelVisible: false, showBadgeInMenuBar: true) - 6.4) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 60.5, panelVisible: false, showBadgeInMenuBar: true) - 1.5) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 60.0, panelVisible: false, showBadgeInMenuBar: true) - 1.0) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 13.1, panelVisible: false, showBadgeInMenuBar: true) - 0.1) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 13.0, panelVisible: false, showBadgeInMenuBar: true) - 1.0) < 1e-9
              && abs(StayLidCore.nextTimerWakeDelay(remaining: 0.3, panelVisible: false, showBadgeInMenuBar: true) - 0.3) < 1e-9)

        do {
            var rem = 28800.0, wakes = 0, missedBadge = false
            while rem > 0 {
                let beforeBadge = StayLidCore.formatCompactBadge(rem)
                let d = StayLidCore.nextTimerWakeDelay(remaining: rem, panelVisible: false, showBadgeInMenuBar: true)
                if rem > 60 && d > 1.0 && StayLidCore.formatCompactBadge(rem - d + 0.05) != beforeBadge { missedBadge = true }
                rem -= d; wakes += 1
                if wakes > 1000 { break }
            }
            check("S84 8h background timer with badge wakes <=545 times without skipping badge", !missedBadge && wakes <= 545 && wakes >= 530)
        }

        // S85: Screen blackout while lid open (manualDim) + fail-safe wake on input, lid close handoff, dim failure, and disable
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 85), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            h.send(.requestManualDim)
            let dimmedOpen = h.s.manualDimActive && h.s.backlightDimmed && h.backlightPanel == 0
            h.send(.lidTick(lidClosed: false, clamshellCausesSleep: true))
            let stayedDimmedOnTick = h.s.manualDimActive && h.s.backlightDimmed
            h.send(.userInputWhileManualDim)
            let wokeOnInput = !h.s.manualDimActive && !h.s.backlightDimmed && h.backlightPanel > 0.5
            // Hand-off to clamshell on lid close, then restore on lid open
            h.send(.requestManualDim)
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
            let handedOff = !h.s.manualDimActive && h.s.backlightDimmed
            h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
            let restoredOnOpen = !h.s.backlightDimmed && h.backlightPanel > 0.5
            // Failed manual dim clears manualDimActive immediately
            h.failNextDim = 1
            h.send(.requestManualDim)
            let clearedOnFail = !h.s.manualDimActive && !h.s.backlightDimmed
            check("S85 screen blackout while lid open wakes on input, hands off on lid close, and fails safe",
                  dimmedOpen && stayedDimmedOnTick && wokeOnInput && handedOff && restoredOnOpen && clearedOnFail)
        }

        // S86: Unplug reminder fires only on AC->Battery while active and not pausing for low battery / AC-Only
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 84), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            h.log = []
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 83), ruleAvailable: true))
            let firedOnUnplug = h.log.contains("notify:unplugReminder(percent: 83)")
            // Subsequent battery tick does NOT re-fire
            h.log = []
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 82), ruleAvailable: true))
            let noRepeat = !h.log.contains(where: { $0.contains("unplugReminder") })
            // Replug then unplug at 15% (triggers low-battery pause -> must NOT fire unplugReminder)
            h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 15), ruleAvailable: true))
            h.log = []
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
            let suppressedOnLowBat = !h.log.contains(where: { $0.contains("unplugReminder") }) && h.s.pausedForLowBattery
            // Disabled setting never fires
            h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
            h.send(.setUnplugReminder(false))
            h.log = []
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 79), ruleAvailable: true))
            let respectsToggle = !h.log.contains(where: { $0.contains("unplugReminder") })
            check("S86 unplug reminder fires only on AC->battery edge when active & unpaused",
                  firedOnUnplug && noRepeat && suppressedOnLowBat && respectsToggle)
        }

        // S87: Lock on lid close emits .lockScreen only on open->closed edge while active & enabled (even if displayWake updated lidClosed)
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            h.log = []
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true))
            let offByDefault = !h.log.contains("lockScreen")
            h.send(.lidChanged(closed: false, clamshellCausesSleep: true, openToClosed: false))
            h.send(.setLockOnLidClose(true))
            h.log = []
            h.send(.displayWake(lidClosed: true))
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true))
            let lockedOnClose = h.log.filter { $0 == "lockScreen" }.count == 1
            h.log = []
            h.send(.lidTick(lidClosed: true, clamshellCausesSleep: true))
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: false))
            let noRepeatOnTick = !h.log.contains("lockScreen")
            check("S87 lock on lid close triggers once on open->closed edge only when enabled",
                  offByDefault && lockedOnClose && noRepeatOnTick)
        }

        // S88: Until Lid Opens one-shot mode arms while open, waits for close->open, disables cleanly, never resurrects on reboot
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true))
            let armedOpen = h.s.isOn && h.s.autoOffOnLidOpen && !h.s.lidClosedSeenWhileArmed && !h.s.shouldRestoreOnLaunch
            // Lid tick while still open must NOT turn off prematurely
            h.send(.lidTick(lidClosed: false, clamshellCausesSleep: true))
            let stillOnBeforeClose = h.s.isOn && h.s.autoOffOnLidOpen
            // Close lid -> latches armed; open lid -> turns off cleanly & records .lidOpened
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
            let latched = h.s.isOn && h.s.lidClosedSeenWhileArmed
            h.advance(10)
            h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
            let disabledOnOpen = !h.s.isOn && !h.s.autoOffOnLidOpen && !h.s.backlightDimmed && h.s.lastSession?.reason == .lidOpened
            check("S88 until-lid-opens waits for close->open transition and disables cleanly",
                  armedOpen && stillOnBeforeClose && latched && disabledOnOpen)
        }

        // S89: Daily Schedule window evaluation (same-day + overnight wrap), suppression on manual Off, and window-end auto-off
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
            // 2026-12-07 is Monday (weekday = 2 -> bit 1)
            let mon10 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10, minute: 0))!
            let mon2330 = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 30))!
            let tue0200 = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 2, minute: 0))!
            let sun10 = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0))!
            let daySched = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskWeekdays, acOnly: true)
            let nightSched = DailySchedule(enabled: true, startMinute: 23 * 60, endMinute: 7 * 60, weekdayMask: DailySchedule.maskWeekdays, acOnly: false)
            let widMon = daySched.activeWindowID(at: mon10, calendar: cal)
            let widSun = daySched.activeWindowID(at: sun10, calendar: cal)
            let widNight1 = nightSched.activeWindowID(at: mon2330, calendar: cal)
            let widNight2 = nightSched.activeWindowID(at: tue0200, calendar: cal)
            let overnightSameID = widNight1 != nil && widNight1 == widNight2

            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h.send(.setSchedule(daySched, windowID: widMon))
            let autoOn = h.s.isOn && h.s.scheduleHeldWindowID == widMon
            // Manual disable inside window suppresses schedule for rest of same window
            h.send(.requestDisable)
            let stayedOff = !h.s.isOn && h.s.suppressedScheduleWindowID == widMon
            h.send(.scheduleTick(windowID: widMon))
            let stillSuppressed = !h.s.isOn
            // Window ends -> suppression clears; next window starts -> auto-enables again; then window ends -> auto-disables
            h.send(.scheduleTick(windowID: nil))
            let nextWid = (widMon ?? 0) + 1440
            h.send(.scheduleTick(windowID: nextWid))
            let reEnabledNextDay = h.s.isOn && h.s.scheduleHeldWindowID == nextWid
            h.advance(60)
            h.send(.scheduleTick(windowID: nil))
            let autoOffAtEnd = !h.s.isOn && h.s.lastSession?.reason == .scheduleEnded
            check("S89 daily schedule handles same-day/overnight windows, manual-off suppression, and window-end auto-off",
                  widMon != nil && widSun == nil && overnightSameID && autoOn && stayedOff && stillSuppressed && reEnabledNextDay && autoOffAtEnd)
        }

        // S90: CLI reference-counted leases compose with manual user hold and drop cleanly on manual Off
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            let cliEnabled = h.s.isOn && h.s.cliLeaseCount == 1 && !h.s.userHeld && !h.s.shouldRestoreOnLaunch
            h.send(.cliLeaseChanged(count: 2, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            let staysOnWhileOneLeft = h.s.isOn && h.s.cliLeaseCount == 1
            h.advance(30)
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true))
            let turnsOffOnZero = !h.s.isOn && h.s.cliLeaseCount == 0 && h.s.lastSession?.reason == .cliFinished
            // Manual user enable + CLI lease -> CLI exit does NOT turn off manual hold
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true))
            let preservesUserHold = h.s.isOn && h.s.userHeld
            // User manual Off while CLI lease active -> user wins & emits dropCliLeases
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.log = []
            h.send(.requestDisable)
            let userWins = !h.s.isOn && h.s.cliLeaseCount == 0 && h.log.contains("dropCliLeases")
            check("S90 CLI leases auto-enable/disable cleanly, respect manual hold, and yield to manual Off",
                  cliEnabled && staysOnWhileOneLeft && turnsOffOnZero && preservesUserHold && userWins)
        }

        // S91: Last session summary records end reasons and clears on uninstall
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: 60))
            h.advance(65)
            let timerRec = h.s.lastSession?.reason == .timer && (h.s.lastSession?.durationSeconds ?? 0) >= 60
            h.send(.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true))
            let clearedOnUninstall = h.s.lastSession == nil && h.s.uninstalled
            check("S91 last session summary records duration/reason and clears on uninstall", timerRec && clearedOnUninstall)
        }

        // S92: CLI duration parser, lease label sanitizer, and v1.2 URL commands (dim & until-open)
        check("S92 parseDurationMinutes, sanitizeLeaseLabel, and v1.2 URLCommand.parse",
              StayLidCore.parseDurationMinutes("30m") == 30
              && StayLidCore.parseDurationMinutes("2h") == 120
              && StayLidCore.parseDurationMinutes("1h30m") == 90
              && StayLidCore.parseDurationMinutes("45") == 45
              && StayLidCore.parseDurationMinutes("99h") == 1440
              && StayLidCore.parseDurationMinutes("0m") == nil
              && StayLidCore.parseDurationMinutes("abc") == nil
              && StayLidCore.sanitizeLeaseLabel("  xcode\nbuild\t") == "xcodebuild"
              && StayLidCore.sanitizeLeaseLabel("") == "task"
              && URLCommand.parse(URL(string: "staylid://dim")!) == .dim
              && URLCommand.parse(URL(string: "staylid://until-open")!) == .untilOpen
              && URLCommand.parse(URL(string: "staylid://dim?minutes=10")!) == nil
              && URLCommand.parse(URL(string: "staylid://off?minutes=10")!) == nil)

        // S93: A CLI lease arriving during automatic disable retains ownership and re-enables without sleeping
        do {
            var s = StayLidState()
            s.battery = BatteryReading(onBattery: false, percent: 90)
            s.lidClosed = true
            func send(_ e: StayLidEvent) -> [StayLidEffect] { StayLidCore.reduce(&s, event: e, now: 100) }
            _ = send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            _ = send(.enableCompleted(ok: true))
            _ = send(.cliLeaseChanged(count: 0, ruleAvailable: true))
            _ = send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            let fx = send(.disableCompleted(ok: true, sleepConfirmedEnabled: true))
            let noSleepOrDrop = !fx.contains(.sleepNow) && !fx.contains(.dropCliLeases) && fx.contains(.setSleepDisabled(true))
            _ = send(.enableCompleted(ok: true))
            check("S93 a CLI lease arriving during automatic disable retains ownership and re-enables",
                  noSleepOrDrop && s.isOn && s.cliLeaseCount == 1 && !s.userHeld && !s.shouldRestoreOnLaunch)
        }

        // S94: Schedule-only and CLI-only sessions never persist restoreOnLaunch or resurrect as permanent user sessions
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            let sched = DailySchedule(enabled: true, startMinute: 1320, endMinute: 360, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            h.send(.setSchedule(sched, windowID: 1))
            let schedNoRestore = h.s.isOn && !h.s.userHeld && !h.s.shouldRestoreOnLaunch && h.s.persistedPauseReason == nil
            h.send(.exitCleanup(interactive: false, beforeCleanupSleepDisabled: true))
            let exitNoRestore = !h.s.shouldRestoreOnLaunch && h.s.persistedPauseReason == nil
            // Simulated relaunch outside the schedule window must stay off
            var h2 = Harness()
            h2.s.shouldRestoreOnLaunch = h.s.shouldRestoreOnLaunch
            h2.s.pauseReason = h.s.persistedPauseReason
            h2.s.schedule = sched
            h2.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            h2.send(.scheduleTick(windowID: nil))
            check("S94 schedule-only sessions never persist restoreOnLaunch or resurrect as permanent user holds",
                  schedNoRestore && exitNoRestore && !h2.s.isOn && !h2.s.userHeld)
        }

        // S95: Paused or busy Until-Open session ends when lid opens and never resumes on recovery (anti hot-bag)
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 50), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true))
            h.send(.lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true))
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
            let pausedOneShot = h.s.isPaused && h.s.autoOffOnLidOpen && h.s.lidClosedSeenWhileArmed
            h.send(.lidChanged(closed: false, clamshellCausesSleep: true, openToClosed: false))
            let clearedOnOpen = !h.s.isPaused && !h.s.autoOffOnLidOpen && !h.s.userHeld
            h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
            let staysOffAfterPlug = !h.s.isOn && !h.s.isBusy

            // Also verify lid opening during initial enable cancels via unownedEnableReason
            var s2 = StayLidState()
            s2.battery = BatteryReading(onBattery: false, percent: 90)
            s2.lidClosed = true
            _ = StayLidCore.reduce(&s2, event: .requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true), now: 10)
            _ = StayLidCore.reduce(&s2, event: .lidChanged(closed: false, clamshellCausesSleep: true, openToClosed: false), now: 11)
            let fx2 = StayLidCore.reduce(&s2, event: .enableCompleted(ok: true), now: 12)
            let cancelsAfterEnable = fx2.contains(.setSleepDisabled(false))
            _ = StayLidCore.reduce(&s2, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 13)

            // Paused one-shot waking with sleepDisabled=true and lid open must release the adopted awake state
            var h3 = Harness()
            h3.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 50), ruleAvailable: true))
            h3.send(.requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true))
            h3.send(.lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true))
            h3.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
            h3.send(.wake(sleepDisabled: true, battery: BatteryReading(onBattery: false, percent: 80), lidClosed: false, ruleAvailable: true))
            let wakeReleasedOneShot = !h3.s.isOn && !h3.s.userHeld && !h3.s.shouldRestoreOnLaunch && h3.s.lastSession?.reason == .lidOpened

            check("S95 Until-Open ends when lid opens while paused, enabling, or waking with sleepDisabled=true",
                  pausedOneShot && clearedOnOpen && staysOffAfterPlug && cancelsAfterEnable && !s2.isOn && s2.lastSession?.reason == .lidOpened && wakeReleasedOneShot)
        }

        // S96: Timer expiring during safety pause or silent lease enable drops user hold without revoking CLI lease
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
            h.send(.requestEnable(safetyConsent: false, timerDuration: 60))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true))
            let pausedBoth = h.s.isPaused && h.s.userHeld && h.s.cliLeaseCount == 1
            h.advance(70)
            let keptLease = h.s.isPaused && !h.s.userHeld && h.s.deadline == nil && h.s.cliLeaseCount == 1
            h.send(.batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true))
            let resumedForLease = h.s.isOn && !h.s.userHeld && h.s.cliLeaseCount == 1

            // Failed safety resume -> lease starts enable before expiry -> completes after expiry -> lease release turns off
            var s2 = StayLidState()
            s2.battery = BatteryReading(onBattery: false, percent: 80)
            _ = StayLidCore.reduce(&s2, event: .requestEnable(safetyConsent: false, timerDuration: 60), now: 100)
            _ = StayLidCore.reduce(&s2, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s2, event: .batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true), now: 110)
            _ = StayLidCore.reduce(&s2, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            // Battery recovers -> attemptRestore(1) fails -> pendingRestore scheduled
            _ = StayLidCore.reduce(&s2, event: .batteryChanged(BatteryReading(onBattery: false, percent: 80), ruleAvailable: true), now: 120)
            _ = StayLidCore.reduce(&s2, event: .enableCompleted(ok: false), now: 121)
            // CLI lease arrives before timer expiry (t=155 < 160), starts silent attempt=0 enable
            _ = StayLidCore.reduce(&s2, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 155)
            // Enable completes AFTER timer expiry (t=165 >= 160) -> must expire userHold & keep lease only
            _ = StayLidCore.reduce(&s2, event: .enableCompleted(ok: true), now: 165)
            let droppedUserOnSilentExpiry = s2.isOn && !s2.userHeld && !s2.shouldRestoreOnLaunch && s2.deadline == nil && s2.cliLeaseCount == 1
            _ = StayLidCore.reduce(&s2, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 170)
            _ = StayLidCore.reduce(&s2, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 171)
            let offAfterLeaseRelease = !s2.isOn && !s2.userHeld && !s2.shouldRestoreOnLaunch

            check("S96 timer expiring during pause or silent lease enable drops user hold without revoking CLI leases",
                  pausedBoth && keptLease && resumedForLease && droppedUserOnSilentExpiry && offAfterLeaseRelease)
        }

        // S97: Schedule identity and boundaries across year-end and spring/fall DST
        do {
            let iso = ISO8601DateFormatter()
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            let yearEnd = DailySchedule(enabled: true, startMinute: 1380, endMinute: 420, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            let dec = yearEnd.activeWindowID(at: iso.date(from: "2027-01-01T07:30:00Z")!, calendar: cal)
            let jan = yearEnd.activeWindowID(at: iso.date(from: "2027-01-01T10:00:00Z")!, calendar: cal)
            let spring = DailySchedule(enabled: true, startMinute: 150, endMinute: 240, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            let before = iso.date(from: "2026-03-08T09:59:59Z")!
            let fall = DailySchedule(enabled: true, startMinute: 90, endMinute: 105, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            check("S97 schedule identity and boundaries agree across year-end and spring/fall DST",
                  dec != nil && dec == jan
                  && spring.nextBoundaryDelay(at: before, calendar: cal) == 1
                  && spring.activeWindowID(at: before.addingTimeInterval(1), calendar: cal) != nil
                  && fall.activeWindowID(at: iso.date(from: "2026-11-01T08:35:00Z")!, calendar: cal) != nil
                  && fall.activeWindowID(at: iso.date(from: "2026-11-01T09:35:00Z")!, calendar: cal) == nil)
        }

        // S98: Unplug reminder suppressed when AC-only schedule disables StayLid, and fires on wake if unplugged during sleep
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 85), ruleAvailable: true))
            let acSched = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
            h.send(.setSchedule(acSched, windowID: 1))
            h.log = []
            h.send(.batteryChanged(BatteryReading(onBattery: true, percent: 84), ruleAvailable: true))
            let noReminderOnAcSchedOff = !h.s.isOn && !h.log.contains(where: { $0.contains("unplugReminder") })

            var h2 = Harness()
            h2.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 85), ruleAvailable: true))
            h2.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            h2.log = []
            h2.send(.wake(sleepDisabled: true, battery: BatteryReading(onBattery: true, percent: 82), lidClosed: false, ruleAvailable: true))
            let firesOnWakeUnplug = h2.s.isOn && h2.log.contains(where: { $0.contains("unplugReminder") })

            var h3 = Harness()
            h3.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 85), ruleAvailable: true))
            h3.send(.setSchedule(acSched, windowID: 1))
            h3.log = []
            h3.send(.wake(sleepDisabled: true, battery: BatteryReading(onBattery: true, percent: 84), lidClosed: false, ruleAvailable: true, scheduleWindowID: .some(1)))
            let noReminderOnWakeAcSchedOff = !h3.s.isOn && !h3.log.contains(where: { $0.contains("unplugReminder") })

            // Waking on AC after an AC-only schedule window has already ended must NOT enable StayLid (including thermally paused schedule)
            var s4 = StayLidState()
            s4.battery = BatteryReading(onBattery: true, percent: 80)
            _ = StayLidCore.reduce(&s4, event: .setSchedule(acSched, windowID: 1), now: 100)
            let fx4 = StayLidCore.reduce(&s4, event: .wake(sleepDisabled: false, battery: BatteryReading(onBattery: false, percent: 90), lidClosed: false, ruleAvailable: true, scheduleWindowID: .some(nil)), now: 200)
            let noEnableAfterWindowEnded = !fx4.contains(.setSleepDisabled(true)) && !s4.isOn && !s4.isBusy && s4.currentScheduleWindowID == nil

            var s5 = StayLidState()
            s5.battery = BatteryReading(onBattery: false, percent: 90)
            s5.thermal = .critical
            _ = StayLidCore.reduce(&s5, event: .setSchedule(acSched, windowID: 1), now: 100)
            let fx5 = StayLidCore.reduce(&s5, event: .wake(sleepDisabled: false, battery: BatteryReading(onBattery: false, percent: 90), thermal: .nominal, lidClosed: false, ruleAvailable: true, scheduleWindowID: .some(nil)), now: 200)
            let noResumeExpiredThermalSched = !fx5.contains(.setSleepDisabled(true)) && !s5.isOn && !s5.isPaused && !s5.isBusy && s5.scheduleHeldWindowID == nil

            check("S98 unplug reminder yields to AC-only schedule disable (battery & wake), catches sleep unplug, and wake respects ended window",
                  noReminderOnAcSchedOff && firesOnWakeUnplug && noReminderOnWakeAcSchedOff && noEnableAfterWindowEnded && noResumeExpiredThermalSched)
        }

        // S99: Failed scheduled enable and external pmset 0 suppress schedule fight; claimManualHold claims CLI session
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: BatteryReading(onBattery: false, percent: 90), ruleAvailable: true))
            let sched = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            h.failNextPmset = 1
            h.send(.setSchedule(sched, windowID: 42))
            let suppressedOnFail = !h.s.isOn && h.s.suppressedScheduleWindowID == 42
            h.failNextPmset = 0
            h.log = []
            h.send(.scheduleTick(windowID: 42))
            let noRetryStorm = !h.s.isOn && !h.log.contains(where: { $0.contains("enableFailed") })

            h.send(.scheduleTick(windowID: nil))
            h.send(.scheduleTick(windowID: 43))
            h.send(.systemSync(sleepDisabled: false, ruleAvailable: true))
            let suppressedOnExternal = !h.s.isOn && h.s.suppressedScheduleWindowID == 43

            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.send(.claimManualHold)
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true))
            let claimedHold = h.s.isOn && h.s.userHeld && h.s.shouldRestoreOnLaunch
            check("S99 schedule suppresses retry storms and external-off fights; claimManualHold takes ownership",
                  suppressedOnFail && noRetryStorm && suppressedOnExternal && claimedHold)
        }

        // S100: Immediate safety recovery still records ended session; sanitizeLeaseLabel bounds UTF-8 to 32 bytes
        do {
            var s = StayLidState()
            s.battery = BatteryReading(onBattery: false, percent: 90)
            _ = StayLidCore.reduce(&s, event: .requestEnable(safetyConsent: false, timerDuration: nil), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true), now: 200)
            // Plug back in while disabling so safety recovers immediately on disableCompleted
            s.battery = BatteryReading(onBattery: false, percent: 16)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 220)
            let recordedBeforeRecovery = s.lastSession?.reason == .batteryPaused && s.lastSession?.durationSeconds == 120
            let cjk = StayLidCore.sanitizeLeaseLabel(String(repeating: "测", count: 20))
            let utf8Bounded = cjk.utf8.count <= 32 && !cjk.isEmpty
            check("S100 immediate safety recovery records last session and sanitizeLeaseLabel bounds UTF-8 bytes",
                  recordedBeforeRecovery && utf8Bounded)
        }

        // S101: Refused CLI lease while safety-blocked (AC-Only or unreadable battery) posts no false pause notification and clears cleanly
        do {
            var s = StayLidState()
            s.batteryThreshold = StayLidState.acOnlyThreshold
            s.battery = BatteryReading(onBattery: true, percent: 80)
            let fx1 = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            let silentPause = s.isPaused && !fx1.contains(where: { if case .notify = $0 { return true }; return false })
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 101)
            let clearedAfterReject = !s.isPaused && !s.isOn && s.cliLeaseCount == 0

            var sNil = StayLidState()
            sNil.batteryThreshold = 20
            sNil.battery = nil
            let fxNil = StayLidCore.reduce(&sNil, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            let nilBatFailsClosed = !fxNil.contains(.setSleepDisabled(true)) && sNil.pausedForLowBattery && !fxNil.contains(where: { if case .notify = $0 { return true }; return false })
            check("S101 blocked CLI lease fails closed without false pause notification (AC-Only & unreadable battery)",
                  silentPause && clearedAfterReject && nilBatFailsClosed)
        }

        // S102: Keep Display Awake while open acquires PreventUserIdleDisplaySleep only when on + open + undimmed, releases on lid close / manual dim / disable / uninstall
        do {
            var h = Harness()
            _ = h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: false, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            let defaultOff = !h.s.keepDisplayAwakeWhileOpen && !h.s.displayAssertionHeld

            _ = h.send(.setKeepDisplayAwakeWhileOpen(true))
            let acquiredOnToggle = h.s.displayAssertionHeld && h.log.contains("displayAssertion +")

            _ = h.send(.lidChanged(closed: true, clamshellCausesSleep: true))
            let releasedOnClose = !h.s.displayAssertionHeld && h.log.contains("displayAssertion -")
            h.advance(0.5)
            let dimmedClosedNoDisplay = h.s.backlightDimmed && !h.s.displayAssertionHeld

            _ = h.send(.lidChanged(closed: false, clamshellCausesSleep: true))
            let reacquiredOnOpen = !h.s.backlightDimmed && h.s.displayAssertionHeld

            _ = h.send(.requestManualDim)
            let releasedOnManualDim = h.s.manualDimActive && h.s.backlightDimmed && !h.s.displayAssertionHeld

            _ = h.send(.userInputWhileManualDim)
            let reacquiredAfterManualWake = !h.s.manualDimActive && !h.s.backlightDimmed && h.s.displayAssertionHeld

            _ = h.send(.requestDisable)
            let releasedOnDisable = !h.s.isOn && !h.s.displayAssertionHeld

            h.failNextDisplayAssertion = 1
            _ = h.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            let failedInitialAcquire = h.s.isOn && !h.s.displayAssertionHeld
            _ = h.send(.systemSync(sleepDisabled: true, ruleAvailable: true))
            let healedOnSync = h.s.displayAssertionHeld

            // Synchronous open-lid watcher callback between enableCompleted(manualDim) and dimBacklight must not cancel blackout or acquire display assertion
            var sDim = StayLidState()
            sDim.keepDisplayAwakeWhileOpen = true; sDim.lidClosed = false; sDim.battery = ac
            _ = StayLidCore.reduce(&sDim, event: .requestEnable(safetyConsent: false, timerDuration: nil, manualDim: true), now: 100)
            let enFx = StayLidCore.reduce(&sDim, event: .enableCompleted(ok: true), now: 101)
            let lidOpenFx = StayLidCore.reduce(&sDim, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: 101)
            let dimResFx = StayLidCore.reduce(&sDim, event: .backlightDimResult(ok: true), now: 101)
            let syncOpenSafe = enFx.contains(.dimBacklight) && !enFx.contains(.acquireDisplayAssertion)
                && sDim.manualDimActive && !lidOpenFx.contains(.acquireDisplayAssertion)
                && sDim.backlightDimmed && !dimResFx.contains(.restoreBacklight(wakeDisplay: true))

            // Wake with sleepDisabled=true while missing display assertion emits exactly one acquireDisplayAssertion
            var sWake = StayLidState()
            sWake.isOn = true; sWake.userHeld = true; sWake.keepDisplayAwakeWhileOpen = true; sWake.lidClosed = false; sWake.battery = ac
            let wakeFx = StayLidCore.reduce(&sWake, event: .wake(sleepDisabled: true, battery: ac, thermal: .nominal, lidClosed: false, ruleAvailable: true), now: 200)
            let singleWakeAcquire = wakeFx.filter { $0 == .acquireDisplayAssertion }.count == 1

            // Safety-triggered disable never acquires a fresh display assertion, and interactive exit releases display assertion before syncDisableSleepOnExit
            var sExit = StayLidState()
            sExit.isOn = true; sExit.userHeld = true; sExit.keepDisplayAwakeWhileOpen = true; sExit.displayAssertionHeld = true; sExit.lidClosed = false; sExit.battery = ac
            let exitFx = StayLidCore.reduce(&sExit, event: .exitCleanup(interactive: true, beforeCleanupSleepDisabled: true), now: 300)
            let relIdx = exitFx.firstIndex(of: .releaseDisplayAssertion) ?? 999
            let syncIdx = exitFx.firstIndex(of: .syncDisableSleepOnExit(interactive: true)) ?? -1
            let releaseBeforeBlockingExit = relIdx < syncIdx

            check("S102 keepDisplayAwakeWhileOpen lifecycle (default off, toggle, lid close/open, manual dim/wake, disable, sync self-heal, sync-open dim, single wake acquire, exit order)",
                  defaultOff && acquiredOnToggle && releasedOnClose && dimmedClosedNoDisplay && reacquiredOnOpen
                  && releasedOnManualDim && reacquiredAfterManualWake && releasedOnDisable && failedInitialAcquire && healedOnSync
                  && syncOpenSafe && singleWakeAcquire && releaseBeforeBlockingExit)
        }

        // S103: Acknowledged clean final CLI release in steady On enters linger (zero pmset), expires cleanly after 60s restoring backlight without waking display and emitting sleepNow
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.advance(0.6) // dim backlight while closed
            h.log = []
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60))
            let lingering = h.s.isOn && !h.s.isBusy && h.s.isCliLingering && h.s.lidClosedSeenDuringLinger
                && h.s.cliLingerDeadline == h.now + 60 && !h.log.contains("pmset 0") && !h.log.contains(where: { $0.hasPrefix("sleepNow") })
            h.advance(30) // early tick: stays lingering
            let stillLingering = h.s.isOn && h.s.isCliLingering && !h.log.contains("pmset 0")
            h.advance(30) // exact expiry at 60s
            let restoreIdx = h.log.firstIndex(of: "restore wake=false") ?? 999
            let sleepIdx = h.log.firstIndex(where: { $0.hasPrefix("sleepNow") }) ?? -1
            let expiredCleanly = !h.s.isOn && !h.s.isCliLingering && !h.s.wantsAwake && h.log.contains("pmset 0")
                && restoreIdx < sleepIdx && h.s.lastSession?.reason == .cliFinished
            check("S103 clean final CLI release enters 60s linger (zero pmset) and expires to restore(wake=false)+sleepNow",
                  lingering && stillLingering && expiredCleanly)
        }

        // S104: Final release while enabling, paused, non-clean, lingerSeconds == 0, or safety-tripped never creates linger
        do {
            var s1 = StayLidState(); s1.battery = ac; s1.lidClosed = true
            _ = StayLidCore.reduce(&s1, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s1, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 101)
            let noLingerEnabling = !s1.isCliLingering && s1.unownedEnableReason == .cli

            var s2 = StayLidState(); s2.battery = BatteryReading(onBattery: true, percent: 15); s2.batteryThreshold = 20
            _ = StayLidCore.reduce(&s2, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s2, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 101)
            let noLingerPaused = !s2.isCliLingering && !s2.isPaused && !s2.isOn

            var h3 = Harness()
            h3.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            h3.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h3.send(.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: false, lingerSeconds: 60))
            let noLingerUnclean = !h3.s.isOn && !h3.s.isCliLingering

            var h4 = Harness()
            h4.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            h4.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h4.send(.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 0))
            let noLingerZero = !h4.s.isOn && !h4.s.isCliLingering

            var s5 = StayLidState(); s5.isOn = true; s5.cliLeaseCount = 1; s5.battery = BatteryReading(onBattery: true, percent: 10); s5.batteryThreshold = 20; s5.batteryArmed = false
            _ = StayLidCore.reduce(&s5, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 100)
            let noLingerSafety = !s5.isCliLingering && s5.isBusy

            check("S104 non-clean, zero-linger, enabling, paused, and safety-tripped final releases never create linger",
                  noLingerEnabling && noLingerPaused && noLingerUnclean && noLingerZero && noLingerSafety)
        }

        // S105: New CLI lease during linger clears cliLingerDeadline with zero pmset calls; stale cliLingerTick is a no-op
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60))
            h.log = []
            h.advance(20)
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            let reacquired = h.s.isOn && !h.s.isCliLingering && h.s.cliLeaseCount == 1 && !h.log.contains("pmset 0") && !h.log.contains("pmset 1")
            h.advance(50)
            h.send(.cliLingerTick)
            let staleTickIgnored = h.s.isOn && h.s.cliLeaseCount == 1 && !h.s.isBusy
            check("S105 new CLI lease during linger cancels linger with zero pmset calls and ignores stale linger tick",
                  reacquired && staleTickIgnored)
        }

        // S106: Manual Off during linger, during in-flight enable, and during in-flight automatic disable invalidates linger immediately and never emits sleepNow
        do {
            // (a) During linger
            var s1 = StayLidState(); s1.isOn = true; s1.sessionStartedAt = 100; s1.lidClosed = true; s1.battery = ac; s1.cliLingerDeadline = 200; s1.lidClosedSeenDuringLinger = true
            let fx1 = StayLidCore.reduce(&s1, event: .requestDisable, now: 110)
            let clearedBeforeEffect = !s1.isCliLingering && fx1.contains(.setSleepDisabled(false))
            let done1 = StayLidCore.reduce(&s1, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            let offNoSleep1 = !s1.isOn && !done1.contains(.sleepNow) && s1.lastSession?.reason == .user

            // (b) During in-flight enable
            var s2 = StayLidState(); s2.lidClosed = true; s2.battery = ac
            _ = StayLidCore.reduce(&s2, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            let reqOff2 = StayLidCore.reduce(&s2, event: .requestDisable, now: 101)
            let markedUser = s2.unownedEnableReason == .user && s2.cliLeaseCount == 0 && reqOff2.contains(.dropCliLeases)
            let enDone2 = StayLidCore.reduce(&s2, event: .enableCompleted(ok: true), now: 102)
            let disablingAsUser: Bool = { if case .disabling(.user, _) = s2.op { return true }; return false }()
            let disDone2 = StayLidCore.reduce(&s2, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 103)
            let offNoSleep2 = enDone2.contains(.setSleepDisabled(false)) && disablingAsUser && !s2.isOn && !disDone2.contains(.sleepNow)

            // (c) During in-flight automatic disable (.cli and .battery)
            var s3 = StayLidState(); s3.isOn = true; s3.sessionStartedAt = 90; s3.lidClosed = true; s3.battery = ac; s3.cliLeaseCount = 1
            _ = StayLidCore.reduce(&s3, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s3, event: .requestDisable, now: 101)
            let promotedUser: Bool = { if case .disabling(.user, _) = s3.op { return true }; return false }()
            let disDone3 = StayLidCore.reduce(&s3, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 102)
            let offNoSleep3 = promotedUser && !s3.isOn && !disDone3.contains(.sleepNow) && s3.lastSession?.reason == .user

            check("S106 manual Off during linger, in-flight enable, and automatic disable uses .user semantics with zero sleepNow",
                  clearedBeforeEffect && offNoSleep1 && markedUser && offNoSleep2 && offNoSleep3)
        }

        // S107: Lid close-to-open edge during linger cancels via all four paths (lidChanged, lidTick, wake, displayWake) with .lidOpened and zero sleepNow
        do {
            func testOpenPath(_ trigger: (inout StayLidState) -> [StayLidEffect]) -> Bool {
                var s = StayLidState(); s.battery = ac; s.lidClosed = true
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
                guard s.isCliLingering && s.lidClosedSeenDuringLinger else { return false }
                let fx = trigger(&s)
                guard !s.isCliLingering && fx.contains(.setSleepDisabled(false)) else { return false }
                let done = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 112)
                return !s.isOn && !done.contains(.sleepNow) && s.lastSession?.reason == .lidOpened
            }
            let p1 = testOpenPath { StayLidCore.reduce(&$0, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: 110) }
            let p2 = testOpenPath { StayLidCore.reduce(&$0, event: .lidTick(lidClosed: false, clamshellCausesSleep: true), now: 110) }
            let p3 = testOpenPath { StayLidCore.reduce(&$0, event: .wake(sleepDisabled: true, battery: ac, thermal: .nominal, lidClosed: false, ruleAvailable: true), now: 110) }
            let p4 = testOpenPath { StayLidCore.reduce(&$0, event: .displayWake(lidClosed: false), now: 110) }
            check("S107 lid open during linger cancels with .lidOpened and zero sleepNow across lidChanged, lidTick, wake, and displayWake",
                  p1 && p2 && p3 && p4)
        }

        // S108: Battery drop or thermal critical during linger invalidates linger on acceptance and transitions directly to Off (never paused)
        do {
            var sBat = StayLidState(); sBat.battery = ac; sBat.lidClosed = true
            _ = StayLidCore.reduce(&sBat, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&sBat, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&sBat, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
            let batTripFx = StayLidCore.reduce(&sBat, event: .batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true), now: 110)
            let batKilledImmediate = !sBat.isCliLingering && batTripFx.contains(.setSleepDisabled(false))
            let batDoneFx = StayLidCore.reduce(&sBat, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            let batDirectOff = !sBat.isOn && !sBat.isPaused && batDoneFx.contains(.sleepNow) && sBat.lastSession?.reason == .batteryOff

            var sThm = StayLidState(); sThm.battery = ac; sThm.lidClosed = true
            _ = StayLidCore.reduce(&sThm, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&sThm, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&sThm, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
            let thmTripFx = StayLidCore.reduce(&sThm, event: .thermalChanged(.critical, ruleAvailable: true), now: 110)
            let thmKilledImmediate = !sThm.isCliLingering && thmTripFx.contains(.setSleepDisabled(false))
            let thmDoneFx = StayLidCore.reduce(&sThm, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            let thmDirectOff = !sThm.isOn && !sThm.isPaused && thmDoneFx.contains(.sleepNow) && sThm.lastSession?.reason == .thermalOff

            check("S108 battery/thermal safety trip during linger invalidates linger immediately and transitions directly to Off (never paused)",
                  batKilledImmediate && batDirectOff && thmKilledImmediate && thmDirectOff)
        }

        // S109: Safety trip during linger with a real new lease arriving in flight enters safety pause and resumes on recovery
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
            _ = StayLidCore.reduce(&s, event: .batteryChanged(BatteryReading(onBattery: true, percent: 15), ruleAvailable: true), now: 110)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 111)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 112)
            let pausedForRealLease = !s.isOn && s.pausedForLowBattery && s.cliLeaseCount == 1 && !s.isCliLingering
            let recFx = StayLidCore.reduce(&s, event: .batteryChanged(ac, ruleAvailable: true), now: 120)
            check("S109 real CLI lease arriving during linger safety disable enters safety pause and resumes on recovery",
                  pausedForRealLease && recFx.contains(.setSleepDisabled(true)))
        }

        // S110: Successful owner claims consume linger; ignored requestEnable while already isOn preserves linger
        do {
            func makeLingering() -> StayLidState {
                var s = StayLidState(); s.battery = ac; s.lidClosed = true
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
                return s
            }
            var sIgnored = makeLingering()
            _ = StayLidCore.reduce(&sIgnored, event: .requestEnable(safetyConsent: false, timerDuration: nil), now: 110)
            let ignoredKeepsLinger = sIgnored.isCliLingering && !sIgnored.userHeld

            var sClaim = makeLingering()
            _ = StayLidCore.reduce(&sClaim, event: .claimManualHold, now: 110)
            let claimClears = !sClaim.isCliLingering && sClaim.userHeld

            var sTimer = makeLingering()
            _ = StayLidCore.reduce(&sTimer, event: .setTimer(duration: 600), now: 110)
            let timerClears = !sTimer.isCliLingering && sTimer.userHeld && sTimer.deadline == 710

            var sOneShot = makeLingering()
            _ = StayLidCore.reduce(&sOneShot, event: .setAutoOffOnLidOpen(true), now: 110)
            let oneShotClears = !sOneShot.isCliLingering && sOneShot.userHeld && sOneShot.autoOffOnLidOpen

            var sSched = makeLingering()
            let sched = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            _ = StayLidCore.reduce(&sSched, event: .setSchedule(sched, windowID: 7), now: 110)
            let schedClears = !sSched.isCliLingering && sSched.scheduleHeldWindowID == 7

            check("S110 owner claims consume linger while ignored requestEnable while already On preserves linger",
                  ignoredKeepsLinger && claimClears && timerClears && oneShotClears && schedClears)
        }

        // S111: Ownerless disable failure enters bounded-backoff recovery (2s, 5s, 15s, 30s), never synthesizes userHeld, and clears on sleepConfirmed/new owner
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 105)
            // Fail #1 -> attempt 1, retryAt = 106 + 2 = 108, emits alert once, NEVER sets userHeld
            let f1 = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 106)
            let step1OK = s.isOn && !s.userHeld && s.ownerlessDisableFailedReason == .cli && s.disableRetryAttempt == 1
                && s.disableRetryAt == 108 && f1.contains(.alert(.disableFailed))
            // Retry #1 at 108 -> fails -> attempt 2, retryAt = 109 + 5 = 114, no duplicate alert
            let r1 = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: 108)
            let f2 = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 109)
            let step2OK = r1.contains(.setSleepDisabled(false)) && !s.userHeld && s.disableRetryAttempt == 2
                && s.disableRetryAt == 114 && !f2.contains(.alert(.disableFailed))
            // Retry #2 at 114 -> fails -> attempt 3, retryAt = 115 + 15 = 130
            _ = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: 114)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 115)
            let step3OK = !s.userHeld && s.disableRetryAttempt == 3 && s.disableRetryAt == 130
            // Retry #3 at 130 -> fails -> attempt 4, retryAt = 131 + 30 = 161
            _ = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: 130)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 131)
            let step4OK = !s.userHeld && s.disableRetryAttempt == 4 && s.disableRetryAt == 161
            // Retry #4 at 161 -> fails -> retries exhausted (disableRetryAt == nil), still visible recovery, still !userHeld
            _ = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: 161)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 162)
            let exhaustedOK = s.isOn && !s.userHeld && s.isRecoveringOwnerlessDisable && s.disableRetryAttempt == 4 && s.disableRetryAt == nil
            // External confirmation (systemSync(false)) clears recovery cleanly
            var sSync = s
            _ = StayLidCore.reduce(&sSync, event: .systemSync(sleepDisabled: false, ruleAvailable: true), now: 170)
            let clearedOnSync = !sSync.isOn && !sSync.isRecoveringOwnerlessDisable && sSync.disableRetryAttempt == 0
            // Legitimate new CLI lease clears recovery cleanly
            var sLease = s
            _ = StayLidCore.reduce(&sLease, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 170)
            let clearedOnLease = sLease.isOn && !sLease.isRecoveringOwnerlessDisable && sLease.cliLeaseCount == 1 && !sLease.userHeld
            // Ownerless battery disable failure also routes through recovery without userHeld
            var sBat = StayLidState(); sBat.isOn = true; sBat.cliLeaseCount = 1; sBat.battery = BatteryReading(onBattery: true, percent: 10)
            sBat.op = .disabling(reason: .battery, thresholdAtStart: 20)
            _ = StayLidCore.reduce(&sBat, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 200)
            _ = StayLidCore.reduce(&sBat, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 201)
            let batRecoveryOK = sBat.isOn && !sBat.userHeld && sBat.ownerlessDisableFailedReason == .battery && sBat.disableRetryAttempt == 1

            check("S111 ownerless disable failure uses bounded backoff (2/5/15/30s), never sets userHeld, and clears on sync/new owner",
                  step1OK && step2OK && step3OK && step4OK && exhaustedOK && clearedOnSync && clearedOnLease && batRecoveryOK)
        }

        // S112: cancelCliLinger ends linger-only hold immediately and sleeps if closed; ignored when any real owner exists
        do {
            var h = Harness()
            h.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 1, ruleAvailable: true))
            h.send(.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60))
            h.log = []
            h.send(.cancelCliLinger)
            let cancelled = !h.s.isOn && !h.s.isCliLingering && h.log.contains("pmset 0") && h.log.contains(where: { $0.hasPrefix("sleepNow") })

            var hOwned = Harness()
            hOwned.send(.launch(sleepDisabled: false, backlightDimmed: false, lidClosed: true, clamshellCausesSleep: true, battery: ac, ruleAvailable: true))
            hOwned.send(.requestEnable(safetyConsent: false, timerDuration: nil))
            hOwned.log = []
            hOwned.send(.cancelCliLinger)
            let ignoredWhenUserHeld = hOwned.s.isOn && hOwned.s.userHeld && !hOwned.log.contains("pmset 0")
            check("S112 cancelCliLinger ends linger-only hold cleanly and ignores states with real owners", cancelled && ignoredWhenUserHeld)
        }

        // S113: Non-interactive exit, powerOffRequested, uninstallCommit, and wake with overdue linger clear linger without re-enabling
        do {
            func makeLingering() -> StayLidState {
                var s = StayLidState(); s.battery = ac; s.lidClosed = true
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
                _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
                return s
            }
            var sExit = makeLingering()
            _ = StayLidCore.reduce(&sExit, event: .exitCleanup(interactive: false, beforeCleanupSleepDisabled: true), now: 120)
            let exitClears = !sExit.isCliLingering && !sExit.shouldRestoreOnLaunch

            var sPow = makeLingering()
            _ = StayLidCore.reduce(&sPow, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 120)
            let powClears = !sPow.isCliLingering && !sPow.shouldRestoreOnLaunch

            var sUn = makeLingering()
            _ = StayLidCore.reduce(&sUn, event: .uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), now: 120)
            let unClears = sUn.uninstalled && !sUn.isCliLingering

            var sWakeOverdue = makeLingering()
            let wakeFx = StayLidCore.reduce(&sWakeOverdue, event: .wake(sleepDisabled: true, battery: ac, thermal: .nominal, lidClosed: true, ruleAvailable: true), now: 200)
            let wakeOverdueClears = !sWakeOverdue.isCliLingering && wakeFx.contains(.setSleepDisabled(false)) && !wakeFx.contains(.setSleepDisabled(true))

            var sWakeOff = makeLingering()
            let wakeOffFx = StayLidCore.reduce(&sWakeOff, event: .wake(sleepDisabled: false, battery: ac, thermal: .nominal, lidClosed: true, ruleAvailable: true), now: 200)
            let wakeOffClears = !sWakeOff.isOn && !sWakeOff.isCliLingering && !wakeOffFx.contains(.setSleepDisabled(true))

            check("S113 exit, powerOff, uninstall, and overdue wake clear linger cleanly without re-enabling",
                  exitClears && powClears && unClears && wakeOverdueClears && wakeOffClears)
        }

        // S114: disableSkippedDueToAdmission clears pending automatic disable op when pre-commit admission supersedes pmset
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 105)
            let wasDisabling: Bool = { if case .disabling(.cli, _) = s.op { return true }; return false }()
            let fx = StayLidCore.reduce(&s, event: .disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: true), now: 106)
            let keptAwake = wasDisabling && s.isOn && !s.isBusy && s.cliLeaseCount == 1 && !s.userHeld
                && !fx.contains(.sleepNow) && !fx.contains(.setSleepDisabled(false)) && !fx.contains(.setSleepDisabled(true))

            // Fallback when skipped with 0 remaining owners re-issues disable rather than leaving an ownerless active state
            var sZero = StayLidState(); sZero.battery = ac; sZero.lidClosed = true
            _ = StayLidCore.reduce(&sZero, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&sZero, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&sZero, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 105)
            let fxZero = StayLidCore.reduce(&sZero, event: .disableSkippedDueToAdmission(activeCliLeaseCount: 0, ruleAvailable: true), now: 106)
            let reDisables = sZero.isBusy && fxZero.contains(.setSleepDisabled(false))
            check("S114 disableSkippedDueToAdmission clears op on pre-commit lease admission and re-disables if ownerless",
                  keptAwake && reDisables)
        }

        // S115: parseDurationSeconds, isValidLeaseKey, and isValidIncarnationToken
        check("S115 parseDurationSeconds, isValidLeaseKey, and isValidIncarnationToken validate bounds and characters",
              StayLidCore.parseDurationSeconds("0", maxSeconds: 600) == 0
              && StayLidCore.parseDurationSeconds("0s", maxSeconds: 600) == 0
              && StayLidCore.parseDurationSeconds("45", maxSeconds: 600) == 45
              && StayLidCore.parseDurationSeconds("45s", maxSeconds: 600) == 45
              && StayLidCore.parseDurationSeconds("2m", maxSeconds: 600) == 120
              && StayLidCore.parseDurationSeconds("1m30s", maxSeconds: 600) == 90
              && StayLidCore.parseDurationSeconds("1h", maxSeconds: 600) == 600
              && StayLidCore.parseDurationSeconds("4h", maxSeconds: 14400) == 14400
              && StayLidCore.parseDurationSeconds("-5", maxSeconds: 600) == nil
              && StayLidCore.parseDurationSeconds("", maxSeconds: 600) == nil
              && StayLidCore.isValidLeaseKey("claude-8f3a12:turn_1.ok")
              && !StayLidCore.isValidLeaseKey("")
              && !StayLidCore.isValidLeaseKey("bad key")
              && !StayLidCore.isValidLeaseKey(String(repeating: "a", count: 65))
              && StayLidCore.isValidIncarnationToken("4f9c2a1b8e7d6c5a0123456789abcdef")
              && !StayLidCore.isValidIncarnationToken("bad:token"))

        // S116: Linger started on open lid does not falsely cancel on lidTick(false), but cancels cleanly after close -> open
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = false
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
            let openLinger = s.isCliLingering && !s.lidClosedSeenDuringLinger
            _ = StayLidCore.reduce(&s, event: .lidTick(lidClosed: false, clamshellCausesSleep: true), now: 106)
            let stillOnOpen = s.isCliLingering && !s.isBusy
            _ = StayLidCore.reduce(&s, event: .lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true), now: 107)
            let sawClose = s.isCliLingering && s.lidClosedSeenDuringLinger
            let openFx = StayLidCore.reduce(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: 108)
            let doneFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 109)
            check("S116 linger on open lid survives open ticks and cancels with .lidOpened only on close->open edge",
                  openLinger && stillOnOpen && sawClose && openFx.contains(.setSleepDisabled(false)) && !s.isOn && !doneFx.contains(.sleepNow) && s.lastSession?.reason == .lidOpened)
        }

        // S117: Manual Off during in-flight enable under low battery still completes with .user semantics and zero sleepNow
        do {
            var s = StayLidState(); s.lidClosed = true; s.battery = BatteryReading(onBattery: true, percent: 10); s.batteryThreshold = 20
            _ = StayLidCore.reduce(&s, event: .requestEnable(safetyConsent: true, timerDuration: nil), now: 100)
            _ = StayLidCore.reduce(&s, event: .requestDisable, now: 101)
            let enFx = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 102)
            let isUserDisable: Bool = { if case .disabling(.user, _) = s.op { return true }; return false }()
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 103)
            check("S117 manual Off during in-flight enable under low battery disables as .user with zero sleepNow",
                  enFx.contains(.setSleepDisabled(false)) && isUserDisable && !s.isOn && !disFx.contains(.sleepNow))
        }

        // S118: cancelCliLinger works during ownerless disable recovery, and manual Off converting .disabling(.cli) to .user re-issues .user on late skip
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 105)
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 106)
            let inRecovery = s.isOn && !s.isBusy && s.isRecoveringOwnerlessDisable && !s.wantsAwake
            let cancelFx = StayLidCore.reduce(&s, event: .cancelCliLinger, now: 107)
            let disablingCli: Bool = { if case .disabling(.cli, _) = s.op { return true }; return false }()
            // Manual Off converts in-flight .disabling(.cli) -> .disabling(.user) before late skip callback arrives
            _ = StayLidCore.reduce(&s, event: .requestDisable, now: 108)
            let convertedUser: Bool = { if case .disabling(.user, _) = s.op { return true }; return false }()
            let skipFx = StayLidCore.reduce(&s, event: .disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: true), now: 109)
            let reissuedUser: Bool = { if case .disabling(.user, _) = s.op { return true }; return false }()
            let doneFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 110)
            check("S118 cancelCliLinger handles ownerless recovery and manual Off converted before skip re-issues .user disable",
                  inRecovery && cancelFx.contains(.setSleepDisabled(false)) && disablingCli && convertedUser
                  && skipFx.contains(.setSleepDisabled(false)) && reissuedUser && !s.isOn && !doneFx.contains(.sleepNow))
        }

        // S119: disableSkippedDueToAdmission assigns activeCliLeaseCount directly (0 clears stale count and resumes disable)
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 105)
            // Simulate stale count = 1 while still .disabling(.cli), then latest snapshot reports 0
            s.cliLeaseCount = 1
            let fx = StayLidCore.reduce(&s, event: .disableSkippedDueToAdmission(activeCliLeaseCount: 0, ruleAvailable: true), now: 106)
            let resumedCli: Bool = { if case .disabling(.cli, _) = s.op { return true }; return false }()
            check("S119 disableSkippedDueToAdmission assigns latest count directly and resumes disable when 0",
                  s.cliLeaseCount == 0 && !s.wantsAwake && resumedCli && fx.contains(.setSleepDisabled(false)))
        }

        // S120: Monotonic lingerNow governs linger deadline & ticks across backward wall-clock jumps and nested wake -> systemSync
        do {
            var s = StayLidState(); s.battery = ac; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 10_000, lingerNow: 500)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 10_000, lingerNow: 500)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 10_010, lingerNow: 510)
            let dlIsMono = s.cliLingerDeadline == 570
            // Wall clock jumps backward by 1 hour, monotonic clock advances only 30s -> still lingering
            _ = StayLidCore.reduce(&s, event: .cliLingerTick, now: 6_410, lingerNow: 540)
            let stillLingeringAfterWallBack = s.isCliLingering && !s.isBusy
            // Wall clock still backward, monotonic clock hits 570 -> wake -> nested systemSync expires linger cleanly!
            let wakeFx = StayLidCore.reduce(&s, event: .wake(sleepDisabled: true, battery: ac, thermal: .nominal, lidClosed: true, ruleAvailable: true, scheduleWindowID: .some(nil)), now: 6_440, lingerNow: 570)
            let expiredOnMonoWake = !s.isCliLingering && wakeFx.contains(.setSleepDisabled(false))
            check("S120 monotonic lingerNow isolates linger deadlines from wall-clock jumps including nested wake->systemSync",
                  dlIsMono && stillLingeringAfterWallBack && expiredOnMonoWake)
        }

        // S121: Repeated and mixed safety observations during ownerless disable recovery share retry backoff and exhaustion budget
        do {
            let low = BatteryReading(onBattery: true, percent: 15)
            // Thermal recovery (both guards armed)
            var st = StayLidState(); st.battery = ac; st.lidClosed = true; st.thermalGuardEnabled = true; st.batteryThreshold = 20
            _ = StayLidCore.reduce(&st, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 100)
            _ = StayLidCore.reduce(&st, event: .enableCompleted(ok: true), now: 100)
            _ = StayLidCore.reduce(&st, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 105)
            _ = StayLidCore.reduce(&st, event: .thermalChanged(.critical, ruleAvailable: true), now: 110)
            _ = StayLidCore.reduce(&st, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 111)
            let thmRec1 = st.ownerlessDisableFailedReason == .thermal && st.disableRetryAttempt == 1 && st.disableRetryAt == 113
            // Repeated critical & cross-guard low-battery samples BEFORE retry due -> MUST NOT bypass backoff!
            let thmEarlyFx = StayLidCore.reduce(&st, event: .thermalChanged(.critical, ruleAvailable: true), now: 112)
            let thmEarlyNoop = !st.isBusy && !thmEarlyFx.contains(.setSleepDisabled(false)) && st.disableRetryAt == 113
            // Exhaust all remaining retries with mixed battery/thermal observations before each due retry
            var t = 113.0
            var thmMixedBeforeRetryOK = true
            for _ in 0..<StayLidState.maxOwnerlessDisableRetries {
                if let due = st.disableRetryAt {
                    let fxNom = StayLidCore.reduce(&st, event: .thermalChanged(.nominal, ruleAvailable: true), now: due - 0.6)
                    let fxLow = StayLidCore.reduce(&st, event: .batteryChanged(low, ruleAvailable: true), now: due - 0.4)
                    let fxCrit = StayLidCore.reduce(&st, event: .thermalChanged(.critical, ruleAvailable: true), now: due - 0.2)
                    if st.isBusy || fxNom.contains(.setSleepDisabled(false)) || fxLow.contains(.setSleepDisabled(false)) || fxCrit.contains(.setSleepDisabled(false))
                        || st.ownerlessDisableFailedReason != .thermal || st.disableRetryAt != due {
                        thmMixedBeforeRetryOK = false
                    }
                    t = due
                }
                _ = StayLidCore.reduce(&st, event: .disableRetryFired(ruleAvailable: true), now: t)
                _ = StayLidCore.reduce(&st, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: t + 0.5)
            }
            let thmExhausted = st.ownerlessDisableFailedReason == .thermal && st.disableRetryAttempt == StayLidState.maxOwnerlessDisableRetries && st.disableRetryAt == nil
            let thmAfterExhNomFx = StayLidCore.reduce(&st, event: .thermalChanged(.nominal, ruleAvailable: true), now: t + 5)
            let thmAfterExhBatFx = StayLidCore.reduce(&st, event: .batteryChanged(low, ruleAvailable: true), now: t + 6)
            let thmAfterExhCritFx = StayLidCore.reduce(&st, event: .thermalChanged(.critical, ruleAvailable: true), now: t + 10)
            let thmAfterExhNoop = !st.isBusy
                && !thmAfterExhNomFx.contains(.setSleepDisabled(false))
                && !thmAfterExhBatFx.contains(.setSleepDisabled(false))
                && !thmAfterExhCritFx.contains(.setSleepDisabled(false))
                && st.ownerlessDisableFailedReason == .thermal && st.disableRetryAt == nil

            // Battery recovery (both guards armed)
            var sb = StayLidState(); sb.battery = ac; sb.lidClosed = true; sb.batteryThreshold = 20; sb.thermalGuardEnabled = true
            _ = StayLidCore.reduce(&sb, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 200)
            _ = StayLidCore.reduce(&sb, event: .enableCompleted(ok: true), now: 200)
            _ = StayLidCore.reduce(&sb, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 205)
            _ = StayLidCore.reduce(&sb, event: .batteryChanged(low, ruleAvailable: true), now: 210)
            _ = StayLidCore.reduce(&sb, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 211)
            let batRec1 = sb.ownerlessDisableFailedReason == .battery && sb.disableRetryAttempt == 1 && sb.disableRetryAt == 213
            let batEarlyFx = StayLidCore.reduce(&sb, event: .batteryChanged(BatteryReading(onBattery: true, percent: 14), ruleAvailable: true), now: 212)
            let batEarlyNoop = !sb.isBusy && !batEarlyFx.contains(.setSleepDisabled(false)) && sb.disableRetryAt == 213
            var tb = 213.0
            var batMixedBeforeRetryOK = true
            for _ in 0..<StayLidState.maxOwnerlessDisableRetries {
                if let due = sb.disableRetryAt {
                    let fxAc = StayLidCore.reduce(&sb, event: .batteryChanged(ac, ruleAvailable: true), now: due - 0.6)
                    let fxCrit = StayLidCore.reduce(&sb, event: .thermalChanged(.critical, ruleAvailable: true), now: due - 0.4)
                    let fxLow = StayLidCore.reduce(&sb, event: .batteryChanged(low, ruleAvailable: true), now: due - 0.2)
                    if sb.isBusy || fxAc.contains(.setSleepDisabled(false)) || fxCrit.contains(.setSleepDisabled(false)) || fxLow.contains(.setSleepDisabled(false))
                        || sb.ownerlessDisableFailedReason != .battery || sb.disableRetryAt != due {
                        batMixedBeforeRetryOK = false
                    }
                    tb = due
                }
                _ = StayLidCore.reduce(&sb, event: .disableRetryFired(ruleAvailable: true), now: tb)
                _ = StayLidCore.reduce(&sb, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: tb + 0.5)
            }
            let batExhausted = sb.ownerlessDisableFailedReason == .battery && sb.disableRetryAttempt == StayLidState.maxOwnerlessDisableRetries && sb.disableRetryAt == nil
            let batAfterExhAcFx = StayLidCore.reduce(&sb, event: .batteryChanged(ac, ruleAvailable: true), now: tb + 5)
            let batAfterExhCritFx = StayLidCore.reduce(&sb, event: .thermalChanged(.critical, ruleAvailable: true), now: tb + 6)
            let batAfterExhLowFx = StayLidCore.reduce(&sb, event: .batteryChanged(BatteryReading(onBattery: true, percent: 12), ruleAvailable: true), now: tb + 10)
            let batAfterExhNoop = !sb.isBusy
                && !batAfterExhAcFx.contains(.setSleepDisabled(false))
                && !batAfterExhCritFx.contains(.setSleepDisabled(false))
                && !batAfterExhLowFx.contains(.setSleepDisabled(false))
                && sb.ownerlessDisableFailedReason == .battery && sb.disableRetryAt == nil

            check("S121 repeated & mixed thermal/battery safety samples share ownerless recovery retry backoff and exhaustion budget",
                  thmRec1 && thmEarlyNoop && thmMixedBeforeRetryOK && thmExhausted && thmAfterExhNoop
                  && batRec1 && batEarlyNoop && batMixedBeforeRetryOK && batExhausted && batAfterExhNoop)
        }

        // MARK: - v1.4.0 Experimental AC-Scoped Wake-Hold Regressions (S122–S129)

        // S122: wakeHoldStarted fail-closed admission gates (AC, watchdog, rule, thermal, unreadable battery, paused)
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            let onBat = BatteryReading(onBattery: true, percent: 90)
            // 1. Rejects when confirmedAC == false (even if battery.onBattery == false, simulating providing == nil!)
            var s1 = StayLidState(); s1.battery = acBat; s1.confirmedAC = false; s1.lidClosed = true
            let fx1 = StayLidCore.reduce(&s1, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let rejectNoAC = !s1.wakeHoldActive && !s1.isBusy && !fx1.contains(.setSleepDisabled(true))
            // 2. Rejects when watchdogArmed == false
            var s2 = StayLidState(); s2.battery = acBat; s2.confirmedAC = true; s2.lidClosed = true
            let fx2 = StayLidCore.reduce(&s2, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: false), now: 100)
            let rejectNoWd = !s2.wakeHoldActive && !s2.isBusy && !fx2.contains(.setSleepDisabled(true))
            // 3. Rejects when ruleAvailable == false
            var s3 = StayLidState(); s3.battery = acBat; s3.confirmedAC = true
            let fx3 = StayLidCore.reduce(&s3, event: .wakeHoldStarted(ruleAvailable: false, watchdogArmed: true), now: 100)
            let rejectNoRule = !s3.wakeHoldActive && !s3.isBusy && !fx3.contains(.setSleepDisabled(true))
            // 4. Rejects when thermal is .serious or .critical
            var s4 = StayLidState(); s4.battery = acBat; s4.confirmedAC = true; s4.thermal = .serious
            let fx4 = StayLidCore.reduce(&s4, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let rejectSerious = !s4.wakeHoldActive && !s4.isBusy && !fx4.contains(.setSleepDisabled(true))
            // 5. Rejects when batteryThreshold > 0 and battery == nil
            var s5 = StayLidState(); s5.battery = nil; s5.confirmedAC = true; s5.batteryThreshold = 20
            let fx5 = StayLidCore.reduce(&s5, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let rejectNilBat = !s5.wakeHoldActive && !s5.isBusy && !fx5.contains(.setSleepDisabled(true))
            // 6. Rejects when safety-paused
            var s6 = StayLidState(); s6.battery = onBat; s6.confirmedAC = true; s6.pauseReason = .battery; s6.userHeld = true
            let fx6 = StayLidCore.reduce(&s6, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let rejectPaused = !s6.wakeHoldActive && !s6.isBusy && !fx6.contains(.setSleepDisabled(true))
            // 7. Admits cleanly when all gates pass (confirmedAC, watchdogArmed, ruleAvailable, thermal <= fair, readable battery)
            var s7 = StayLidState(); s7.battery = acBat; s7.confirmedAC = true; s7.thermal = .fair; s7.lidClosed = true
            let fx7 = StayLidCore.reduce(&s7, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let en7 = StayLidCore.reduce(&s7, event: .enableCompleted(ok: true), now: 101)
            let admitOK = fx7.contains(.setSleepDisabled(true)) && s7.isOn && s7.wakeHoldActive && s7.wantsAwake && !s7.userHeld && !s7.shouldRestoreOnLaunch && !en7.contains(.setSleepDisabled(false))
            check("S122 wakeHoldStarted enforces all fail-closed admission gates and admits cleanly on confirmed AC",
                  rejectNoAC && rejectNoWd && rejectNoRule && rejectSerious && rejectNilBat && rejectPaused && admitOK)
        }

        // S123: Unplug or unknown power source (providing == nil) during active wake hold revokes immediately and sleeps
        do {
            let acBat = BatteryReading(onBattery: false, percent: 95)
            let hiBat = BatteryReading(onBattery: true, percent: 95)
            // Case A: unplug at 95% battery (well above 20% threshold)
            var sa = StayLidState(); sa.battery = acBat; sa.confirmedAC = true; sa.lidClosed = true; sa.unplugReminderEnabled = true
            _ = StayLidCore.reduce(&sa, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sa, event: .enableCompleted(ok: true), now: 101)
            let unFx = StayLidCore.reduce(&sa, event: .batteryChanged(hiBat, ruleAvailable: true, confirmedAC: false), now: 120)
            let unDone = StayLidCore.reduce(&sa, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 121)
            let unplugOK = !sa.wakeHoldActive && !sa.confirmedAC && unFx.contains(.setSleepDisabled(false))
                && !unFx.contains(.notify(.unplugReminder(percent: 95)))
                && !sa.isOn && !sa.isPaused && unDone.contains(.sleepNow) && sa.lastSession?.reason == .wakeHoldEnded
            // Case B: providing == nil (battery.onBattery == false, confirmedAC == false)
            var sb = StayLidState(); sb.battery = acBat; sb.confirmedAC = true; sb.lidClosed = true
            _ = StayLidCore.reduce(&sb, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sb, event: .enableCompleted(ok: true), now: 101)
            let unkFx = StayLidCore.reduce(&sb, event: .batteryChanged(acBat, ruleAvailable: true, confirmedAC: false), now: 120)
            let unkDone = StayLidCore.reduce(&sb, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 121)
            let unknownOK = !sb.wakeHoldActive && !sb.confirmedAC && unkFx.contains(.setSleepDisabled(false))
                && !sb.isOn && !sb.isPaused && unkDone.contains(.sleepNow)
            check("S123 unplug or unknown power source (providing == nil) during active wake hold revokes immediately and re-sleeps",
                  unplugOK && unknownOK)
        }

        // S124: AC loss during in-flight wakeHold enable immediately disables upon enableCompleted and sleeps
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let lossFx = StayLidCore.reduce(&s, event: .powerConfirmationChanged(confirmedAC: false), now: 100.5)
            let enFx = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            let disIsWakeHold: Bool = { if case .disabling(.wakeHold, _) = s.op { return true }; return false }()
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 102)
            check("S124 AC loss during in-flight wakeHold enable disables immediately on completion and sleeps",
                  !s.wakeHoldActive && lossFx == [.dropAcScopedWakeLeases] && enFx.contains(.setSleepDisabled(false)) && !enFx.contains(.dimBacklight)
                  && disIsWakeHold && !s.isOn && !s.isPaused && disFx.contains(.sleepNow))
        }

        // S125: Thermal critical trip during wakeHold or inherited AC-scoped leases revokes immediately and never enters safety pause
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true; s.thermalGuardEnabled = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 110)
            let thermFx = StayLidCore.reduce(&s, event: .thermalChanged(.critical, ruleAvailable: true), now: 120)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 121)
            check("S125 thermal critical trip during wakeHold + inherited AC-scoped lease revokes directly to thermalOff + sleepNow without pausing",
                  !s.wakeHoldActive && s.cliLeaseCount == 0 && s.acScopedCliLeaseCount == 0
                  && thermFx.contains(.dropAcScopedWakeLeases) && thermFx.contains(.setSleepDisabled(false))
                  && !s.isOn && !s.isPaused && disFx.contains(.sleepNow) && s.lastSession?.reason == .thermalOff)
        }

        // MARKED EDIT 2026-12-11: owner decision 2026-12-11: no forced time limit / user fallback criteria (wakeHoldEnded ends the handoff window only; inherited wake-scoped leases keep their scope until task exit or power/thermal revocation)
        // S126: wakeHoldEnded ends wakeHoldActive without dropping inherited wake-scoped leases; power loss revokes; idle wake sleeps; duplicate wakeHoldEnded is a no-op
        do {
            let acBat = BatteryReading(onBattery: false, percent: 90)
            let hiBat = BatteryReading(onBattery: true, percent: 95)
            // (a) Hold + one scoped lease: wakeHoldEnded clears wakeHoldActive only and keeps lease running
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 120)
            let endFx = StayLidCore.reduce(&s, event: .wakeHoldEnded, now: 400)
            let handoffKeptOK = !s.wakeHoldActive && s.cliLeaseCount == 1 && s.acScopedCliLeaseCount == 1
                && s.isOn && !s.isBusy
                && !endFx.contains(.dropAcScopedWakeLeases) && !endFx.contains(.setSleepDisabled(false))
            // (e) Duplicate wakeHoldEnded after expiry is a complete no-op
            let beforeDup = s
            let dupFx = StayLidCore.reduce(&s, event: .wakeHoldEnded, now: 401)
            let dupNoopOK = dupFx.isEmpty && s == beforeDup
            // (b) Subsequent unplug with battery wakes off revokes inherited lease and reaches Off with .sleepNow
            let unplugFx = StayLidCore.reduce(&s, event: .batteryChanged(hiBat, ruleAvailable: true, confirmedAC: false), now: 410)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 411)
            let unplugRevokedOK = !s.wakeHoldActive && s.cliLeaseCount == 0 && s.acScopedCliLeaseCount == 0
                && unplugFx.contains(.dropAcScopedWakeLeases) && unplugFx.contains(.setSleepDisabled(false))
                && !s.isOn && !s.isPaused && disFx.contains(.sleepNow)

            // (c) Hold with no lease: wakeHoldEnded reaches Off with .sleepNow and lastSession.reason == .wakeHoldEnded
            var si = StayLidState(); si.battery = acBat; si.confirmedAC = true; si.lidClosed = true
            _ = StayLidCore.reduce(&si, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&si, event: .enableCompleted(ok: true), now: 101)
            let idleEndFx = StayLidCore.reduce(&si, event: .wakeHoldEnded, now: 400)
            let idleDisFx = StayLidCore.reduce(&si, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 401)
            let idleSleepOK = !si.wakeHoldActive && idleEndFx.contains(.setSleepDisabled(false))
                && !si.isOn && !si.isPaused && idleDisFx.contains(.sleepNow) && si.lastSession?.reason == .wakeHoldEnded

            // (d) Mixed case (regular + scoped lease): wakeHoldEnded preserves both (cliLeaseCount == 2, acScopedCliLeaseCount == 1)
            var sm = StayLidState(); sm.battery = acBat; sm.confirmedAC = true; sm.lidClosed = true
            _ = StayLidCore.reduce(&sm, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 0), now: 100)
            _ = StayLidCore.reduce(&sm, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sm, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 110)
            _ = StayLidCore.reduce(&sm, event: .cliLeaseChanged(count: 2, ruleAvailable: true, acScopedCount: 1), now: 120)
            let mixedEndFx = StayLidCore.reduce(&sm, event: .wakeHoldEnded, now: 400)
            let mixedOK = !sm.wakeHoldActive && sm.acScopedCliLeaseCount == 1 && sm.cliLeaseCount == 2
                && sm.isOn && !sm.isBusy
                && !mixedEndFx.contains(.dropAcScopedWakeLeases) && !mixedEndFx.contains(.setSleepDisabled(false))

            check("S126 wakeHoldEnded ends handoff window only, preserves scoped leases, sleeps when idle, and ignores stale duplicate",
                  handoffKeptOK && dupNoopOK && unplugRevokedOK && idleSleepOK && mixedOK)
        }

        // S127: Manual Off preempts wakeHold with .user semantics & zero sleepNow; cancelCliLinger refuses while wakeHoldActive
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            let idleCancelFx = StayLidCore.reduce(&s, event: .cancelCliLinger, now: 105)
            let idleRefused = idleCancelFx.isEmpty && s.isOn && s.wakeHoldActive
            let offFx = StayLidCore.reduce(&s, event: .requestDisable, now: 110)
            let doneFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            check("S127 manual Off preempts wakeHold cleanly without sleepNow and cancelCliLinger refuses while wakeHoldActive",
                  idleRefused && offFx.contains(.setSleepDisabled(false)) && !s.isOn && !s.wakeHoldActive && !doneFx.contains(.sleepNow))
        }

        // S128: Overlap with user hold / non-AC-scoped CLI lease preserves non-wake owners when wakeHold ends or AC is lost
        do {
            let acBat = BatteryReading(onBattery: false, percent: 90)
            let hiBat = BatteryReading(onBattery: true, percent: 90)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .requestEnable(safetyConsent: false, timerDuration: nil), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 110)
            // 2 leases: 1 regular + 1 AC-scoped inherited
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 2, ruleAvailable: true, acScopedCount: 1), now: 120)
            let lossFx = StayLidCore.reduce(&s, event: .batteryChanged(hiBat, ruleAvailable: true, confirmedAC: false), now: 130)
            check("S128 AC loss clears only wakeHold and AC-scoped leases while preserving userHold and regular CLI lease",
                  !s.wakeHoldActive && s.acScopedCliLeaseCount == 0 && s.cliLeaseCount == 1
                  && s.userHeld && s.isOn && !s.isBusy
                  && lossFx.contains(.dropAcScopedWakeLeases) && !lossFx.contains(.setSleepDisabled(false)))
        }

        // S129: Exit, powerOffRequested, uninstallCommit, and external disable clear wakeHoldActive and never resurrect it
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var s1 = StayLidState(); s1.battery = acBat; s1.confirmedAC = true
            _ = StayLidCore.reduce(&s1, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s1, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s1, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 110)
            let clearedOnPowerOff = !s1.wakeHoldActive && !s1.shouldRestoreOnLaunch
            _ = StayLidCore.reduce(&s1, event: .powerOffGraceElapsed(token: s1.powerOffToken, sleepDisabled: false, ruleAvailable: true), now: 135)
            let noResurrectAfterGrace = !s1.wakeHoldActive && !s1.isOn && !s1.isBusy && !s1.wantsAwake

            var s2 = StayLidState(); s2.battery = acBat; s2.confirmedAC = true
            _ = StayLidCore.reduce(&s2, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s2, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s2, event: .systemSync(sleepDisabled: false, ruleAvailable: true), now: 120)
            let clearedOnExternal = !s2.wakeHoldActive && !s2.isOn && !s2.wantsAwake

            var s3 = StayLidState(); s3.battery = acBat; s3.confirmedAC = true
            _ = StayLidCore.reduce(&s3, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s3, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s3, event: .uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), now: 120)
            let clearedOnUninstall = s3.uninstalled && !s3.wakeHoldActive && !s3.confirmedAC && !s3.wantsAwake

            check("S129 powerOffRequested/grace, external disable, and uninstall clear wakeHoldActive without resurrection",
                  clearedOnPowerOff && noResurrectAfterGrace && clearedOnExternal && clearedOnUninstall)
        }

        // S130: Pre-expiry unplug during wakeHold + inherited AC-scoped lease and AC-scoped linger revoke immediately and sleep
        do {
            let acBat = BatteryReading(onBattery: false, percent: 90)
            let hiBat = BatteryReading(onBattery: true, percent: 90)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 120)
            let unplugFx = StayLidCore.reduce(&s, event: .batteryChanged(hiBat, ruleAvailable: true, confirmedAC: false), now: 150)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 151)
            let preExpiryOK = !s.wakeHoldActive && s.cliLeaseCount == 0 && s.acScopedCliLeaseCount == 0
                && unplugFx.contains(.dropAcScopedWakeLeases) && unplugFx.contains(.setSleepDisabled(false))
                && !s.isOn && disFx.contains(.sleepNow)

            // AC-scoped linger provenance: standalone AC-scoped lease clean release -> AC-scoped linger -> AC loss revokes immediately
            var sl = StayLidState(); sl.battery = acBat; sl.confirmedAC = true; sl.lidClosed = true
            _ = StayLidCore.reduce(&sl, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 100)
            _ = StayLidCore.reduce(&sl, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sl, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 120)
            let acLingerCreated = sl.isCliLingering && sl.cliLingerAcScoped && sl.isOn
            let lossLingerFx = StayLidCore.reduce(&sl, event: .powerConfirmationChanged(confirmedAC: false), now: 130)
            let lossLingerDone = StayLidCore.reduce(&sl, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 131)
            let acLingerOK = acLingerCreated && !sl.isCliLingering && !sl.cliLingerAcScoped
                && lossLingerFx.contains(.dropAcScopedWakeLeases) && lossLingerFx.contains(.setSleepDisabled(false))
                && !sl.isOn && lossLingerDone.contains(.sleepNow)

            // Unspecified explicitConfirmedAC (nil) on batteryChanged also fails closed to confirmedAC == false
            var sn = StayLidState(); sn.battery = acBat; sn.confirmedAC = true; sn.lidClosed = true
            _ = StayLidCore.reduce(&sn, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sn, event: .enableCompleted(ok: true), now: 101)
            let nilConfFx = StayLidCore.reduce(&sn, event: .batteryChanged(acBat, ruleAvailable: true, confirmedAC: nil), now: 120)
            let nilConfOK = !sn.confirmedAC && !sn.wakeHoldActive && nilConfFx.contains(.setSleepDisabled(false))

            check("S130 pre-expiry unplug, AC-scoped linger revocation, and fail-closed nil confirmedAC on batteryChanged",
                  preExpiryOK && acLingerOK && nilConfOK)
        }

        // S131: Unconfirmed rollback on wake-scoped enable enters ownerless disable recovery and systemSync(true) never synthesizes userHeld
        do {
            let acBat = BatteryReading(onBattery: false, percent: 95)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let failFx = StayLidCore.reduce(&s, event: .enableCompleted(ok: false, rollbackConfirmed: false), now: 101)
            let enteredRecovery = s.isOn && !s.isBusy && !s.userHeld && !s.wakeHoldActive && !s.shouldRestoreOnLaunch
                && s.isRecoveringOwnerlessDisable && s.ownerlessDisableFailedReason == .wakeHold
                && s.disableRetryAttempt == 1 && s.disableRetryAt != nil
                && failFx.contains(.dropAcScopedWakeLeases) && failFx.contains(.alert(.disableFailed))
            // Subsequent systemSync(true) preserves recovery without fabricating userHeld!
            let syncFx = StayLidCore.reduce(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: true), now: 102)
            let preservedRecovery = s.isOn && !s.userHeld && !s.shouldRestoreOnLaunch
                && s.isRecoveringOwnerlessDisable && s.ownerlessDisableFailedReason == .wakeHold
                && !syncFx.contains(.acquireIdleAssertion)
            // Retry fires and completes cleanly -> Off + sleepNow
            let retryFx = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: 105)
            let doneFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 106)
            let recoveredOK = retryFx.contains(.setSleepDisabled(false)) && !s.isOn && !s.isRecoveringOwnerlessDisable
                && !s.userHeld && doneFx.contains(.sleepNow)

            check("S131 unconfirmed wake enable rollback enters ownerless recovery and systemSync(true) never synthesizes userHeld",
                  enteredRecovery && preservedRecovery && recoveredOK)
        }

        // S132: Manual Off clears wake scope on acceptance & after failed disable; Off during enable rejects second wakeHoldStarted while busy
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            // Case A: Manual Off during active wakeHold + AC-scoped lease clears scope immediately and stays cleared if disable fails
            var sa = StayLidState(); sa.battery = acBat; sa.confirmedAC = true; sa.lidClosed = true
            _ = StayLidCore.reduce(&sa, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sa, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sa, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 102)
            let offFx = StayLidCore.reduce(&sa, event: .requestDisable, now: 110)
            let clearedOnAccept = !sa.wakeHoldActive && sa.acScopedCliLeaseCount == 0 && sa.cliLeaseCount == 0
                && offFx.contains(.dropAcScopedWakeLeases) && offFx.contains(.setSleepDisabled(false))
            let failDisFx = StayLidCore.reduce(&sa, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 111)
            let staysClearedOnFail = !sa.wakeHoldActive && sa.acScopedCliLeaseCount == 0 && !sa.userHeld
                && sa.isRecoveringOwnerlessDisable && sa.ownerlessDisableFailedReason == .user
                && !failDisFx.contains(.sleepNow)

            // Case B: Manual Off during in-flight wake enable; second wakeHoldStarted while busy is rejected and cannot clear unownedEnableReason
            var sb = StayLidState(); sb.battery = acBat; sb.confirmedAC = true; sb.lidClosed = true
            _ = StayLidCore.reduce(&sb, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sb, event: .requestDisable, now: 100.2)
            let dupWakeFx = StayLidCore.reduce(&sb, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100.4)
            let rejectedWhileBusy = !sb.wakeHoldActive && sb.unownedEnableReason == .user && dupWakeFx.isEmpty
            let enFx = StayLidCore.reduce(&sb, event: .enableCompleted(ok: true), now: 101)
            let disIsUser: Bool = { if case .disabling(.user, _) = sb.op { return true }; return false }()
            let doneFx = StayLidCore.reduce(&sb, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 102)
            let offDuringEnableOK = rejectedWhileBusy && enFx.contains(.setSleepDisabled(false)) && disIsUser && !sb.isOn && !doneFx.contains(.sleepNow)

            check("S132 manual Off clears wake scope on acceptance/failure and second wakeHoldStarted is rejected while busy",
                  clearedOnAccept && staysClearedOnFail && offDuringEnableOK)
        }

        // S133: hardwareSampled unknown AC via thermal, concurrent low-battery+unplug ordering, critical thermal with thermalGuard off, and disableSkippedDueToAdmission acScopedCount
        do {
            let acBat = BatteryReading(onBattery: false, percent: 95)
            let lowBat = BatteryReading(onBattery: true, percent: 10)
            // Case A: Unknown power (confirmedAC=false) received via hardwareSampled during thermal callback revokes wakeHold
            var sa = StayLidState(); sa.battery = acBat; sa.confirmedAC = true; sa.lidClosed = true
            _ = StayLidCore.reduce(&sa, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sa, event: .enableCompleted(ok: true), now: 101)
            let hFx = StayLidCore.reduce(&sa, event: .hardwareSampled(battery: acBat, thermal: .nominal, confirmedAC: false, lidClosed: true, clamshellCausesSleep: true, ruleAvailable: true), now: 110)
            let unknownViaThermalOK = !sa.confirmedAC && !sa.wakeHoldActive && hFx.contains(.dropAcScopedWakeLeases) && hFx.contains(.setSleepDisabled(false))

            // Case B: Concurrent low-battery + unplug with wakeHold + regular CLI lease -> established .battery safety trip wins first!
            var sb = StayLidState(); sb.battery = acBat; sb.confirmedAC = true; sb.lidClosed = true; sb.batteryThreshold = 20
            _ = StayLidCore.reduce(&sb, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 0), now: 100)
            _ = StayLidCore.reduce(&sb, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sb, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 105)
            let concFx = StayLidCore.reduce(&sb, event: .batteryChanged(lowBat, ruleAvailable: true, confirmedAC: false), now: 110)
            let disIsBattery: Bool = { if case .disabling(.battery, _) = sb.op { return true }; return false }()
            let concurrentSafetyWinsOK = !sb.wakeHoldActive && disIsBattery && concFx.contains(.dropAcScopedWakeLeases) && concFx.contains(.setSleepDisabled(false))

            // Case C: Critical thermal with thermalGuardEnabled == false STILL revokes wakeHold/AC-scoped leases while preserving regular userHeld
            var sc1 = StayLidState(); sc1.battery = acBat; sc1.confirmedAC = true; sc1.lidClosed = true; sc1.thermalGuardEnabled = false
            _ = StayLidCore.reduce(&sc1, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sc1, event: .enableCompleted(ok: true), now: 101)
            let tOffFx = StayLidCore.reduce(&sc1, event: .thermalChanged(.critical, ruleAvailable: true), now: 110)
            let tOffDone = StayLidCore.reduce(&sc1, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 111)
            let critRevokesWithoutGuard = !sc1.wakeHoldActive && tOffFx.contains(.setSleepDisabled(false)) && !sc1.isOn && tOffDone.contains(.sleepNow)

            var sc2 = StayLidState(); sc2.battery = acBat; sc2.confirmedAC = true; sc2.lidClosed = true; sc2.thermalGuardEnabled = false
            _ = StayLidCore.reduce(&sc2, event: .requestEnable(safetyConsent: false, timerDuration: nil), now: 100)
            _ = StayLidCore.reduce(&sc2, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sc2, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 105)
            _ = StayLidCore.reduce(&sc2, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 106)
            let tMixedFx = StayLidCore.reduce(&sc2, event: .thermalChanged(.critical, ruleAvailable: true), now: 110)
            let critPreservesUserWithoutGuard = !sc2.wakeHoldActive && sc2.acScopedCliLeaseCount == 0 && sc2.cliLeaseCount == 0
                && sc2.userHeld && sc2.isOn && !sc2.isBusy
                && tMixedFx.contains(.dropAcScopedWakeLeases) && !tMixedFx.contains(.setSleepDisabled(false))

            // Case D: disableSkippedDueToAdmission carries acScopedCount and drops newly inherited scoped leases if confirmedAC == false
            var sd = StayLidState(); sd.battery = acBat; sd.confirmedAC = true; sd.lidClosed = true
            _ = StayLidCore.reduce(&sd, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sd, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sd, event: .powerConfirmationChanged(confirmedAC: false), now: 110)
            let skipFx = StayLidCore.reduce(&sd, event: .disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: true, acScopedCount: 1), now: 111)
            let skipDropsScopedOK = sd.cliLeaseCount == 0 && sd.acScopedCliLeaseCount == 0
                && skipFx.contains(.dropAcScopedWakeLeases) && skipFx.contains(.setSleepDisabled(false))

            check("S133 hardwareSampled unknown AC, concurrent low-battery+unplug safety priority, critical thermal w/ guard off & skipped-disable acScopedCount",
                  unknownViaThermalOK && concurrentSafetyWinsOK && critRevokesWithoutGuard && critPreservesUserWithoutGuard && skipDropsScopedOK)
        }

        // S134: Rejected AC-scoped CLI lease on missing rule while Off clears powerWatcherActive cleanly
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true
            let fx = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: false, acScopedCount: 1), now: 100)
            check("S134 rejected AC-scoped CLI lease on missing rule while Off does not leak powerWatcherActive",
                  !s.isOn && !s.isBusy && s.cliLeaseCount == 0 && s.acScopedCliLeaseCount == 0
                  && !s.powerWatcherActive && fx.contains(.dropCliLeases) && fx.contains(.notify(.missingRule)))
        }

        // S135: Flag off — unplug mid-hold revokes immediately
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            let hiBat = BatteryReading(onBattery: true, percent: 80)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.allowScheduledWakeOnBattery = false
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            let fx = StayLidCore.reduce(&s, event: .batteryChanged(hiBat, ruleAvailable: true, confirmedAC: false), now: 105)
            check("S135 flag off unplug mid-hold revokes",
                  !s.wakeHoldActive && !s.hasAcScopedWakeOwnership && fx.contains(.dropAcScopedWakeLeases) && fx.contains(.setSleepDisabled(false)))
        }

        // S136: Flag on, battery 60%, nominal thermal — admitted
        do {
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            var s = StayLidState(); s.battery = bat60; s.confirmedAC = false; s.allowScheduledWakeOnBattery = true
            let fx = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            check("S136 flag on battery 60% nominal thermal admits wake hold",
                  s.wakeHoldActive && s.isEnabling && s.powerWatcherActive && fx.contains(.setSleepDisabled(true)))
        }

        // S137: Flag on, AC to battery at 60% keeps the hold
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            let fx = StayLidCore.reduce(&s, event: .batteryChanged(bat60, ruleAvailable: true, confirmedAC: false), now: 105)
            check("S137 flag on AC to battery at 60% keeps wake hold",
                  s.isOn && !s.isBusy && s.wakeHoldActive && !s.confirmedAC && !fx.contains(.setSleepDisabled(false)) && !fx.contains(.dropAcScopedWakeLeases))
        }

        // S138: 21% to 20% across limit 0, limit 20 wake-only, and limit 20 with user hold
        do {
            let bat21 = BatteryReading(onBattery: true, percent: 21)
            let bat20 = BatteryReading(onBattery: true, percent: 20)
            // Limit 0: .wakeHold revoke, no pause
            var s0 = StayLidState(); s0.batteryThreshold = 0; s0.battery = bat21; s0.confirmedAC = false; s0.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&s0, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s0, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s0, event: .batteryChanged(bat20, ruleAvailable: true, confirmedAC: false), now: 105)
            let lim0ReasonOK: Bool = { if case .disabling(.wakeHold, _)? = s0.op { return true }; return false }()
            _ = StayLidCore.reduce(&s0, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 106)
            let lim0OK = lim0ReasonOK && !s0.isOn && !s0.isPaused && !s0.wakeHoldActive
            // Limit 20, wake only: .battery disable, ends Off, not paused
            var s20 = StayLidState(); s20.batteryThreshold = 20; s20.battery = bat21; s20.confirmedAC = false; s20.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&s20, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s20, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s20, event: .batteryChanged(bat20, ruleAvailable: true, confirmedAC: false), now: 105)
            let lim20ReasonOK: Bool = { if case .disabling(.battery, _)? = s20.op { return true }; return false }()
            _ = StayLidCore.reduce(&s20, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 106)
            let lim20OK = lim20ReasonOK && !s20.isOn && !s20.isPaused && !s20.wakeHoldActive
            // Limit 20 with user hold: battery pause, wake scope cleared
            var sUser = StayLidState(); sUser.batteryThreshold = 20; sUser.battery = bat21; sUser.confirmedAC = false; sUser.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&sUser, event: .requestEnable(safetyConsent: false, timerDuration: nil), now: 100)
            _ = StayLidCore.reduce(&sUser, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sUser, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 102)
            _ = StayLidCore.reduce(&sUser, event: .batteryChanged(bat20, ruleAvailable: true, confirmedAC: false), now: 105)
            _ = StayLidCore.reduce(&sUser, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 106)
            let userOK = !sUser.isOn && sUser.pausedForLowBattery && sUser.userHeld && !sUser.hasAcScopedWakeOwnership
            check("S138 21% to 20% floor across limit 0, limit 20 wake-only, and limit 20 with user hold",
                  lim0OK && lim20OK && userOK)
        }

        // S139: .serious on battery gives .disabling(.wakeHold); regular lease arriving before disableCompleted is re-enabled, not thermal-paused
        do {
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            var s = StayLidState(); s.battery = bat60; s.confirmedAC = false; s.allowScheduledWakeOnBattery = true; s.thermalGuardEnabled = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .thermalChanged(.serious, ruleAvailable: true), now: 105)
            let isWakeHoldDisabling: Bool = { if case .disabling(.wakeHold, _)? = s.op { return true }; return false }()
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 0), now: 106)
            let fx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 107)
            check("S139 .serious on battery uses .wakeHold and regular lease re-enables instead of thermal-pausing",
                  isWakeHoldDisabling && !s.isPaused && s.cliLeaseCount == 1 && s.isEnabling && fx.contains(.setSleepDisabled(true)))
        }

        // S140: AC hold at .serious, then unplug revokes immediately
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .thermalChanged(.serious, ruleAvailable: true), now: 102)
            let keptOnAC = s.isOn && s.wakeHoldActive && !s.isBusy
            let fx = StayLidCore.reduce(&s, event: .batteryChanged(bat60, ruleAvailable: true, confirmedAC: false), now: 105)
            let isWakeHoldDisabling: Bool = { if case .disabling(.wakeHold, _)? = s.op { return true }; return false }()
            check("S140 AC hold at .serious kept on AC, then unplug revokes with .wakeHold",
                  keptOnAC && !s.wakeHoldActive && isWakeHoldDisabling && fx.contains(.setSleepDisabled(false)))
        }

        // S141: Switch off mid-hold on battery revokes; switch off on AC changes nothing
        do {
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            let acBat = BatteryReading(onBattery: false, percent: 100)
            var sBat = StayLidState(); sBat.battery = bat60; sBat.confirmedAC = false; sBat.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&sBat, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sBat, event: .enableCompleted(ok: true), now: 101)
            let fxBat = StayLidCore.reduce(&sBat, event: .setAllowScheduledWakeOnBattery(false), now: 105)
            let batRevoked = !sBat.allowScheduledWakeOnBattery && !sBat.wakeHoldActive && fxBat.contains(.setSleepDisabled(false)) && fxBat.contains(.persistState)

            var sAC = StayLidState(); sAC.battery = acBat; sAC.confirmedAC = true; sAC.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&sAC, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sAC, event: .enableCompleted(ok: true), now: 101)
            let fxAC = StayLidCore.reduce(&sAC, event: .setAllowScheduledWakeOnBattery(false), now: 105)
            let acKept = !sAC.allowScheduledWakeOnBattery && sAC.wakeHoldActive && sAC.isOn && !sAC.isBusy && !fxAC.contains(.setSleepDisabled(false)) && fxAC.contains(.persistState)
            check("S141 switch off mid-hold revokes on battery and changes nothing on AC", batRevoked && acKept)
        }

        // S142: AC Only limit declines admission on battery; setBatteryThreshold(100) mid-hold on battery ends it
        do {
            let bat80 = BatteryReading(onBattery: true, percent: 80)
            var sAdmit = StayLidState(); sAdmit.batteryThreshold = StayLidState.acOnlyThreshold; sAdmit.battery = bat80; sAdmit.confirmedAC = false; sAdmit.allowScheduledWakeOnBattery = true
            let fxAdmit = StayLidCore.reduce(&sAdmit, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            let admitDeclined = !sAdmit.wakeHoldActive && !sAdmit.isBusy && !fxAdmit.contains(.setSleepDisabled(true))

            var sMid = StayLidState(); sMid.batteryThreshold = 20; sMid.battery = bat80; sMid.confirmedAC = false; sMid.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&sMid, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sMid, event: .enableCompleted(ok: true), now: 101)
            let fxMid = StayLidCore.reduce(&sMid, event: .setBatteryThreshold(100), now: 105)
            _ = StayLidCore.reduce(&sMid, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 106)
            let midEnded = !sMid.wakeHoldActive && !sMid.isOn && !sMid.isPaused && fxMid.contains(.setSleepDisabled(false))
            check("S142 AC Only declines battery wake admission and setBatteryThreshold(100) ends battery wake hold", admitDeclined && midEnded)
        }

        // S143: Unknown power (confirmedAC == false, battery.onBattery == false) and nil battery both fail closed with flag on
        do {
            let upsLike = BatteryReading(onBattery: false, percent: 100)
            var sUnk = StayLidState(); sUnk.batteryThreshold = 0; sUnk.battery = upsLike; sUnk.confirmedAC = false; sUnk.allowScheduledWakeOnBattery = true
            let fxUnk = StayLidCore.reduce(&sUnk, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            var sNil = StayLidState(); sNil.batteryThreshold = 0; sNil.battery = nil; sNil.confirmedAC = false; sNil.allowScheduledWakeOnBattery = true
            let fxNil = StayLidCore.reduce(&sNil, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            check("S143 unknown power and nil battery fail closed even with battery wake flag on",
                  !sUnk.wakeHoldActive && !fxUnk.contains(.setSleepDisabled(true))
                  && !sNil.wakeHoldActive && !fxNil.contains(.setSleepDisabled(true))
                  && StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, battery: upsLike) == .unknownPowerSource
                  && StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, battery: nil) == .batteryUnavailable)
        }

        // S144: Revoke during enable on battery, then enableCompleted(ok) disables at once
        do {
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            let bat20 = BatteryReading(onBattery: true, percent: 20)
            var s = StayLidState(); s.batteryThreshold = 0; s.battery = bat60; s.confirmedAC = false; s.allowScheduledWakeOnBattery = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .batteryChanged(bat20, ruleAvailable: true, confirmedAC: false), now: 101)
            let revokedMidEnable = !s.wakeHoldActive && s.isEnabling && s.unownedEnableReason == .wakeHold
            let fx = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 102)
            let disablingNow: Bool = { if case .disabling(.wakeHold, _)? = s.op { return true }; return false }()
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 103)
            check("S144 revoke during enable on battery disables at once on enableCompleted(ok)",
                  revokedMidEnable && disablingNow && fx.contains(.setSleepDisabled(false)) && !s.isOn && !s.isBusy)
        }

        // S145: Uninstall clears allowScheduledWakeOnBattery and resets user fallback criteria to 20 / true
        do {
            var s = StayLidState()
            s.allowScheduledWakeOnBattery = true
            s.scheduledWakeMinBattery = 50
            s.scheduledWakeStopOnSeriousThermal = false
            _ = StayLidCore.reduce(&s, event: .uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), now: 100)
            check("S145 uninstall clears allowScheduledWakeOnBattery and resets fallback criteria",
                  s.uninstalled && !s.allowScheduledWakeOnBattery
                  && s.scheduledWakeMinBattery == 20 && s.scheduledWakeStopOnSeriousThermal)
        }

        // S146: Exhaustive battery-floor verdict table across {10,20,30,50} x {0,10,20,30,50,100} x 0...100 x 4 power shapes
        do {
            var tableOK = true
            for minBat in [10, 20, 30, 50] {
                for th in [0, 10, 20, 30, 50, 100] {
                    for pct in 0...100 {
                        let bOn = BatteryReading(onBattery: true, percent: pct)
                        let bOff = BatteryReading(onBattery: false, percent: pct)
                        let expectedBat: StayLidState.WakePowerVerdict = (th == 100) ? .acOnlyLimit : (pct > max(th, minBat) ? .battery : .lowBattery)
                        if StayLidState.wakePowerVerdict(confirmedAC: true, allowOnBattery: true, batteryThreshold: th, minWakeBattery: minBat, battery: bOff) != .ac
                            || StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: th, minWakeBattery: minBat, battery: bOn) != expectedBat
                            || StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: th, minWakeBattery: minBat, battery: nil) != .batteryUnavailable
                            || StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: th, minWakeBattery: minBat, battery: bOff) != .unknownPowerSource {
                            tableOK = false; break
                        }
                    }
                    if !tableOK { break }
                }
                if !tableOK { break }
            }
            check("S146 exhaustive wakePowerVerdict floor table (9,696 combinations)", tableOK)
        }

        // S147: Expiry with scoped lease on AC, then unplug with battery wakes off revokes immediately
        do {
            let acBat = BatteryReading(onBattery: false, percent: 100)
            let bat80 = BatteryReading(onBattery: true, percent: 80)
            var s = StayLidState(); s.battery = acBat; s.confirmedAC = true; s.lidClosed = true; s.allowScheduledWakeOnBattery = false
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 110)
            _ = StayLidCore.reduce(&s, event: .wakeHoldEnded, now: 200)
            let stillOnAfterExpiry = s.isOn && !s.wakeHoldActive && s.acScopedCliLeaseCount == 1
            let unplugFx = StayLidCore.reduce(&s, event: .batteryChanged(bat80, ruleAvailable: true, confirmedAC: false), now: 210)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 211)
            check("S147 handed-off scoped lease revokes on unplug in AC-only mode",
                  stillOnAfterExpiry && unplugFx.contains(.dropAcScopedWakeLeases) && unplugFx.contains(.setSleepDisabled(false))
                  && !s.isOn && disFx.contains(.sleepNow))
        }

        // S148: Handed-off scoped lease on battery respects custom 10% and 50% floors
        do {
            var s10 = StayLidState(); s10.batteryThreshold = 0; s10.allowScheduledWakeOnBattery = true; s10.scheduledWakeMinBattery = 10
            s10.battery = BatteryReading(onBattery: true, percent: 11); s10.confirmedAC = false; s10.lidClosed = true
            _ = StayLidCore.reduce(&s10, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s10, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s10, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 110)
            _ = StayLidCore.reduce(&s10, event: .wakeHoldEnded, now: 200)
            let kept11 = s10.isOn && !s10.wakeHoldActive && s10.acScopedCliLeaseCount == 1
            let rev10Fx = StayLidCore.reduce(&s10, event: .batteryChanged(BatteryReading(onBattery: true, percent: 10), ruleAvailable: true, confirmedAC: false), now: 210)
            _ = StayLidCore.reduce(&s10, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 211)
            let rev10OK = kept11 && rev10Fx.contains(.dropAcScopedWakeLeases) && !s10.isOn

            var s50 = StayLidState(); s50.batteryThreshold = 0; s50.allowScheduledWakeOnBattery = true; s50.scheduledWakeMinBattery = 50
            s50.battery = BatteryReading(onBattery: true, percent: 51); s50.confirmedAC = false; s50.lidClosed = true
            _ = StayLidCore.reduce(&s50, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s50, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s50, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 110)
            _ = StayLidCore.reduce(&s50, event: .wakeHoldEnded, now: 200)
            let kept51 = s50.isOn && !s50.wakeHoldActive && s50.acScopedCliLeaseCount == 1
            let rev50Fx = StayLidCore.reduce(&s50, event: .batteryChanged(BatteryReading(onBattery: true, percent: 50), ruleAvailable: true, confirmedAC: false), now: 210)
            _ = StayLidCore.reduce(&s50, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 211)
            let rev50OK = kept51 && rev50Fx.contains(.dropAcScopedWakeLeases) && !s50.isOn
            check("S148 handed-off scoped lease enforces custom 10% and 50% battery floors", rev10OK && rev50OK)
        }

        // S149: Raising scheduledWakeMinBattery to 50% at 40% mid-hold revokes; invalid values (15, 0, 100) are ignored with no effects
        do {
            var s = StayLidState(); s.batteryThreshold = 0; s.allowScheduledWakeOnBattery = true; s.scheduledWakeMinBattery = 20
            s.battery = BatteryReading(onBattery: true, percent: 40); s.confirmedAC = false
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            let bad15 = StayLidCore.reduce(&s, event: .setScheduledWakeMinBattery(15), now: 102)
            let bad0 = StayLidCore.reduce(&s, event: .setScheduledWakeMinBattery(0), now: 103)
            let bad100 = StayLidCore.reduce(&s, event: .setScheduledWakeMinBattery(100), now: 104)
            let ignoredOK = bad15.isEmpty && bad0.isEmpty && bad100.isEmpty && s.scheduledWakeMinBattery == 20 && s.wakeHoldActive
            let raiseFx = StayLidCore.reduce(&s, event: .setScheduledWakeMinBattery(50), now: 105)
            check("S149 setScheduledWakeMinBattery(50) at 40% revokes mid-hold and rejects invalid values",
                  ignoredOK && s.scheduledWakeMinBattery == 50 && !s.wakeHoldActive
                  && raiseFx.contains(.persistState) && raiseFx.contains(.setSleepDisabled(false)))
        }

        // S150: Critical-only thermal option keeps battery hold & handed-off lease at .serious and cuts at .critical
        do {
            var s = StayLidState(); s.batteryThreshold = 0; s.allowScheduledWakeOnBattery = true
            s.scheduledWakeStopOnSeriousThermal = false; s.thermalGuardEnabled = false
            s.battery = BatteryReading(onBattery: true, percent: 60); s.confirmedAC = false
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 105)
            let serFx = StayLidCore.reduce(&s, event: .thermalChanged(.serious, ruleAvailable: true), now: 110)
            let keptHold = s.isOn && !s.isBusy && s.wakeHoldActive && s.acScopedCliLeaseCount == 1 && !serFx.contains(.setSleepDisabled(false))
            _ = StayLidCore.reduce(&s, event: .wakeHoldEnded, now: 120)
            let keptLease = s.isOn && !s.isBusy && !s.wakeHoldActive && s.acScopedCliLeaseCount == 1
            let critFx = StayLidCore.reduce(&s, event: .thermalChanged(.critical, ruleAvailable: true), now: 130)
            let critIsThermal: Bool = { if case .disabling(.thermal, _)? = s.op { return true }; return false }()
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 131)
            check("S150 Critical-only thermal option keeps battery hold/lease at .serious and cuts at .critical",
                  keptHold && keptLease && critIsThermal && critFx.contains(.dropAcScopedWakeLeases) && !s.isOn)
        }

        // S151: Critical-only thermal option still declines fresh wake admission at .serious
        do {
            var s = StayLidState(); s.batteryThreshold = 0; s.allowScheduledWakeOnBattery = true
            s.scheduledWakeStopOnSeriousThermal = false; s.thermal = .serious
            s.battery = BatteryReading(onBattery: true, percent: 80); s.confirmedAC = false
            let fx = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            check("S151 Critical-only thermal option still declines fresh admission at .serious",
                  !s.wakeHoldActive && !s.isBusy && !fx.contains(.setSleepDisabled(true)))
        }

        // S152: Handed-off scoped lease finishing cleanly after wakeHoldEnded creates scoped linger and sleeps on lid closed
        do {
            var s = StayLidState(); s.batteryThreshold = 0; s.allowScheduledWakeOnBattery = true
            s.battery = BatteryReading(onBattery: true, percent: 70); s.confirmedAC = false; s.lidClosed = true
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 110)
            _ = StayLidCore.reduce(&s, event: .wakeHoldEnded, now: 200)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 250)
            let lingerCreated = s.isOn && s.isCliLingering && s.cliLingerAcScoped && s.cliLeaseCount == 0
            let tickFx = StayLidCore.reduce(&s, event: .cliLingerTick, now: 311)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 312)
            check("S152 handed-off scoped lease clean finish creates scoped linger and sleeps when lid closed",
                  lingerCreated && tickFx.contains(.setSleepDisabled(false)) && !s.isOn && !s.isCliLingering && disFx.contains(.sleepNow))
        }

        // S153: Tightening thermal cutoff to Hot (stopOnSerious=true) mid-hold at .serious revokes on battery, no-op on AC
        do {
            var sBat = StayLidState(); sBat.batteryThreshold = 0; sBat.allowScheduledWakeOnBattery = true
            sBat.scheduledWakeStopOnSeriousThermal = false; sBat.thermalGuardEnabled = false
            sBat.battery = BatteryReading(onBattery: true, percent: 70); sBat.confirmedAC = false
            _ = StayLidCore.reduce(&sBat, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sBat, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sBat, event: .thermalChanged(.serious, ruleAvailable: true), now: 105)
            let revFx = StayLidCore.reduce(&sBat, event: .setScheduledWakeStopOnSeriousThermal(true), now: 110)
            let isWakeHoldDis: Bool = { if case .disabling(.wakeHold, _)? = sBat.op { return true }; return false }()

            var sAC = StayLidState(); sAC.batteryThreshold = 0; sAC.allowScheduledWakeOnBattery = true
            sAC.scheduledWakeStopOnSeriousThermal = false; sAC.thermalGuardEnabled = false
            sAC.battery = BatteryReading(onBattery: false, percent: 100); sAC.confirmedAC = true
            _ = StayLidCore.reduce(&sAC, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
            _ = StayLidCore.reduce(&sAC, event: .enableCompleted(ok: true), now: 101)
            _ = StayLidCore.reduce(&sAC, event: .thermalChanged(.serious, ruleAvailable: true), now: 105)
            let acFx = StayLidCore.reduce(&sAC, event: .setScheduledWakeStopOnSeriousThermal(true), now: 110)
            check("S153 switching thermal cutoff to Hot mid-hold at .serious revokes on battery and keeps AC",
                  sBat.scheduledWakeStopOnSeriousThermal && !sBat.wakeHoldActive && isWakeHoldDis && revFx.contains(.setSleepDisabled(false))
                  && sAC.scheduledWakeStopOnSeriousThermal && sAC.wakeHoldActive && sAC.isOn && !acFx.contains(.setSleepDisabled(false)))
        }
    }
}

// MARKED EDIT 2026-12-11: owner decision 2026-12-11: no forced time limit / user fallback criteria (10/20/30/50% user floor; identical at default 20%)
@inline(__always) func oracleBatteryWakeOK(_ s: StayLidState) -> Bool {
    guard s.allowScheduledWakeOnBattery, let b = s.battery, b.onBattery, s.batteryThreshold != 100 else { return false }
    return b.percent > max(s.batteryThreshold, s.scheduledWakeMinBattery)
}

// MARK: - Zero-Allocation Effect Bitmask & 51 Step Invariants (I1–I51)

struct EffectMask: StayLidEffectSink {
    var bits: UInt32 = 0
    var restoreFalseBeforeSleepNow = false
    static let setSleepOn: UInt32       = 1 << 0
    static let setSleepOff: UInt32      = 1 << 1
    static let sleepNow: UInt32         = 1 << 2
    static let dimBacklight: UInt32     = 1 << 3
    static let restoreWakeTrue: UInt32  = 1 << 4
    static let restoreWakeFalse: UInt32 = 1 << 5
    static let acquireAssertion: UInt32 = 1 << 6
    static let releaseAssertion: UInt32 = 1 << 7
    static let lockScreen: UInt32       = 1 << 8
    static let dropCliLeases: UInt32            = 1 << 9
    static let unplugNotify: UInt32             = 1 << 10
    static let acquireDisplayAssertion: UInt32  = 1 << 11
    static let releaseDisplayAssertion: UInt32  = 1 << 12
    static let dropAcScopedWakeLeases: UInt32   = 1 << 13

    @inline(__always) mutating func emit(_ e: StayLidEffect) {
        switch e {
        case .setSleepDisabled(true): bits |= Self.setSleepOn
        case .setSleepDisabled(false): bits |= Self.setSleepOff
        case .sleepNow:
            if (bits & Self.restoreWakeFalse) != 0 { restoreFalseBeforeSleepNow = true }
            bits |= Self.sleepNow
        case .dimBacklight: bits |= Self.dimBacklight
        case .restoreBacklight(true): bits |= Self.restoreWakeTrue
        case .restoreBacklight(false): bits |= Self.restoreWakeFalse
        case .acquireIdleAssertion: bits |= Self.acquireAssertion
        case .releaseIdleAssertion: bits |= Self.releaseAssertion
        case .acquireDisplayAssertion: bits |= Self.acquireDisplayAssertion
        case .releaseDisplayAssertion: bits |= Self.releaseDisplayAssertion
        case .lockScreen: bits |= Self.lockScreen
        case .dropCliLeases: bits |= Self.dropCliLeases
        case .dropAcScopedWakeLeases: bits |= Self.dropAcScopedWakeLeases
        case .notify(.unplugReminder): bits |= Self.unplugNotify
        default: break
        }
    }
    @inline(__always) func has(_ m: UInt32) -> Bool { (bits & m) != 0 }
}

struct NullSink: StayLidEffectSink {
    @inline(__always) mutating func emit(_ e: StayLidEffect) {}
}

@inline(__always)
func checkEventAndEffectInvariants(before: StayLidState, event: StayLidEvent, after: StayLidState, fx: EffectMask, now: TimeInterval, lingerNow: TimeInterval) -> UInt8 {
    let b = before
    let a = after
    if fx.bits != 0 {
        if a.lidClosed == true && fx.has(EffectMask.restoreWakeTrue) { return 1 }
        if fx.has(EffectMask.sleepNow) {
            if b.backlightDimmed && a.lidClosed == true && !fx.restoreFalseBeforeSleepNow { return 2 }
            if a.clamshellCausesSleep == false { return 4 }
            if case .disabling(let r, _)? = b.op, (r == .user || r == .lidOpened) { return 62 }
            if case .requestDisable = event { return 62 }
        }
        if fx.has(EffectMask.dimBacklight) {
            if let due = b.pendingDimAt, now < due {
                switch event { case .lidDebounceFired, .lidTick: return 3; default: break }
            }
            if a.clamshellCausesSleep == false && !a.manualDimActive { return 4 }
            if b.backlightDimmed { return 15 }
        }
        if fx.has(EffectMask.setSleepOn) {
            switch event {
            case .requestEnable, .setTimer: break
            default:
                if b.timerExpired(at: now) && (a.userHeld || a.deadline != nil || (a.cliLeaseCount == 0 && a.scheduleHeldWindowID == nil && !a.wakeHoldActive)) { return 6 }
                if a.thermalGuardEnabled {
                    if a.thermal == .critical { return 24 }
                    if a.thermal == .serious {
                        if b.pausedForThermal { return 23 }
                        if case .disabling(.thermal, _)? = b.op { return 23 }
                    }
                }
                if b.cliLingerDeadline != nil && b.cliLingerDeadline! <= lingerNow && !a.userHeld && a.cliLeaseCount == 0 && a.scheduleHeldWindowID == nil && !a.wakeHoldActive { return 60 }
            }
        }
        if fx.has(EffectMask.lockScreen) {
            if case .lidChanged(true, _, true) = event, b.lockOnLidClose, b.isOn, !b.terminating {} else { return 31 }
        }
        if fx.has(EffectMask.unplugNotify) {
            var ok = false
            if case .batteryChanged(let br?, _, _) = event, br.onBattery { ok = true }
            else if case .wake(_, let br?, _, _, _, _, _) = event, br.onBattery { ok = true }
            if !(ok && b.unplugReminderEnabled && b.isOn && !b.isAcOnly && b.battery?.onBattery == false && !a.isBusy && a.isOn) { return 32 }
        }
        if (fx.has(EffectMask.setSleepOn) && fx.has(EffectMask.setSleepOff))
            || (fx.has(EffectMask.acquireAssertion) && fx.has(EffectMask.releaseAssertion))
            || (fx.has(EffectMask.acquireDisplayAssertion) && fx.has(EffectMask.releaseDisplayAssertion))
            || (fx.has(EffectMask.dimBacklight) && (fx.has(EffectMask.restoreWakeTrue) || fx.has(EffectMask.restoreWakeFalse))) { return 52 }
        if b.terminating && a.terminating {
            if fx.has(EffectMask.setSleepOn) || fx.has(EffectMask.acquireAssertion) || fx.has(EffectMask.acquireDisplayAssertion)
                || fx.has(EffectMask.dimBacklight) || fx.has(EffectMask.sleepNow) || fx.has(EffectMask.lockScreen) { return 58 }
        }
        if b.uninstalled && (fx.has(EffectMask.setSleepOn) || fx.has(EffectMask.dimBacklight) || fx.has(EffectMask.sleepNow)) { return 17 }
    }
    switch event {
    case .exitCleanup(let interactive, let beforeSleep):
        if !b.uninstalled {
            if interactive {
                if a.shouldRestoreOnLaunch || a.pauseReason != nil || a.deadline != nil { return 5 }
            } else if !b.terminating {
                if beforeSleep == true && b.userHeld && !b.autoOffOnLidOpen && !b.pendingAutoOffOnEnable,
                   case .enabling? = b.op, !b.isOn,
                   let pdl = b.pendingTimerDeadlineOnEnable, a.deadline != pdl { return 19 }
                if case .disabling(let reason, _)? = b.op, (reason == .user || reason == .timer),
                   (a.shouldRestoreOnLaunch || a.pauseReason != nil) { return 20 }
            }
        }
    case .batteryChanged(let reading, _, _):
        if b.pausedForLowBattery && !b.isOn && b.batteryThreshold > 0 && fx.has(EffectMask.setSleepOn) {
            if let br = reading {
                if br.onBattery && (b.isAcOnly || br.percent < b.batteryResumePercent) { return 7 }
            } else { return 8 }
        }
    case .uninstallCommit(let confirmed, let removed):
        if !b.uninstalled {
            if !(confirmed && removed) {
                if a.uninstalled { return 11 }
            } else {
                if a.wakeHoldActive || a.acScopedCliLeaseCount > 0 || a.cliLingerAcScoped
                    || a.ownerlessDisableFailedReason != nil || a.cliLeaseCount > 0
                    || a.userHeld || a.scheduleHeldWindowID != nil || a.isOn || a.isBusy { return 78 }
                if a.allowScheduledWakeOnBattery || a.scheduledWakeMinBattery != StayLidState.defaultScheduledWakeMinBattery || !a.scheduledWakeStopOnSeriousThermal { return 84 }
            }
        }
    case .enableCompleted(let ok, let rollbackConfirmed):
        if !b.terminating && !b.uninstalled {
            if ok {
                if case .enabling(_, _, _, 0, _, _, _)? = b.op,
                   b.pauseReason != nil, b.pendingTimerDurationOnEnable == nil, b.pendingTimerDeadlineOnEnable == nil,
                   let prevDl = b.deadline, prevDl > now, a.deadline != prevDl { return 18 }
            } else if b.isEnabling {
                if rollbackConfirmed {
                    if a.wakeHoldActive || a.acScopedCliLeaseCount > 0 || a.cliLingerDeadline != nil
                        || a.cliLingerAcScoped || a.ownerlessDisableFailedReason != nil { return 68 }
                } else {
                    if !a.isOn || !a.isRecoveringOwnerlessDisable || a.userHeld
                        || a.wakeHoldActive || a.cliLeaseCount > 0 || a.acScopedCliLeaseCount > 0
                        || a.cliLingerDeadline != nil || a.scheduleHeldWindowID != nil || a.shouldRestoreOnLaunch { return 69 }
                }
            }
        }
    case .requestEnable(_, let d?, nil, _, _, _):
        if d <= 0 && !b.isBusy && fx.has(EffectMask.setSleepOn) { return 21 }
    case .backlightDimResult(true):
        if b.terminating && !b.uninstalled && !(fx.has(EffectMask.restoreWakeTrue) || fx.has(EffectMask.restoreWakeFalse)) { return 22 }
    case .wake(let wakeOn, let wakeBat, _, _, _, let widOpt, _):
        if !a.uninstalled && b.isPaused && !b.isBusy && !b.terminating
            && !b.userHeld && b.cliLeaseCount == 0 && !b.shouldRestoreOnLaunch && b.schedule.isValid {
            let effWid = widOpt ?? b.currentScheduleWindowID
            let acBlocked = b.schedule.acOnly && (wakeBat?.onBattery != false)
            if wakeOn != true && (effWid == nil || acBlocked) && fx.has(EffectMask.setSleepOn) { return 43 }
        }
    case .displayAssertionResult(true):
        if !a.shouldHoldDisplayAssertion && !fx.has(EffectMask.releaseDisplayAssertion) { return 51 }
    case .requestDisable:
        if !b.terminating && !b.uninstalled {
            if a.cliLingerDeadline != nil { return 62 }
            if a.wakeHoldActive || a.acScopedCliLeaseCount > 0 || a.cliLingerAcScoped || fx.has(EffectMask.sleepNow) { return 74 }
        }
    case .disableCompleted(false, false):
        if !b.terminating && !b.uninstalled {
            if !b.userHeld && a.userHeld { return 63 }
            if case .disabling? = b.op, b.ownerlessDisableFailedReason != nil, a.ownerlessDisableFailedReason != nil {
                if a.disableRetryAttempt != min(StayLidState.maxOwnerlessDisableRetries, b.disableRetryAttempt + 1) { return 79 }
            }
        }
    case .wakeHoldStarted(let rule, let wd):
        let gatesOK = !b.terminating && !b.uninstalled && !b.isPaused && !b.isBusy && b.pendingRestore == nil && !b.wakeHoldActive
            // MARKED EDIT 2026-12-10: battery-allowed scheduled wake (owner decision); identical when allowScheduledWakeOnBattery == false
            && (b.confirmedAC || oracleBatteryWakeOK(b)) && wd && rule
            && (b.thermal == .nominal || b.thermal == .fair)
            && (b.batteryThreshold == 0 || b.battery != nil)
            && !b.needsLowBatteryConsent()
        if !gatesOK && (fx.has(EffectMask.setSleepOn) || (!b.wakeHoldActive && a.wakeHoldActive)) { return 66 }
    case .setAllowScheduledWakeOnBattery(let on):
        if fx.has(EffectMask.setSleepOn) || (!b.wakeHoldActive && a.wakeHoldActive) || a.cliLeaseCount > b.cliLeaseCount { return 81 }
        if !b.terminating && !b.uninstalled {
            if a.allowScheduledWakeOnBattery != on { return 82 }
        } else if a.allowScheduledWakeOnBattery != b.allowScheduledWakeOnBattery { return 82 }
        if b.confirmedAC && b.hasAcScopedWakeOwnership && !a.hasAcScopedWakeOwnership { return 83 }
    case .setScheduledWakeMinBattery(let pct):
        if fx.has(EffectMask.setSleepOn) || (!b.wakeHoldActive && a.wakeHoldActive) || a.cliLeaseCount > b.cliLeaseCount { return 81 }
        if !b.terminating && !b.uninstalled && StayLidState.scheduledWakeMinBatteryChoices.contains(pct) {
            if a.scheduledWakeMinBattery != pct { return 82 }
        } else if a.scheduledWakeMinBattery != b.scheduledWakeMinBattery { return 82 }
        if b.confirmedAC && b.hasAcScopedWakeOwnership && !a.hasAcScopedWakeOwnership { return 83 }
    case .setScheduledWakeStopOnSeriousThermal(let on):
        if fx.has(EffectMask.setSleepOn) || (!b.wakeHoldActive && a.wakeHoldActive) || a.cliLeaseCount > b.cliLeaseCount { return 81 }
        if !b.terminating && !b.uninstalled {
            if a.scheduledWakeStopOnSeriousThermal != on { return 82 }
        } else if a.scheduledWakeStopOnSeriousThermal != b.scheduledWakeStopOnSeriousThermal { return 82 }
        if b.confirmedAC && b.hasAcScopedWakeOwnership && !a.hasAcScopedWakeOwnership { return 83 }
    default: break
    }
    // Frame conditions: only the matching setter or uninstallCommit may alter each battery-wake setting
    switch event {
    case .setAllowScheduledWakeOnBattery, .uninstallCommit: break
    default: if a.allowScheduledWakeOnBattery != b.allowScheduledWakeOnBattery { return 82 }
    }
    switch event {
    case .setScheduledWakeMinBattery, .uninstallCommit: break
    default: if a.scheduledWakeMinBattery != b.scheduledWakeMinBattery { return 82 }
    }
    switch event {
    case .setScheduledWakeStopOnSeriousThermal, .uninstallCommit: break
    default: if a.scheduledWakeStopOnSeriousThermal != b.scheduledWakeStopOnSeriousThermal { return 82 }
    }
    switch event {
    case .thermalChanged, .batteryChanged, .powerConfirmationChanged, .hardwareSampled, .setBatteryThreshold, .setAllowScheduledWakeOnBattery, .setScheduledWakeMinBattery, .setScheduledWakeStopOnSeriousThermal:
        if a.thermal != .critical {
            let wasThermalDisabling: Bool = { if case .disabling(.thermal, _)? = b.op { return true }; return false }()
            let isThermalDisabling: Bool = { if case .disabling(.thermal, _)? = a.op { return true }; return false }()
            if (!wasThermalDisabling && isThermalDisabling) || (b.unownedEnableReason != .thermal && a.unownedEnableReason == .thermal) { return 85 }
        }
    default: break
    }
    if b.acScopedCliLeaseCount > 0 && a.acScopedCliLeaseCount < b.acScopedCliLeaseCount {
        switch event {
        case .cliLeaseChanged, .disableSkippedDueToAdmission: break
        default:
            if !fx.has(EffectMask.dropAcScopedWakeLeases) && !fx.has(EffectMask.dropCliLeases) { return 75 }
        }
    }
    if b.cliLingerDeadline != nil, case .disabling(let r, _)? = a.op, (r == .battery || r == .thermal), a.cliLingerDeadline != nil { return 61 }
    if b.cliLingerDeadline == nil, let deadline = a.cliLingerDeadline,
       deadline > lingerNow + StayLidState.maxCliLingerSeconds + 1e-6 { return 79 }
    return 0
}

@inline(__always)
func checkAfterStateInvariants(_ a: StayLidState, beforeUninstalled: Bool) -> UInt8 {
    if beforeUninstalled {
        if a.isOn || a.isBusy || a.lidWatcherActive || a.powerWatcherActive || a.idleAssertionHeld { return 17 }
    }
    if !(a.batteryThreshold == StayLidState.acOnlyThreshold || (a.batteryThreshold >= 0 && a.batteryThreshold <= 80)) { return 16 }
    if a.timerTotalDuration < 0 || (a.deadline == nil && a.timerTotalDuration != 0) { return 54 }
    if a.dimFailures < 0 || a.dimFailures > StayLidState.maxDimFailures { return 56 }
    if let ls = a.lastSession, ls.durationSeconds < 0 { return 57 }
    if a.acScopedCliLeaseCount < 0 || a.acScopedCliLeaseCount > a.cliLeaseCount { return 65 }
    if a.lidClosedSeenWhileArmed && !a.autoOffOnLidOpen && !a.pendingAutoOffOnEnable { return 45 }

    // Uninstalled branch (rare)
    if a.uninstalled {
        if !a.isOn && a.idleAssertionHeld { return 9 }
        if a.isOn && a.pauseReason != nil { return 14 }
        if a.cliLeaseCount > 0 || a.acScopedCliLeaseCount > 0 || a.wakeHoldActive || a.cliLingerDeadline != nil || a.lidClosedSeenDuringLinger || a.cliLingerAcScoped || a.ownerlessDisableFailedReason != nil || a.disableRetryAt != nil || a.disableRetryAttempt != 0 || a.manualDimActive || a.autoOffOnLidOpen || a.schedule.enabled || a.keepDisplayAwakeWhileOpen || a.displayAssertionHeld || a.lastSession != nil || a.unownedEnableReason != nil || a.pendingAutoOffOnEnable || a.pendingManualDimOnEnable || a.pendingTimerDurationOnEnable != nil || a.pendingTimerDeadlineOnEnable != nil { return 30 }
        if a.terminating && (a.isOn || a.isBusy || a.idleAssertionHeld || a.displayAssertionHeld || a.powerWatcherActive || a.lidWatcherActive || a.pendingDimAt != nil || a.pendingRestore != nil || a.timerRetryAt != nil || a.scheduleHeldWindowID != nil || a.dimFailures > 0 || a.sessionStartedAt != nil) { return 53 }
        if a.timerRetryAt != nil && (!a.isOn || a.deadline == nil || a.terminating) { return 47 }
        if a.pendingRestore != nil && (a.isOn || a.isBusy || a.terminating) { return 48 }
        if a.pendingDimAt != nil && !a.canDimNow { return 49 }
        if a.sessionStartedAt != nil && (!a.isOn || a.terminating) { return 50 }
        if !a.terminating && a.dimFailures != 0 && !a.isOn { return 56 }
        return 0
    }

    // Terminating branch (rare)
    if a.terminating {
        if a.isOn || a.isBusy || a.idleAssertionHeld || a.displayAssertionHeld || a.powerWatcherActive || a.lidWatcherActive || a.pendingDimAt != nil || a.pendingRestore != nil || a.timerRetryAt != nil || a.cliLingerDeadline != nil || a.lidClosedSeenDuringLinger || a.cliLingerAcScoped || a.wakeHoldActive || a.acScopedCliLeaseCount > 0 || a.ownerlessDisableFailedReason != nil || a.disableRetryAt != nil || a.disableRetryAttempt != 0 { return 53 }
        if a.cliLeaseCount != 0 { return 41 }
        if a.scheduleHeldWindowID != nil { return 55 }
        if a.dimFailures > 0 { return 56 }
        if a.sessionStartedAt != nil || (a.autoOffOnLidOpen && !a.userHeld) { return 50 }
        if a.manualDimActive { return 29 }
        if a.pendingManualDimOnEnable || a.pendingAutoOffOnEnable { return 34 }
        if a.unownedEnableReason != nil { return 35 }
        if a.autoOffOnLidOpen && a.shouldRestoreOnLaunch { return 36 }
        if a.lidClosedSeenWhileArmed && !a.autoOffOnLidOpen { return 45 }
        if a.pendingTimerDurationOnEnable != nil || a.pendingTimerDeadlineOnEnable != nil { return 46 }
        return 0
    }

    // Hot running branch (!uninstalled && !terminating)
    if a.isOn {
        if a.pauseReason != nil { return 14 }
        let isTransientDisabling: Bool = { if case .disabling(let r, _)? = a.op { return r == .cli || r == .lidOpened || r == .schedule || r == .wakeHold }; return false }()
        let mayRestore = a.userHeld && !a.autoOffOnLidOpen && !isTransientDisabling
        if !(a.powerWatcherActive && a.lidWatcherActive && (!a.shouldRestoreOnLaunch || mayRestore)) { return 25 }
        if a.thermalGuardEnabled && a.thermal != .critical && !a.thermalArmed { return 26 }
        if a.batteryThreshold > 0 && a.battery.map({ !$0.onBattery }) == true && !a.batteryArmed { return 27 }
        if !a.isBusy && !a.wantsAwake && !a.isRecoveringOwnerlessDisable { return 39 }
        if a.manualDimActive && a.lidClosed == true { return 29 }
        if a.pendingRestore != nil { return 48 }
        if a.timerRetryAt != nil && a.deadline == nil { return 47 }
    } else {
        if a.idleAssertionHeld { return 9 }
        if a.manualDimActive { return 29 }
        if a.dimFailures > 0 { return 56 }
        if a.sessionStartedAt != nil { return 50 }
        if a.timerRetryAt != nil { return 47 }
        if a.cliLingerDeadline != nil { return 59 }
        if a.ownerlessDisableFailedReason != nil { return 63 }
        if !a.isBusy {
            if a.pauseReason == nil {
                if !a.shouldRestoreOnLaunch && a.deadline != nil { return 28 }
                if a.pendingRestore == nil {
                    if a.cliLeaseCount > 0 { return 33 }
                    if a.wantsAwake { return 44 }
                }
            } else {
                if !a.wantsAwake && !a.shouldRestoreOnLaunch { return 40 }
                if !a.userHeld && a.cliLeaseCount == 0 && a.scheduleHeldWindowID == nil && !a.shouldRestoreOnLaunch { return 61 }
                if a.hasAcScopedWakeOwnership { return 77 }
            }
        } else if a.pendingRestore != nil { return 48 }
        if a.wakeHoldActive && !a.isEnabling { return 64 }
    }
    if a.backlightDimmed && !a.lidWatcherActive { return 13 }
    if !a.isEnabling {
        if a.pendingManualDimOnEnable || a.pendingAutoOffOnEnable { return 34 }
        if a.unownedEnableReason != nil { return 35 }
        if a.pendingTimerDurationOnEnable != nil || a.pendingTimerDeadlineOnEnable != nil { return 46 }
    } else if case .enabling(_, _, _, _, _, _, true)? = a.op {
        if a.userHeld || a.isPaused { return 76 }
    }
    if a.autoOffOnLidOpen {
        if a.shouldRestoreOnLaunch { return 36 }
        if !a.userHeld { return 50 }
    }
    if let held = a.scheduleHeldWindowID {
        if held == a.suppressedScheduleWindowID { return 37 }
        if !a.schedule.isValid || a.currentScheduleWindowID != held || (a.schedule.acOnly && a.battery?.onBattery != false) { return 38 }
    }
    if a.cliLeaseCount < 0 || a.cliLeaseCount > StayLidState.maxCliLeases { return 41 }
    if a.schedule.isValid && !a.powerWatcherActive { return 42 }
    if a.pendingDimAt != nil && !a.canDimNow { return 49 }
    if a.displayAssertionHeld && !a.shouldHoldDisplayAssertion { return 51 }
    if a.cliLingerDeadline != nil {
        if a.isBusy || a.cliLeaseCount > 0 || a.userHeld || a.scheduleHeldWindowID != nil || a.wakeHoldActive || a.isRecoveringOwnerlessDisable { return 59 }
        // MARKED EDIT 2026-12-10: battery-allowed scheduled wake (owner decision); identical when allowScheduledWakeOnBattery == false
        if a.cliLingerAcScoped && !a.confirmedAC && !oracleBatteryWakeOK(a) { return 70 }
    } else if a.lidClosedSeenDuringLinger || a.cliLingerAcScoped { return 59 }
    if a.ownerlessDisableFailedReason != nil {
        if a.wantsAwake || a.disableRetryAttempt < 1 || a.disableRetryAttempt > StayLidState.maxOwnerlessDisableRetries { return 63 }
        if a.disableRetryAt != nil && a.isBusy { return 63 }
    } else if a.disableRetryAt != nil || a.disableRetryAttempt != 0 { return 63 }
    if a.hasAcScopedWakeOwnership {
        // MARKED EDIT 2026-12-10: battery-allowed scheduled wake (owner decision); identical when allowScheduledWakeOnBattery == false
        if !a.confirmedAC && !oracleBatteryWakeOK(a) { return a.wakeHoldActive ? 64 : (a.acScopedCliLeaseCount > 0 ? 65 : 67) }
        // MARKED EDIT 2026-12-11: owner decision 2026-12-11: user fallback criteria (thermal cutoff selectable; identical at default scheduledWakeStopOnSeriousThermal == true)
        if !a.confirmedAC && a.scheduledWakeStopOnSeriousThermal && a.thermal.rawValue > ThermalLevel.fair.rawValue { return 80 }
        if a.isPaused { return 77 }
        if !a.powerWatcherActive { return 71 }
        if a.thermal == .critical { return 72 }
        if a.batteryThreshold > 0 && a.battery == nil { return 73 }
    }
    return 0
}

@inline(__always)
func checkStepInvariantsCode(before: StayLidState, event: StayLidEvent, after: StayLidState, fx: EffectMask, now: TimeInterval, lingerNow: TimeInterval? = nil) -> UInt8 {
    let code = checkEventAndEffectInvariants(before: before, event: event, after: after, fx: fx, now: now, lingerNow: lingerNow ?? now)
    if code != 0 { return code }
    return checkAfterStateInvariants(after, beforeUninstalled: before.uninstalled)
}

func invariantMessage(_ code: UInt8) -> String { "I\(code) VIOLATED" }

// MARK: - Part 2: Property-Based Tests (25,000 Traces + 70,000 Pure Helper Property Checks)

struct SplitMix64 {
    var state: UInt64
    @inline(__always) mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    @inline(__always) mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    @inline(__always) mutating func bool() -> Bool { (next() & 1) == 1 }
}

var propertyTraces = 0, propertyTransitions = 0, helperChecks = 0
var propertyFailure: String? = nil

func runPropertyTests(traceCount: Int = 25_000) {
    let batPercents = [5, 15, 20, 21, 22, 24, 25, 35, 60, 80, 100]
    let thermals = ThermalLevel.allCases
    let thresholds = [-5, 0, 10, 20, 30, 40, 50, 80, 95, 100]
    let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    final class TraceWorkerResult { var traces = 0, trans = 0; var fail: String? = nil }
    let results = (0..<workers).map { _ in TraceWorkerResult() }
    let chunk = (traceCount + workers - 1) / workers

    DispatchQueue.concurrentPerform(iterations: workers) { w in
        let lo = min(traceCount, w * chunk), hi = min(traceCount, lo + chunk)
        var rng = SplitMix64(state: 0x57A1_11D0_2026_1204 ^ (UInt64(w &+ 1) &* 0x9e3779b97f4a7c15))
        var localTraces = 0, localTrans = 0
        for t in lo..<hi {
            var s = StayLidState()
            var now: TimeInterval = 1_000_000
            if rng.int(4) == 0 { s.shouldRestoreOnLaunch = rng.bool() }
            if rng.int(4) == 0 { s.pauseReason = [nil, .battery, .thermal][rng.int(3)] }
            if rng.int(4) == 0 { s.deadline = now + [-30.0, 0.0, 60.0][rng.int(3)] }
            s.batteryThreshold = StayLidCore.clampBatteryThreshold(thresholds[rng.int(thresholds.count)])
            s.thermalGuardEnabled = rng.bool()
            s.allowScheduledWakeOnBattery = rng.bool()
            s.scheduledWakeMinBattery = [10, 20, 30, 50][rng.int(4)]
            s.scheduledWakeStopOnSeriousThermal = rng.bool()

            let initBat: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: batPercents[rng.int(batPercents.count)])
            let launchEv = StayLidEvent.launch(
                sleepDisabled: rng.bool(), backlightDimmed: rng.bool(), lidClosed: [nil, false, true][rng.int(3)],
                clamshellCausesSleep: rng.bool(), battery: initBat, thermal: thermals[rng.int(thermals.count)], ruleAvailable: rng.int(5) != 0,
                confirmedAC: initBat?.onBattery == false && rng.bool()
            )
            let beforeLaunch = s
            var lfx = EffectMask()
            StayLidCore.reduceInto(&s, event: launchEv, now: now, sink: &lfx)
            localTrans += 1
            let lcode = checkStepInvariantsCode(before: beforeLaunch, event: launchEv, after: s, fx: lfx, now: now)
            if lcode != 0 {
                results[w].fail = "Trace #\(t) launch: \(invariantMessage(lcode))"; break
            }
            localTraces += 1

            let steps = 25 + rng.int(25)
            var failedStep = false
            for step in 0..<steps {
                var before = s
                now += [0.0, 0.2, 0.5, 1.0, 5.0, 30.0, 120.0][rng.int(7)]
                let ev: StayLidEvent
                switch rng.int(54) {
                case 0:
                    let durOpt: TimeInterval? = [nil, -10.0, 0.0, 60.0][rng.int(4)]
                    let dlOpt: TimeInterval? = rng.int(4) == 0 ? now + [-5.0, 60.0][rng.int(2)] : nil
                    ev = .requestEnable(safetyConsent: rng.bool(), timerDuration: durOpt, timerDeadline: dlOpt, thermalConsent: rng.bool(), autoOffOnLidOpen: rng.int(4) == 0, manualDim: rng.int(4) == 0)
                case 1: ev = .requestDisable
                case 2: ev = .cancelSafetyPause
                case 3:
                    let dlOpt: TimeInterval? = rng.int(3) == 0 ? now + [-5.0, 90.0][rng.int(2)] : nil
                    ev = .setTimer(duration: [0, 30, 60, 1800][rng.int(4)], deadline: dlOpt)
                case 4: ev = .extendTimer(seconds: [-10, 0, 900][rng.int(3)])
                case 5: ev = .cancelTimer
                case 6: ev = .setBatteryThreshold(thresholds[rng.int(thresholds.count)])
                case 7: ev = .setThermalGuard(rng.bool())
                case 8: ev = .thermalChanged(thermals[rng.int(thermals.count)], ruleAvailable: rng.int(5) != 0)
                case 9:
                    let nextClosed = rng.bool()
                    ev = .lidChanged(closed: nextClosed, clamshellCausesSleep: rng.bool(), openToClosed: nextClosed && s.lidClosed == false)
                case 10: ev = .lidDebounceFired
                case 11: ev = .lidTick(lidClosed: [nil, false, true][rng.int(3)], clamshellCausesSleep: rng.bool())
                case 12: ev = .backlightDimResult(ok: rng.bool())
                case 13: ev = .backlightRestoreResult(ok: rng.bool())
                case 14: ev = .assertionResult(held: rng.bool())
                case 15:
                    let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: batPercents[rng.int(batPercents.count)])
                    let confOpt: Bool? = [nil, false, true][rng.int(3)]
                    ev = .batteryChanged(b, ruleAvailable: rng.int(5) != 0, confirmedAC: confOpt)
                case 16: ev = .systemSync(sleepDisabled: [nil, false, true][rng.int(3)], ruleAvailable: rng.int(5) != 0)
                case 17: ev = .timerTick
                case 18: ev = .restoreRetryFired(ruleAvailable: rng.int(4) != 0)
                case 19: ev = .enableCompleted(ok: rng.bool(), rollbackConfirmed: rng.int(4) != 0)
                case 20: ev = .disableCompleted(ok: rng.bool(), sleepConfirmedEnabled: rng.bool())
                case 21: ev = .powerOffRequested(beforeCleanupSleepDisabled: [nil, false, true][rng.int(3)])
                case 22: ev = .powerOffGraceElapsed(token: rng.bool() ? s.powerOffToken : max(0, s.powerOffToken - 1), sleepDisabled: [nil, false, true][rng.int(3)], ruleAvailable: rng.bool())
                case 23:
                    let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: [15, 22, 25, 80, 100][rng.int(5)])
                    let swid: Int?? = [nil, .some(nil), .some(1), .some(2)][rng.int(4)]
                    let confOpt: Bool? = [nil, false, true][rng.int(3)]
                    ev = .wake(sleepDisabled: [nil, false, true][rng.int(3)], battery: b, thermal: thermals[rng.int(thermals.count)], lidClosed: [nil, false, true][rng.int(3)], ruleAvailable: rng.int(5) != 0, scheduleWindowID: swid, confirmedAC: confOpt)
                case 24: ev = .displayWake(lidClosed: [nil, false, true][rng.int(3)])
                case 25: ev = .exitCleanup(interactive: false, beforeCleanupSleepDisabled: [nil, false, true][rng.int(3)])
                case 26: ev = .exitCleanup(interactive: true, beforeCleanupSleepDisabled: [nil, false, true][rng.int(3)])
                case 27: ev = .uninstallCommit(sleepConfirmedEnabled: rng.bool(), ruleRemoved: rng.bool())
                case 28: ev = .requestManualDim
                case 29: ev = .userInputWhileManualDim
                case 30: ev = .setAutoOffOnLidOpen(rng.bool())
                case 31: ev = .setLockOnLidClose(rng.bool())
                case 32: ev = .setUnplugReminder(rng.bool())
                case 33:
                    let c = [0, 1, 2][rng.int(3)]
                    let clean = c == 0 && rng.bool()
                    let linger: TimeInterval = clean ? [0, 30, 60, 600][rng.int(4)] : 0
                    let acC = c > 0 && rng.bool() ? rng.int(c + 1) : 0
                    ev = .cliLeaseChanged(count: c, ruleAvailable: rng.int(5) != 0, cleanFinalRelease: clean, lingerSeconds: linger, acScopedCount: acC)
                case 34:
                    let sched = DailySchedule(enabled: rng.bool(), startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: rng.bool())
                    ev = .setSchedule(sched, windowID: sched.isValid && rng.bool() ? 1 : nil)
                case 35: ev = .scheduleTick(windowID: [nil, 1, 2][rng.int(3)])
                case 36: ev = .claimManualHold
                case 37: ev = .setKeepDisplayAwakeWhileOpen(rng.bool())
                case 38: ev = .displayAssertionResult(held: rng.bool())
                case 39: ev = .cliLingerTick
                case 40: ev = .cancelCliLinger
                case 41: ev = .disableRetryFired(ruleAvailable: rng.int(5) != 0)
                case 42:
                    let cOpt: Int? = [nil, 0, 1, 2][rng.int(4)]
                    let acOpt: Int? = cOpt.map { c in rng.bool() ? rng.int(c + 1) : nil } ?? nil
                    ev = .disableSkippedDueToAdmission(activeCliLeaseCount: cOpt, ruleAvailable: rng.int(5) != 0, acScopedCount: acOpt)
                case 43: ev = .cliLeaseChanged(count: 0, ruleAvailable: rng.int(5) != 0, cleanFinalRelease: true, lingerSeconds: 60)
                case 44: ev = .wakeHoldStarted(ruleAvailable: rng.int(5) != 0, watchdogArmed: rng.int(4) != 0)
                case 45: ev = .wakeHoldEnded
                case 46: ev = .wakeHoldRevoked
                case 47: ev = .powerConfirmationChanged(confirmedAC: rng.bool())
                case 48:
                    let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: batPercents[rng.int(batPercents.count)])
                    ev = .hardwareSampled(battery: b, thermal: thermals[rng.int(thermals.count)], confirmedAC: b?.onBattery != true && rng.bool(), lidClosed: [nil, false, true][rng.int(3)], clamshellCausesSleep: rng.bool(), ruleAvailable: rng.int(5) != 0)
                case 49:
                    ev = .enableCompleted(ok: false, rollbackConfirmed: false)
                case 50:
                    ev = .setAllowScheduledWakeOnBattery(rng.bool())
                case 51:
                    ev = .setScheduledWakeMinBattery([0, 10, 15, 20, 30, 50, 100][rng.int(7)])
                case 52:
                    ev = .setScheduledWakeStopOnSeriousThermal(rng.bool())
                default:
                    if s.uninstalled { ev = .timerTick; break }
                    var persisted = StayLidState()
                    persisted.shouldRestoreOnLaunch = s.shouldRestoreOnLaunch; persisted.pauseReason = s.persistedPauseReason
                    persisted.deadline = s.deadline; persisted.timerTotalDuration = s.timerTotalDuration
                    persisted.batteryThreshold = s.batteryThreshold; persisted.thermalGuardEnabled = s.thermalGuardEnabled
                    persisted.allowScheduledWakeOnBattery = s.allowScheduledWakeOnBattery
                    persisted.scheduledWakeMinBattery = s.scheduledWakeMinBattery
                    persisted.scheduledWakeStopOnSeriousThermal = s.scheduledWakeStopOnSeriousThermal
                    persisted.keepDisplayAwakeWhileOpen = s.keepDisplayAwakeWhileOpen
                    let wasDimmed = s.backlightDimmed; s = persisted; before = persisted
                    let b: BatteryReading? = rng.int(5) == 0 ? nil : BatteryReading(onBattery: rng.bool(), percent: batPercents[rng.int(batPercents.count)])
                    ev = .launch(sleepDisabled: rng.bool(), backlightDimmed: wasDimmed, lidClosed: [nil, false, true][rng.int(3)], clamshellCausesSleep: rng.bool(), battery: b, thermal: thermals[rng.int(thermals.count)], ruleAvailable: rng.int(5) != 0)
                }

                var fx = EffectMask()
                StayLidCore.reduceInto(&s, event: ev, now: now, sink: &fx)
                localTrans += 1
                let code = checkStepInvariantsCode(before: before, event: ev, after: s, fx: fx, now: now)
                if code != 0 {
                    results[w].fail = "Trace #\(t) step \(step) (\(ev)): \(invariantMessage(code))"
                    failedStep = true; break
                }
            }
            if failedStep { break }
        }
        results[w].traces = localTraces
        results[w].trans = localTrans
    }
    for r in results {
        propertyTraces += r.traces; propertyTransitions += r.trans
        if propertyFailure == nil, let f = r.fail { propertyFailure = f }
    }
    if propertyFailure != nil { return }
    var rng = SplitMix64(state: 0x57A1_11D0_2026_1204)

    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
    for _ in 0..<10_000 {
        let m = Int(rng.next() % 2000) - 200
        let up = rng.bool(), fine = rng.bool()
        let stepped = StayLidCore.stepCustomMinutes(m, up: up, fine: fine)
        guard (1...1440).contains(stepped) else { propertyFailure = "stepCustomMinutes out of bounds: \(stepped)"; return }
        let cm = StayLidCore.stepClockMinute(m, up: up, fine: fine)
        guard (0..<1440).contains(cm) else { propertyFailure = "stepClockMinute out of bounds: \(cm)"; return }
        let clampedTh = StayLidCore.clampBatteryThreshold(m)
        guard clampedTh == 100 || (0...80).contains(clampedTh) else { propertyFailure = "clampBatteryThreshold invalid: \(clampedTh)"; return }
        let nowD = Date(timeIntervalSince1970: 1_700_000_000 + Double(rng.int(86400 * 30)))
        let dl = StayLidCore.deadlineForClockTime(hour: rng.int(24), minute: rng.int(60), now: nowD, calendar: cal)
        let delta = dl.timeIntervalSince(nowD)
        guard delta > 0 && delta <= 86400.5 else { propertyFailure = "deadlineForClockTime delta invalid: \(delta)"; return }
        let rem = Double(rng.int(30_000)) + Double(rng.int(1000)) / 1000.0 - 5.0
        let pv = rng.bool(), badge = rng.bool()
        let delay = StayLidCore.nextTimerWakeDelay(remaining: rem, retryRemaining: rem <= 0 ? 12.0 : nil, panelVisible: pv, showBadgeInMenuBar: badge)
        guard delay.isFinite && delay >= 0.05 else { propertyFailure = "nextTimerWakeDelay invalid: \(delay)"; return }
        if !pv && badge && rem > 60.5 {
            let cur = StayLidCore.formatCompactBadge(rem)
            if delay > 0.1 && StayLidCore.formatCompactBadge(rem - delay + 0.02) != cur {
                propertyFailure = "nextTimerWakeDelay skipped badge for rem=\(rem) delay=\(delay)"; return
            }
            if StayLidCore.formatCompactBadge(max(0, rem - delay - 0.001)) == cur {
                propertyFailure = "nextTimerWakeDelay did not advance badge for rem=\(rem) delay=\(delay)"; return
            }
        }
        helperChecks += 5
        let sMin = rng.int(1440), eMin = rng.int(1440), mask = rng.int(128)
        let sched = DailySchedule(enabled: true, startMinute: sMin, endMinute: eMin, weekdayMask: mask, acOnly: rng.bool())
        let wid = sched.activeWindowID(at: nowD, calendar: cal)
        if !sched.isValid && wid != nil { propertyFailure = "DailySchedule invalid returned non-nil wid"; return }
        if sched.isValid {
            guard let nd = sched.nextBoundaryDelay(at: nowD, calendar: cal), nd > 0 && nd <= 7 * 86400 + 3600 else {
                propertyFailure = "DailySchedule nextBoundaryDelay out of bounds"; return
            }
        }
        let lbl = StayLidCore.sanitizeLeaseLabel("test_\(m)_\n\t")
        guard !lbl.isEmpty && lbl.utf8.count <= 32 else { propertyFailure = "sanitizeLeaseLabel invalid"; return }
        helperChecks += 2
    }

    // MARK: Bug-to-Property Regression Suite (B23–B33)
    // B23: Waking from schedule-only pause after window ended or AC-blocked never re-enables
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: rng.bool())
        s.currentScheduleWindowID = 100; s.scheduleHeldWindowID = 100
        s.pauseReason = rng.bool() ? .thermal : .battery
        s.thermal = .critical; s.battery = BatteryReading(onBattery: rng.bool(), percent: 15)
        let wakeAC = BatteryReading(onBattery: false, percent: 90)
        let wakeBat = BatteryReading(onBattery: true, percent: 90)
        let ended = rng.bool()
        let bat = ended ? (rng.bool() ? wakeAC : wakeBat) : (s.schedule.acOnly ? wakeBat : wakeAC)
        let swid: Int?? = ended ? .some(nil) : .some(100)
        if !ended && !s.schedule.acOnly { continue }
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .wake(sleepDisabled: false, battery: bat, thermal: .nominal, lidClosed: rng.bool(), ruleAvailable: true, scheduleWindowID: swid), now: 5000, sink: &fx)
        guard !fx.has(EffectMask.setSleepOn) && s.scheduleHeldWindowID == nil else {
            propertyFailure = "B23 VIOLATED: schedule-only wake resumed expired/AC-blocked window"; return
        }
        helperChecks += 1
    }
    // B24: One-shot lid-open across active, paused, and wake never leaves restore persistence
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.battery = BatteryReading(onBattery: false, percent: 90); s.lidClosed = true
        s.autoOffOnLidOpen = true; s.lidClosedSeenWhileArmed = true; s.userHeld = true
        if rng.bool() { s.isOn = true } else { s.pauseReason = rng.bool() ? .battery : .thermal }
        var fx = EffectMask()
        let ev: StayLidEvent = rng.bool()
            ? .wake(sleepDisabled: rng.bool(), battery: s.battery, thermal: .nominal, lidClosed: false, ruleAvailable: true)
            : .lidChanged(closed: false, clamshellCausesSleep: true)
        StayLidCore.reduceInto(&s, event: ev, now: 5000, sink: &fx)
        guard !s.shouldRestoreOnLaunch && !s.autoOffOnLidOpen else {
            propertyFailure = "B24 VIOLATED: one-shot leaked autoOffOnLidOpen or shouldRestoreOnLaunch"; return
        }
        helperChecks += 1
    }
    // B25: Silent resume / battery / thermal recovery never re-enables an expired user-only timer
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.userHeld = true; s.shouldRestoreOnLaunch = true; s.pauseReason = rng.bool() ? .battery : .thermal
        s.deadline = 4000; s.battery = BatteryReading(onBattery: true, percent: 10); s.thermal = .critical
        var fx = EffectMask()
        let ev: StayLidEvent = [
            .batteryChanged(BatteryReading(onBattery: false, percent: 100), ruleAvailable: true),
            .thermalChanged(.nominal, ruleAvailable: true),
            .wake(sleepDisabled: false, battery: BatteryReading(onBattery: false, percent: 100), thermal: .nominal, lidClosed: false, ruleAvailable: true)
        ][rng.int(3)]
        StayLidCore.reduceInto(&s, event: ev, now: 5000, sink: &fx)
        guard !fx.has(EffectMask.setSleepOn) && !s.isOn && s.deadline == nil else {
            propertyFailure = "B25 VIOLATED: expired timer re-enabled on \(ev)"; return
        }
        helperChecks += 1
    }
    // B26: Unreadable battery fails closed across CLI lease, schedule, and restore when batteryThreshold > 0
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.batteryThreshold = [10, 20, 30, StayLidState.acOnlyThreshold][rng.int(4)]
        s.battery = nil
        var fx = EffectMask()
        switch rng.int(3) {
        case 0: StayLidCore.reduceInto(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 5000, sink: &fx)
        case 1:
            let sched = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            StayLidCore.reduceInto(&s, event: .setSchedule(sched, windowID: 1), now: 5000, sink: &fx)
        default:
            s.userHeld = true; s.shouldRestoreOnLaunch = true; s.pauseReason = .battery
            s.pendingRestore = PendingRestore(at: 4999, attempt: 1, fromPause: .battery, silentResume: false, immediate: false)
            StayLidCore.reduceInto(&s, event: .restoreRetryFired(ruleAvailable: true), now: 5000, sink: &fx)
        }
        guard !fx.has(EffectMask.setSleepOn) else { propertyFailure = "B26 VIOLATED: enabled with unreadable battery"; return }
        helperChecks += 1
    }
    // B27 (2026-12-09 v1.3.0): Failed ownerless battery/thermal disable enters bounded-backoff recovery without synthesizing userHeld or reboot restore intent
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.isOn = true; s.cliLeaseCount = 1; s.battery = BatteryReading(onBattery: true, percent: 15)
        s.thermalGuardEnabled = true; s.thermalArmed = true
        s.op = .disabling(reason: rng.bool() ? .battery : .thermal, thresholdAtStart: 20)
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 5000, sink: &fx)
        StayLidCore.reduceInto(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 5001, sink: &fx)
        guard s.isOn && !s.userHeld && s.isRecoveringOwnerlessDisable && s.disableRetryAt != nil && !s.shouldRestoreOnLaunch else { propertyFailure = "B27a VIOLATED: failed ownerless disable synthesized userHeld or skipped recovery"; return }
        StayLidCore.reduceInto(&s, event: .thermalChanged(.critical, ruleAvailable: true), now: 5002, sink: &fx)
        StayLidCore.reduceInto(&s, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 5003, sink: &fx)
        guard !s.shouldRestoreOnLaunch && s.pauseReason == nil && !s.isRecoveringOwnerlessDisable else { propertyFailure = "B27b VIOLATED: failed CLI disable created reboot restore intent on thermal shutdown"; return }
        helperChecks += 2
    }
    // B28: Failed restore retry drops cleanly when last owner already left (no zombie pendingRestore, I40)
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.pauseReason = .battery; s.cliLeaseCount = 1
        s.op = .enabling(safetyConsent: false, fromPause: .battery, silentResume: true, attempt: 1, allowImmediateResume: false)
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 5000, sink: &fx)
        StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false), now: 5001, sink: &fx)
        guard s.pendingRestore == nil && !s.isPaused && !s.wantsAwake else { propertyFailure = "B28 VIOLATED: zombie retry scheduled after owner dropped"; return }
        helperChecks += 1
    }
    // B29: Failed attempt-0 enable while paused with held schedule clears scheduleHeldWindowID (I37/I40)
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
        s.currentScheduleWindowID = 77; s.scheduleHeldWindowID = 77; s.pauseReason = .battery
        s.userHeld = rng.bool(); s.shouldRestoreOnLaunch = s.userHeld
        s.op = .enabling(safetyConsent: true, fromPause: nil, silentResume: false, attempt: 0, allowImmediateResume: false)
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false), now: 5000, sink: &fx)
        guard s.scheduleHeldWindowID == nil && s.suppressedScheduleWindowID == 77 && (!s.isPaused || s.wantsAwake || s.shouldRestoreOnLaunch) else {
            propertyFailure = "B29 VIOLATED: schedule held & suppressed simultaneously"; return
        }
        helperChecks += 1
    }
    // B30: Non-interactive exit clears stale scheduleHeldWindowID and powerOffGraceElapsed restores powerWatcherActive
    for _ in 0..<2_000 {
        var s = StayLidState()
        s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
        s.currentScheduleWindowID = 88; s.scheduleHeldWindowID = 88; s.isOn = true
        s.battery = BatteryReading(onBattery: false, percent: 90)
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 5000, sink: &fx)
        guard s.scheduleHeldWindowID == nil else { propertyFailure = "B30a VIOLATED: stale scheduleHeldWindowID after powerOff"; return }
        s.battery = BatteryReading(onBattery: true, percent: 90)
        StayLidCore.reduceInto(&s, event: .powerOffGraceElapsed(token: s.powerOffToken, sleepDisabled: false, ruleAvailable: true), now: 5025, sink: &fx)
        guard s.powerWatcherActive && !s.isOn && !s.isBusy else { propertyFailure = "B30b VIOLATED: grace elapsed broke powerWatcher or resurrected stale schedule"; return }
        // Eligible schedule re-evaluation inside powerOffGraceElapsed after canceled shutdown on AC must resume schedule protection
        var s2 = StayLidState()
        s2.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
        s2.currentScheduleWindowID = 88; s2.scheduleHeldWindowID = 88; s2.isOn = true
        s2.battery = BatteryReading(onBattery: false, percent: 90)
        var fx2 = EffectMask()
        StayLidCore.reduceInto(&s2, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 5000, sink: &fx2)
        StayLidCore.reduceInto(&s2, event: .powerOffGraceElapsed(token: s2.powerOffToken, sleepDisabled: false, ruleAvailable: true, scheduleWindowID: 88), now: 5025, sink: &fx2)
        guard !s2.terminating && s2.isEnabling && s2.scheduleHeldWindowID == 88 else { propertyFailure = "B30c VIOLATED: eligible schedule failed to re-arm inside powerOffGraceElapsed"; return }
        helperChecks += 1
    }
    // B31: Differential oracle — DailySchedule O(1) fast path matches Calendar.nextDate reference across 5 timezones & DST transitions
    let tzIDs = ["UTC", "America/Los_Angeles", "Europe/London", "Asia/Tokyo", "Australia/Lord_Howe"]
    let tzCals: [Calendar] = tzIDs.compactMap { id in
        guard let tz = TimeZone(identifier: id) else { return nil }
        var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c
    }
    // Anchors include US spring-forward (2026-03-08), US fall-back (2026-11-01), mid-winter, mid-summer
    let anchorEpochs: [TimeInterval] = [1_772_928_000, 1_793_491_200, 1_768_000_000, 1_783_000_000]
    for i in 0..<500 {
        let c = tzCals[i % tzCals.count]
        let base = anchorEpochs[rng.int(anchorEpochs.count)]
        let dt = Date(timeIntervalSince1970: base + Double(rng.int(86400 * 14) - 86400 * 3) + Double(rng.int(60)))
        let sched = DailySchedule(enabled: true, startMinute: rng.int(1440), endMinute: rng.int(1440), weekdayMask: 1 + rng.int(127), acOnly: rng.bool())
        let fastW = sched.activeWindowID(at: dt, calendar: c)
        let refW = sched.activeWindowIDReference(at: dt, calendar: c)
        guard fastW == refW else { propertyFailure = "B31 activeWindowID mismatch tz=\(c.timeZone.identifier) dt=\(dt) fast=\(String(describing: fastW)) ref=\(String(describing: refW))"; return }
        let fastD = sched.nextBoundaryDelay(at: dt, calendar: c)
        let refD = sched.nextBoundaryDelayReference(at: dt, calendar: c)
        let dMatch: Bool = {
            switch (fastD, refD) {
            case (nil, nil): return true
            case let (a?, b?): return abs(a - b) < 1e-6
            default: return false
            }
        }()
        guard dMatch else { propertyFailure = "B31 nextBoundaryDelay mismatch tz=\(c.timeZone.identifier) dt=\(dt) fast=\(String(describing: fastD)) ref=\(String(describing: refD))"; return }
        helperChecks += 2
    }
    // B31 edge cases: out-of-range minute normalization & historical sub-minute timezone offset (Africa/Monrovia 1970)
    do {
        var normalized = DailySchedule(enabled: true, startMinute: 43_740, endMinute: -60, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
        guard normalized.startMinute == 540 && normalized.endMinute == 1380 else { propertyFailure = "B31 normalization mismatch: \(normalized.startMinute)/\(normalized.endMinute)"; return }
        normalized.startMinute = 100_000; normalized.endMinute = -100_000
        guard normalized.startMinute == ((100_000 % 1440) + 1440) % 1440 && normalized.endMinute == ((-100_000 % 1440) + 1440) % 1440 else {
            propertyFailure = "B31 setter normalization mismatch"; return
        }
        if let monrovia = TimeZone(identifier: "Africa/Monrovia") {
            var mc = Calendar(identifier: .gregorian); mc.timeZone = monrovia
            let dt1970 = Date(timeIntervalSince1970: 86_400 * 100 + 3600 * 9)
            let s = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
            guard s.activeWindowID(at: dt1970, calendar: mc) == s.activeWindowIDReference(at: dt1970, calendar: mc) else {
                propertyFailure = "B31 sub-minute tz activeWindowID mismatch"; return
            }
            let fd = s.nextBoundaryDelay(at: dt1970, calendar: mc), rd = s.nextBoundaryDelayReference(at: dt1970, calendar: mc)
            guard (fd == nil && rd == nil) || (fd != nil && rd != nil && abs(fd! - rd!) < 1e-6) else {
                propertyFailure = "B31 sub-minute tz nextBoundaryDelay mismatch"; return
            }
        }
        helperChecks += 4
    }
    // B32: Differential oracle — URLCommand.parse fast UTF-8 parser matches URLComponents reference
    func refParseURL(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == "staylid", let host = url.host?.lowercased() else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.allSatisfy({ ["minutes", "m"].contains($0.name.lowercased()) }), items.count <= 1 else { return nil }
        var mins: Int? = nil
        if let item = items.first { guard let v = item.value.flatMap({ Int($0) }), v >= 1 else { return nil }; mins = min(1440, v) }
        switch host {
        case "on", "enable": return .on(minutes: mins)
        case "off", "disable": return items.isEmpty ? .off : nil
        case "toggle": return items.isEmpty ? .toggle : nil
        case "timer": return mins.map(URLCommand.timer)
        case "dim", "blackout": return items.isEmpty ? .dim : nil
        case "until-open", "oneshot": return items.isEmpty ? .untilOpen : nil
        default: return nil
        }
    }
    let urlHosts = ["on", "ON", "[on]", "enable", "off", "disable", "toggle", "timer", "dim", "blackout", "until-open", "oneshot", "bogus"]
    let urlQueries = ["", "?", "?m=1", "?minutes=60", "?MINUTES=99999", "?m=0", "?m=-5", "?m=+60", "?m=6%30", "?m=60&x=1", "?foo=60", "?m=999999999999999999999999", "/extra?m=30", "?m=30#frag"]
    for _ in 0..<3_000 {
        let sch = rng.int(10) == 0 ? "https" : (rng.bool() ? "staylid" : "StayLid")
        let s = "\(sch)://\(urlHosts[rng.int(urlHosts.count)])\(urlQueries[rng.int(urlQueries.count)])"
        if let u = URL(string: s) {
            guard URLCommand.parse(u) == refParseURL(u) else { propertyFailure = "B32 URLCommand.parse mismatch for \(s)"; return }
            helperChecks += 1
        }
    }
    if let base = URL(string: "staylid://on?m=30"), let rel = URL(string: "", relativeTo: base) {
        guard URLCommand.parse(rel) == refParseURL(rel) else { propertyFailure = "B32 relative URL mismatch"; return }
        helperChecks += 1
    }
    // B33: Differential oracle — zero-alloc formatRemaining matches String(format:)
    for _ in 0..<5_000 {
        let sec = Double(rng.int(400_000)) - 10.0 + Double(rng.int(1000)) / 1000.0
        let t = max(0, Int(sec.rounded(.up))), h = t / 3600, m = (t % 3600) / 60, sv = t % 60
        let ref = h > 0 ? String(format: "%d:%02d:%02d", h, m, sv) : String(format: "%d:%02d", m, sv)
        guard StayLidCore.formatRemaining(sec) == ref else { propertyFailure = "B33 formatRemaining mismatch for \(sec)"; return }
        helperChecks += 1
    }
    guard StayLidCore.formatRemaining(.nan) == "0:00",
          StayLidCore.formatRemaining(-.infinity) == "0:00",
          !StayLidCore.formatRemaining(.infinity).isEmpty,
          !StayLidCore.formatRemaining(1e30).isEmpty else {
        propertyFailure = "B33 non-finite formatRemaining mismatch"; return
    }
    helperChecks += 4
    // B34: In-flight timed enable canceled (success & failure branches) and non-restorable exit / grace recovery never leak deadline or userHeld
    for _ in 0..<2_000 {
        let ok = rng.bool()
        var s = StayLidState()
        s.lidClosed = true; s.battery = BatteryReading(onBattery: false, percent: 100)
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .requestEnable(safetyConsent: false, timerDuration: 60, autoOffOnLidOpen: true), now: 5000, sink: &fx)
        if rng.bool() {
            StayLidCore.reduceInto(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: 5001, sink: &fx)
            StayLidCore.reduceInto(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 5001, sink: &fx)
            StayLidCore.reduceInto(&s, event: .enableCompleted(ok: ok), now: 5002, sink: &fx)
            guard !s.userHeld && s.deadline == nil && (ok ? s.isOn : !s.isOn) else { propertyFailure = "B34a VIOLATED (ok=\(ok)): one-shot lid-open during in-flight timed enable leaked deadline"; return }
        } else {
            StayLidCore.reduceInto(&s, event: .cancelTimer, now: 5001, sink: &fx)
            StayLidCore.reduceInto(&s, event: .enableCompleted(ok: ok), now: 5002, sink: &fx)
            guard s.deadline == nil && (ok ? s.isOn : !s.isOn) else { propertyFailure = "B34b VIOLATED (ok=\(ok)): cancelTimer during in-flight timed enable resurrected deadline"; return }
        }
        // B34c: doExit cleanup asserted directly (before powerOffGraceElapsed)
        var s2 = StayLidState()
        s2.isOn = false; s2.userHeld = true; s2.shouldRestoreOnLaunch = false; s2.deadline = 5100
        s2.op = .enabling(safetyConsent: false, fromPause: nil, silentResume: false, attempt: 0, allowImmediateResume: false)
        var fx2 = EffectMask()
        StayLidCore.reduceInto(&s2, event: .powerOffRequested(beforeCleanupSleepDisabled: false), now: 5000, sink: &fx2)
        guard s2.terminating && !s2.userHeld && s2.deadline == nil else { propertyFailure = "B34c VIOLATED: doExit on non-restorable path leaked deadline/userHeld"; return }
        // B34d: powerOffGraceElapsed cleanup asserted independently
        var s3 = StayLidState()
        s3.terminating = true; s3.powerOffToken = 1; s3.userHeld = true; s3.shouldRestoreOnLaunch = false; s3.deadline = 5100
        var fx3 = EffectMask()
        StayLidCore.reduceInto(&s3, event: .powerOffGraceElapsed(token: 1, sleepDisabled: false, ruleAvailable: true), now: 5025, sink: &fx3)
        guard !s3.terminating && !s3.isOn && !s3.userHeld && s3.deadline == nil else { propertyFailure = "B34d VIOLATED: powerOffGraceElapsed leaked deadline/userHeld"; return }
        // B34e: failed manual enable while shouldRestoreOnLaunch drops userHeld (I44), preserves S65 deadline across shutdown/grace, and a subsequent CLI session never inherits old timer
        var s4 = StayLidState()
        s4.shouldRestoreOnLaunch = true; s4.userHeld = true; s4.deadline = 5600; s4.battery = BatteryReading(onBattery: false, percent: 100)
        s4.op = .enabling(safetyConsent: false, fromPause: nil, silentResume: false, attempt: 0, allowImmediateResume: false)
        var fx4 = EffectMask()
        StayLidCore.reduceInto(&s4, event: .enableCompleted(ok: false), now: 5000, sink: &fx4)
        guard !s4.userHeld && s4.shouldRestoreOnLaunch && s4.deadline == 5600 else { propertyFailure = "B34e1 VIOLATED: failed manual enable leaked userHeld or lost S65 deadline"; return }
        var s4Exit = s4
        StayLidCore.reduceInto(&s4Exit, event: .powerOffRequested(beforeCleanupSleepDisabled: false), now: 5001, sink: &fx4)
        guard s4Exit.shouldRestoreOnLaunch && s4Exit.deadline == 5600 else { propertyFailure = "B34e1b VIOLATED: shutdown lost saved timer after failed manual retry"; return }
        StayLidCore.reduceInto(&s4Exit, event: .powerOffGraceElapsed(token: s4Exit.powerOffToken, sleepDisabled: false, ruleAvailable: true), now: 5025, sink: &fx4)
        guard !s4Exit.terminating && s4Exit.userHeld && s4Exit.isEnabling && s4Exit.deadline == 5600 else { propertyFailure = "B34e1c VIOLATED: grace recovery failed to restore userHeld/timer"; return }
        StayLidCore.reduceInto(&s4, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 5001, sink: &fx4)
        StayLidCore.reduceInto(&s4, event: .enableCompleted(ok: true), now: 5002, sink: &fx4)
        guard s4.isOn && !s4.userHeld && !s4.shouldRestoreOnLaunch && s4.deadline == nil else { propertyFailure = "B34e2 VIOLATED: CLI session inherited leftover manual timer"; return }
        StayLidCore.reduceInto(&s4, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 5003, sink: &fx4)
        StayLidCore.reduceInto(&s4, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 5004, sink: &fx4)
        guard !s4.isOn && !s4.wantsAwake && !s4.shouldRestoreOnLaunch && s4.deadline == nil else { propertyFailure = "B34e3 VIOLATED: CLI session left StayLid on or kept stale deadline after lease ended"; return }
        helperChecks += 8
    }
    // B35: 7-day DailySchedule weekdayMask clamping & nextBoundaryDelay positive delay/upper bound
    do {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for rawMask in [-1, 0, 128, 255, 1, 0b0111110, 0b1000001, 0b1111111] {
            let s = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: rawMask, acOnly: false)
            guard s.weekdayMask == (rawMask & 0x7F) else { propertyFailure = "B35 weekdayMask clamping mismatch for \(rawMask)"; return }
            if (rawMask & 0x7F) == 0 {
                guard !s.isValid && s.nextBoundaryDelay(at: Date(timeIntervalSinceReferenceDate: 800_000_000), calendar: cal) == nil else {
                    propertyFailure = "B35 empty weekdayMask should be invalid"; return
                }
            }
            helperChecks += 1
        }
        for _ in 0..<1_000 {
            let mask = 1 + rng.int(127)
            let start = rng.int(1440), end = (start + 1 + rng.int(1439)) % 1440
            let s = DailySchedule(enabled: true, startMinute: start, endMinute: end, weekdayMask: mask, acOnly: rng.bool())
            let dt = Date(timeIntervalSinceReferenceDate: 757_382_400 + Double(rng.int(31_536_000)))
            guard let d = s.nextBoundaryDelay(at: dt, calendar: cal), d > 0 && d <= 7 * 86_400 + 7_200 else {
                propertyFailure = "B35 nextBoundaryDelay out of bounds for mask=\(mask)"; return
            }
            helperChecks += 1
        }
    }
    // B36: Differential oracle — deadlineForClockTime fast Gregorian path matches Calendar.nextDate across DST & non-DST zones
    do {
        let tzIDs = ["America/Los_Angeles", "America/New_York", "Europe/London", "Australia/Lord_Howe", "Asia/Tokyo", "UTC"]
        let cals: [Calendar] = tzIDs.compactMap { id in
            guard let tz = TimeZone(identifier: id) else { return nil }
            var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c
        }
        // DST transition anchors (both sides), leap day (Feb 29 UTC), pre-1970, fractional seconds & clamping
        let anchors: [TimeInterval] = [
            -1_000_000_000,         // pre-1970 date (1969-04-24)
            763_207_200 - 3_600,    // 2025-03-09 09:00Z (1h before LA spring forward)
            763_207_200,            // 2025-03-09 10:00Z (exact LA spring forward)
            763_207_200 + 3_600,    // 2025-03-09 11:00Z (1h after LA spring forward)
            783_766_800 - 3_600,    // 2025-11-02 08:00Z (1h before LA fall back)
            783_766_800,            // 2025-11-02 09:00Z (exact LA fall back)
            783_766_800 + 3_600,    // 2025-11-02 10:00Z (1h after LA fall back)
            803_251_800,            // 2026-06-15 summer
            857_088_000,            // 2028-02-29 00:00Z leap day
        ]
        // Fixed-offset GMT aliasing regression: TimeZone(secondsFromGMT: 0) and (secondsFromGMT: 20) share identifier "GMT"
        if let tz0 = TimeZone(secondsFromGMT: 0), let tz20 = TimeZone(secondsFromGMT: 20) {
            var c0 = Calendar(identifier: .gregorian); c0.timeZone = tz0
            var c20 = Calendar(identifier: .gregorian); c20.timeZone = tz20
            let dt = Date(timeIntervalSinceReferenceDate: 803_210_000)
            let f0 = StayLidCore.deadlineForClockTime(hour: 12, minute: 0, now: dt, calendar: c0)
            let r0 = StayLidCore.deadlineForClockTimeReference(hour: 12, minute: 0, now: dt, calendar: c0)
            let f20 = StayLidCore.deadlineForClockTime(hour: 12, minute: 0, now: dt, calendar: c20)
            let r20 = StayLidCore.deadlineForClockTimeReference(hour: 12, minute: 0, now: dt, calendar: c20)
            guard abs(f0.timeIntervalSince(r0)) < 1e-6 && abs(f20.timeIntervalSince(r20)) < 1e-6 else {
                propertyFailure = "B36 fixed-offset GMT cache aliasing mismatch: f20=\(f20) r20=\(r20)"; return
            }
            helperChecks += 2
        }
        for cal in cals {
            for base in anchors {
                for frac in [0.0, 0.25, 0.5, 0.999] {
                    let dt = Date(timeIntervalSinceReferenceDate: base + frac)
                    for (h, m) in [(-5, 0), (0, 0), (1, 30), (2, 15), (14, 30), (23, 59), (25, 75)] {
                        let fast = StayLidCore.deadlineForClockTime(hour: h, minute: m, now: dt, calendar: cal)
                        let ref = StayLidCore.deadlineForClockTimeReference(hour: h, minute: m, now: dt, calendar: cal)
                        guard abs(fast.timeIntervalSince(ref)) < 1e-6 else {
                            propertyFailure = "B36 deadlineForClockTime mismatch tz=\(cal.timeZone.identifier) h=\(h) m=\(m) dt=\(dt): fast=\(fast) ref=\(ref)"; return
                        }
                        helperChecks += 1
                    }
                }
            }
        }
        for _ in 0..<2_000 {
            let cal = cals[rng.int(cals.count)]
            let dt = Date(timeIntervalSinceReferenceDate: 757_382_400 + Double(rng.int(63_072_000)) + Double(rng.int(1000)) / 1000.0)
            let h = rng.int(26) - 1, m = rng.int(64) - 2
            let fast = StayLidCore.deadlineForClockTime(hour: h, minute: m, now: dt, calendar: cal)
            let ref = StayLidCore.deadlineForClockTimeReference(hour: h, minute: m, now: dt, calendar: cal)
            guard abs(fast.timeIntervalSince(ref)) < 1e-6 else {
                propertyFailure = "B36 random deadlineForClockTime mismatch tz=\(cal.timeZone.identifier) h=\(h) m=\(m)"; return
            }
            helperChecks += 1
        }
    }
    // B37: Differential oracles — parseDurationMinutes, sanitizeLeaseLabel, formatCompactBadge
    do {
        let durCases = [
            "", "   \t\n ", "0", "-5", "+5", "+0", "+", "+1h", "1", "90", "1440", "99999",
            "99999999999999999999", "99999999999999999999h", "0h0m", "1h0m", "0h1m",
            " 2h30m ", "1H15M", "1h30", "h", "m", "1hm", "1h 30m", "1x", "abc",
            "\u{00A0}30m", "1\u{0660}m", "\u{0662}h\u{0663}\u{0660}m", "  \u{2000}45  ",
            "+1234567890123456789012345", "1h2h3m4m"
        ]
        for s in durCases {
            guard StayLidCore.parseDurationMinutes(s) == StayLidCore.parseDurationMinutesReference(s) else {
                propertyFailure = "B37a parseDurationMinutes mismatch for \(s.debugDescription)"; return
            }
            helperChecks += 1
        }
        let durChars: [Character] = ["0", "1", "5", "9", "h", "H", "m", "M", " ", "\t", "\n", "+", "-", "x", "\u{00A0}"]
        for _ in 0..<2_000 {
            let n = rng.int(10)
            var s = ""; s.reserveCapacity(n)
            for _ in 0..<n { s.append(durChars[rng.int(durChars.count)]) }
            guard StayLidCore.parseDurationMinutes(s) == StayLidCore.parseDurationMinutesReference(s) else {
                propertyFailure = "B37a random parseDurationMinutes mismatch for \(s.debugDescription)"; return
            }
            helperChecks += 1
        }

        let lblCases = [
            "", "   ", "\t\n\r\u{0000}\u{001F}\u{007F}", "  xcodebuild  ",
            String(repeating: "a", count: 30) + "   b",
            String(repeating: "a", count: 30) + "     ",
            String(repeating: "a", count: 32) + "xyz",
            "a\u{0000}b\u{0007}c\n d",
            "构建测试任务 🚀🔥 — 很长的中文和Emoji标签不会被截断成非法UTF8",
            "\u{00A0}  中文 \u{000B} 标签  \u{00A0}",
            "e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}e\u{0301}"
        ]
        for s in lblCases {
            let fast = StayLidCore.sanitizeLeaseLabel(s)
            let ref = StayLidCore.sanitizeLeaseLabelReference(s)
            guard fast == ref && fast.utf8.count <= 32 && !fast.isEmpty else {
                propertyFailure = "B37b sanitizeLeaseLabel mismatch for \(s.debugDescription): fast=\(fast.debugDescription) ref=\(ref.debugDescription)"; return
            }
            helperChecks += 1
        }
        let lblChars: [Character] = ["a", "Z", "0", " ", "\t", "\n", "\u{0000}", "\u{007F}", "-", "_", "中", "🚀"]
        for _ in 0..<2_000 {
            let n = rng.int(48)
            var s = ""; s.reserveCapacity(n)
            for _ in 0..<n { s.append(lblChars[rng.int(lblChars.count)]) }
            let fast = StayLidCore.sanitizeLeaseLabel(s)
            let ref = StayLidCore.sanitizeLeaseLabelReference(s)
            guard fast == ref && fast.utf8.count <= 32 && !fast.isEmpty else {
                propertyFailure = "B37b random sanitizeLeaseLabel mismatch for \(s.debugDescription)"; return
            }
            helperChecks += 1
        }

        func refCompactBadge(_ seconds: TimeInterval) -> String {
            let t = seconds > 0 ? (Int(exactly: seconds.rounded(.up)) ?? Int.max) : 0
            if t >= 3600 { let h = t / 3600, m = (t % 3600) / 60; return m > 0 ? "\(h)h\(m)m" : "\(h)h" }
            return t >= 60 ? "\(t / 60)m" : "\(t)s"
        }
        for sec in [-10.0, 0.0, 0.1, 1.0, 59.0, 59.1, 60.0, 60.1, 3599.0, 3599.5, 3600.0, 3601.0, 3660.0, 86400.0, .nan, -.infinity, .infinity, 1e30] as [TimeInterval] {
            guard StayLidCore.formatCompactBadge(sec) == refCompactBadge(sec) else {
                propertyFailure = "B37c formatCompactBadge mismatch for \(sec)"; return
            }
            helperChecks += 1
        }
        for _ in 0..<1_000 {
            let sec = Double(rng.int(200_000)) - 5.0 + Double(rng.int(1000)) / 1000.0
            guard StayLidCore.formatCompactBadge(sec) == refCompactBadge(sec) else {
                propertyFailure = "B37c random formatCompactBadge mismatch for \(sec)"; return
            }
            helperChecks += 1
        }
    }
    // B38 (I45): Paused-session one-shot enable failure never leaks lidClosedSeenWhileArmed
    for _ in 0..<500 {
        var s = StayLidState()
        s.pauseReason = rng.bool() ? .battery : .thermal
        s.shouldRestoreOnLaunch = true; s.userHeld = true
        s.battery = BatteryReading(onBattery: true, percent: 15); s.batteryThreshold = 20
        s.lidClosed = false
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .requestEnable(safetyConsent: true, timerDuration: nil, thermalConsent: true, autoOffOnLidOpen: true), now: 5000, sink: &fx)
        StayLidCore.reduceInto(&s, event: .lidChanged(closed: true, clamshellCausesSleep: true), now: 5001, sink: &fx)
        guard s.isEnabling && s.pendingAutoOffOnEnable && s.lidClosedSeenWhileArmed else {
            propertyFailure = "B38 setup failed to reach pending one-shot enabling state"; return
        }
        StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false), now: 5002, sink: &fx)
        guard !s.lidClosedSeenWhileArmed && !s.autoOffOnLidOpen && !s.pendingAutoOffOnEnable else {
            propertyFailure = "B38 VIOLATED: failed one-shot enable while paused leaked lidClosedSeenWhileArmed"; return
        }
        helperChecks += 1
    }
    // B39 (I47): Canceling timer (via cancelTimer or one-shot lid open) during in-flight .disabling(.timer) never leaks timerRetryAt or emits timerOffFailed on failure
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.deadline = 5000; s.timerTotalDuration = 60
        s.battery = BatteryReading(onBattery: false, percent: 100)
        let useOneShot = rng.bool()
        if useOneShot { s.autoOffOnLidOpen = true; s.lidClosed = true; s.lidClosedSeenWhileArmed = true }
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .timerTick, now: 5000, sink: &fx)
        guard case .disabling(.timer, _)? = s.op else {
            propertyFailure = "B39 setup failed to reach .disabling(.timer)"; return
        }
        if useOneShot {
            StayLidCore.reduceInto(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: 5001, sink: &fx)
        } else {
            StayLidCore.reduceInto(&s, event: .cancelTimer, now: 5001, sink: &fx)
        }
        guard s.deadline == nil else {
            propertyFailure = "B39 setup failed to clear deadline before disableCompleted"; return
        }
        let failFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 5002)
        guard s.timerRetryAt == nil && !failFx.contains(.notify(.timerOffFailed)) else {
            propertyFailure = "B39 VIOLATED: failed timer disable after cancel/lid-open leaked timerRetryAt or timerOffFailed"; return
        }
        helperChecks += 1
    }
    // B40 (I49): pendingDimAt never persists when !canDimNow across lidChanged/lidTick/wake/displayWake/backlightDimResult
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.lidClosed = true; s.clamshellCausesSleep = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.pendingDimAt = 5000.5
        var fx = EffectMask()
        switch rng.int(5) {
        case 0: StayLidCore.reduceInto(&s, event: .lidChanged(closed: true, clamshellCausesSleep: false), now: 5000.2, sink: &fx)
        case 1: StayLidCore.reduceInto(&s, event: .lidTick(lidClosed: true, clamshellCausesSleep: false), now: 5000.2, sink: &fx)
        case 2: StayLidCore.reduceInto(&s, event: .wake(sleepDisabled: true, battery: s.battery, thermal: .nominal, lidClosed: false, ruleAvailable: true), now: 5000.2, sink: &fx)
        case 3: StayLidCore.reduceInto(&s, event: .displayWake(lidClosed: false), now: 5000.2, sink: &fx)
        default: StayLidCore.reduceInto(&s, event: .backlightDimResult(ok: true), now: 5000.2, sink: &fx)
        }
        guard !s.canDimNow && s.pendingDimAt == nil else {
            propertyFailure = "B40 VIOLATED: stale pendingDimAt persisted while !canDimNow"; return
        }
        helperChecks += 1
    }
    // B41 (I51): keepDisplayAwakeWhileOpen holds display assertion only when on + open + undimmed, and releases immediately on any disqualifying transition or stale callback
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.keepDisplayAwakeWhileOpen = true; s.displayAssertionHeld = true
        s.lidClosed = false; s.battery = BatteryReading(onBattery: false, percent: 100)
        var fx = EffectMask()
        switch rng.int(6) {
        case 0: StayLidCore.reduceInto(&s, event: .lidChanged(closed: true, clamshellCausesSleep: rng.bool()), now: 5000, sink: &fx)
        case 1: StayLidCore.reduceInto(&s, event: .requestManualDim, now: 5000, sink: &fx)
        case 2: StayLidCore.reduceInto(&s, event: .setKeepDisplayAwakeWhileOpen(false), now: 5000, sink: &fx)
        case 3: StayLidCore.reduceInto(&s, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 5000, sink: &fx)
        case 4: StayLidCore.reduceInto(&s, event: .uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), now: 5000, sink: &fx)
        default:
            s.lidClosed = true // simulate out-of-band hardware sampling before a non-lid event
            StayLidCore.reduceInto(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 5000, sink: &fx)
        }
        guard !s.shouldHoldDisplayAssertion && !s.displayAssertionHeld && fx.has(EffectMask.releaseDisplayAssertion) else {
            propertyFailure = "B41 VIOLATED: displayAssertionHeld was not released when shouldHoldDisplayAssertion became false"; return
        }
        var lateFx = EffectMask()
        StayLidCore.reduceInto(&s, event: .displayAssertionResult(held: true), now: 5001, sink: &lateFx)
        guard !s.displayAssertionHeld && lateFx.has(EffectMask.releaseDisplayAssertion) else {
            propertyFailure = "B41 VIOLATED: stale displayAssertionResult(true) leaked displayAssertionHeld"; return
        }
        helperChecks += 1
    }
    // B42: Synchronous open-lid watcher callback between enableCompleted(manualDim) and backlightDimResult(true) never cancels blackout or acquires display assertion
    for _ in 0..<500 {
        var s = StayLidState()
        s.keepDisplayAwakeWhileOpen = rng.bool()
        s.lidClosed = false
        s.clamshellCausesSleep = rng.bool()
        s.battery = BatteryReading(onBattery: false, percent: 100)
        _ = StayLidCore.reduce(&s, event: .requestEnable(safetyConsent: false, timerDuration: nil, manualDim: true), now: 5000)
        let enFx = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
        let openFx = StayLidCore.reduce(&s, event: .lidChanged(closed: false, clamshellCausesSleep: s.clamshellCausesSleep), now: 5001)
        let dimFx = StayLidCore.reduce(&s, event: .backlightDimResult(ok: true), now: 5001)
        guard enFx.contains(.dimBacklight) && !enFx.contains(.acquireDisplayAssertion)
            && !openFx.contains(.acquireDisplayAssertion) && !dimFx.contains(.acquireDisplayAssertion)
            && s.manualDimActive && s.backlightDimmed
            && !s.displayAssertionHeld && !dimFx.contains(.restoreBacklight(wakeDisplay: true)) else {
            propertyFailure = "B42 VIOLATED: synchronous open-lid callback during manual-dim enable canceled blackout or acquired display assertion"; return
        }
        helperChecks += 1
    }
    // B43: Safety-triggered disable never acquires display assertion while busy, and failed disable reacquires when still eligible
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.keepDisplayAwakeWhileOpen = true; s.lidClosed = false
        s.thermalGuardEnabled = true; s.batteryThreshold = 20
        let useThermal = rng.bool()
        if useThermal {
            s.thermal = .critical; s.battery = BatteryReading(onBattery: false, percent: 100)
        } else {
            s.thermal = .nominal; s.battery = BatteryReading(onBattery: true, percent: 10)
        }
        let syncFx = StayLidCore.reduce(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: true), now: 5000)
        guard s.isBusy && !syncFx.contains(.acquireDisplayAssertion) && !s.displayAssertionHeld else {
            propertyFailure = "B43a VIOLATED: safety-triggered disable acquired display assertion while busy"; return
        }
        // Recover safety condition before failed disable completes -> eligible session must reacquire display assertion
        s.thermal = .nominal; s.battery = BatteryReading(onBattery: false, percent: 100)
        let failFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: 5001)
        guard !s.isBusy && s.isOn && failFx.contains(.acquireDisplayAssertion) else {
            propertyFailure = "B43b VIOLATED: failed disable did not reacquire display assertion for eligible session"; return
        }
        helperChecks += 1
    }
    // B44: doExit releases display assertion strictly before syncDisableSleepOnExit, and wake emits at most one acquireDisplayAssertion
    for _ in 0..<500 {
        let interactive = rng.bool()
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.keepDisplayAwakeWhileOpen = true; s.displayAssertionHeld = true; s.lidClosed = false
        s.battery = BatteryReading(onBattery: false, percent: 100)
        let exitFx = StayLidCore.reduce(&s, event: .exitCleanup(interactive: interactive, beforeCleanupSleepDisabled: true), now: 5000)
        let relIdx = exitFx.firstIndex(of: .releaseDisplayAssertion) ?? 999
        let syncIdx = exitFx.firstIndex(of: .syncDisableSleepOnExit(interactive: interactive)) ?? -1
        guard relIdx < syncIdx else {
            propertyFailure = "B44a VIOLATED: doExit did not release display assertion before syncDisableSleepOnExit"; return
        }
        var sWake = StayLidState()
        sWake.isOn = true; sWake.userHeld = true; sWake.keepDisplayAwakeWhileOpen = true; sWake.lidClosed = false
        let ac = BatteryReading(onBattery: false, percent: 100); sWake.battery = ac
        let wakeFx = StayLidCore.reduce(&sWake, event: .wake(sleepDisabled: true, battery: ac, thermal: .nominal, lidClosed: false, ruleAvailable: true), now: 5010)
        guard wakeFx.filter({ $0 == .acquireDisplayAssertion }).count == 1 else {
            propertyFailure = "B44b VIOLATED: wake emitted duplicate or missing acquireDisplayAssertion"; return
        }
        helperChecks += 1
    }
    // B45 (I53): Interactive exitCleanup while already terminating with a valid DailySchedule never restarts powerWatcherActive
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.powerWatcherActive = true
        s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: rng.bool())
        var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .powerOffRequested(beforeCleanupSleepDisabled: rng.bool()), now: 5000, sink: &fx)
        StayLidCore.reduceInto(&s, event: .exitCleanup(interactive: true, beforeCleanupSleepDisabled: rng.bool()), now: 5001, sink: &fx)
        guard s.terminating && !s.powerWatcherActive && !s.lidWatcherActive else {
            propertyFailure = "B45 VIOLATED: exitCleanup while terminating restarted powerWatcherActive"; return
        }
        helperChecks += 1
    }
    // B46 (I56): doExit resets dimFailures to 0, and backlightDimResult(false) while off or terminating never increments dimFailures
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.dimFailures = 1 + rng.int(StayLidState.maxDimFailures)
        var fx = EffectMask()
        if rng.bool() {
            StayLidCore.reduceInto(&s, event: .powerOffRequested(beforeCleanupSleepDisabled: true), now: 5000, sink: &fx)
        } else {
            StayLidCore.reduceInto(&s, event: .exitCleanup(interactive: rng.bool(), beforeCleanupSleepDisabled: true), now: 5000, sink: &fx)
        }
        guard s.dimFailures == 0 else {
            propertyFailure = "B46a VIOLATED: doExit failed to reset dimFailures"; return
        }
        StayLidCore.reduceInto(&s, event: .backlightDimResult(ok: false), now: 5001, sink: &fx)
        guard s.dimFailures == 0 else {
            propertyFailure = "B46b VIOLATED: late backlightDimResult(false) while terminating incremented dimFailures"; return
        }
        // Also verify off/non-terminating ignores failure and active state caps at maxDimFailures
        var sOff = StayLidState()
        StayLidCore.reduceInto(&sOff, event: .backlightDimResult(ok: false), now: 5002, sink: &fx)
        var sCap = StayLidState()
        sCap.isOn = true; sCap.userHeld = true; sCap.dimFailures = StayLidState.maxDimFailures
        StayLidCore.reduceInto(&sCap, event: .backlightDimResult(ok: false), now: 5002, sink: &fx)
        guard sOff.dimFailures == 0 && sCap.dimFailures == StayLidState.maxDimFailures else {
            propertyFailure = "B46c VIOLATED: dimFailures off-state guard or maxDimFailures cap failed"; return
        }
        helperChecks += 1
    }
    // B47: Differential oracle — parseDurationSeconds fast path matches parseDurationSecondsReference
    do {
        let secCases = [
            "", "   \t\n ", "0", "0s", "0m", "0h", "-5", "+0", "+45", "+", "+1s", "1", "60", "600", "14400", "999999",
            "99999999999999999999", "99999999999999999999s", "1h30m15s", " 2M10S ", "1h30", "s", "m", "h", "1ms", "1m 30s",
            "1x", "abc", "\u{00A0}30s", "1\u{0660}s", "+1234567890123456789012345"
        ]
        for s in secCases {
            for cap in [0, 600, 14400] {
                guard StayLidCore.parseDurationSeconds(s, maxSeconds: cap) == StayLidCore.parseDurationSecondsReference(s, maxSeconds: cap) else {
                    propertyFailure = "B47a parseDurationSeconds mismatch for \(s.debugDescription) cap=\(cap)"; return
                }
                helperChecks += 1
            }
        }
        let secChars: [Character] = ["0", "1", "5", "9", "h", "H", "m", "M", "s", "S", " ", "\t", "+", "-", "x", "\u{00A0}"]
        for _ in 0..<2_000 {
            let n = rng.int(10)
            var s = ""; s.reserveCapacity(n)
            for _ in 0..<n { s.append(secChars[rng.int(secChars.count)]) }
            let cap = [60, 600, 14400][rng.int(3)]
            guard StayLidCore.parseDurationSeconds(s, maxSeconds: cap) == StayLidCore.parseDurationSecondsReference(s, maxSeconds: cap) else {
                propertyFailure = "B47b random parseDurationSeconds mismatch for \(s.debugDescription)"; return
            }
            helperChecks += 1
        }
    }
    // B48 (I59/I61): Safety trip during linger clears cliLingerDeadline immediately and never enters safety pause without a real owner
    for _ in 0..<1_000 {
        var s = StayLidState()
        s.isOn = true; s.cliLingerDeadline = 5060; s.lidClosed = true; s.lidClosedSeenDuringLinger = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.batteryThreshold = 20; s.thermalGuardEnabled = true
        let useBat = rng.bool()
        let fx1 = StayLidCore.reduce(&s, event: useBat ? .batteryChanged(BatteryReading(onBattery: true, percent: 10), ruleAvailable: true) : .thermalChanged(.critical, ruleAvailable: true), now: 5010)
        guard !s.isCliLingering && fx1.contains(.setSleepDisabled(false)) else {
            propertyFailure = "B48a VIOLATED: safety trip did not clear linger before disabling"; return
        }
        let fx2 = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 5011)
        guard !s.isOn && !s.isPaused && !s.isCliLingering && fx2.contains(.sleepNow) else {
            propertyFailure = "B48b VIOLATED: linger safety trip entered pause or skipped sleepNow"; return
        }
        helperChecks += 1
    }
    // B49 (I62): Manual Off during in-flight enable or automatic disable never emits automatic sleepNow
    for _ in 0..<1_000 {
        var s = StayLidState(); s.lidClosed = true; s.battery = BatteryReading(onBattery: false, percent: 90)
        if rng.bool() {
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true), now: 5000)
            _ = StayLidCore.reduce(&s, event: .requestDisable, now: 5001)
            let enFx = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5002)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 5003)
            guard enFx.contains(.setSleepDisabled(false)) && !disFx.contains(.sleepNow) && !s.isOn else {
                propertyFailure = "B49a VIOLATED: manual Off during enable emitted sleepNow or stayed on"; return
            }
        } else {
            s.isOn = true; s.cliLeaseCount = 1
            let reasons: [OffReason] = [.cli, .schedule, .timer, .battery, .thermal, .lidOpened]
            s.op = .disabling(reason: reasons[rng.int(reasons.count)], thresholdAtStart: 20)
            _ = StayLidCore.reduce(&s, event: .requestDisable, now: 5001)
            let disFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 5002)
            guard !disFx.contains(.sleepNow) && !s.isOn && s.cliLeaseCount == 0 else {
                propertyFailure = "B49b VIOLATED: manual Off during automatic disable emitted sleepNow"; return
            }
        }
        helperChecks += 1
    }
    // B50 (I63): Ownerless disable failures across all non-user reasons never synthesize userHeld and cap retries at maxOwnerlessDisableRetries
    for _ in 0..<500 {
        let reasons: [OffReason] = [.cli, .lidOpened, .schedule, .battery, .thermal]
        var s = StayLidState(); s.isOn = true; s.battery = BatteryReading(onBattery: false, percent: 90)
        s.op = .disabling(reason: reasons[rng.int(reasons.count)], thresholdAtStart: 20)
        var t: TimeInterval = 5000
        for step in 1...6 {
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: t)
            guard !s.userHeld && s.isRecoveringOwnerlessDisable && s.disableRetryAttempt == min(step, StayLidState.maxOwnerlessDisableRetries) else {
                propertyFailure = "B50 VIOLATED at step \(step): synthesized userHeld or unbounded retries"; return
            }
            if let due = s.disableRetryAt {
                t = due
                _ = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: t)
                t += 1
            } else {
                guard step > StayLidState.maxOwnerlessDisableRetries else {
                    propertyFailure = "B50 VIOLATED: stopped retrying early at step \(step)"; return
                }
                break
            }
        }
        helperChecks += 1
    }
    // B51 (I64/I66): wakeHoldStarted always fails closed whenever any pre-enable gate fails (unconfirmed AC, watchdog failure, serious/critical thermal, unreadable battery, busy, or already wakeHoldActive)
    for _ in 0..<1_000 {
        var s = StayLidState()
        let acBat = BatteryReading(onBattery: false, percent: 100)
        s.battery = rng.int(4) == 0 ? nil : (rng.bool() ? acBat : BatteryReading(onBattery: true, percent: 90))
        s.batteryThreshold = [0, 20, 100][rng.int(3)]
        s.confirmedAC = (s.battery?.onBattery != true) && rng.bool()
        s.thermal = ThermalLevel.allCases[rng.int(4)]
        let startBusy = rng.int(4) == 0
        let startAlreadyWake = !startBusy && s.confirmedAC && rng.int(4) == 0
        if startBusy {
            s.op = .enabling(safetyConsent: false, fromPause: nil, silentResume: true, attempt: 0, allowImmediateResume: false)
        } else if startAlreadyWake {
            s.isOn = true; s.wakeHoldActive = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        }
        let wd = rng.bool(), rule = rng.bool()
        let expectOK = !startBusy && !startAlreadyWake && s.confirmedAC && wd && rule && (s.thermal == .nominal || s.thermal == .fair) && (s.batteryThreshold == 0 || s.battery != nil) && !s.needsLowBatteryConsent()
        let fx = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: rule, watchdogArmed: wd), now: 5000)
        if expectOK {
            guard s.wakeHoldActive && fx.contains(.setSleepDisabled(true)) else {
                propertyFailure = "B51a VIOLATED: valid wakeHoldStarted was rejected"; return
            }
        } else if !startAlreadyWake {
            guard !s.wakeHoldActive && !fx.contains(.setSleepDisabled(true)) else {
                propertyFailure = "B51b VIOLATED: invalid wakeHoldStarted failed open"; return
            }
        } else {
            guard !fx.contains(.setSleepDisabled(true)) else {
                propertyFailure = "B51c VIOLATED: duplicate wakeHoldStarted re-enabled while active"; return
            }
        }
        helperChecks += 1
    }
    // B52 (I65/I67): Loss of confirmedAC (unplug or providing == nil) immediately revokes wakeHoldActive, inherited AC-scoped CLI leases, and AC-scoped linger (emitting dropAcScopedWakeLeases)
    for _ in 0..<1_000 {
        var s = StayLidState(); s.lidClosed = true
        s.battery = BatteryReading(onBattery: false, percent: 95); s.confirmedAC = true
        let mode = rng.int(3)
        if mode == 0 {
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
        } else if mode == 1 {
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 5002)
        } else {
            // Standalone AC-scoped lease -> clean final release -> AC-scoped linger
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: 5002)
            guard s.isCliLingering && s.cliLingerAcScoped else {
                propertyFailure = "B52 setup VIOLATED: failed to create AC-scoped linger"; return
            }
        }
        let lossEv: StayLidEvent = rng.bool()
            ? .batteryChanged(BatteryReading(onBattery: false, percent: 95), ruleAvailable: true, confirmedAC: false)
            : .batteryChanged(BatteryReading(onBattery: true, percent: 95), ruleAvailable: true, confirmedAC: false)
        let hadScopedLeases = s.acScopedCliLeaseCount > 0
        let fx = StayLidCore.reduce(&s, event: lossEv, now: 5010)
        guard !s.wakeHoldActive && s.acScopedCliLeaseCount == 0 && s.cliLeaseCount == 0
                && !s.confirmedAC && !s.cliLingerAcScoped && fx.contains(.setSleepDisabled(false))
                && (!hadScopedLeases || fx.contains(.dropAcScopedWakeLeases)) else {
            propertyFailure = "B52 VIOLATED: AC loss failed to revoke wake ownership or evict inherited leases"
            return
        }
        helperChecks += 1
    }
    // B53 (I64/I65): Thermal critical during wakeHold or AC-scoped leases revokes, evicts, disables & sleeps independently of legacy thermalGuardEnabled
    for _ in 0..<500 {
        var s = StayLidState(); s.lidClosed = true; s.thermalGuardEnabled = rng.bool()
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let mode = rng.int(3)
        if mode == 0 {
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
        } else if mode == 1 {
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 5002)
        } else {
            _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: 5000)
            _ = StayLidCore.reduce(&s, event: .enableCompleted(ok: true), now: 5001)
        }
        let hadScopedLeases = s.acScopedCliLeaseCount > 0
        let tripFx = StayLidCore.reduce(&s, event: .thermalChanged(.critical, ruleAvailable: true), now: 5005)
        let doneFx = StayLidCore.reduce(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 5006)
        guard tripFx.contains(.setSleepDisabled(false)),
              !hadScopedLeases || tripFx.contains(.dropAcScopedWakeLeases),
              !s.isOn && !s.isPaused && !s.wakeHoldActive && s.acScopedCliLeaseCount == 0 && doneFx.contains(.sleepNow) else {
            propertyFailure = "B53 VIOLATED: thermal trip failed to revoke, disable, or sleep"
            return
        }
        helperChecks += 1
    }
    // MARK: Historical Bug-to-Property Regression Suite (B54–B63)
    // B54: Timer expiry with concurrent CLI/schedule/wake owners clears timer without disabling; without concurrent owners starts .disabling(.timer)
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.shouldRestoreOnLaunch = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        s.deadline = 5000; s.timerTotalDuration = 60
        let hasCli = rng.bool(), hasSched = rng.bool(), hasWake = rng.bool()
        if hasCli { s.cliLeaseCount = 1 + rng.int(3) }
        if hasSched { s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true); s.currentScheduleWindowID = 1; s.scheduleHeldWindowID = 1 }
        if hasWake { s.wakeHoldActive = true }
        let fx = StayLidCore.reduce(&s, event: .timerTick, now: 5000)
        if hasCli || hasSched || hasWake {
            guard s.isOn && !s.isBusy && !s.userHeld && s.deadline == nil && !fx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B54 VIOLATED: timer expiry disabled sleep despite concurrent owner"; return
            }
        } else {
            guard case .disabling(.timer, _)? = s.op, fx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B54 VIOLATED: timer expiry without concurrent owner failed to disable"; return
            }
        }
        helperChecks += 1
    }
    // B55: cancelCliLinger (idle-only Off) rejected whenever any real owner exists; accepted during linger or ownerless recovery
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let mode = rng.int(5)
        if mode == 0 { s.userHeld = true }
        else if mode == 1 { s.cliLeaseCount = 1 }
        else if mode == 2 { s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true); s.currentScheduleWindowID = 1; s.scheduleHeldWindowID = 1 }
        else if mode == 3 { s.wakeHoldActive = true }
        else if rng.bool() { s.cliLingerDeadline = 5060 }
        else { s.ownerlessDisableFailedReason = .cli; s.disableRetryAttempt = 1; s.disableRetryAt = 5005 }
        let fx = StayLidCore.reduce(&s, event: .cancelCliLinger, now: 5000)
        if mode < 4 {
            guard !s.isBusy && !fx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B55 VIOLATED: cancelCliLinger disabled despite active owner (mode=\(mode))"; return
            }
        } else {
            guard case .disabling(.cli, _)? = s.op, s.cliLingerDeadline == nil, fx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B55 VIOLATED: cancelCliLinger failed to disable idle linger/recovery"; return
            }
        }
        helperChecks += 1
    }
    // B56: disableSkippedDueToAdmission never leaves phantom ownerless isOn; user disable always retries
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = rng.bool()
        let reasons: [OffReason] = [.user, .cli, .timer, .schedule, .lidOpened, .wakeHold]
        let r = reasons[rng.int(reasons.count)]
        s.op = .disabling(reason: r, thresholdAtStart: 20)
        let activeCli = rng.int(3), acScoped = activeCli > 0 ? rng.int(activeCli + 1) : 0
        let fx = StayLidCore.reduce(&s, event: .disableSkippedDueToAdmission(activeCliLeaseCount: activeCli, ruleAvailable: true, acScopedCount: acScoped), now: 5000)
        if r == .user {
            guard case .disabling(.user, _)? = s.op, fx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B56 VIOLATED: user disable skipped did not re-issue user disable"; return
            }
        } else {
            guard !(s.isOn && !s.isBusy && !s.wantsAwake) else {
                propertyFailure = "B56 VIOLATED: disableSkippedDueToAdmission left phantom ownerless isOn"; return
            }
        }
        helperChecks += 1
    }
    // B57: Monotonic linger clock immunity across arbitrary wall-clock jumps
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.cliLeaseCount = 1; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let wall0: TimeInterval = 1_700_000_000
        let mono0: TimeInterval = 10_000
        let lingerSec = TimeInterval(10 + rng.int(590))
        let beforeRelease = s
        let release = StayLidEvent.cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: lingerSec)
        var releaseEffects = EffectMask()
        StayLidCore.reduceInto(&s, event: release, now: wall0, lingerNow: mono0, sink: &releaseEffects)
        let releaseCode = checkStepInvariantsCode(before: beforeRelease, event: release, after: s, fx: releaseEffects, now: wall0, lingerNow: mono0)
        guard releaseCode == 0 else { propertyFailure = "B57 VIOLATED: \(invariantMessage(releaseCode))"; return }
        guard let dl = s.cliLingerDeadline, dl == mono0 + lingerSec else {
            propertyFailure = "B57 VIOLATED: linger deadline not anchored to monotonic clock"; return
        }
        let wallJump = wall0 + Double(rng.int(172_800) - 86_400)
        _ = StayLidCore.reduce(&s, event: .cliLingerTick, now: wallJump, lingerNow: mono0 + lingerSec - 1)
        guard s.isOn && !s.isBusy && s.isCliLingering else {
            propertyFailure = "B57 VIOLATED: wall-clock jump prematurely expired monotonic linger"; return
        }
        let fxExp = StayLidCore.reduce(&s, event: .cliLingerTick, now: wall0 - 86_400, lingerNow: mono0 + lingerSec)
        guard case .disabling(.cli, _)? = s.op, !s.isCliLingering, fxExp.contains(.setSleepDisabled(false)) else {
            propertyFailure = "B57 VIOLATED: monotonic deadline expiry failed under backward wall jump"; return
        }
        helperChecks += 1
    }
    // B58: Ownerless disable failure retry backoff monotonicity & retry cap
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let reasons: [OffReason] = [.cli, .timer, .schedule, .lidOpened, .wakeHold]
        let r = reasons[rng.int(reasons.count)]
        s.op = .disabling(reason: r, thresholdAtStart: 20)
        var t: TimeInterval = 5000
        for expectedAttempt in 1...StayLidState.maxOwnerlessDisableRetries {
            _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: t)
            guard !s.userHeld && s.isOn && s.disableRetryAttempt == expectedAttempt && s.ownerlessDisableFailedReason == r else {
                propertyFailure = "B58 VIOLATED: attempt \(expectedAttempt) state mismatch"; return
            }
            let expectedBackoff = StayLidState.ownerlessDisableBackoff[expectedAttempt - 1]
            guard let retryAt = s.disableRetryAt, abs((retryAt - t) - expectedBackoff) < 1e-6 else {
                propertyFailure = "B58 VIOLATED: backoff mismatch at attempt \(expectedAttempt)"; return
            }
            t = retryAt
            let rfx = StayLidCore.reduce(&s, event: .disableRetryFired(ruleAvailable: true), now: t)
            guard case .disabling(r, _)? = s.op, rfx.contains(.setSleepDisabled(false)) else {
                propertyFailure = "B58 VIOLATED: retry did not re-issue disable at attempt \(expectedAttempt)"; return
            }
        }
        // Final failure after all maxOwnerlessDisableRetries exhausted stops scheduling further retries
        _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: t)
        guard !s.userHeld && s.isOn && s.disableRetryAttempt == StayLidState.maxOwnerlessDisableRetries && s.disableRetryAt == nil else {
            propertyFailure = "B58 VIOLATED: final retry failure did not stop scheduling retries"; return
        }
        helperChecks += 1
    }
    // B59 (I69): Unconfirmed enable rollback enters ownerless recovery and never adopts userHeld
    for _ in 0..<500 {
        var s = StayLidState()
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let wakeScoped = rng.bool()
        if wakeScoped {
            _ = StayLidCore.reduce(&s, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 5000)
        } else {
            _ = StayLidCore.reduce(&s, event: .requestEnable(safetyConsent: false, timerDuration: 60), now: 5000)
        }
        let before = s; var fx = EffectMask()
        StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false, rollbackConfirmed: false), now: 5001, sink: &fx)
        let vc = checkStepInvariantsCode(before: before, event: .enableCompleted(ok: false, rollbackConfirmed: false), after: s, fx: fx, now: 5001)
        guard vc == 0 && s.isOn && s.isRecoveringOwnerlessDisable && !s.userHeld && !s.wakeHoldActive else {
            propertyFailure = "B59 VIOLATED (code=\(vc)): unconfirmed rollback recovery invariant failed"; return
        }
        helperChecks += 1
    }
    // B60: hardwareSampled & batteryChanged fail-closed confirmedAC resolution
    for _ in 0..<1_000 {
        var s = StayLidState(); s.confirmedAC = rng.bool()
        let onBat = rng.bool()
        let bat: BatteryReading? = rng.int(4) == 0 ? nil : BatteryReading(onBattery: onBat, percent: 50 + rng.int(50))
        let explicit = rng.bool()
        _ = StayLidCore.reduce(&s, event: .hardwareSampled(battery: bat, thermal: .nominal, confirmedAC: explicit, lidClosed: false, clamshellCausesSleep: true, ruleAvailable: true), now: 5000)
        let expected = explicit && (bat?.onBattery != true)
        guard s.confirmedAC == expected else {
            propertyFailure = "B60 VIOLATED: hardwareSampled confirmedAC=\(s.confirmedAC) expected=\(expected)"; return
        }
        let batteryConfirmation: Bool? = rng.bool() ? explicit : nil
        _ = StayLidCore.reduce(&s, event: .batteryChanged(bat, ruleAvailable: true, confirmedAC: batteryConfirmation), now: 5001)
        guard s.confirmedAC == (batteryConfirmation == true && bat?.onBattery != true) else {
            propertyFailure = "B60 VIOLATED: batteryChanged accepted unconfirmed AC"; return
        }
        helperChecks += 1
    }
    // B61: Selective AC-scoped eviction preserves concurrent regular owners (user / schedule / regular CLI)
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.lidWatcherActive = true; s.powerWatcherActive = true
        s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        s.thermalGuardEnabled = false; s.batteryThreshold = 20
        s.wakeHoldActive = true; s.acScopedCliLeaseCount = 1
        let regOwner = rng.int(3); s.cliLeaseCount = regOwner == 2 ? 2 : 1
        if regOwner == 0 { s.userHeld = true }
        else if regOwner == 1 { s.schedule = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false); s.currentScheduleWindowID = 1; s.scheduleHeldWindowID = 1 }
        // regOwner == 2 relies on the 1 regular CLI lease (cliLeaseCount 2 - acScopedCliLeaseCount 1 == 1)
        let trig = rng.int(3)
        let ev: StayLidEvent = trig == 0 ? .powerConfirmationChanged(confirmedAC: false) : (trig == 1 ? .thermalChanged(.critical, ruleAvailable: true) : .batteryChanged(nil, ruleAvailable: true, confirmedAC: false))
        let fx = StayLidCore.reduce(&s, event: ev, now: 5010)
        guard !s.wakeHoldActive && s.acScopedCliLeaseCount == 0 && s.cliLeaseCount == (regOwner == 2 ? 1 : 0)
                && s.userHeld == (regOwner == 0) && s.scheduleHeldWindowID == (regOwner == 1 ? 1 : nil)
                && s.isOn && !s.isBusy && fx.contains(.dropAcScopedWakeLeases) && !fx.contains(.setSleepDisabled(false)) else {
            propertyFailure = "B61 VIOLATED: selective AC eviction corrupted regular owner (regOwner=\(regOwner), trig=\(trig))"; return
        }
        helperChecks += 1
    }
    // B62: Display assertion mutual exclusion with lid closed, manual dim, backlight dim, off, and terminating
    for _ in 0..<500 {
        var s = StayLidState()
        s.isOn = true; s.userHeld = true; s.keepDisplayAwakeWhileOpen = true
        s.lidWatcherActive = true; s.powerWatcherActive = true; s.lidClosed = false
        s.displayAssertionHeld = true; s.battery = BatteryReading(onBattery: false, percent: 100); s.confirmedAC = true
        let mode = rng.int(5)
        let ev: StayLidEvent
        switch mode {
        case 0: ev = .lidChanged(closed: true, clamshellCausesSleep: true, openToClosed: true)
        case 1: ev = .requestManualDim
        case 2: ev = .backlightDimResult(ok: true)
        case 3: ev = .exitCleanup(interactive: true, beforeCleanupSleepDisabled: true)
        default: ev = .setKeepDisplayAwakeWhileOpen(false)
        }
        let fx = StayLidCore.reduce(&s, event: ev, now: 5000)
        guard !s.displayAssertionHeld && fx.contains(.releaseDisplayAssertion) else {
            propertyFailure = "B62 VIOLATED: displayAssertionHeld not released on mode=\(mode)"; return
        }
        let staleFx = StayLidCore.reduce(&s, event: .displayAssertionResult(held: true), now: 5001)
        guard !s.displayAssertionHeld && staleFx.contains(.releaseDisplayAssertion) else {
            propertyFailure = "B62 VIOLATED: stale displayAssertionResult(true) not released immediately"; return
        }
        helperChecks += 1
    }
    // B63: 5,000 multi-timezone schedule and clock-deadline differential trials, including 1,000 duration and label trials.
    do {
        let tzIDs = ["America/New_York", "Europe/London", "Australia/Sydney", "Asia/Shanghai", "UTC", "Pacific/Auckland"]
        let dstAnchors: [TimeInterval] = [
            1_772_953_200, // 2026-03-08 US spring-forward
            1_774_746_000, // 2026-03-29 EU spring-forward
            1_775_350_800, // 2026-04-05 AU fall-back
            1_791_075_600, // 2026-10-04 AU spring-forward
            1_792_890_000, // 2026-10-25 EU fall-back
            1_793_512_800  // 2026-11-01 US fall-back
        ]
        let totalSamples = 5_000
        let perTZ = (totalSamples + tzIDs.count - 1) / tzIDs.count
        var lrng = SplitMix64(state: 0xB630_2026_1209)
        let durTokens = ["", " ", "0", "0s", "1", "90", "+45", "-5", "2h30m", "2h30m15s", "1H15M", "99999999999999999999", "1h2", "abc", " 45m "]
        var done = 0
        for tzID in tzIDs {
            guard let tz = TimeZone(identifier: tzID) else { continue }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
            for _ in 0..<perTZ {
                guard done < totalSamples else { break }
                let i = done; done += 1
                let base = (i % 3 == 0) ? dstAnchors[lrng.int(dstAnchors.count)] : (1_767_225_600 + Double(lrng.int(365 * 86_400)))
                let nowD = Date(timeIntervalSince1970: base + Double(lrng.int(259_200) - 129_600))
                let sched = DailySchedule(enabled: true, startMinute: lrng.int(1440), endMinute: lrng.int(1440), weekdayMask: 1 + lrng.int(127), acOnly: lrng.bool())
                let fastW = sched.activeWindowID(at: nowD, calendar: cal)
                let refW = sched.activeWindowIDReference(at: nowD, calendar: cal)
                guard fastW == refW else {
                    propertyFailure = "B63 VIOLATED: activeWindowID fast=\(String(describing: fastW)) != ref=\(String(describing: refW)) tz=\(tzID)"; return
                }
                let fastD = sched.nextBoundaryDelay(at: nowD, calendar: cal)
                let refD = sched.nextBoundaryDelayReference(at: nowD, calendar: cal)
                if let fd = fastD, let rd = refD {
                    guard abs(fd - rd) < 1e-6 else {
                        propertyFailure = "B63 VIOLATED: nextBoundaryDelay fast=\(fd) != ref=\(rd) tz=\(tzID)"; return
                    }
                } else if (fastD == nil) != (refD == nil) {
                    propertyFailure = "B63 VIOLATED: nextBoundaryDelay nil mismatch tz=\(tzID)"; return
                }
                let h = lrng.int(24), m = lrng.int(60)
                let dlFast = StayLidCore.deadlineForClockTime(hour: h, minute: m, now: nowD, calendar: cal)
                let dlRef = StayLidCore.deadlineForClockTimeReference(hour: h, minute: m, now: nowD, calendar: cal)
                guard abs(dlFast.timeIntervalSince(dlRef)) < 1e-6 else {
                    propertyFailure = "B63 VIOLATED: deadlineForClockTime fast=\(dlFast) != ref=\(dlRef) tz=\(tzID)"; return
                }
                if i < 1_000 {
                    let raw = durTokens[lrng.int(durTokens.count)]
                    guard StayLidCore.parseDurationMinutes(raw) == StayLidCore.parseDurationMinutesReference(raw),
                          StayLidCore.parseDurationSeconds(raw) == StayLidCore.parseDurationSecondsReference(raw) else {
                        propertyFailure = "B63 VIOLATED: duration differential mismatch on '\(raw)'"; return
                    }
                    let rawLbl = (i % 2 == 0) ? "  build\t\n\u{0007}job-\(i)  " : "   \u{0000}\u{001F}   "
                    guard StayLidCore.sanitizeLeaseLabel(rawLbl) == StayLidCore.sanitizeLeaseLabelReference(rawLbl) else {
                        propertyFailure = "B63 VIOLATED: sanitizeLeaseLabel differential mismatch"; return
                    }
                }
                helperChecks += 3
            }
        }
    }
}

// MARK: - Part 3: Multi-Core Bit-Packed BFS Model Check (Canonical Abstraction)

struct FlatUInt64Set {
    var keys: UnsafeMutablePointer<UInt64>
    var mask: Int
    var count = 0
    static let emptyKey: UInt64 = ~0

    init(capacityPow2: Int) {
        var cap = 1024; while cap < capacityPow2 { cap <<= 1 }
        mask = cap - 1
        keys = .allocate(capacity: cap)
        keys.initialize(repeating: Self.emptyKey, count: cap)
    }
    func destroy() { keys.deallocate() }

    @inline(__always) static func mix(_ k: UInt64) -> UInt64 {
        var z = k &+ 0x9e3779b97f4a7c15
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        return z ^ (z >> 27)
    }

    @inline(__always) private func hash(_ k: UInt64) -> Int {
        Int(truncatingIfNeeded: Self.mix(k)) & mask
    }

    private mutating func grow() {
        let oldCap = mask + 1, newCap = oldCap << 1, newMask = newCap - 1
        let nk = UnsafeMutablePointer<UInt64>.allocate(capacity: newCap)
        nk.initialize(repeating: Self.emptyKey, count: newCap)
        for i in 0..<oldCap {
            let k = keys[i]
            if k != Self.emptyKey {
                var idx = Int(truncatingIfNeeded: Self.mix(k)) & newMask
                while nk[idx] != Self.emptyKey { idx = (idx + 1) & newMask }
                nk[idx] = k
            }
        }
        keys.deallocate(); keys = nk; mask = newMask
    }

    @inline(__always) func contains(_ key: UInt64, mixed: UInt64) -> Bool {
        var idx = Int(truncatingIfNeeded: mixed) & mask
        while true {
            let cur = keys[idx]
            if cur == Self.emptyKey { return false }
            if cur == key { return true }
            idx = (idx + 1) & mask
        }
    }

    @inline(__always) func contains(_ key: UInt64) -> Bool {
        contains(key, mixed: Self.mix(key))
    }

    @inline(__always) mutating func insert(_ key: UInt64) -> Bool {
        if (count + 1) * 10 >= (mask + 1) * 7 { grow() }
        var idx = hash(key)
        while true {
            let cur = keys[idx]
            if cur == Self.emptyKey { keys[idx] = key; count += 1; return true }
            if cur == key { return false }
            idx = (idx + 1) & mask
        }
    }
}

@inline(__always)
func decodeOffReason(_ idx: UInt64) -> OffReason {
    switch idx {
    case 0: return .user
    case 1: return .timer
    case 2: return .battery
    case 3: return .thermal
    case 4: return .lidOpened
    case 5: return .schedule
    case 6: return .cli
    default: return .wakeHold
    }
}

/// Canonical abstraction bit-packer (51 bits). An abstraction, not a mathematical bisimulation:
/// thresholds are {0, 20, AC-Only}, battery is {AC, <=20, 21-24, >=25, unreadable}, times are none/due/future.
@inline(__always)
func packCanonical(_ s: StayLidState, at eventTime: TimeInterval, includeThermalAndAcOnly: Bool) -> UInt64 {
    if s.uninstalled { return (1 << 2) | (s.backlightDimmed ? (1 << 22) : 0) }
    var k: UInt64 = 0
    if s.isOn { k |= 1 << 0 }
    if s.terminating { k |= 1 << 1 }
    if s.userQuit { k |= 1 << 3 }
    if s.shouldRestoreOnLaunch { k |= 1 << 4 }
    let prCode: UInt64 = s.pauseReason == nil ? 0 : (s.pauseReason == .battery ? 1 : 2)
    k |= prCode << 5
    var opCode: UInt64 = 0
    if let op = s.op {
        switch op {
        case .enabling(let consent, let fp, let silent, let att, let imm, let thermConsent, _):
            let fpC: UInt64 = fp == nil ? 0 : (fp == .battery ? 1 : 2)
            let attC = UInt64(min(3, max(0, att)))
            opCode = 1 + (consent ? 1 : 0) + (imm ? 2 : 0) + (silent ? 4 : 0) + fpC * 8 + attC * 24
            if thermConsent { k |= 1 << 49 }
        case .disabling(let reason, let th):
            let rC: UInt64 = { switch reason { case .user: return 0; case .timer: return 1; case .battery: return 2; case .thermal: return 3; case .lidOpened: return 4; case .schedule: return 5; case .cli: return 6; case .wakeHold: return 7 } }()
            let thC: UInt64 = th == 0 ? 0 : (th == StayLidState.acOnlyThreshold ? 2 : 1)
            opCode = 97 + rC * 3 + thC
        }
    }
    if s.userHeld { k |= 1 << 50 }
    k |= (opCode & 0x7F) << 7
    @inline(__always) func tCode(_ t: TimeInterval?) -> UInt64 { t == nil ? 0 : (t! <= eventTime ? 1 : 2) }
    k |= tCode(s.deadline) << 14
    k |= tCode(s.pendingDimAt) << 16
    k |= tCode(s.timerRetryAt) << 18
    let ptCode: UInt64 = s.pendingTimerDeadlineOnEnable != nil ? tCode(s.pendingTimerDeadlineOnEnable) : (s.pendingTimerDurationOnEnable != nil ? 2 : 0)
    k |= ptCode << 20
    if s.backlightDimmed { k |= 1 << 22 }
    if s.idleAssertionHeld { k |= 1 << 23 }
    if s.lidWatcherActive { k |= 1 << 24 }
    if s.powerWatcherActive { k |= 1 << 25 }
    let thCode: UInt64 = s.batteryThreshold == 0 ? 0 : (includeThermalAndAcOnly && s.isAcOnly ? 2 : 1)
    if !s.isOn || thCode == 0 || s.batteryArmed { k |= 1 << 26 }
    if includeThermalAndAcOnly {
        if s.thermalGuardEnabled { k |= 1 << 28 }
        let thmCode: UInt64 = s.thermal == .critical ? 2 : (s.thermal == .serious ? 1 : 0)
        k |= thmCode << 40
        if !s.isOn || !s.thermalGuardEnabled || s.thermalArmed { k |= 1 << 27 }
    }
    if s.lidClosed == true { k |= 1 << 29 }
    if s.clamshellCausesSleep { k |= 1 << 30 }
    if s.ruleAvailable { k |= 1 << 31 }
    k |= thCode << 32
    let df: UInt64 = (!s.isOn || s.terminating || s.backlightDimmed) ? 0 : UInt64(min(s.dimFailures, StayLidState.maxDimFailures))
    k |= df << 34
    let batCode: UInt64
    if let b = s.battery {
        if !b.onBattery { batCode = 1 }
        else if thCode == 2 { batCode = 2 }
        else if b.percent <= 20 { batCode = 2 }
        else if b.percent < 25 { batCode = 3 }
        else { batCode = 4 }
    } else { batCode = 0 }
    k |= batCode << 37
    var prst: UInt64 = 0
    if let r = s.pendingRestore {
        let due: UInt64 = r.at <= eventTime ? 1 : 0
        let fpC: UInt64 = r.fromPause == nil ? 0 : (r.fromPause == .battery ? 1 : 2)
        let attC = UInt64(min(3, max(1, r.attempt)) - 1)
        prst = 1 + due + (r.immediate ? 2 : 0) + (r.silentResume ? 4 : 0) + fpC * 8 + attC * 24
    }
    k |= (prst & 0x7F) << 42
    @inline(__always) func rCode(_ r: OffReason?) -> UInt64 {
        guard let r = r else { return 0 }
        switch r { case .user: return 1; case .timer: return 2; case .battery: return 3; case .thermal: return 4; case .lidOpened: return 5; case .schedule: return 6; case .cli, .wakeHold: return 7 }
    }
    k |= rCode(s.ownerlessDisableFailedReason) << 51 // bits 51..53
    k |= tCode(s.disableRetryAt) << 54               // bits 54..55
    k |= UInt64(min(4, max(0, s.disableRetryAttempt))) << 56 // bits 56..58
    let uorC: UInt64 = s.unownedEnableReason == nil ? 0 : (s.unownedEnableReason == .user ? 1 : (s.unownedEnableReason == .cli ? 2 : (s.unownedEnableReason == .schedule ? 3 : 4)))
    k |= uorC << 59                                  // bits 59..61
    return k
}

@inline(__always)
func unpackCanonical(_ k: UInt64, origin: TimeInterval, includeThermalAndAcOnly: Bool) -> StayLidState {
    var s = StayLidState()
    if (k & (1 << 2)) != 0 {
        s.uninstalled = true; s.terminating = true; s.backlightDimmed = (k & (1 << 22)) != 0
        return s
    }
    s.isOn = (k & (1 << 0)) != 0
    s.terminating = (k & (1 << 1)) != 0
    s.powerOffToken = s.terminating ? 1 : 0
    s.userQuit = (k & (1 << 3)) != 0
    s.shouldRestoreOnLaunch = (k & (1 << 4)) != 0
    let prCode = (k >> 5) & 0x3
    s.pauseReason = prCode == 0 ? nil : (prCode == 1 ? .battery : .thermal)
    let opCode = (k >> 7) & 0x7F
    if opCode >= 1 && opCode <= 96 {
        let v = opCode - 1
        let consent = (v & 1) != 0, imm = (v & 2) != 0, silent = (v & 4) != 0
        let fpC = (v / 8) % 3, att = Int(v / 24)
        let fp: PauseReason? = fpC == 0 ? nil : (fpC == 1 ? .battery : .thermal)
        s.op = .enabling(safetyConsent: consent, fromPause: fp, silentResume: silent, attempt: att, allowImmediateResume: imm, thermalConsent: (k & (1 << 49)) != 0)
    } else if opCode >= 97 {
        let v = opCode - 97
        let rC = v / 3, thC = v % 3
        let reason: OffReason = { switch rC { case 0: return .user; case 1: return .timer; case 2: return .battery; case 3: return .thermal; case 4: return .lidOpened; case 5: return .schedule; default: return .cli } }()
        let th = thC == 0 ? 0 : (thC == 2 ? StayLidState.acOnlyThreshold : 20)
        s.op = .disabling(reason: reason, thresholdAtStart: th)
    }
    s.userHeld = (k & (1 << 50)) != 0
    @inline(__always) func unTime(_ c: UInt64, nom: TimeInterval) -> TimeInterval? { c == 0 ? nil : (c == 1 ? origin : origin + nom) }
    s.deadline = unTime((k >> 14) & 0x3, nom: 100)
    s.pendingDimAt = unTime((k >> 16) & 0x3, nom: 0.5)
    s.timerRetryAt = unTime((k >> 18) & 0x3, nom: 30)
    s.pendingTimerDeadlineOnEnable = unTime((k >> 20) & 0x3, nom: 100)
    s.backlightDimmed = (k & (1 << 22)) != 0
    s.idleAssertionHeld = (k & (1 << 23)) != 0
    s.lidWatcherActive = (k & (1 << 24)) != 0
    s.powerWatcherActive = (k & (1 << 25)) != 0
    s.batteryArmed = (k & (1 << 26)) != 0
    s.thermalArmed = includeThermalAndAcOnly ? ((k & (1 << 27)) != 0) : true
    s.thermalGuardEnabled = includeThermalAndAcOnly ? ((k & (1 << 28)) != 0) : false
    s.lidClosed = (k & (1 << 29)) != 0
    s.clamshellCausesSleep = (k & (1 << 30)) != 0
    s.ruleAvailable = (k & (1 << 31)) != 0
    let thCode = (k >> 32) & 0x3
    s.batteryThreshold = thCode == 0 ? 0 : (thCode == 2 ? StayLidState.acOnlyThreshold : 20)
    s.dimFailures = Int((k >> 34) & 0x7)
    switch (k >> 37) & 0x7 {
    case 1: s.battery = BatteryReading(onBattery: false, percent: 100)
    case 2: s.battery = BatteryReading(onBattery: true, percent: 15)
    case 3: s.battery = BatteryReading(onBattery: true, percent: 22)
    case 4: s.battery = BatteryReading(onBattery: true, percent: 25)
    default: s.battery = nil
    }
    if includeThermalAndAcOnly {
        let tc = (k >> 40) & 0x3
        s.thermal = tc == 0 ? .nominal : (tc == 1 ? .serious : .critical)
    } else { s.thermal = .nominal }
    let prst = (k >> 42) & 0x7F
    if prst >= 1 {
        let v = prst - 1
        let due = (v & 1) != 0, imm = (v & 2) != 0, silent = (v & 4) != 0
        let fpC = (v / 8) % 3, att = Int(v / 24) + 1
        let fp: PauseReason? = fpC == 0 ? nil : (fpC == 1 ? .battery : .thermal)
        s.pendingRestore = PendingRestore(at: due ? origin : origin + 2, attempt: att, fromPause: fp, silentResume: silent, immediate: imm)
    }
    let recC = (k >> 51) & 0x7
    if recC > 0 { s.ownerlessDisableFailedReason = decodeOffReason(recC - 1) }
    s.disableRetryAt = unTime((k >> 54) & 0x3, nom: 2)
    s.disableRetryAttempt = Int((k >> 56) & 0x7)
    switch (k >> 59) & 0x7 {
    case 1: s.unownedEnableReason = .user
    case 2: s.unownedEnableReason = .cli
    case 3: s.unownedEnableReason = .schedule
    case 4: s.unownedEnableReason = .lidOpened
    default: s.unownedEnableReason = nil
    }
    return s
}

struct FormalResult {
    var visitedStates = 0
    var transitionsChecked = 0
    var completed = false
    var counterexample: String? = nil
    var livenessViolations = 0
    var unreachableSafeOffStates = 0
    var lingerStatesReached = 0
    var recoveryStatesReached = 0
    var autonomousLingerStuck = 0
    var bfsElapsed: Double = 0
    var livenessElapsed: Double = 0
}

struct ShardPtrBox: @unchecked Sendable {
    let ptr: UnsafeMutablePointer<FlatUInt64Set>
}

final class BFSShardWorkerBox {
    var trans = 0, live = 0, stuck = 0, lingerCount = 0, recoveryCount = 0, autoStuck = 0, ce: String? = nil
    var extraA = 0, extraB = 0, extraC = 0, extraD = 0
    var extraE = 0, extraF = 0, extraG = 0, extraH = 0, extraI = 0
    var shards: [ContiguousArray<UInt64>]
    init(shardCount: Int, cap: Int) {
        shards = (0..<shardCount).map { _ in var a = ContiguousArray<UInt64>(); a.reserveCapacity(cap); return a }
    }
}

func mergeBFSShards(
    shardTables: ShardPtrBox, workerBoxes: [BFSShardWorkerBox], nextShards: [BFSShardWorkerBox],
    activeWorkers: Int, shardCount: Int, frontier: inout ContiguousArray<UInt64>,
    allStates: inout ContiguousArray<UInt64>, collectAll: Bool
) {
    DispatchQueue.concurrentPerform(iterations: shardCount) { sh in
        let outBox = nextShards[sh]
        var out = ContiguousArray<UInt64>(); swap(&out, &outBox.shards[0]); out.removeAll(keepingCapacity: true)
        for w in 0..<activeWorkers {
            for nk in workerBoxes[w].shards[sh] { if shardTables.ptr[sh].insert(nk) { out.append(nk) } }
        }
        swap(&out, &outBox.shards[0])
    }
    frontier.removeAll(keepingCapacity: true)
    for sh in 0..<shardCount {
        let chunk = nextShards[sh].shards[0]
        frontier.append(contentsOf: chunk)
        if collectAll { allStates.append(contentsOf: chunk) }
    }
}

/// Multi-core level-synchronous BFS over representative reducer states.
/// Uses thread-local shard buffers (zero false sharing, zero ARC, zero COW in inner loop)
/// and parallel per-shard deduplication between BFS levels.
func runParallelFormalVerifier(maxStates: Int, includeThermalAndAcOnly: Bool, verifyMultiStepLiveness: Bool) -> FormalResult {
    let t0 = CFAbsoluteTimeGetCurrent()
    let origin: TimeInterval = 10_000
    var res = FormalResult()
    let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    let shardCount = 8
    // 256K total slots for v1.0.2 domain (~160k states, 2MB L2-resident, zero grow)
    let rawTables = UnsafeMutablePointer<FlatUInt64Set>.allocate(capacity: shardCount)
    for sh in 0..<shardCount { rawTables.advanced(by: sh).initialize(to: FlatUInt64Set(capacityPow2: includeThermalAndAcOnly ? 1 << 20 : 1 << 15)) }
    defer { for sh in 0..<shardCount { rawTables[sh].destroy() }; rawTables.deinitialize(count: shardCount); rawTables.deallocate() }
    let shardTables = ShardPtrBox(ptr: rawTables)

    let batAC = BatteryReading(onBattery: false, percent: 100)
    let batLow = BatteryReading(onBattery: true, percent: 15)
    let batHyst = BatteryReading(onBattery: true, percent: 22)
    let batRec = BatteryReading(onBattery: true, percent: 25)

    var frontier = ContiguousArray<UInt64>(); frontier.reserveCapacity(includeThermalAndAcOnly ? 262_144 : 32_768)
    var allStates = ContiguousArray<UInt64>()
    if verifyMultiStepLiveness { allStates.reserveCapacity(includeThermalAndAcOnly ? 2_400_000 : 170_000) }
    let initRestores = includeThermalAndAcOnly ? [false, true] : [false]
    let initPauses: [PauseReason?] = includeThermalAndAcOnly ? [nil, .battery, .thermal] : [nil]
    for initOn in [false, true] {
        for initLid in [false, true] {
            for initBat in [batAC, batLow] {
                for initRestore in initRestores {
                    for initPause in initPauses {
                        if initOn && (initRestore || initPause != nil) { continue }
                        var s = StayLidState()
                        s.thermalGuardEnabled = includeThermalAndAcOnly
                        s.shouldRestoreOnLaunch = initRestore
                        s.pauseReason = initPause
                        var fx = EffectMask()
                        StayLidCore.reduceInto(&s, event: .launch(sleepDisabled: initOn, backlightDimmed: false, lidClosed: initLid, clamshellCausesSleep: true, battery: initBat, thermal: .nominal, ruleAvailable: true), now: origin, sink: &fx)
                        let key = packCanonical(s, at: origin, includeThermalAndAcOnly: includeThermalAndAcOnly)
                        let sh = Int(FlatUInt64Set.mix(key) >> 61)
                        if shardTables.ptr[sh].insert(key) { frontier.append(key); if verifyMultiStepLiveness { allStates.append(key) } }
                    }
                }
            }
        }
    }

    let workerBoxes = (0..<workers).map { _ in BFSShardWorkerBox(shardCount: shardCount, cap: includeThermalAndAcOnly ? 4096 : 1024) }
    let nextShards = (0..<shardCount).map { _ -> BFSShardWorkerBox in BFSShardWorkerBox(shardCount: 1, cap: includeThermalAndAcOnly ? 16_384 : 4096) }

    while !frontier.isEmpty && res.visitedStates < maxStates {
        let levelCount = frontier.count
        res.visitedStates += levelCount
        let activeWorkers = levelCount < 256 ? 1 : workers
        let chunkSize = (levelCount + activeWorkers - 1) / activeWorkers

        frontier.withUnsafeBufferPointer { fBuf in
            DispatchQueue.concurrentPerform(iterations: activeWorkers) { w in
                let box = workerBoxes[w]
                box.trans = 0; box.live = 0; box.ce = nil
                var s0 = ContiguousArray<UInt64>(); swap(&s0, &box.shards[0]); s0.removeAll(keepingCapacity: true)
                var s1 = ContiguousArray<UInt64>(); swap(&s1, &box.shards[1]); s1.removeAll(keepingCapacity: true)
                var s2 = ContiguousArray<UInt64>(); swap(&s2, &box.shards[2]); s2.removeAll(keepingCapacity: true)
                var s3 = ContiguousArray<UInt64>(); swap(&s3, &box.shards[3]); s3.removeAll(keepingCapacity: true)
                var s4 = ContiguousArray<UInt64>(); swap(&s4, &box.shards[4]); s4.removeAll(keepingCapacity: true)
                var s5 = ContiguousArray<UInt64>(); swap(&s5, &box.shards[5]); s5.removeAll(keepingCapacity: true)
                var s6 = ContiguousArray<UInt64>(); swap(&s6, &box.shards[6]); s6.removeAll(keepingCapacity: true)
                var s7 = ContiguousArray<UInt64>(); swap(&s7, &box.shards[7]); s7.removeAll(keepingCapacity: true)
                defer {
                    swap(&s0, &box.shards[0]); swap(&s1, &box.shards[1]); swap(&s2, &box.shards[2]); swap(&s3, &box.shards[3])
                    swap(&s4, &box.shards[4]); swap(&s5, &box.shards[5]); swap(&s6, &box.shards[6]); swap(&s7, &box.shards[7])
                }

                let lo = w * chunkSize
                let hi = min(levelCount, lo + chunkSize)
                guard lo < hi else { return }
                var tCount = 0, lViol = 0
                var ce: String? = nil
                let tblPtr = shardTables.ptr

                for i in lo..<hi {
                    let curKey = fBuf[i]
                    let state = unpackCanonical(curKey, origin: origin, includeThermalAndAcOnly: includeThermalAndAcOnly)
                    var r0 = curKey, r1 = curKey, r2 = curKey, r3 = curKey
                    var r4 = curKey, r5 = curKey, r6 = curKey, r7 = curKey, rIdx = 0

                    @inline(__always) func checkAndEnqueue(_ nk: UInt64) {
                        let mixed = FlatUInt64Set.mix(nk)
                        let sh = Int(mixed >> 61)
                        if !tblPtr[sh].contains(nk, mixed: mixed) {
                            switch sh {
                            case 0: s0.append(nk); case 1: s1.append(nk); case 2: s2.append(nk); case 3: s3.append(nk)
                            case 4: s4.append(nk); case 5: s5.append(nk); case 6: s6.append(nk); default: s7.append(nk)
                            }
                        }
                    }

                    @inline(__always) func emitKey(_ ev: StayLidEvent, _ tNow: TimeInterval) -> Bool {
                        var next = state
                        var fx = EffectMask()
                        StayLidCore.reduceInto(&next, event: ev, now: tNow, sink: &fx)
                        tCount += 1
                        let vCode = checkStepInvariantsCode(before: state, event: ev, after: next, fx: fx, now: tNow)
                        if vCode != 0 { ce = "\(invariantMessage(vCode)) on \(ev)"; return false }
                        let nk = packCanonical(next, at: tNow, includeThermalAndAcOnly: includeThermalAndAcOnly)
                        if nk != curKey && nk != r0 && nk != r1 && nk != r2 && nk != r3 && nk != r4 && nk != r5 && nk != r6 && nk != r7 {
                            switch rIdx & 7 { case 0: r0 = nk; case 1: r1 = nk; case 2: r2 = nk; case 3: r3 = nk; case 4: r4 = nk; case 5: r5 = nk; case 6: r6 = nk; default: r7 = nk }
                            rIdx &+= 1
                            checkAndEnqueue(nk)
                        }
                        return true
                    }

                    // Recovery checks I12 & I10
                    if let op = state.op {
                        var tmp = state; var ns = NullSink()
                        switch op {
                        case .enabling: StayLidCore.reduceInto(&tmp, event: .enableCompleted(ok: false), now: origin, sink: &ns)
                        case .disabling: StayLidCore.reduceInto(&tmp, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: origin, sink: &ns)
                        }
                        if tmp.isBusy { lViol += 1 }
                    }
                    if state.terminating && !state.userQuit && !state.uninstalled {
                        var tmp = state; var ns = NullSink()
                        StayLidCore.reduceInto(&tmp, event: .powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: state.ruleAvailable), now: origin, sink: &ns)
                        if tmp.terminating { lViol += 1 }
                    }

                    @inline(__always) func pushState(_ n: StayLidState) {
                        let nk = packCanonical(n, at: origin, includeThermalAndAcOnly: includeThermalAndAcOnly)
                        if nk != curKey { checkAndEnqueue(nk) }
                    }
                    if includeThermalAndAcOnly && !state.uninstalled {
                        if let d = state.deadline, d > origin { var n = state; n.deadline = origin; pushState(n) }
                        if let d = state.pendingDimAt, d > origin { var n = state; n.pendingDimAt = origin; pushState(n) }
                        if let d = state.timerRetryAt, d > origin { var n = state; n.timerRetryAt = origin; pushState(n) }
                        if let d = state.pendingTimerDeadlineOnEnable, d > origin { var n = state; n.pendingTimerDeadlineOnEnable = origin; pushState(n) }
                        if let r = state.pendingRestore, r.at > origin { var n = state; n.pendingRestore!.at = origin; pushState(n) }
                        // richer alphabet (zero heap allocations, no duplicate transitions)
                        @inline(__always) func emitWake(_ sd: Bool?, _ th: ThermalLevel) -> Bool {
                            if !emitKey(.wake(sleepDisabled: sd, battery: batAC, thermal: th, lidClosed: state.lidClosed, ruleAvailable: state.ruleAvailable), origin) { return false }
                            if !emitKey(.wake(sleepDisabled: sd, battery: batLow, thermal: th, lidClosed: state.lidClosed, ruleAvailable: state.ruleAvailable), origin) { return false }
                            if state.battery != batAC && state.battery != batLow {
                                if !emitKey(.wake(sleepDisabled: sd, battery: state.battery, thermal: th, lidClosed: state.lidClosed, ruleAvailable: state.ruleAvailable), origin) { return false }
                            }
                            return true
                        }
                        @inline(__always) func emitWakeAllTh(_ sd: Bool?) -> Bool {
                            emitWake(sd, .nominal) && emitWake(sd, .serious) && emitWake(sd, .critical)
                        }
                        if !(emitWakeAllTh(state.isOn) && emitWakeAllTh(!state.isOn) && emitWakeAllTh(nil)) { break }
                        if !emitKey(.thermalChanged(.nominal, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.thermalChanged(.serious, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.thermalChanged(.critical, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(batAC, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(batLow, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(batHyst, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(batRec, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(nil, ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.batteryChanged(state.battery, ruleAvailable: !state.ruleAvailable), origin) { break }
                        if !emitKey(.timerTick, origin) { break }
                        if !emitKey(.lidDebounceFired, origin) { break }
                        if !emitKey(.restoreRetryFired(ruleAvailable: state.ruleAvailable), origin) { break }
                        if !emitKey(.backlightDimResult(ok: true), origin) { break }
                        if !emitKey(.backlightDimResult(ok: false), origin) { break }
                        if !emitKey(.backlightRestoreResult(ok: true), origin) { break }
                        if !emitKey(.backlightRestoreResult(ok: false), origin) { break }
                        if !emitKey(.assertionResult(held: true), origin) { break }
                        if !emitKey(.assertionResult(held: false), origin) { break }
                        if !emitKey(.powerOffRequested(beforeCleanupSleepDisabled: nil), origin) { break }
                        if !emitKey(.powerOffRequested(beforeCleanupSleepDisabled: !state.isOn), origin) { break }
                        if !emitKey(.exitCleanup(interactive: false, beforeCleanupSleepDisabled: !state.isOn), origin) { break }
                        if !emitKey(.requestEnable(safetyConsent: false, timerDuration: nil, timerDeadline: origin + 100), origin) { break }
                        if !emitKey(.lidTick(lidClosed: state.lidClosed, clamshellCausesSleep: state.clamshellCausesSleep), origin) { break }
                        if !emitKey(.lidChanged(closed: state.lidClosed == true, clamshellCausesSleep: !state.clamshellCausesSleep), origin) { break }
                        if !emitKey(.displayWake(lidClosed: state.lidClosed), origin) { break }
                        // relaunch from persisted fields
                        var persisted = StayLidState()
                        persisted.shouldRestoreOnLaunch = state.shouldRestoreOnLaunch; persisted.pauseReason = state.pauseReason
                        persisted.deadline = state.deadline; persisted.batteryThreshold = state.batteryThreshold; persisted.thermalGuardEnabled = state.thermalGuardEnabled
                        @inline(__always) func relaunchStep(_ sd: Bool) -> Bool {
                            var n = persisted; var fx = EffectMask()
                            let ev = StayLidEvent.launch(sleepDisabled: sd, backlightDimmed: state.backlightDimmed, lidClosed: state.lidClosed, clamshellCausesSleep: state.clamshellCausesSleep, battery: state.battery, thermal: state.thermal, ruleAvailable: state.ruleAvailable)
                            StayLidCore.reduceInto(&n, event: ev, now: origin, sink: &fx); tCount += 1
                            let vCode = checkStepInvariantsCode(before: persisted, event: ev, after: n, fx: fx, now: origin)
                            if vCode != 0 { ce = "\(invariantMessage(vCode)) on RELAUNCH \(ev)\n   PERSISTED: \(persisted)\n   AFTER: \(n)"; return false }
                            pushState(n); return true
                        }
                        if !(relaunchStep(false) && relaunchStep(true)) { break }
                    }

                    // Core transitions
                    if !emitKey(.requestEnable(safetyConsent: false, timerDuration: nil), origin) { break }
                    if !emitKey(.requestEnable(safetyConsent: true, timerDuration: 60), origin) { break }
                    if !emitKey(.requestDisable, origin) { break }
                    if !emitKey(.cancelSafetyPause, origin) { break }
                    if !emitKey(.setTimer(duration: 60), origin) { break }
                    if !emitKey(.cancelTimer, origin) { break }
                    if !emitKey(.setBatteryThreshold(0), origin) { break }
                    if !emitKey(.setBatteryThreshold(20), origin) { break }
                    if !emitKey(.lidChanged(closed: !(state.lidClosed == true), clamshellCausesSleep: state.clamshellCausesSleep), origin) { break }
                    if !emitKey(.lidTick(lidClosed: state.lidClosed, clamshellCausesSleep: !state.clamshellCausesSleep), origin) { break }
                    if !emitKey(.systemSync(sleepDisabled: state.isOn, ruleAvailable: state.ruleAvailable), origin) { break }
                    if !emitKey(.systemSync(sleepDisabled: !state.isOn, ruleAvailable: state.ruleAvailable), origin) { break }
                    if !emitKey(.wake(sleepDisabled: state.isOn, battery: state.battery, thermal: state.thermal, lidClosed: state.lidClosed, ruleAvailable: state.ruleAvailable), origin) { break }
                    if !emitKey(.displayWake(lidClosed: nil), origin) { break }
                    if !emitKey(.powerOffRequested(beforeCleanupSleepDisabled: state.isOn), origin) { break }
                    if !emitKey(.exitCleanup(interactive: true, beforeCleanupSleepDisabled: state.isOn), origin) { break }
                    if !emitKey(.uninstallCommit(sleepConfirmedEnabled: false, ruleRemoved: true), origin) { break }
                    if !emitKey(.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: false), origin) { break }
                    if !emitKey(.uninstallCommit(sleepConfirmedEnabled: true, ruleRemoved: true), origin) { break }

                    if includeThermalAndAcOnly {
                        if !emitKey(.requestEnable(safetyConsent: false, timerDuration: nil, thermalConsent: true), origin) { break }
                        if !emitKey(.requestEnable(safetyConsent: true, timerDuration: nil, thermalConsent: true), origin) { break }
                        if !emitKey(.setBatteryThreshold(StayLidState.acOnlyThreshold), origin) { break }
                        if !emitKey(.extendTimer(seconds: 900), origin) { break }
                        if !emitKey(.setThermalGuard(!state.thermalGuardEnabled), origin) { break }
                        if !emitKey(.exitCleanup(interactive: false, beforeCleanupSleepDisabled: state.isOn), origin) { break }
                        if !emitKey(.systemSync(sleepDisabled: nil, ruleAvailable: state.ruleAvailable), origin) { break }
                    }

                    if state.isOn && !state.idleAssertionHeld {
                        if !emitKey(.assertionResult(held: true), origin) { break }
                        if !emitKey(.assertionResult(held: false), origin) { break }
                    }
                    if state.pendingDimAt != nil { if !emitKey(.lidDebounceFired, origin + 1) { break } }
                    if state.deadline != nil { if !emitKey(.timerTick, origin + 200) { break } }
                    if state.pendingRestore != nil {
                        if !emitKey(.restoreRetryFired(ruleAvailable: state.ruleAvailable), origin + 5) { break }
                        if !emitKey(.restoreRetryFired(ruleAvailable: false), origin + 5) { break }
                    }
                    if state.terminating {
                        if !emitKey(.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: state.ruleAvailable), origin + 25) { break }
                        if includeThermalAndAcOnly {
                            if !emitKey(.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: true, ruleAvailable: state.ruleAvailable), origin + 25) { break }
                        }
                    }
                    if case .enabling = state.op {
                        if !emitKey(.enableCompleted(ok: true), origin) { break }
                        if !emitKey(.enableCompleted(ok: false), origin) { break }
                    }
                    if case .disabling = state.op {
                        if !emitKey(.disableCompleted(ok: true, sleepConfirmedEnabled: true), origin) { break }
                        if !emitKey(.disableCompleted(ok: false, sleepConfirmedEnabled: true), origin) { break }
                        if !emitKey(.disableCompleted(ok: false, sleepConfirmedEnabled: false), origin) { break }
                    }
                    if state.backlightDimmed {
                        if !emitKey(.backlightRestoreResult(ok: true), origin) { break }
                        if !emitKey(.backlightRestoreResult(ok: false), origin) { break }
                    } else if state.isOn && state.lidClosed == true {
                        if !emitKey(.backlightDimResult(ok: true), origin) { break }
                        if !emitKey(.backlightDimResult(ok: false), origin) { break }
                    }
                    if !includeThermalAndAcOnly {
                        if state.battery != batAC { if !emitKey(.batteryChanged(batAC, ruleAvailable: state.ruleAvailable), origin) { break } }
                        if state.battery != batLow { if !emitKey(.batteryChanged(batLow, ruleAvailable: state.ruleAvailable), origin) { break } }
                        if !state.isAcOnly {
                            if state.battery != batHyst { if !emitKey(.batteryChanged(batHyst, ruleAvailable: state.ruleAvailable), origin) { break } }
                            if state.battery != batRec { if !emitKey(.batteryChanged(batRec, ruleAvailable: state.ruleAvailable), origin) { break } }
                        }
                        if state.battery != nil { if !emitKey(.batteryChanged(nil, ruleAvailable: state.ruleAvailable), origin) { break } }
                    }
                }
                box.trans = tCount; box.live = lViol; box.ce = ce
            }
        }

        for w in 0..<activeWorkers {
            res.transitionsChecked += workerBoxes[w].trans
            res.livenessViolations += workerBoxes[w].live
            if res.counterexample == nil, let ce = workerBoxes[w].ce { res.counterexample = ce }
        }
        if res.counterexample != nil { break }

        mergeBFSShards(shardTables: shardTables, workerBoxes: workerBoxes, nextShards: nextShards, activeWorkers: activeWorkers, shardCount: shardCount, frontier: &frontier, allStates: &allStates, collectAll: verifyMultiStepLiveness)
    }

    res.completed = frontier.isEmpty && res.counterexample == nil
    res.bfsElapsed = CFAbsoluteTimeGetCurrent() - t0
    let tLive0 = CFAbsoluteTimeGetCurrent()

    // Bounded SafeOff reachability check (parallel across every reachable non-uninstalled, non-userQuit state):
    // Verify that every explored state has a bounded cooperative path to SafeOff
    // (!isOn && !isBusy && !backlightDimmed && !idleAssertionHeld && !terminating && !uninstalled).
    if verifyMultiStepLiveness && res.completed {
        let total = allStates.count
        let chunk = (total + workers - 1) / workers
        allStates.withUnsafeBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: workers) { w in
                let lo = min(total, w * chunk), hi = min(total, lo + chunk)
                var stuck = 0, ns = NullSink()
                for i in lo..<hi {
                    let k = buf[i]
                    if (k & (1 << 2)) != 0 || (k & (1 << 3)) != 0 { continue }
                    var s = unpackCanonical(k, origin: origin, includeThermalAndAcOnly: includeThermalAndAcOnly)
                    var t = origin
                    if s.terminating { t += 25; StayLidCore.reduceInto(&s, event: .powerOffGraceElapsed(token: s.powerOffToken, sleepDisabled: false, ruleAvailable: s.ruleAvailable), now: t, sink: &ns) }
                    for _ in 0..<2 {
                        if case .enabling = s.op { StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false), now: t, sink: &ns) }
                        if case .disabling = s.op { StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns) }
                    }
                    if s.isOn {
                        StayLidCore.reduceInto(&s, event: .requestDisable, now: t, sink: &ns)
                        StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns)
                    }
                    if s.lidClosed == true { StayLidCore.reduceInto(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: t, sink: &ns) }
                    if s.backlightDimmed { StayLidCore.reduceInto(&s, event: .backlightRestoreResult(ok: true), now: t, sink: &ns) }
                    if s.isOn || s.isBusy || s.backlightDimmed || s.idleAssertionHeld || s.terminating { stuck += 1 }
                }
                workerBoxes[w].stuck = stuck
            }
        }
        res.unreachableSafeOffStates = workerBoxes.reduce(0) { $0 + $1.stuck }
    }

    res.livenessElapsed = CFAbsoluteTimeGetCurrent() - tLive0
    return res
}

// MARK: - Layer 3C: Exhaustive v1.3.0 Composition Model Check (Schedule + CLI + Linger + Recovery + One-Shot + Manual Dim + Wake + Safety)

@inline(__always)
func packV130(_ s: StayLidState, at t: TimeInterval) -> UInt64 {
    var k: UInt64 = 0
    if s.isOn { k |= 1 << 0 }
    if s.terminating { k |= 1 << 1 }
    if s.shouldRestoreOnLaunch { k |= 1 << 2 }
    if s.userHeld { k |= 1 << 3 }
    if s.cliLeaseCount > 0 { k |= 1 << 4 }
    if s.schedule.enabled { k |= 1 << 5 }
    if s.schedule.acOnly { k |= 1 << 6 }
    let prC: UInt64 = s.pauseReason == nil ? 0 : (s.pauseReason == .battery ? 1 : 2)
    k |= prC << 7 // bits 7..8
    var opC: UInt64 = 0
    var enAtt: UInt64 = 0
    if let op = s.op {
        switch op {
        case .enabling(let c, let fp, let sil, let att, _, _, _):
            let fpC: UInt64 = fp == nil ? 0 : (fp == .battery ? 1 : 2)
            opC = 1 + (c ? 1 : 0) + (sil ? 2 : 0) + fpC * 4 // 1..12
            enAtt = UInt64(min(3, max(0, att)))
        case .disabling(let r, _):
            let rC: UInt64 = { switch r { case .user: return 0; case .timer: return 1; case .battery: return 2; case .thermal: return 3; case .lidOpened: return 4; case .schedule: return 5; case .cli: return 6; case .wakeHold: return 7 } }()
            opC = 13 + rC // 13..20
        }
    }
    k |= (opC & 0x1F) << 9 // bits 9..13
    @inline(__always) func wCode(_ w: Int?) -> UInt64 { w == nil ? 0 : (w == 1 ? 1 : 2) }
    k |= wCode(s.currentScheduleWindowID) << 14 // 14..15
    k |= wCode(s.scheduleHeldWindowID) << 16 // 16..17
    k |= wCode(s.suppressedScheduleWindowID) << 18 // 18..19
    if s.autoOffOnLidOpen { k |= 1 << 20 }
    if s.lidClosedSeenWhileArmed { k |= 1 << 21 }
    if s.pendingAutoOffOnEnable { k |= 1 << 22 }
    if s.manualDimActive { k |= 1 << 23 }
    if s.pendingManualDimOnEnable { k |= 1 << 24 }
    // Distinct unownedEnableReason encoding: bits 25..26 (low 2 bits) + bit 49 (high bit)
    // 0 = nil, 1 = cli, 2 = schedule, 3 = lidOpened, 4 = user (no collision with .lidOpened!)
    let uorC: UInt64 = {
        guard let r = s.unownedEnableReason else { return 0 }
        switch r { case .cli: return 1; case .schedule: return 2; case .lidOpened: return 3; case .user: return 4; default: return 1 }
    }()
    k |= (uorC & 0x3) << 25 // 25..26
    if (uorC & 0x4) != 0 { k |= 1 << 49 } // bit 49
    if s.lidClosed == true { k |= 1 << 27 }
    if s.lidClosed == nil { k |= 1 << 59 }
    if s.backlightDimmed { k |= 1 << 28 }
    if s.idleAssertionHeld { k |= 1 << 29 }
    if s.lidWatcherActive { k |= 1 << 30 }
    if s.powerWatcherActive { k |= 1 << 31 }
    let batC: UInt64 = s.battery == nil ? 0 : (!s.battery!.onBattery ? 1 : (s.battery!.percent <= 20 ? 2 : 3))
    k |= batC << 32 // 32..33
    if s.thermal == .critical { k |= 1 << 34 }
    if s.ruleAvailable { k |= 1 << 35 }
    if s.lockOnLidClose { k |= 1 << 36 }
    if s.unplugReminderEnabled { k |= 1 << 37 }
    let dlC: UInt64 = s.deadline == nil ? 0 : (s.deadline! <= t ? 1 : 2)
    k |= dlC << 38 // 38..39
    let prAtt: UInt64 = s.pendingRestore.map { UInt64(min(3, max(1, $0.attempt))) } ?? 0
    k |= prAtt << 40 // 40..41
    if !s.isOn || s.batteryArmed { k |= 1 << 42 }
    if !s.isOn || s.thermalArmed { k |= 1 << 43 }
    if s.pendingTimerDurationOnEnable != nil { k |= 1 << 44 }
    k |= enAtt << 45 // 45..46
    // v1.3.0: cliLingerDeadline (none=0, due=1, future=2) in bits 47..48
    let lingerC: UInt64 = s.cliLingerDeadline == nil ? 0 : (s.cliLingerDeadline! <= t ? 1 : 2)
    k |= lingerC << 47 // 47..48
    if s.lidClosedSeenDuringLinger { k |= 1 << 50 } // bit 50
    let recC: UInt64 = {
        guard let r = s.ownerlessDisableFailedReason else { return 0 }
        switch r { case .user: return 1; case .timer: return 2; case .battery: return 3; case .thermal: return 4; case .lidOpened: return 5; case .schedule: return 6; case .cli, .wakeHold: return 7 }
    }()
    k |= recC << 51 // 51..53
    let retryC: UInt64 = s.disableRetryAt == nil ? 0 : (s.disableRetryAt! <= t ? 1 : 2)
    k |= retryC << 54 // 54..55
    k |= UInt64(min(4, max(0, s.disableRetryAttempt))) << 56 // 56..58
    return k
}

@inline(__always)
func unpackV130(_ k: UInt64, origin: TimeInterval) -> StayLidState {
    var s = StayLidState()
    s.isOn = (k & (1 << 0)) != 0
    s.terminating = (k & (1 << 1)) != 0
    s.powerOffToken = s.terminating ? 1 : 0
    s.shouldRestoreOnLaunch = (k & (1 << 2)) != 0
    s.userHeld = (k & (1 << 3)) != 0
    s.cliLeaseCount = (k & (1 << 4)) != 0 ? 1 : 0
    s.schedule = DailySchedule(enabled: (k & (1 << 5)) != 0, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: (k & (1 << 6)) != 0)
    let prC = (k >> 7) & 0x3
    s.pauseReason = prC == 0 ? nil : (prC == 1 ? .battery : .thermal)
    let opC = (k >> 9) & 0x1F
    if opC >= 1 && opC <= 12 {
        let v = opC - 1
        let c = (v & 1) != 0, sil = (v & 2) != 0, att = Int((k >> 45) & 0x3)
        let fpC = v / 4
        let fp: PauseReason? = fpC == 0 ? nil : (fpC == 1 ? .battery : .thermal)
        s.op = .enabling(safetyConsent: c, fromPause: fp, silentResume: sil, attempt: att, allowImmediateResume: false)
    } else if opC >= 13 {
        let r: OffReason = { switch opC - 13 { case 0: return .user; case 1: return .timer; case 2: return .battery; case 3: return .thermal; case 4: return .lidOpened; case 5: return .schedule; default: return .cli } }()
        s.op = .disabling(reason: r, thresholdAtStart: 20)
    }
    @inline(__always) func unW(_ c: UInt64) -> Int? { c == 0 ? nil : (c == 1 ? 1 : 2) }
    s.currentScheduleWindowID = unW((k >> 14) & 0x3)
    s.scheduleHeldWindowID = unW((k >> 16) & 0x3)
    s.suppressedScheduleWindowID = unW((k >> 18) & 0x3)
    s.autoOffOnLidOpen = (k & (1 << 20)) != 0
    s.lidClosedSeenWhileArmed = (k & (1 << 21)) != 0
    s.pendingAutoOffOnEnable = (k & (1 << 22)) != 0
    s.manualDimActive = (k & (1 << 23)) != 0
    s.pendingManualDimOnEnable = (k & (1 << 24)) != 0
    let uorC = ((k >> 25) & 0x3) | (((k >> 49) & 0x1) << 2)
    switch uorC {
    case 1: s.unownedEnableReason = .cli
    case 2: s.unownedEnableReason = .schedule
    case 3: s.unownedEnableReason = .lidOpened
    case 4: s.unownedEnableReason = .user
    default: s.unownedEnableReason = nil
    }
    s.lidClosed = (k & (1 << 59)) != 0 ? nil : ((k & (1 << 27)) != 0)
    s.backlightDimmed = (k & (1 << 28)) != 0
    s.idleAssertionHeld = (k & (1 << 29)) != 0
    s.lidWatcherActive = (k & (1 << 30)) != 0
    s.powerWatcherActive = (k & (1 << 31)) != 0
    switch (k >> 32) & 0x3 {
    case 1: s.battery = BatteryReading(onBattery: false, percent: 100)
    case 2: s.battery = BatteryReading(onBattery: true, percent: 15)
    case 3: s.battery = BatteryReading(onBattery: true, percent: 50)
    default: s.battery = nil
    }
    s.thermal = (k & (1 << 34)) != 0 ? .critical : .nominal
    s.ruleAvailable = (k & (1 << 35)) != 0
    s.lockOnLidClose = (k & (1 << 36)) != 0
    s.unplugReminderEnabled = (k & (1 << 37)) != 0
    let dlC = (k >> 38) & 0x3
    s.deadline = dlC == 0 ? nil : (dlC == 1 ? origin : origin + 100)
    let prAtt = Int((k >> 40) & 0x3)
    if prAtt > 0 { s.pendingRestore = PendingRestore(at: origin, attempt: prAtt, fromPause: s.pauseReason, silentResume: true, immediate: false) }
    s.batteryArmed = (k & (1 << 42)) != 0
    s.thermalArmed = (k & (1 << 43)) != 0
    if (k & (1 << 44)) != 0 { s.pendingTimerDurationOnEnable = 60 }
    let lingerC = (k >> 47) & 0x3
    s.cliLingerDeadline = lingerC == 0 ? nil : (lingerC == 1 ? origin : origin + 60)
    s.lidClosedSeenDuringLinger = (k & (1 << 50)) != 0
    let recC = (k >> 51) & 0x7
    if recC > 0 { s.ownerlessDisableFailedReason = decodeOffReason(recC - 1) }
    let retryC = (k >> 54) & 0x3
    s.disableRetryAt = retryC == 0 ? nil : (retryC == 1 ? origin : origin + 5)
    s.disableRetryAttempt = Int((k >> 56) & 0x7)
    s.batteryThreshold = 20; s.thermalGuardEnabled = true; s.clamshellCausesSleep = true
    return s
}

func runV130FormalVerifier(maxStates: Int = 4_000_000) -> FormalResult {
    let t0 = CFAbsoluteTimeGetCurrent()
    let origin: TimeInterval = 10_000
    var res = FormalResult()
    let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    let shardCount = 8
    let rawTables = UnsafeMutablePointer<FlatUInt64Set>.allocate(capacity: shardCount)
    for sh in 0..<shardCount { rawTables.advanced(by: sh).initialize(to: FlatUInt64Set(capacityPow2: 1 << 18)) }
    defer { for sh in 0..<shardCount { rawTables[sh].destroy() }; rawTables.deinitialize(count: shardCount); rawTables.deallocate() }
    let shardTables = ShardPtrBox(ptr: rawTables)
    let batAC = BatteryReading(onBattery: false, percent: 100)
    let batLow = BatteryReading(onBattery: true, percent: 15)
    let batOk = BatteryReading(onBattery: true, percent: 50)
    let schedOnAC = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
    let schedOnAny = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: false)
    let schedOff = DailySchedule(enabled: false, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)

    var frontier = ContiguousArray<UInt64>(); frontier.reserveCapacity(65_536)
    var allStates = ContiguousArray<UInt64>(); allStates.reserveCapacity(524_288)
    for initOn in [false, true] {
        for initLid in [false, true] {
            for initBat in [batAC, batLow, nil] as [BatteryReading?] {
                var s = StayLidState()
                s.lockOnLidClose = true; s.unplugReminderEnabled = true
                var fx = EffectMask()
                StayLidCore.reduceInto(&s, event: .launch(sleepDisabled: initOn, backlightDimmed: false, lidClosed: initLid, clamshellCausesSleep: true, battery: initBat, thermal: .nominal, ruleAvailable: true), now: origin, sink: &fx)
                let key = packV130(s, at: origin)
                let sh = Int(FlatUInt64Set.mix(key) >> 61)
                if shardTables.ptr[sh].insert(key) { frontier.append(key); allStates.append(key) }
            }
        }
    }

    let wBoxes = (0..<workers).map { _ in BFSShardWorkerBox(shardCount: shardCount, cap: 2048) }
    let nextShards = (0..<shardCount).map { _ in BFSShardWorkerBox(shardCount: 1, cap: 8192) }

    while !frontier.isEmpty && res.visitedStates < maxStates {
        let levelCount = frontier.count
        res.visitedStates += levelCount
        let activeW = levelCount < 128 ? 1 : workers
        let chunk = (levelCount + activeW - 1) / activeW
        frontier.withUnsafeBufferPointer { fBuf in
            DispatchQueue.concurrentPerform(iterations: activeW) { w in
                let box = wBoxes[w]; box.trans = 0; box.live = 0; box.ce = nil
                var s0 = ContiguousArray<UInt64>(); swap(&s0, &box.shards[0]); s0.removeAll(keepingCapacity: true)
                var s1 = ContiguousArray<UInt64>(); swap(&s1, &box.shards[1]); s1.removeAll(keepingCapacity: true)
                var s2 = ContiguousArray<UInt64>(); swap(&s2, &box.shards[2]); s2.removeAll(keepingCapacity: true)
                var s3 = ContiguousArray<UInt64>(); swap(&s3, &box.shards[3]); s3.removeAll(keepingCapacity: true)
                var s4 = ContiguousArray<UInt64>(); swap(&s4, &box.shards[4]); s4.removeAll(keepingCapacity: true)
                var s5 = ContiguousArray<UInt64>(); swap(&s5, &box.shards[5]); s5.removeAll(keepingCapacity: true)
                var s6 = ContiguousArray<UInt64>(); swap(&s6, &box.shards[6]); s6.removeAll(keepingCapacity: true)
                var s7 = ContiguousArray<UInt64>(); swap(&s7, &box.shards[7]); s7.removeAll(keepingCapacity: true)
                defer {
                    swap(&s0, &box.shards[0]); swap(&s1, &box.shards[1]); swap(&s2, &box.shards[2]); swap(&s3, &box.shards[3])
                    swap(&s4, &box.shards[4]); swap(&s5, &box.shards[5]); swap(&s6, &box.shards[6]); swap(&s7, &box.shards[7])
                }
                let lo = w * chunk, hi = min(levelCount, lo + chunk)
                guard lo < hi else { return }
                var tCount = 0, ce: String? = nil
                let tblPtr = shardTables.ptr

                for i in lo..<hi {
                    let curKey = fBuf[i]
                    let state = unpackV130(curKey, origin: origin)
                    var r0 = curKey, r1 = curKey, r2 = curKey, r3 = curKey, rIdx = 0
                    @inline(__always) func enqueueKey(_ nk: UInt64) {
                        if nk != curKey && nk != r0 && nk != r1 && nk != r2 && nk != r3 {
                            switch rIdx & 3 { case 0: r0 = nk; case 1: r1 = nk; case 2: r2 = nk; default: r3 = nk }
                            rIdx &+= 1
                            let mixed = FlatUInt64Set.mix(nk)
                            let sh = Int(mixed >> 61)
                            if !tblPtr[sh].contains(nk, mixed: mixed) {
                                switch sh { case 0: s0.append(nk); case 1: s1.append(nk); case 2: s2.append(nk); case 3: s3.append(nk); case 4: s4.append(nk); case 5: s5.append(nk); case 6: s6.append(nk); default: s7.append(nk) }
                            }
                        }
                    }
                    @inline(__always) func step(_ ev: StayLidEvent, _ tNow: TimeInterval = origin) -> Bool {
                        var next = state; var fx = EffectMask()
                        StayLidCore.reduceInto(&next, event: ev, now: tNow, sink: &fx)
                        tCount += 1
                        let vc = checkStepInvariantsCode(before: state, event: ev, after: next, fx: fx, now: tNow)
                        if vc != 0 { ce = "\(invariantMessage(vc)) on \(ev)\n   BEFORE: \(state)\n   AFTER: \(next)"; return false }
                        enqueueKey(packV130(next, at: tNow))
                        return true
                    }
                    // Explicit time-advance-to-due successor so both sides (future and due) of every deadline boundary are explored
                    if (state.cliLingerDeadline.map { $0 > origin } ?? false)
                        || (state.deadline.map { $0 > origin } ?? false)
                        || (state.disableRetryAt.map { $0 > origin } ?? false) {
                        enqueueKey(packV130(state, at: origin + 200))
                    }
                    // User / one-shot / manual-dim / CLI / linger / schedule / safety / wake alphabet
                    if !step(.requestEnable(safetyConsent: false, timerDuration: nil)) { break }
                    if !step(.requestEnable(safetyConsent: false, timerDuration: 60)) { break }
                    if !step(.setTimer(duration: 60)) { break }
                    if !step(.requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true)) { break }
                    if !step(.requestEnable(safetyConsent: false, timerDuration: nil, manualDim: true)) { break }
                    if !step(.requestDisable) { break }
                    if !step(.cancelSafetyPause) { break }
                    if !step(.claimManualHold) { break }
                    if !step(.setAutoOffOnLidOpen(!state.autoOffOnLidOpen)) { break }
                    if !step(.requestManualDim) { break }
                    if state.manualDimActive { if !step(.userInputWhileManualDim) { break } }
                    if state.cliLeaseCount == 0 {
                        if !step(.cliLeaseChanged(count: 1, ruleAvailable: state.ruleAvailable)) { break }
                    } else {
                        // Zero-linger / crash release AND nonzero clean final release (60s linger)
                        if !step(.cliLeaseChanged(count: 0, ruleAvailable: state.ruleAvailable, cleanFinalRelease: false, lingerSeconds: 0)) { break }
                        if !step(.cliLeaseChanged(count: 0, ruleAvailable: state.ruleAvailable, cleanFinalRelease: true, lingerSeconds: 60)) { break }
                    }
                    if state.cliLingerDeadline != nil {
                        // Early/exact/overdue linger tick + explicit cancelCliLinger
                        if !step(.cliLingerTick, origin) { break }
                        if !step(.cliLingerTick, origin + 60) { break }
                        if !step(.cliLingerTick, origin + 100) { break }
                        if !step(.cancelCliLinger) { break }
                    } else if state.isRecoveringOwnerlessDisable {
                        if !step(.cancelCliLinger) { break }
                    }
                    if state.disableRetryAt != nil {
                        if !step(.disableRetryFired(ruleAvailable: state.ruleAvailable), origin + 5) { break }
                    }
                    if !step(.setSchedule(state.schedule.enabled ? (state.schedule.acOnly ? schedOnAny : schedOff) : schedOnAC, windowID: state.schedule.enabled ? nil : 1)) { break }
                    if state.schedule.enabled {
                        if !step(.scheduleTick(windowID: nil)) { break }
                        if !step(.scheduleTick(windowID: 1)) { break }
                        if !step(.scheduleTick(windowID: 2)) { break }
                    }
                    if !step(.lidChanged(closed: !(state.lidClosed == true), clamshellCausesSleep: true, openToClosed: state.lidClosed == false)) { break }
                    for lid in [nil, false, true] as [Bool?] {
                        if !step(.lidTick(lidClosed: lid, clamshellCausesSleep: true))
                            || !step(.displayWake(lidClosed: lid)) { break }
                    }
                    if ce != nil { break }
                    if !step(.batteryChanged(batAC, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.batteryChanged(batOk, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.batteryChanged(batLow, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.batteryChanged(nil, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.thermalChanged(state.thermal == .critical ? .nominal : .critical, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.wake(sleepDisabled: false, battery: batAC, thermal: .nominal, lidClosed: false, ruleAvailable: true, scheduleWindowID: .some(nil))) { break }
                    if !step(.wake(sleepDisabled: false, battery: batOk, thermal: .nominal, lidClosed: state.lidClosed, ruleAvailable: true, scheduleWindowID: .some(1))) { break }
                    if !step(.wake(sleepDisabled: true, battery: batAC, thermal: .nominal, lidClosed: false, ruleAvailable: true, scheduleWindowID: .some(nil))) { break }
                    if !step(.powerOffRequested(beforeCleanupSleepDisabled: state.isOn)) { break }
                    if state.terminating {
                        if !step(.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: true, scheduleWindowID: nil), origin + 25) { break }
                        if state.schedule.enabled { if !step(.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: true, scheduleWindowID: 1), origin + 25) { break } }
                    }
                    if case .enabling = state.op {
                        if !step(.enableCompleted(ok: true), origin) { break }
                        if !step(.enableCompleted(ok: true), origin + 200) { break }
                        if !step(.enableCompleted(ok: false), origin) { break }
                    }
                    if case .disabling(let r, _) = state.op {
                        if !step(.disableCompleted(ok: true, sleepConfirmedEnabled: true), origin) { break }
                        if !step(.disableCompleted(ok: true, sleepConfirmedEnabled: true), origin + 200) { break }
                        if !step(.disableCompleted(ok: false, sleepConfirmedEnabled: false), origin) { break }
                        if r == .cli || r == .timer || r == .schedule || r == .lidOpened || r == .user {
                            if !step(.disableSkippedDueToAdmission(activeCliLeaseCount: 0, ruleAvailable: state.ruleAvailable), origin)
                                || !step(.disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: state.ruleAvailable), origin) { break }
                        }
                    }
                    if state.deadline != nil { if !step(.timerTick, origin + 200) { break } }
                    if state.pendingRestore != nil { if !step(.restoreRetryFired(ruleAvailable: true), origin + 5) { break } }
                    if state.backlightDimmed { if !step(.backlightRestoreResult(ok: true)) { break } }
                    else if state.isOn { if !step(.backlightDimResult(ok: true)) { break } }
                }
                box.trans = tCount; box.ce = ce
            }
        }
        for w in 0..<activeW {
            res.transitionsChecked += wBoxes[w].trans
            if res.counterexample == nil, let ce = wBoxes[w].ce { res.counterexample = ce }
        }
        if res.counterexample != nil { break }
        mergeBFSShards(shardTables: shardTables, workerBoxes: wBoxes, nextShards: nextShards, activeWorkers: activeW, shardCount: shardCount, frontier: &frontier, allStates: &allStates, collectAll: true)
    }
    res.completed = frontier.isEmpty && res.counterexample == nil
    res.bfsElapsed = CFAbsoluteTimeGetCurrent() - t0
    let tLive = CFAbsoluteTimeGetCurrent()
    if res.completed {
        let total = allStates.count, chunk = (total + workers - 1) / workers
        allStates.withUnsafeBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: workers) { w in
                let lo = min(total, w * chunk), hi = min(total, lo + chunk)
                var stuck = 0, lingerCnt = 0, recCnt = 0, autoStuck = 0, ns = NullSink()
                for i in lo..<hi {
                    let k = buf[i]
                    if ((k >> 47) & 0x3) != 0 { lingerCnt += 1 }
                    if ((k >> 51) & 0x7) != 0 { recCnt += 1 }
                    var s = unpackV130(k, origin: origin); var t = origin
                    // Autonomous linger expiry check: under fair time advance + successful system effects (NO manual Off!),
                    // every linger-only state must expire cleanly to Off.
                    if s.cliLingerDeadline != nil && !s.terminating {
                        var sl = s; let tl = origin + 200
                        StayLidCore.reduceInto(&sl, event: .cliLingerTick, now: tl, sink: &ns)
                        if case .disabling = sl.op {
                            StayLidCore.reduceInto(&sl, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: tl, sink: &ns)
                        }
                        if sl.isOn || sl.isBusy || sl.isCliLingering || sl.wantsAwake || sl.isPaused { autoStuck += 1 }
                    }
                    // Cooperative SafeOff reachability across every reachable state
                    if s.terminating { t += 25; StayLidCore.reduceInto(&s, event: .powerOffGraceElapsed(token: s.powerOffToken, sleepDisabled: false, ruleAvailable: true), now: t, sink: &ns) }
                    for _ in 0..<2 {
                        if case .enabling = s.op { StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false), now: t, sink: &ns) }
                        if case .disabling = s.op { StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns) }
                    }
                    if s.isOn {
                        StayLidCore.reduceInto(&s, event: .requestDisable, now: t, sink: &ns)
                        StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns)
                    } else if s.isPaused || s.pendingRestore != nil || s.cliLeaseCount > 0 {
                        StayLidCore.reduceInto(&s, event: .cancelSafetyPause, now: t, sink: &ns)
                    }
                    if s.lidClosed == true { StayLidCore.reduceInto(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: t, sink: &ns) }
                    if s.backlightDimmed { StayLidCore.reduceInto(&s, event: .backlightRestoreResult(ok: true), now: t, sink: &ns) }
                    if s.isOn || s.isBusy || s.isPaused || s.backlightDimmed || s.idleAssertionHeld || s.terminating || s.cliLeaseCount > 0 || s.manualDimActive || s.isCliLingering || s.isRecoveringOwnerlessDisable { stuck += 1 }
                }
                wBoxes[w].stuck = stuck
                wBoxes[w].lingerCount = lingerCnt
                wBoxes[w].recoveryCount = recCnt
                wBoxes[w].autoStuck = autoStuck
            }
        }
        res.unreachableSafeOffStates = wBoxes.reduce(0) { $0 + $1.stuck }
        res.lingerStatesReached = wBoxes.reduce(0) { $0 + $1.lingerCount }
        res.recoveryStatesReached = wBoxes.reduce(0) { $0 + $1.recoveryCount }
        res.autonomousLingerStuck = wBoxes.reduce(0) { $0 + $1.autoStuck }
    }
    res.livenessElapsed = CFAbsoluteTimeGetCurrent() - tLive
    return res
}

// MARK: - Layer 3D: Finite v1.4.0 AC-Scoped Wake-Hold Composition Model Check

struct WakeHoldFormalResult {
    var visitedStates = 0
    var transitionsChecked = 0
    var completed = false
    var counterexample: String? = nil
    var unreachableSafeOffStates = 0
    var wakeHoldStatesReached = 0
    var acScopedLeaseStatesReached = 0
    var acLingerStatesReached = 0
    var batteryWakeHoldStatesReached = 0
    var batteryScopedLeaseStatesReached = 0
    var batteryScopedLingerStatesReached = 0
    var acLossApplicableStates = 0
    var acLossRevokeStuck = 0
    var batteryRevokeApplicableStates = 0
    var batteryRevokeStuck = 0
    var acScopedExpiryApplicableStates = 0
    var acScopedExpiryStuck = 0
    var bfsElapsed: Double = 0
    var livenessElapsed: Double = 0
}

/// 56-bit canonical abstraction for v1.5.0 wake-hold composition (bits 0..55):
/// encodes wakeHoldActive, confirmedAC, regular+wake-scoped CLI leases, cliLingerAcScoped,
/// userHeld, schedule (on/acOnly), safety pauses, battery buckets, thermal (.nominal/.serious/.critical),
/// thermalGuardEnabled (bit 51), wakeScoped enabling (bit 52), batteryThreshold {0, 20} (bit 53),
/// allowScheduledWakeOnBattery (bit 54), scheduledWakeStopOnSeriousThermal (bit 55),
/// op (.enabling/.disabling including .wakeHold), unownedEnableReason, ownerlessDisableRecovery, and lidClosed.
/// Explicitly excluded from this finite abstraction: uninstall and display assertions.
@inline(__always)
func packV140(_ s: StayLidState, at t: TimeInterval) -> UInt64 {
    var k: UInt64 = 0
    if s.isOn { k |= 1 << 0 }
    if s.terminating { k |= 1 << 1 }
    if s.shouldRestoreOnLaunch { k |= 1 << 2 }
    if s.userHeld { k |= 1 << 3 }
    if s.wakeHoldActive { k |= 1 << 4 }
    if s.confirmedAC { k |= 1 << 5 }
    // cli lease composition: 0=none, 1=regular(1,0), 2=acScoped(1,1), 3=mixed(2,1)
    let cliC: UInt64 = s.cliLeaseCount == 0 ? 0 : (s.acScopedCliLeaseCount == 0 ? 1 : (s.cliLeaseCount == s.acScopedCliLeaseCount ? 2 : 3))
    k |= cliC << 6 // bits 6..7
    let prC: UInt64 = s.pauseReason == nil ? 0 : (s.pauseReason == .battery ? 1 : 2)
    k |= prC << 8 // bits 8..9
    var opC: UInt64 = 0
    if let op = s.op {
        switch op {
        case .enabling(let c, let fp, let sil, let att, _, _, let wakeScoped):
            let fpC: UInt64 = fp == nil ? 0 : (fp == .battery ? 1 : 2)
            opC = 1 + (c ? 1 : 0) + (sil ? 2 : 0) + fpC * 4 // 1..12
            k |= UInt64(min(3, max(0, att))) << 45 // bits 45..46
            if wakeScoped { k |= 1 << 52 }
        case .disabling(let r, _):
            let rC: UInt64 = { switch r { case .user: return 0; case .timer: return 1; case .battery: return 2; case .thermal: return 3; case .lidOpened: return 4; case .schedule: return 5; case .cli: return 6; case .wakeHold: return 7 } }()
            opC = 13 + rC // 13..20
        }
    }
    k |= (opC & 0x1F) << 10 // bits 10..14
    let uorC: UInt64 = {
        guard let r = s.unownedEnableReason else { return 0 }
        switch r { case .cli: return 1; case .schedule: return 2; case .lidOpened: return 3; case .user: return 4; case .wakeHold: return 5; case .thermal: return 6; default: return 1 }
    }()
    k |= (uorC & 0x7) << 15 // bits 15..17
    if s.lidClosed == true { k |= 1 << 18 }
    if s.backlightDimmed { k |= 1 << 19 }
    if s.idleAssertionHeld { k |= 1 << 20 }
    if s.lidWatcherActive { k |= 1 << 21 }
    if s.powerWatcherActive { k |= 1 << 22 }
    let batC: UInt64 = s.battery == nil ? 0 : (!s.battery!.onBattery ? 1 : (s.battery!.percent <= 20 ? 2 : 3))
    k |= batC << 23 // bits 23..24
    let thmC: UInt64 = s.thermal == .critical ? 2 : (s.thermal == .serious ? 1 : 0)
    k |= thmC << 25 // bits 25..26
    if s.ruleAvailable { k |= 1 << 27 }
    if !s.isOn || s.batteryArmed { k |= 1 << 28 }
    if !s.isOn || s.thermalArmed { k |= 1 << 29 }
    let lingerC: UInt64 = s.cliLingerDeadline == nil ? 0 : (s.cliLingerDeadline! <= t ? 1 : 2)
    k |= lingerC << 30 // bits 30..31
    if s.lidClosedSeenDuringLinger { k |= 1 << 32 }
    if s.cliLingerAcScoped { k |= 1 << 33 }
    let recC: UInt64 = {
        guard let r = s.ownerlessDisableFailedReason else { return 0 }
        switch r { case .user: return 1; case .timer: return 2; case .battery: return 3; case .thermal: return 4; case .lidOpened: return 5; case .schedule: return 6; case .cli: return 7; case .wakeHold: return 8 }
    }()
    k |= (recC & 0xF) << 34 // bits 34..37
    let retryC: UInt64 = s.disableRetryAt == nil ? 0 : (s.disableRetryAt! <= t ? 1 : 2)
    k |= retryC << 38 // bits 38..39
    k |= UInt64(min(4, max(0, s.disableRetryAttempt))) << 40 // bits 40..42
    let prAtt: UInt64 = s.pendingRestore.map { UInt64(min(3, max(1, $0.attempt))) } ?? 0
    k |= prAtt << 43 // bits 43..44
    if s.schedule.enabled { k |= 1 << 47 }
    if s.scheduleHeldWindowID != nil { k |= 1 << 48 }
    if s.currentScheduleWindowID != nil { k |= 1 << 49 }
    if s.suppressedScheduleWindowID != nil { k |= 1 << 50 }
    if s.thermalGuardEnabled { k |= 1 << 51 }
    if s.batteryThreshold == 0 { k |= 1 << 53 }
    if s.allowScheduledWakeOnBattery { k |= 1 << 54 }
    if s.scheduledWakeStopOnSeriousThermal { k |= 1 << 55 }
    return k
}

@inline(__always)
func unpackV140(_ k: UInt64, origin: TimeInterval) -> StayLidState {
    var s = StayLidState()
    s.isOn = (k & (1 << 0)) != 0
    s.terminating = (k & (1 << 1)) != 0
    s.powerOffToken = s.terminating ? 1 : 0
    s.shouldRestoreOnLaunch = (k & (1 << 2)) != 0
    s.userHeld = (k & (1 << 3)) != 0
    s.wakeHoldActive = (k & (1 << 4)) != 0
    s.confirmedAC = (k & (1 << 5)) != 0
    switch (k >> 6) & 0x3 {
    case 1: s.cliLeaseCount = 1; s.acScopedCliLeaseCount = 0
    case 2: s.cliLeaseCount = 1; s.acScopedCliLeaseCount = 1
    case 3: s.cliLeaseCount = 2; s.acScopedCliLeaseCount = 1
    default: s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0
    }
    let prC = (k >> 8) & 0x3
    s.pauseReason = prC == 0 ? nil : (prC == 1 ? .battery : .thermal)
    let opC = (k >> 10) & 0x1F
    if opC >= 1 && opC <= 12 {
        let v = opC - 1
        let c = (v & 1) != 0, sil = (v & 2) != 0, att = Int((k >> 45) & 0x3)
        let fpC = v / 4
        let fp: PauseReason? = fpC == 0 ? nil : (fpC == 1 ? .battery : .thermal)
        let wakeScoped = (k & (1 << 52)) != 0
        s.op = .enabling(safetyConsent: c, fromPause: fp, silentResume: sil, attempt: att, allowImmediateResume: false, wakeScoped: wakeScoped)
    } else if opC >= 13 {
        s.op = .disabling(reason: decodeOffReason(min(7, opC - 13)), thresholdAtStart: 20)
    }
    switch (k >> 15) & 0x7 {
    case 1: s.unownedEnableReason = .cli
    case 2: s.unownedEnableReason = .schedule
    case 3: s.unownedEnableReason = .lidOpened
    case 4: s.unownedEnableReason = .user
    case 5: s.unownedEnableReason = .wakeHold
    case 6: s.unownedEnableReason = .thermal
    default: s.unownedEnableReason = nil
    }
    s.lidClosed = (k & (1 << 18)) != 0
    s.backlightDimmed = (k & (1 << 19)) != 0
    s.idleAssertionHeld = (k & (1 << 20)) != 0
    s.lidWatcherActive = (k & (1 << 21)) != 0
    s.powerWatcherActive = (k & (1 << 22)) != 0
    switch (k >> 23) & 0x3 {
    case 1: s.battery = BatteryReading(onBattery: false, percent: 100)
    case 2: s.battery = BatteryReading(onBattery: true, percent: 15)
    case 3: s.battery = BatteryReading(onBattery: true, percent: 90)
    default: s.battery = nil
    }
    switch (k >> 25) & 0x3 {
    case 1: s.thermal = .serious
    case 2: s.thermal = .critical
    default: s.thermal = .nominal
    }
    s.ruleAvailable = (k & (1 << 27)) != 0
    s.batteryArmed = (k & (1 << 28)) != 0
    s.thermalArmed = (k & (1 << 29)) != 0
    let lingerC = (k >> 30) & 0x3
    s.cliLingerDeadline = lingerC == 0 ? nil : (lingerC == 1 ? origin : origin + 60)
    s.lidClosedSeenDuringLinger = (k & (1 << 32)) != 0
    s.cliLingerAcScoped = (k & (1 << 33)) != 0
    let recC = (k >> 34) & 0xF
    if recC > 0 && recC <= 8 { s.ownerlessDisableFailedReason = decodeOffReason(recC - 1) }
    let retryC = (k >> 38) & 0x3
    s.disableRetryAt = retryC == 0 ? nil : (retryC == 1 ? origin : origin + 5)
    s.disableRetryAttempt = Int((k >> 40) & 0x7)
    let prAtt = Int((k >> 43) & 0x3)
    if prAtt > 0 { s.pendingRestore = PendingRestore(at: origin, attempt: prAtt, fromPause: s.pauseReason, silentResume: true, immediate: false) }
    s.schedule = DailySchedule(enabled: (k & (1 << 47)) != 0, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
    s.scheduleHeldWindowID = (k & (1 << 48)) != 0 ? 1 : nil
    s.currentScheduleWindowID = (k & (1 << 49)) != 0 ? 1 : nil
    s.suppressedScheduleWindowID = (k & (1 << 50)) != 0 ? 1 : nil
    s.batteryThreshold = (k & (1 << 53)) != 0 ? 0 : 20; s.thermalGuardEnabled = (k & (1 << 51)) != 0; s.allowScheduledWakeOnBattery = (k & (1 << 54)) != 0; s.scheduledWakeStopOnSeriousThermal = (k & (1 << 55)) != 0; s.clamshellCausesSleep = true
    return s
}

func runV140WakeHoldFormalVerifier(maxStates: Int = 4_000_000) -> WakeHoldFormalResult {
    let t0 = CFAbsoluteTimeGetCurrent()
    let origin: TimeInterval = 10_000
    var res = WakeHoldFormalResult()
    let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    let shardCount = 8
    let rawTables = UnsafeMutablePointer<FlatUInt64Set>.allocate(capacity: shardCount)
    for sh in 0..<shardCount { rawTables.advanced(by: sh).initialize(to: FlatUInt64Set(capacityPow2: 1 << 17)) }
    defer { for sh in 0..<shardCount { rawTables[sh].destroy() }; rawTables.deinitialize(count: shardCount); rawTables.deallocate() }
    let shardTables = ShardPtrBox(ptr: rawTables)
    let batAC = BatteryReading(onBattery: false, percent: 100)
    let batHi = BatteryReading(onBattery: true, percent: 90)
    let batLow = BatteryReading(onBattery: true, percent: 15)
    let schedOn = DailySchedule(enabled: true, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)
    let schedOff = DailySchedule(enabled: false, startMinute: 540, endMinute: 1080, weekdayMask: DailySchedule.maskEveryDay, acOnly: true)

    var frontier = ContiguousArray<UInt64>(); frontier.reserveCapacity(32_768)
    var allStates = ContiguousArray<UInt64>(); allStates.reserveCapacity(262_144)
    for initOn in [false, true] {
        for initLid in [false, true] {
            for (initBat, initConf) in [(batAC, true), (batAC, false), (batHi, false), (nil, false)] as [(BatteryReading?, Bool)] {
                var s = StayLidState()
                var fx = EffectMask()
                StayLidCore.reduceInto(&s, event: .launch(sleepDisabled: initOn, backlightDimmed: false, lidClosed: initLid, clamshellCausesSleep: true, battery: initBat, thermal: .nominal, ruleAvailable: true, confirmedAC: initConf), now: origin, sink: &fx)
                let key = packV140(s, at: origin)
                let sh = Int(FlatUInt64Set.mix(key) >> 61)
                if shardTables.ptr[sh].insert(key) { frontier.append(key); allStates.append(key) }
            }
        }
    }

    let wBoxes = (0..<workers).map { _ in BFSShardWorkerBox(shardCount: shardCount, cap: 2048) }
    let nextShards = (0..<shardCount).map { _ in BFSShardWorkerBox(shardCount: 1, cap: 8192) }

    while !frontier.isEmpty && res.visitedStates < maxStates {
        let levelCount = frontier.count
        res.visitedStates += levelCount
        let activeW = levelCount < 128 ? 1 : workers
        let chunk = (levelCount + activeW - 1) / activeW
        frontier.withUnsafeBufferPointer { fBuf in
            DispatchQueue.concurrentPerform(iterations: activeW) { w in
                let box = wBoxes[w]; box.trans = 0; box.ce = nil
                var s0 = ContiguousArray<UInt64>(); swap(&s0, &box.shards[0]); s0.removeAll(keepingCapacity: true)
                var s1 = ContiguousArray<UInt64>(); swap(&s1, &box.shards[1]); s1.removeAll(keepingCapacity: true)
                var s2 = ContiguousArray<UInt64>(); swap(&s2, &box.shards[2]); s2.removeAll(keepingCapacity: true)
                var s3 = ContiguousArray<UInt64>(); swap(&s3, &box.shards[3]); s3.removeAll(keepingCapacity: true)
                var s4 = ContiguousArray<UInt64>(); swap(&s4, &box.shards[4]); s4.removeAll(keepingCapacity: true)
                var s5 = ContiguousArray<UInt64>(); swap(&s5, &box.shards[5]); s5.removeAll(keepingCapacity: true)
                var s6 = ContiguousArray<UInt64>(); swap(&s6, &box.shards[6]); s6.removeAll(keepingCapacity: true)
                var s7 = ContiguousArray<UInt64>(); swap(&s7, &box.shards[7]); s7.removeAll(keepingCapacity: true)
                defer {
                    swap(&s0, &box.shards[0]); swap(&s1, &box.shards[1]); swap(&s2, &box.shards[2]); swap(&s3, &box.shards[3])
                    swap(&s4, &box.shards[4]); swap(&s5, &box.shards[5]); swap(&s6, &box.shards[6]); swap(&s7, &box.shards[7])
                }
                let lo = w * chunk, hi = min(levelCount, lo + chunk)
                guard lo < hi else { return }
                var tCount = 0, ce: String? = nil
                let tblPtr = shardTables.ptr

                for i in lo..<hi {
                    let curKey = fBuf[i]
                    let state = unpackV140(curKey, origin: origin)
                    var r0 = curKey, r1 = curKey, r2 = curKey, r3 = curKey, rIdx = 0
                    @inline(__always) func enqueueKey(_ nk: UInt64) {
                        if nk != curKey && nk != r0 && nk != r1 && nk != r2 && nk != r3 {
                            switch rIdx & 3 { case 0: r0 = nk; case 1: r1 = nk; case 2: r2 = nk; default: r3 = nk }
                            rIdx &+= 1
                            let mixed = FlatUInt64Set.mix(nk)
                            let sh = Int(mixed >> 61)
                            if !tblPtr[sh].contains(nk, mixed: mixed) {
                                switch sh { case 0: s0.append(nk); case 1: s1.append(nk); case 2: s2.append(nk); case 3: s3.append(nk); case 4: s4.append(nk); case 5: s5.append(nk); case 6: s6.append(nk); default: s7.append(nk) }
                            }
                        }
                    }
                    @inline(__always) func step(_ ev: StayLidEvent, _ tNow: TimeInterval = origin) -> Bool {
                        var next = state; var fx = EffectMask()
                        StayLidCore.reduceInto(&next, event: ev, now: tNow, sink: &fx)
                        tCount += 1
                        let vc = checkStepInvariantsCode(before: state, event: ev, after: next, fx: fx, now: tNow)
                        if vc != 0 { ce = "\(invariantMessage(vc)) on \(ev)\n   BEFORE: \(state)\n   AFTER: \(next)"; return false }
                        enqueueKey(packV140(next, at: tNow))
                        return true
                    }
                    if (state.cliLingerDeadline.map { $0 > origin } ?? false) || (state.disableRetryAt.map { $0 > origin } ?? false) {
                        enqueueKey(packV140(state, at: origin + 200))
                    }
                    // Wake-hold lifecycle + power confirmation
                    if !step(.wakeHoldStarted(ruleAvailable: state.ruleAvailable, watchdogArmed: true)) { break }
                    if !step(.wakeHoldStarted(ruleAvailable: state.ruleAvailable, watchdogArmed: false)) { break }
                    if !step(.wakeHoldEnded) { break }
                    if !step(.wakeHoldRevoked) { break }
                    if !step(.powerConfirmationChanged(confirmedAC: !state.confirmedAC)) { break }
                    // User & schedule overlap
                    if !step(.requestEnable(safetyConsent: false, timerDuration: nil)) { break }
                    if !step(.requestDisable) { break }
                    if !step(.cancelSafetyPause) { break }
                    if !step(.setSchedule(state.schedule.enabled ? schedOff : schedOn, windowID: state.schedule.enabled ? nil : 1)) { break }
                    // CLI leases: regular, inherited AC-scoped, mixed, clean release, crash release
                    if !step(.cliLeaseChanged(count: 1, ruleAvailable: state.ruleAvailable, acScopedCount: 0)) { break }
                    if !step(.cliLeaseChanged(count: 1, ruleAvailable: state.ruleAvailable, acScopedCount: 1)) { break }
                    if !step(.cliLeaseChanged(count: 2, ruleAvailable: state.ruleAvailable, acScopedCount: 1)) { break }
                    if state.cliLeaseCount > 0 {
                        if !step(.cliLeaseChanged(count: 0, ruleAvailable: state.ruleAvailable, cleanFinalRelease: false, lingerSeconds: 0)) { break }
                        if !step(.cliLeaseChanged(count: 0, ruleAvailable: state.ruleAvailable, cleanFinalRelease: true, lingerSeconds: 60)) { break }
                    }
                    if state.cliLingerDeadline != nil {
                        // Test early/exact/overdue linger separately
                        if !step(.cliLingerTick, origin) { break }
                        if !step(.cliLingerTick, origin + 60) { break }
                        if !step(.cliLingerTick, origin + 100) { break }
                        if !step(.cancelCliLinger) { break }
                    }
                    if state.disableRetryAt != nil {
                        // Test exact/early/future retry separately
                        if !step(.disableRetryFired(ruleAvailable: state.ruleAvailable), origin) { break }
                        if !step(.disableRetryFired(ruleAvailable: state.ruleAvailable), origin + 5) { break }
                    }
                    // Power / thermal / thermal-guard toggle / battery-threshold toggle / battery-wake toggle / hardware sample / lid / wake / power-off
                    if !step(.setThermalGuard(!state.thermalGuardEnabled)) { break }
                    if !step(.setBatteryThreshold(state.batteryThreshold == 0 ? 20 : 0)) { break }
                    if !step(.setAllowScheduledWakeOnBattery(!state.allowScheduledWakeOnBattery)) { break }
                    if !step(.setScheduledWakeStopOnSeriousThermal(!state.scheduledWakeStopOnSeriousThermal)) { break }
                    if !step(.batteryChanged(batAC, ruleAvailable: state.ruleAvailable, confirmedAC: true)) { break }
                    if !step(.batteryChanged(batAC, ruleAvailable: state.ruleAvailable, confirmedAC: false)) { break } // providing == nil
                    if !step(.batteryChanged(batHi, ruleAvailable: state.ruleAvailable, confirmedAC: false)) { break }
                    if !step(.batteryChanged(batLow, ruleAvailable: state.ruleAvailable, confirmedAC: false)) { break }
                    if !step(.batteryChanged(nil, ruleAvailable: state.ruleAvailable, confirmedAC: false)) { break }
                    if !step(.thermalChanged(.nominal, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.thermalChanged(.serious, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.thermalChanged(.critical, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.hardwareSampled(battery: batAC, thermal: .nominal, confirmedAC: false, lidClosed: state.lidClosed, clamshellCausesSleep: true, ruleAvailable: state.ruleAvailable)) { break }
                    if !step(.lidChanged(closed: !(state.lidClosed == true), clamshellCausesSleep: true)) { break }
                    if !step(.wake(sleepDisabled: false, battery: batAC, thermal: .nominal, lidClosed: state.lidClosed, ruleAvailable: true, confirmedAC: true)) { break }
                    if !step(.wake(sleepDisabled: true, battery: batHi, thermal: .nominal, lidClosed: state.lidClosed, ruleAvailable: true, confirmedAC: false)) { break }
                    if !step(.powerOffRequested(beforeCleanupSleepDisabled: state.isOn)) { break }
                    if state.terminating {
                        if !step(.powerOffGraceElapsed(token: state.powerOffToken, sleepDisabled: false, ruleAvailable: true), origin + 25) { break }
                    }
                    if case .enabling = state.op {
                        if !step(.enableCompleted(ok: true, rollbackConfirmed: true)) { break }
                        if !step(.enableCompleted(ok: false, rollbackConfirmed: true)) { break }
                        if !step(.enableCompleted(ok: false, rollbackConfirmed: false)) { break }
                    }
                    if case .disabling = state.op {
                        if !step(.disableCompleted(ok: true, sleepConfirmedEnabled: true)) { break }
                        if !step(.disableCompleted(ok: false, sleepConfirmedEnabled: false)) { break }
                        if !step(.disableSkippedDueToAdmission(activeCliLeaseCount: 0, ruleAvailable: state.ruleAvailable, acScopedCount: 0)) { break }
                        if !step(.disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: state.ruleAvailable, acScopedCount: 0)) { break }
                        if !step(.disableSkippedDueToAdmission(activeCliLeaseCount: 1, ruleAvailable: state.ruleAvailable, acScopedCount: 1)) { break }
                    }
                    if state.pendingRestore != nil { if !step(.restoreRetryFired(ruleAvailable: true), origin + 5) { break } }
                }
                box.trans = tCount; box.ce = ce
            }
        }
        for w in 0..<activeW {
            res.transitionsChecked += wBoxes[w].trans
            if res.counterexample == nil, let ce = wBoxes[w].ce { res.counterexample = ce }
        }
        if res.counterexample != nil { break }
        mergeBFSShards(shardTables: shardTables, workerBoxes: wBoxes, nextShards: nextShards, activeWorkers: activeW, shardCount: shardCount, frontier: &frontier, allStates: &allStates, collectAll: true)
    }
    res.completed = frontier.isEmpty && res.counterexample == nil
    res.bfsElapsed = CFAbsoluteTimeGetCurrent() - t0
    let tLive = CFAbsoluteTimeGetCurrent()
    if res.completed {
        let total = allStates.count, chunk = (total + workers - 1) / workers
        allStates.withUnsafeBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: workers) { w in
                let lo = min(total, w * chunk), hi = min(total, lo + chunk)
                var stuck = 0, wakeCnt = 0, acLeaseCnt = 0, acLingerCnt = 0
                var batWakeCnt = 0, batLeaseCnt = 0, batLingerCnt = 0
                var acLossApp = 0, acRevokeStuck = 0, batRevokeApp = 0, batRevokeStuck = 0, acExpApp = 0, acExpStuck = 0
                var ns = NullSink()
                @inline(__always) func checkReachesOff(from s0: StayLidState, event ev: StayLidEvent, tr: TimeInterval) -> Bool {
                    var sr = s0
                    var fx = EffectMask()
                    StayLidCore.reduceInto(&sr, event: ev, now: tr, sink: &fx)
                    if s0.acScopedCliLeaseCount > 0 && !fx.has(EffectMask.dropAcScopedWakeLeases) { return false }
                    if case .enabling = sr.op {
                        StayLidCore.reduceInto(&sr, event: .enableCompleted(ok: true), now: tr, sink: &fx)
                    }
                    if case .disabling = sr.op,
                       fx.has(EffectMask.setSleepOff) || (s0.isOn && s0.isBusy && !s0.isEnabling) {
                        StayLidCore.reduceInto(&sr, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: tr, sink: &fx)
                    }
                    return !(sr.isOn || sr.isBusy || sr.wantsAwake || sr.hasAcScopedWakeOwnership || sr.isPaused
                        || sr.pendingRestore != nil || sr.shouldRestoreOnLaunch)
                }
                for i in lo..<hi {
                    let k = buf[i]
                    let isConfirmedACBit = (k & (1 << 5)) != 0
                    if (k & (1 << 4)) != 0 { wakeCnt += 1; if !isConfirmedACBit { batWakeCnt += 1 } }
                    if ((k >> 6) & 0x3) >= 2 { acLeaseCnt += 1; if !isConfirmedACBit { batLeaseCnt += 1 } }
                    if (k & (1 << 33)) != 0 { acLingerCnt += 1; if !isConfirmedACBit { batLingerCnt += 1 } }
                    let s0 = unpackV140(k, origin: origin)
                    let isAcScopedOnly = !s0.terminating && s0.hasAcScopedWakeOwnership
                        && !s0.userHeld && s0.scheduleHeldWindowID == nil
                        && s0.cliLeaseCount == s0.acScopedCliLeaseCount && !s0.shouldRestoreOnLaunch
                    // MARKED EDIT 2026-12-10: L1/L3 bodies moved unchanged into checkReachesOff (shared with L2); flag-off behaviour identical
                    // L1: powerConfirmationChanged(false) on every wake-scoped-only state, split by allowScheduledWakeOnBattery
                    if isAcScopedOnly {
                        let tr = origin + 1
                        acLossApp += 1
                        if !s0.allowScheduledWakeOnBattery {
                            if !checkReachesOff(from: s0, event: .powerConfirmationChanged(confirmedAC: false), tr: tr) {
                                acRevokeStuck += 1
                            }
                        } else {
                            var sr = s0
                            var revokeFX = EffectMask()
                            StayLidCore.reduceInto(&sr, event: .powerConfirmationChanged(confirmedAC: false), now: tr, sink: &revokeFX)
                            let scopeMustFail = !oracleBatteryWakeOK(sr) || sr.thermal == .critical || (sr.scheduledWakeStopOnSeriousThermal && sr.thermal.rawValue > ThermalLevel.fair.rawValue) || (sr.batteryThreshold > 0 && sr.battery == nil)
                            if scopeMustFail {
                                if !checkReachesOff(from: s0, event: .powerConfirmationChanged(confirmedAC: false), tr: tr) {
                                    acRevokeStuck += 1
                                }
                            } else {
                                if !sr.hasAcScopedWakeOwnership || revokeFX.has(EffectMask.setSleepOff) || revokeFX.has(EffectMask.dropAcScopedWakeLeases) {
                                    acRevokeStuck += 1
                                }
                            }
                        }

                        // L2: From every wake-scoped-only state with flag on and !confirmedAC, all unconditional revocations + thermal cutoff rules must hold
                        // (note: batAC has onBattery == false, so a waiting AC-only DailySchedule window legitimately claims scheduleHeldWindowID after wake scope is revoked).
                        if s0.allowScheduledWakeOnBattery && !s0.confirmedAC {
                            batRevokeApp += 1
                            let waitingAcSchedule = s0.schedule.isValid && s0.currentScheduleWindowID != nil && s0.suppressedScheduleWindowID == nil
                            let alwaysOffRevocations: [StayLidEvent] = [
                                .batteryChanged(batLow, ruleAvailable: s0.ruleAvailable, confirmedAC: false),
                                .batteryChanged(nil, ruleAvailable: s0.ruleAvailable, confirmedAC: false),
                                .thermalChanged(.critical, ruleAvailable: s0.ruleAvailable),
                                .setAllowScheduledWakeOnBattery(false),
                                .setBatteryThreshold(100),
                                .wakeHoldRevoked
                            ]
                            var l2Failed = false
                            for rev in alwaysOffRevocations {
                                if !checkReachesOff(from: s0, event: rev, tr: tr) {
                                    l2Failed = true; break
                                }
                            }
                            if !l2Failed {
                                if s0.scheduledWakeStopOnSeriousThermal {
                                    if !checkReachesOff(from: s0, event: .thermalChanged(.serious, ruleAvailable: s0.ruleAvailable), tr: tr) {
                                        l2Failed = true
                                    }
                                } else {
                                    var ss = s0; var sfx = EffectMask()
                                    StayLidCore.reduceInto(&ss, event: .thermalChanged(.serious, ruleAvailable: s0.ruleAvailable), now: tr, sink: &sfx)
                                    if !ss.hasAcScopedWakeOwnership || sfx.has(EffectMask.setSleepOff) || sfx.has(EffectMask.dropAcScopedWakeLeases) {
                                        l2Failed = true
                                    } else if !checkReachesOff(from: ss, event: .setScheduledWakeStopOnSeriousThermal(true), tr: tr + 1) {
                                        l2Failed = true
                                    }
                                }
                            }
                            if !l2Failed {
                                let unkEv = StayLidEvent.batteryChanged(batAC, ruleAvailable: s0.ruleAvailable, confirmedAC: false)
                                if waitingAcSchedule {
                                    var su = s0; var ufx = EffectMask()
                                    StayLidCore.reduceInto(&su, event: unkEv, now: tr, sink: &ufx)
                                    if su.hasAcScopedWakeOwnership
                                        || (s0.acScopedCliLeaseCount > 0 && !ufx.has(EffectMask.dropAcScopedWakeLeases))
                                        || su.scheduleHeldWindowID != s0.currentScheduleWindowID {
                                        l2Failed = true
                                    }
                                } else if !checkReachesOff(from: s0, event: unkEv, tr: tr) {
                                    l2Failed = true
                                }
                            }
                            if l2Failed { batRevokeStuck += 1 }
                        }

                        // MARKED EDIT 2026-12-11: owner decision 2026-12-11: no forced time limit / user fallback criteria (L3 split 3 ways: idle expiry -> Off; lease handoff -> keeps scope & wakeHoldRevoked -> Off; stale !wakeHoldActive -> no-op)
                        // L3: Effect-backed wake-scoped expiry check (.wakeHoldEnded) split three ways
                        acExpApp += 1
                        if s0.wakeHoldActive && s0.acScopedCliLeaseCount == 0 && !s0.cliLingerAcScoped {
                            if !checkReachesOff(from: s0, event: .wakeHoldEnded, tr: tr) {
                                acExpStuck += 1
                            }
                        } else if s0.wakeHoldActive && s0.acScopedCliLeaseCount > 0 {
                            var sr = s0; var efx = EffectMask()
                            StayLidCore.reduceInto(&sr, event: .wakeHoldEnded, now: tr, sink: &efx)
                            let handoffOK = !sr.wakeHoldActive
                                && sr.cliLeaseCount == s0.cliLeaseCount
                                && sr.acScopedCliLeaseCount == s0.acScopedCliLeaseCount
                                && sr.cliLingerDeadline == s0.cliLingerDeadline
                                && sr.cliLingerAcScoped == s0.cliLingerAcScoped
                                && !efx.has(EffectMask.dropAcScopedWakeLeases)
                                && !efx.has(EffectMask.setSleepOff)
                                && sr.hasAcScopedWakeOwnership
                            if !handoffOK || !checkReachesOff(from: sr, event: .wakeHoldRevoked, tr: tr + 1) {
                                acExpStuck += 1
                            }
                        } else if !s0.wakeHoldActive {
                            var sr = s0; var efx = EffectMask()
                            StayLidCore.reduceInto(&sr, event: .wakeHoldEnded, now: tr, sink: &efx)
                            if packV140(sr, at: tr) != packV140(s0, at: tr) || efx.bits != 0 {
                                acExpStuck += 1
                            }
                        }
                    }
                    // Scripted manual recovery reachability across every reachable state
                    var s = s0; var t = origin
                    if s.terminating { t += 25; StayLidCore.reduceInto(&s, event: .powerOffGraceElapsed(token: s.powerOffToken, sleepDisabled: false, ruleAvailable: true), now: t, sink: &ns) }
                    for _ in 0..<2 {
                        if case .enabling = s.op { StayLidCore.reduceInto(&s, event: .enableCompleted(ok: false, rollbackConfirmed: true), now: t, sink: &ns) }
                        if case .disabling = s.op { StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns) }
                    }
                    if s.isOn {
                        StayLidCore.reduceInto(&s, event: .requestDisable, now: t, sink: &ns)
                        StayLidCore.reduceInto(&s, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: t, sink: &ns)
                    } else if s.isPaused || s.pendingRestore != nil || s.cliLeaseCount > 0 || s.shouldRestoreOnLaunch {
                        StayLidCore.reduceInto(&s, event: .cancelSafetyPause, now: t, sink: &ns)
                    }
                    if s.lidClosed == true { StayLidCore.reduceInto(&s, event: .lidChanged(closed: false, clamshellCausesSleep: true), now: t, sink: &ns) }
                    if s.backlightDimmed { StayLidCore.reduceInto(&s, event: .backlightRestoreResult(ok: true), now: t, sink: &ns) }
                    if s.isOn || s.isBusy || s.isPaused || s.backlightDimmed || s.idleAssertionHeld || s.displayAssertionHeld
                        || s.terminating || s.cliLeaseCount > 0 || s.wakeHoldActive || s.acScopedCliLeaseCount > 0
                        || s.isCliLingering || s.isRecoveringOwnerlessDisable || s.pendingRestore != nil || s.shouldRestoreOnLaunch {
                        stuck += 1
                    }
                }
                wBoxes[w].stuck = stuck
                wBoxes[w].lingerCount = wakeCnt
                wBoxes[w].recoveryCount = acLeaseCnt
                wBoxes[w].autoStuck = acRevokeStuck
                wBoxes[w].extraA = acLingerCnt
                wBoxes[w].extraB = acLossApp
                wBoxes[w].extraC = acExpApp
                wBoxes[w].extraD = acExpStuck
                wBoxes[w].extraE = batWakeCnt
                wBoxes[w].extraF = batLeaseCnt
                wBoxes[w].extraG = batLingerCnt
                wBoxes[w].extraH = batRevokeApp
                wBoxes[w].extraI = batRevokeStuck
            }
        }
        res.unreachableSafeOffStates = wBoxes.reduce(0) { $0 + $1.stuck }
        res.wakeHoldStatesReached = wBoxes.reduce(0) { $0 + $1.lingerCount }
        res.acScopedLeaseStatesReached = wBoxes.reduce(0) { $0 + $1.recoveryCount }
        res.acLossRevokeStuck = wBoxes.reduce(0) { $0 + $1.autoStuck }
        res.acLingerStatesReached = wBoxes.reduce(0) { $0 + $1.extraA }
        res.acLossApplicableStates = wBoxes.reduce(0) { $0 + $1.extraB }
        res.acScopedExpiryApplicableStates = wBoxes.reduce(0) { $0 + $1.extraC }
        res.acScopedExpiryStuck = wBoxes.reduce(0) { $0 + $1.extraD }
        res.batteryWakeHoldStatesReached = wBoxes.reduce(0) { $0 + $1.extraE }
        res.batteryScopedLeaseStatesReached = wBoxes.reduce(0) { $0 + $1.extraF }
        res.batteryScopedLingerStatesReached = wBoxes.reduce(0) { $0 + $1.extraG }
        res.batteryRevokeApplicableStates = wBoxes.reduce(0) { $0 + $1.extraH }
        res.batteryRevokeStuck = wBoxes.reduce(0) { $0 + $1.extraI }
    }
    res.livenessElapsed = CFAbsoluteTimeGetCurrent() - tLive
    return res
}

// MARK: - Run All Verification Layers

runRegressionScenarios()
let tReg = CFAbsoluteTimeGetCurrent() - tStart

let tPropStart = CFAbsoluteTimeGetCurrent()
runPropertyTests(traceCount: 25_000)
let tProp = CFAbsoluteTimeGetCurrent() - tPropStart

// 3A: Apples-to-apples speed benchmark on v1.0.2 domain (5.7967s baseline)
let bench = runParallelFormalVerifier(maxStates: 1_000_000, includeThermalAndAcOnly: false, verifyMultiStepLiveness: true)
// 3B: Finite v1.1 reducer model check (Thermal Guard + AC-Only + persisted-launch seeds + SafeOff reachability)
let full = runParallelFormalVerifier(maxStates: 6_000_000, includeThermalAndAcOnly: true, verifyMultiStepLiveness: true)
// 3C: Finite v1.3.0 composition model check (Schedule + CLI + Linger + Recovery + One-Shot + Manual Dim + Wake + Safety)
let v130mc = runV130FormalVerifier(maxStates: 4_000_000)
// 3D: Finite v1.5.0 wake-hold composition model check (56-bit: WakeHold + ConfirmedAC + AllowBattery + ThermalCutoff + Inherited Scoped Leases + Safety)
let v140mc = runV140WakeHoldFormalVerifier(maxStates: 4_000_000)

let totalTime = CFAbsoluteTimeGetCurrent() - tStart
let v102BaselineSeconds = 5.7967
let speedup = v102BaselineSeconds / max(0.0001, bench.bfsElapsed)

print("=== StayLid v1.5.0 Verification Report ===")
print(String(format: "1. Regression Scenarios (S1–S153): %d/%d passed (%.4fs)", passCount, passCount + failMessages.count, tReg))
for f in failMessages { print("   ❌ FAIL: \(f)") }
print(String(format: "2. Property-Based Tests (B1–B63, I1–I85): %d traces / %d transitions + %d helper props -> %@ (%.4fs)",
             propertyTraces, propertyTransitions, helperChecks, propertyFailure == nil ? "PASS (0 failures)" : "FAIL: \(propertyFailure!)", tProp))
print(String(format: "3A. Multi-Core Bit-Packed BFS (v1.0.2 domain + SafeOff reachability): %d states / %d transitions / recovery=%d / stuck=%d -> %@ (BFS %.4fs [%.1fx faster than v1.0.2 5.80s], reachability %.4fs)",
             bench.visitedStates, bench.transitionsChecked, bench.livenessViolations, bench.unreachableSafeOffStates,
             (bench.completed && bench.livenessViolations == 0 && bench.unreachableSafeOffStates == 0) ? "PASS (no counterexample in explored abstraction)" : "FAIL",
             bench.bfsElapsed, speedup, bench.livenessElapsed))
print(String(format: "3B. Finite v1.1 reducer model check (Thermal + AC-Only + Persisted Launch Seeds): %d states / %d transitions / recovery=%d / stuck=%d -> %@ (BFS %.4fs, reachability %.4fs)",
             full.visitedStates, full.transitionsChecked, full.livenessViolations, full.unreachableSafeOffStates,
             (full.completed && full.livenessViolations == 0 && full.unreachableSafeOffStates == 0) ? "PASS (no counterexample in explored abstraction)" : (full.counterexample != nil ? "COUNTEREXAMPLE" : (!full.completed ? "STATE-LIMIT" : "FAIL")),
             full.bfsElapsed, full.livenessElapsed))
print(String(format: "3C. Finite v1.3.0 composition model check (Schedule + CLI + Linger + Recovery + One-Shot + Manual Dim + Wake): %d states (%d linger, %d recovery) / %d transitions / stuck=%d / lingerAutoOffStuck=%d -> %@ (BFS %.4fs, reachability %.4fs)",
             v130mc.visitedStates, v130mc.lingerStatesReached, v130mc.recoveryStatesReached, v130mc.transitionsChecked,
             v130mc.unreachableSafeOffStates, v130mc.autonomousLingerStuck,
             (v130mc.completed && v130mc.counterexample == nil && v130mc.unreachableSafeOffStates == 0 && v130mc.autonomousLingerStuck == 0 && v130mc.lingerStatesReached > 0) ? "PASS (no counterexample in explored finite abstraction)" : (v130mc.counterexample != nil ? "COUNTEREXAMPLE" : (!v130mc.completed ? "STATE-LIMIT" : "FAIL")),
             v130mc.bfsElapsed, v130mc.livenessElapsed))
let v140OK = v140mc.completed && v140mc.counterexample == nil && v140mc.unreachableSafeOffStates == 0
    && v140mc.acLossRevokeStuck == 0 && v140mc.batteryRevokeStuck == 0 && v140mc.acScopedExpiryStuck == 0
    && v140mc.wakeHoldStatesReached > 0 && v140mc.acScopedLeaseStatesReached > 0 && v140mc.acLingerStatesReached > 0
    && v140mc.batteryWakeHoldStatesReached > 0 && v140mc.batteryScopedLeaseStatesReached > 0 && v140mc.batteryScopedLingerStatesReached > 0
    && v140mc.acLossApplicableStates > 0 && v140mc.batteryRevokeApplicableStates > 0 && v140mc.acScopedExpiryApplicableStates > 0
print(String(format: "3D. Finite v1.5.0 wake-hold model check (56-bit; AC+Battery WakeHold + ThermalCutoff + Inherited Leases + Scoped Linger + ThermalGuard + Threshold + Safety): %d states (%d wakeHold [%d bat], %d scopedLeases [%d bat], %d scopedLinger [%d bat]) / %d transitions / manualRecoveryStuck=%d / L1_acLossStuck=%d (%d app) / L2_batRevokeStuck=%d (%d app) / L3_expiryStuck=%d (%d app) -> %@ (BFS %.4fs, reachability %.4fs)",
             v140mc.visitedStates, v140mc.wakeHoldStatesReached, v140mc.batteryWakeHoldStatesReached,
             v140mc.acScopedLeaseStatesReached, v140mc.batteryScopedLeaseStatesReached,
             v140mc.acLingerStatesReached, v140mc.batteryScopedLingerStatesReached,
             v140mc.transitionsChecked, v140mc.unreachableSafeOffStates,
             v140mc.acLossRevokeStuck, v140mc.acLossApplicableStates,
             v140mc.batteryRevokeStuck, v140mc.batteryRevokeApplicableStates,
             v140mc.acScopedExpiryStuck, v140mc.acScopedExpiryApplicableStates,
             v140OK ? "PASS (no counterexample in explored finite abstraction)" : (v140mc.counterexample != nil ? "COUNTEREXAMPLE" : (!v140mc.completed ? "STATE-LIMIT" : "FAIL")),
             v140mc.bfsElapsed, v140mc.livenessElapsed))
for (label, r) in [("3A", bench), ("3B", full), ("3C", v130mc)] {
    if let ce = r.counterexample { print("   🔍 Counterexample (\(label)): \(ce)") }
}
if let ce = v140mc.counterexample { print("   🔍 Counterexample (3D): \(ce)") }
print(String(format: "Total verification runtime: %.4fs", totalTime))

let allOK = failMessages.isEmpty && propertyFailure == nil
    && bench.completed && bench.counterexample == nil && bench.livenessViolations == 0 && bench.unreachableSafeOffStates == 0
    && full.completed && full.counterexample == nil && full.livenessViolations == 0 && full.unreachableSafeOffStates == 0
    && v130mc.completed && v130mc.counterexample == nil && v130mc.unreachableSafeOffStates == 0 && v130mc.autonomousLingerStuck == 0 && v130mc.lingerStatesReached > 0
    && v140OK
exit(allOK ? 0 : 1)
