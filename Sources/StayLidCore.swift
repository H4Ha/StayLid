// StayLidCore — Pure Functional State Machine (Zero IO)
// Compiled directly into StayLid.app, property-based tests, and BFS model checker.

import Foundation

struct BatteryReading: Equatable, Hashable { var onBattery: Bool; var percent: Int }
enum OffReason: String, Equatable, Hashable { case user, timer, battery }
enum PowerOp: Equatable, Hashable {
    case enabling(lowBatteryConsent: Bool, fromBatteryPause: Bool, attempt: Int, allowImmediateResume: Bool)
    case disabling(reason: OffReason, thresholdAtStart: Int)
}
struct PendingRestore: Equatable, Hashable { var at: TimeInterval; var attempt: Int; var fromPause, immediate: Bool }
enum NotifyKind: Equatable, Hashable {
    case lowBatteryPaused(percent: Int?), lowBatteryOff, timerEnded, timerOffFailed, missingRule, autoResumed, autoResumeFailed(fromBatteryPause: Bool), externallyDisabled
}
enum AlertKind: Equatable, Hashable { case enableFailed, disableFailed, sleepStillDisabled, uninstallFailedSleep }
enum StayLidEffect: Equatable {
    case setSleepDisabled(Bool), syncDisableSleepOnExit(interactive: Bool), sleepNow
    case acquireIdleAssertion, releaseIdleAssertion, dimBacklight, restoreBacklight(wakeDisplay: Bool), reassertBacklightSoon
    case notify(NotifyKind), alert(AlertKind), schedulePowerOffGrace(token: Int), persistState
}

struct StayLidState: Equatable, Hashable {
    var isOn = false, terminating = false, uninstalled = false, userQuit = false, op: PowerOp? = nil, powerOffToken = 0
    var shouldRestoreOnLaunch = false, pausedForLowBattery = false
    var deadline: TimeInterval? = nil, timerTotalDuration: TimeInterval = 0, sessionStartedAt: TimeInterval? = nil
    var batteryThreshold = 20, dimFailures = 0
    var idleAssertionHeld = false, lidWatcherActive = false, powerWatcherActive = false, backlightDimmed = false, batteryArmed = true
    var pendingDimAt: TimeInterval? = nil, timerRetryAt: TimeInterval? = nil, pendingRestore: PendingRestore? = nil
    var pendingTimerDurationOnEnable: TimeInterval? = nil, pendingTimerDeadlineOnEnable: TimeInterval? = nil
    var lidClosed: Bool? = false, clamshellCausesSleep = true, battery: BatteryReading? = nil, ruleAvailable = true

    var isBusy: Bool { op != nil }
    var isPaused: Bool { !isOn && pausedForLowBattery }
    var canDimNow: Bool { isOn && !terminating && lidClosed == true && clamshellCausesSleep && !backlightDimmed }
    var batteryResumePercent: Int { min(100, batteryThreshold + Self.batteryHysteresis) }
    static let batteryHysteresis = 5, maxRestoreAttempts = 3, maxDimFailures = 5
    static let lidDebounceSeconds: TimeInterval = 0.5, timerRetrySeconds: TimeInterval = 30, restoreRetrySeconds: TimeInterval = 2

    func isBatteryRecovered(allowImmediateResume: Bool = false) -> Bool {
        guard batteryThreshold > 0 else { return true }
        guard let b = battery else { return false }
        return !b.onBattery || (allowImmediateResume ? b.percent > batteryThreshold : b.percent >= batteryResumePercent)
    }
    func needsLowBatteryConsent() -> Bool { batteryThreshold > 0 && battery.map { $0.onBattery && $0.percent <= batteryThreshold } == true }
    func timerExpired(at now: TimeInterval) -> Bool { deadline.map { $0 <= now } == true }
}

enum StayLidEvent: Equatable {
    case launch(sleepDisabled: Bool, backlightDimmed: Bool, lidClosed: Bool?, clamshellCausesSleep: Bool, battery: BatteryReading?, ruleAvailable: Bool)
    case requestEnable(lowBatteryConsent: Bool, timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil), requestDisable, cancelLowBatteryPause
    case setTimer(duration: TimeInterval, deadline: TimeInterval? = nil), extendTimer(seconds: TimeInterval), cancelTimer, setBatteryThreshold(Int)
    case lidChanged(closed: Bool, clamshellCausesSleep: Bool), lidDebounceFired, lidTick(lidClosed: Bool?, clamshellCausesSleep: Bool)
    case backlightDimResult(ok: Bool), backlightRestoreResult(ok: Bool), assertionResult(held: Bool)
    case batteryChanged(BatteryReading?, ruleAvailable: Bool), systemSync(sleepDisabled: Bool?, ruleAvailable: Bool)
    case timerTick, restoreRetryFired(ruleAvailable: Bool), enableCompleted(ok: Bool), disableCompleted(ok: Bool, sleepConfirmedEnabled: Bool)
    case wake(sleepDisabled: Bool?, battery: BatteryReading?, lidClosed: Bool?, ruleAvailable: Bool), displayWake(lidClosed: Bool?)
    case powerOffRequested(beforeCleanupSleepDisabled: Bool?), powerOffGraceElapsed(token: Int, sleepDisabled: Bool?, ruleAvailable: Bool)
    case exitCleanup(interactive: Bool, beforeCleanupSleepDisabled: Bool?), uninstallCommit(sleepConfirmedEnabled: Bool, ruleRemoved: Bool)
}

enum StayLidCore {
    static func deadlineForClockTime(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date {
        let time = DateComponents(hour: max(0, min(23, hour)), minute: max(0, min(59, minute)), second: 0)
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward) ?? now.addingTimeInterval(3600)
    }
    static func clampedCustomDuration(hours: Int, minutes: Int) -> TimeInterval {
        TimeInterval(max(1, min(1440, max(0, hours) * 60 + max(0, minutes))) * 60)
    }
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded(.up))), h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
    static func formatCompactBadge(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded(.up)))
        if t >= 3600 { let h = t / 3600, m = (t % 3600) / 60; return m > 0 ? "\(h)h\(m)m" : "\(h)h" }
        return t >= 60 ? "\(t / 60)m" : "\(t)s"
    }

    static func reduce(_ s: inout StayLidState, event: StayLidEvent, now: TimeInterval) -> [StayLidEffect] {
        var fx: [StayLidEffect] = []
        if s.uninstalled { if case .backlightRestoreResult(true) = event { s.backlightDimmed = false }; return fx }

        func clearTimer() { s.deadline = nil; s.timerTotalDuration = 0; s.timerRetryAt = nil }
        func resetIntent(_ notify: NotifyKind? = nil) {
            clearTimer(); s.pausedForLowBattery = false; s.shouldRestoreOnLaunch = false; s.powerWatcherActive = false
            fx.append(.persistState); if let n = notify { fx.append(.notify(n)) }
        }
        func holdPause(notify: Bool) {
            s.pausedForLowBattery = true; s.shouldRestoreOnLaunch = true; s.powerWatcherActive = true
            fx.append(.persistState); if notify { fx.append(.notify(.lowBatteryPaused(percent: s.battery?.percent))) }
        }
        func startProtection(consent: Bool) {
            if !s.idleAssertionHeld { fx.append(.acquireIdleAssertion) }
            s.lidWatcherActive = true; s.powerWatcherActive = true; s.batteryArmed = !consent
            if s.canDimNow && s.pendingDimAt == nil { s.dimFailures = 0; s.pendingDimAt = now + StayLidState.lidDebounceSeconds }
            checkBattery(immediate: false)
        }
        func stopProtection(restoreWhileClosed: Bool, keepPowerWatcher: Bool) {
            if s.idleAssertionHeld { s.idleAssertionHeld = false; fx.append(.releaseIdleAssertion) }
            s.powerWatcherActive = keepPowerWatcher; s.pendingDimAt = nil; s.dimFailures = 0
            if s.backlightDimmed {
                let closed = s.lidClosed == true
                if !(closed && !restoreWhileClosed) { fx.append(.restoreBacklight(wakeDisplay: !closed)) }
                s.lidWatcherActive = true
            } else { s.lidWatcherActive = false }
        }
        func startEnable(consent: Bool, fromPause: Bool, attempt: Int, immediate: Bool, dur: TimeInterval? = nil, deadline: TimeInterval? = nil) {
            guard !s.terminating, !s.isBusy, !s.isOn, deadline.map({ $0 > now }) ?? true else { return }
            s.pendingRestore = nil; s.pendingTimerDurationOnEnable = dur; s.pendingTimerDeadlineOnEnable = deadline
            s.op = .enabling(lowBatteryConsent: consent, fromBatteryPause: fromPause, attempt: attempt, allowImmediateResume: immediate)
            fx.append(.setSleepDisabled(true))
        }
        func startDisable(_ reason: OffReason) {
            guard !s.terminating, !s.isBusy, s.isOn else { return }
            s.op = .disabling(reason: reason, thresholdAtStart: s.batteryThreshold); fx.append(.setSleepDisabled(false))
        }
        func attemptRestore(attempt: Int, fromPause: Bool, immediate: Bool) {
            guard !s.terminating, !s.isBusy, !s.isOn, (s.shouldRestoreOnLaunch || s.pausedForLowBattery) else { return }
            if s.timerExpired(at: now) { resetIntent(); return }
            if (fromPause || s.pausedForLowBattery) ? !s.isBatteryRecovered(allowImmediateResume: immediate) : s.needsLowBatteryConsent() { holdPause(notify: true); return }
            guard s.ruleAvailable else { resetIntent(.missingRule); return }
            startEnable(consent: false, fromPause: fromPause, attempt: attempt, immediate: immediate)
        }
        func checkBattery(immediate: Bool) {
            if s.isOn {
                guard s.batteryThreshold > 0, let b = s.battery else { return }
                if !b.onBattery || b.percent > s.batteryThreshold { s.batteryArmed = true }
                else if s.batteryArmed && !s.isBusy { s.batteryArmed = false; startDisable(.battery) }
            } else if s.pausedForLowBattery && !s.isBusy && !s.terminating && s.pendingRestore == nil {
                if s.timerExpired(at: now) { resetIntent(); return }
                guard s.isBatteryRecovered(allowImmediateResume: immediate) else { return }
                guard s.ruleAvailable else { resetIntent(.missingRule); return }
                attemptRestore(attempt: 1, fromPause: true, immediate: immediate)
            }
        }
        func runTimerTick() {
            guard !s.terminating, s.timerExpired(at: now) else { return }
            if !s.isOn {
                if s.isBusy { return }
                s.pendingRestore = nil; resetIntent()
            } else if s.timerRetryAt.map({ now >= $0 }) ?? true { startDisable(.timer) }
        }
        func doExit(interactive: Bool, beforeCleanup: Bool?) {
            if interactive { s.userQuit = true }
            if s.terminating {
                if interactive { resetIntent(); if beforeCleanup != false { fx.append(.syncDisableSleepOnExit(interactive: true)) } }
                return
            }
            s.terminating = true; s.pendingRestore = nil; s.pendingDimAt = nil; s.pendingTimerDurationOnEnable = nil; s.pendingTimerDeadlineOnEnable = nil
            s.timerRetryAt = nil; s.lidWatcherActive = false; s.powerWatcherActive = false
            if interactive { s.shouldRestoreOnLaunch = false; s.pausedForLowBattery = false; clearTimer() }
            if s.backlightDimmed { fx.append(.restoreBacklight(wakeDisplay: s.lidClosed != true)) }
            if !interactive {
                if case .disabling(let reason, _) = s.op, beforeCleanup == false {
                    if reason == .battery && !s.timerExpired(at: now) { s.pausedForLowBattery = true; s.shouldRestoreOnLaunch = true }
                    else { s.shouldRestoreOnLaunch = false; s.pausedForLowBattery = false; clearTimer() }
                } else if s.isOn && beforeCleanup == false { s.shouldRestoreOnLaunch = false; s.pausedForLowBattery = false; clearTimer() }
                else if case .enabling = s.op, !s.isOn, beforeCleanup == true { s.shouldRestoreOnLaunch = true; s.pausedForLowBattery = false }
            }
            s.op = nil; s.isOn = false; s.sessionStartedAt = nil
            if beforeCleanup != false { fx.append(.syncDisableSleepOnExit(interactive: interactive)) }
            if s.idleAssertionHeld { s.idleAssertionHeld = false; fx.append(.releaseIdleAssertion) }
            fx.append(.persistState)
        }

        switch event {
        case .launch(let on, let dimmed, let lid, let causes, let bat, let rule):
            s.lidClosed = lid; s.clamshellCausesSleep = causes; s.battery = bat; s.ruleAvailable = rule; s.backlightDimmed = dimmed; s.isOn = on
            if dimmed && lid != true { fx.append(.restoreBacklight(wakeDisplay: true)) }
            if on { s.pausedForLowBattery = false; s.shouldRestoreOnLaunch = true; s.sessionStartedAt = now; fx.append(.persistState); startProtection(consent: false); runTimerTick() }
            else if s.shouldRestoreOnLaunch || s.pausedForLowBattery { if dimmed { s.lidWatcherActive = true }; attemptRestore(attempt: 1, fromPause: s.pausedForLowBattery, immediate: false) }
            else { clearTimer(); if dimmed { s.lidWatcherActive = true }; fx.append(.persistState) }

        case .requestEnable(let consent, let dur, let deadline): startEnable(consent: consent, fromPause: false, attempt: 0, immediate: false, dur: dur, deadline: deadline)
        case .requestDisable: startDisable(.user)
        case .cancelLowBatteryPause: guard !s.isBusy, !s.terminating else { return fx }; s.pendingRestore = nil; resetIntent()
        case .setTimer(let dur, let deadline):
            let end = deadline ?? now + dur; guard !s.isBusy, !s.terminating, end > now else { return fx }
            if s.isOn { s.deadline = end; s.timerTotalDuration = end - now; s.timerRetryAt = nil; fx.append(.persistState) }
            else { startEnable(consent: false, fromPause: false, attempt: 0, immediate: false, dur: dur, deadline: deadline) }
        case .extendTimer(let sec):
            guard !s.isBusy, !s.terminating, sec > 0, s.isOn else { return fx }
            let dl = max(now, s.deadline ?? now) + sec
            s.deadline = dl; s.timerTotalDuration = max(s.timerTotalDuration, dl - now); s.timerRetryAt = nil; fx.append(.persistState)
        case .cancelTimer: guard !s.terminating else { return fx }; clearTimer(); fx.append(.persistState)
        case .setBatteryThreshold(let pct):
            guard !s.terminating else { return fx }
            s.batteryThreshold = max(0, min(80, pct)); s.batteryArmed = true; fx.append(.persistState); checkBattery(immediate: true)

        case .lidChanged(let closed, let causes):
            s.lidClosed = closed; s.clamshellCausesSleep = causes; s.pendingDimAt = nil
            if closed { if s.isOn && !s.terminating { s.dimFailures = 0; s.pendingDimAt = now + StayLidState.lidDebounceSeconds } }
            else { if s.backlightDimmed { fx.append(.restoreBacklight(wakeDisplay: true)) }; if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false } }
        case .lidDebounceFired:
            guard let due = s.pendingDimAt, now >= due else { return fx }
            s.pendingDimAt = nil; if s.canDimNow { fx.append(.dimBacklight) }
        case .lidTick(let lid, let causes):
            s.lidClosed = lid; s.clamshellCausesSleep = causes
            if let due = s.pendingDimAt, now >= due { s.pendingDimAt = nil; if s.canDimNow { fx.append(.dimBacklight) }; return fx }
            if s.backlightDimmed && lid != true { fx.append(.restoreBacklight(wakeDisplay: true)) }
            else if s.canDimNow && s.pendingDimAt == nil && s.dimFailures < StayLidState.maxDimFailures { fx.append(.dimBacklight) }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }

        case .backlightDimResult(let ok):
            if ok { s.backlightDimmed = true; s.dimFailures = 0; if !s.terminating { s.lidWatcherActive = true; if s.lidClosed != true { fx.append(.restoreBacklight(wakeDisplay: true)) } } }
            else { s.dimFailures += 1 }
        case .backlightRestoreResult(let ok):
            if ok { s.backlightDimmed = false; if s.lidClosed != true { fx.append(.reassertBacklightSoon) }; if !s.isOn { s.lidWatcherActive = false } }
            else if s.backlightDimmed && !s.terminating { s.lidWatcherActive = true }
        case .assertionResult(let held):
            if held && (!s.isOn || s.terminating) { s.idleAssertionHeld = false; fx.append(.releaseIdleAssertion) } else { s.idleAssertionHeld = held }
        case .batteryChanged(let r, let rule): s.battery = r; s.ruleAvailable = rule; checkBattery(immediate: false)

        case .systemSync(let actual, let rule):
            s.ruleAvailable = rule; guard !s.isBusy, !s.terminating, let actual = actual else { return fx }
            if actual == s.isOn {
                if s.isOn { if !s.idleAssertionHeld { fx.append(.acquireIdleAssertion) }; checkBattery(immediate: false) }
                else if s.pausedForLowBattery { checkBattery(immediate: false) }
                return fx
            }
            s.pendingRestore = nil; s.isOn = actual; s.shouldRestoreOnLaunch = actual; s.pausedForLowBattery = false; fx.append(.persistState)
            if actual { s.sessionStartedAt = now; startProtection(consent: false); runTimerTick() }
            else { s.sessionStartedAt = nil; clearTimer(); stopProtection(restoreWhileClosed: false, keepPowerWatcher: false); fx.append(.notify(.externallyDisabled)) }

        case .timerTick: runTimerTick()
        case .restoreRetryFired(let rule):
            s.ruleAvailable = rule; guard let pr = s.pendingRestore, now >= pr.at else { return fx }
            s.pendingRestore = nil; attemptRestore(attempt: pr.attempt, fromPause: pr.fromPause, immediate: pr.immediate)

        case .enableCompleted(let ok):
            guard case .enabling(let consent, let fromPause, let attempt, let immediate) = s.op else { return fx }
            s.op = nil; let dur = s.pendingTimerDurationOnEnable, deadline = s.pendingTimerDeadlineOnEnable
            s.pendingTimerDurationOnEnable = nil; s.pendingTimerDeadlineOnEnable = nil; guard !s.terminating else { return fx }
            if ok {
                s.isOn = true; s.pausedForLowBattery = false; s.shouldRestoreOnLaunch = true; s.sessionStartedAt = now
                if let deadline = deadline { s.deadline = deadline; s.timerTotalDuration = max(0, deadline - now); s.timerRetryAt = nil }
                else if let dur = dur { s.deadline = now + dur; s.timerTotalDuration = dur; s.timerRetryAt = nil }
                else if attempt == 0 { clearTimer() }
                fx.append(.persistState); if fromPause { fx.append(.notify(.autoResumed)) }; startProtection(consent: consent); runTimerTick()
            } else if attempt > 0 && attempt < StayLidState.maxRestoreAttempts {
                s.pendingRestore = PendingRestore(at: now + StayLidState.restoreRetrySeconds, attempt: attempt + 1, fromPause: fromPause, immediate: immediate)
            } else if attempt >= StayLidState.maxRestoreAttempts { resetIntent(.autoResumeFailed(fromBatteryPause: fromPause)) }
            else { fx.append(.alert(.enableFailed)) }

        case .disableCompleted(let ok, let confirmed):
            guard case .disabling(let reason, let thresholdAtStart) = s.op else { return fx }
            s.op = nil; guard !s.terminating else { return fx }
            if ok || confirmed {
                s.isOn = false; s.sessionStartedAt = nil
                let willSleep = reason != .user && s.lidClosed == true && s.clamshellCausesSleep
                if reason == .battery {
                    if s.timerExpired(at: now) { resetIntent(.lowBatteryOff); stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false); if willSleep { fx.append(.sleepNow) } }
                    else {
                        let lowered = s.batteryThreshold < thresholdAtStart; s.timerRetryAt = nil
                        if s.isBatteryRecovered(allowImmediateResume: lowered) { holdPause(notify: false); stopProtection(restoreWhileClosed: false, keepPowerWatcher: true); attemptRestore(attempt: 1, fromPause: false, immediate: lowered) }
                        else { holdPause(notify: true); stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: true); if willSleep { fx.append(.sleepNow) } }
                    }
                } else { resetIntent(reason == .timer ? .timerEnded : nil); stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false); if willSleep { fx.append(.sleepNow) } }
            } else {
                switch reason {
                case .user: fx.append(.alert(.disableFailed))
                case .timer: if s.timerRetryAt == nil { fx.append(.notify(.timerOffFailed)) }; s.timerRetryAt = now + StayLidState.timerRetrySeconds
                case .battery: s.batteryArmed = true
                }
            }

        case .wake(let on, let bat, let lid, let rule):
            s.lidClosed = lid; s.battery = bat; s.ruleAvailable = rule
            if s.backlightDimmed && lid != true { fx.append(.restoreBacklight(wakeDisplay: true)) }
            fx.append(contentsOf: reduce(&s, event: .systemSync(sleepDisabled: on, ruleAvailable: rule), now: now))
            if !s.isOn && s.pausedForLowBattery { checkBattery(immediate: false) }
        case .displayWake(let lid):
            s.lidClosed = lid; if s.backlightDimmed && lid != true { fx.append(.restoreBacklight(wakeDisplay: true)) }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .powerOffRequested(let before): doExit(interactive: false, beforeCleanup: before); s.powerOffToken += 1; fx.append(.schedulePowerOffGrace(token: s.powerOffToken))
        case .powerOffGraceElapsed(let tok, let on, let rule):
            s.ruleAvailable = rule; guard tok == s.powerOffToken, s.terminating, !s.userQuit else { return fx }
            s.terminating = false; s.op = nil; if s.backlightDimmed { s.lidWatcherActive = true }
            if on == true { fx.append(contentsOf: reduce(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: rule), now: now)) }
            else if s.shouldRestoreOnLaunch || s.pausedForLowBattery { attemptRestore(attempt: 1, fromPause: s.pausedForLowBattery, immediate: false) }
        case .exitCleanup(let interactive, let before): doExit(interactive: interactive, beforeCleanup: before)
        case .uninstallCommit(let confirmed, let removed):
            guard confirmed && removed else { fx.append(.alert(.uninstallFailedSleep)); return fx }
            s.uninstalled = true; s.terminating = true; s.op = nil; s.pendingRestore = nil; s.isOn = false; s.sessionStartedAt = nil
            resetIntent(); stopProtection(restoreWhileClosed: true, keepPowerWatcher: false); s.lidWatcherActive = false
        }
        return fx
    }
}

enum DisplayPhase: Equatable { case off, turningOn, on, turningOff, paused }

extension StayLidState {
    var displayPhase: DisplayPhase {
        switch op {
        case .enabling?: return .turningOn
        case .disabling?: return .turningOff
        case nil: return isOn ? .on : (isPaused ? .paused : .off)
        }
    }
    func timerFractionRemaining(now: TimeInterval) -> Double? {
        guard let dl = deadline else { return nil }
        let remaining = max(0, dl - now)
        guard timerTotalDuration > 0 else { return remaining > 0 ? 1 : 0 }
        return min(1, remaining / timerTotalDuration)
    }
}

extension StayLidCore {
    /// Adaptive custom-duration step: 5 min below 1 h, 15 min to 4 h, 30 min to 24 h (range 5...1440);
    /// fine = ±1 min (range 1...1440).
    static func stepCustomMinutes(_ m: Int, up: Bool, fine: Bool = false) -> Int {
        if fine { return max(1, min(1440, m + (up ? 1 : -1))) }
        let v = max(1, min(1440, m)); if !up && v <= 5 { return v }
        let probe = up ? v : v - 1, step = probe < 60 ? 5 : (probe < 240 ? 15 : 30)
        let next = up ? (v / step + 1) * step : ((v - 1) / step) * step
        return max(5, min(1440, next))
    }
    /// Clock-time step for "Until Time": snaps to quarter hours, wraps at midnight; fine = ±1 min.
    static func stepClockMinute(_ minuteOfDay: Int, up: Bool, fine: Bool = false) -> Int {
        let m = ((minuteOfDay % 1440) + 1440) % 1440, step = fine ? 1 : 15
        if up { return ((m / step + 1) * step) % 1440 }
        return m % step == 0 ? (m - step + 1440) % 1440 : (m / step) * step
    }
}
