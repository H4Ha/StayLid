// StayLidCore — Pure Functional State Machine & Helpers (Zero IO)
// Compiled directly into StayLid.app, property-based tests, and formal verifier.

import Foundation

struct BatteryReading: Equatable, Hashable {
    var onBattery: Bool; var percent: Int; var isCharging = false; var minutesRemaining: Int? = nil
}
enum ThermalLevel: Int, Equatable, Hashable, CaseIterable { case nominal = 0, fair = 1, serious = 2, critical = 3 }
enum PauseReason: String, Equatable, Hashable { case battery, thermal }
enum OffReason: String, Equatable, Hashable { case user, timer, battery, thermal }
enum DisplayPhase: Equatable { case off, turningOn, on, turningOff, pausedBattery, pausedThermal }

enum PowerOp: Equatable, Hashable {
    case enabling(safetyConsent: Bool, fromPause: PauseReason?, silentResume: Bool, attempt: Int, allowImmediateResume: Bool, thermalConsent: Bool = false)
    case disabling(reason: OffReason, thresholdAtStart: Int)
}
struct PendingRestore: Equatable, Hashable {
    var at: TimeInterval; var attempt: Int; var fromPause: PauseReason?; var silentResume, immediate: Bool
}
enum NotifyKind: Equatable, Hashable {
    case lowBatteryPaused(percent: Int?, acOnly: Bool), lowBatteryOff, thermalPaused, thermalOff
    case timerEnded, timerOffFailed, missingRule, autoResumed(fromPause: PauseReason, acOnly: Bool)
    case autoResumeFailed(fromPause: PauseReason?), externallyDisabled
}
enum AlertKind: Equatable, Hashable { case enableFailed, disableFailed, sleepStillDisabled, uninstallFailedSleep }
enum StayLidEffect: Equatable {
    case setSleepDisabled(Bool), syncDisableSleepOnExit(interactive: Bool), sleepNow
    case acquireIdleAssertion, releaseIdleAssertion, dimBacklight, restoreBacklight(wakeDisplay: Bool), reassertBacklightSoon
    case notify(NotifyKind), alert(AlertKind), schedulePowerOffGrace(token: Int), persistState
}

protocol StayLidEffectSink { mutating func emit(_ effect: StayLidEffect) }
private struct ArrayEffectSink: StayLidEffectSink {
    var effects: [StayLidEffect] = []
    @inline(__always) mutating func emit(_ effect: StayLidEffect) { effects.append(effect) }
}

struct StayLidState: Equatable, Hashable {
    var isOn = false, terminating = false, uninstalled = false, userQuit = false, op: PowerOp? = nil, powerOffToken = 0
    var shouldRestoreOnLaunch = false, pauseReason: PauseReason? = nil
    var deadline: TimeInterval? = nil, timerTotalDuration: TimeInterval = 0, sessionStartedAt: TimeInterval? = nil
    var batteryThreshold = 20, thermalGuardEnabled = true, dimFailures = 0
    var idleAssertionHeld = false, lidWatcherActive = false, powerWatcherActive = false, backlightDimmed = false
    var batteryArmed = true, thermalArmed = true
    var pendingDimAt: TimeInterval? = nil, timerRetryAt: TimeInterval? = nil, pendingRestore: PendingRestore? = nil
    var pendingTimerDurationOnEnable: TimeInterval? = nil, pendingTimerDeadlineOnEnable: TimeInterval? = nil
    var lidClosed: Bool? = false, clamshellCausesSleep = true
    var battery: BatteryReading? = nil, thermal: ThermalLevel = .nominal, ruleAvailable = true

    static let acOnlyThreshold = 100, batteryHysteresis = 5, maxRestoreAttempts = 3, maxDimFailures = 5
    static let lidDebounceSeconds: TimeInterval = 0.5, timerRetrySeconds: TimeInterval = 30, restoreRetrySeconds: TimeInterval = 2

    @inline(__always) var isBusy: Bool { op != nil }
    @inline(__always) var isEnabling: Bool { if case .enabling = op { return true }; return false }
    @inline(__always) var isPaused: Bool { !isOn && pauseReason != nil }
    @inline(__always) var pausedForLowBattery: Bool { !isOn && pauseReason == .battery }
    @inline(__always) var pausedForThermal: Bool { !isOn && pauseReason == .thermal }
    @inline(__always) var isAcOnly: Bool { batteryThreshold == Self.acOnlyThreshold }
    @inline(__always) var canDimNow: Bool { isOn && !terminating && lidClosed == true && clamshellCausesSleep && !backlightDimmed }
    @inline(__always) var batteryResumePercent: Int { isAcOnly ? 101 : min(100, batteryThreshold + Self.batteryHysteresis) }
    var displayPhase: DisplayPhase {
        switch op {
        case .enabling?: return .turningOn
        case .disabling?: return .turningOff
        case nil: return isOn ? .on : (pauseReason == .battery ? .pausedBattery : (pauseReason == .thermal ? .pausedThermal : .off))
        }
    }

    @inline(__always) func isBatteryRecovered(allowImmediateResume: Bool = false) -> Bool {
        guard batteryThreshold > 0 else { return true }; guard let b = battery else { return false }
        if !b.onBattery { return true }; if isAcOnly { return false }
        return allowImmediateResume ? b.percent > batteryThreshold : b.percent >= batteryResumePercent
    }
    @inline(__always) func isThermalRecovered() -> Bool { !thermalGuardEnabled || thermal.rawValue <= ThermalLevel.fair.rawValue }
    @inline(__always) func needsLowBatteryConsent() -> Bool { batteryThreshold > 0 && battery.map { $0.onBattery && (isAcOnly || $0.percent <= batteryThreshold) } == true }
    @inline(__always) func needsThermalConsent() -> Bool { thermalGuardEnabled && thermal == .critical }
    @inline(__always) func timerExpired(at now: TimeInterval) -> Bool { deadline.map { $0 <= now } == true }
    func timerFractionRemaining(now: TimeInterval) -> Double? {
        guard let dl = deadline else { return nil }; let rem = max(0, dl - now)
        return timerTotalDuration > 0 ? min(1, rem / timerTotalDuration) : (rem > 0 ? 1 : 0)
    }

    @inline(__always) fileprivate mutating func clearTimer() { deadline = nil; timerTotalDuration = 0; timerRetryAt = nil }
    @inline(__always) fileprivate mutating func resetIntent<S: StayLidEffectSink>(_ notify: NotifyKind? = nil, sink: inout S) {
        clearTimer(); pauseReason = nil; shouldRestoreOnLaunch = false; powerWatcherActive = false
        sink.emit(.persistState); if let n = notify { sink.emit(.notify(n)) }
    }
    @inline(__always) fileprivate mutating func holdPause<S: StayLidEffectSink>(_ reason: PauseReason, notify: Bool, sink: inout S) {
        pauseReason = reason; shouldRestoreOnLaunch = true; powerWatcherActive = true; sink.emit(.persistState)
        if notify { sink.emit(.notify(reason == .battery ? .lowBatteryPaused(percent: battery?.percent, acOnly: isAcOnly) : .thermalPaused)) }
    }
    @inline(__always) fileprivate func blockingSafetyReason(fromPause: PauseReason?, immediateBattery: Bool) -> PauseReason? {
        if (fromPause == .thermal || pauseReason == .thermal) ? !isThermalRecovered() : needsThermalConsent() { return .thermal }
        if (fromPause == .battery || pauseReason == .battery) ? !isBatteryRecovered(allowImmediateResume: immediateBattery) : needsLowBatteryConsent() { return .battery }
        return nil
    }
    @inline(__always) fileprivate mutating func startProtection<S: StayLidEffectSink>(consent: Bool, thermalConsent: Bool = false, now: TimeInterval, sink: inout S) {
        if !idleAssertionHeld { sink.emit(.acquireIdleAssertion) }
        lidWatcherActive = true; powerWatcherActive = true; batteryArmed = !consent; thermalArmed = !thermalConsent
        if canDimNow && pendingDimAt == nil { dimFailures = 0; pendingDimAt = now + Self.lidDebounceSeconds }
        checkSafety(immediateBattery: false, now: now, sink: &sink)
    }
    @inline(__always) fileprivate mutating func stopProtection<S: StayLidEffectSink>(restoreWhileClosed: Bool, keepPowerWatcher: Bool, sink: inout S) {
        if idleAssertionHeld { idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) }
        powerWatcherActive = keepPowerWatcher; pendingDimAt = nil; dimFailures = 0
        if backlightDimmed { let closed = lidClosed == true; if !(closed && !restoreWhileClosed) { sink.emit(.restoreBacklight(wakeDisplay: !closed)) }; lidWatcherActive = true }
        else { lidWatcherActive = false }
    }
    @inline(__always) fileprivate mutating func startEnable<S: StayLidEffectSink>(
        consent: Bool, fromPause: PauseReason?, silentResume: Bool, attempt: Int, immediate: Bool, dur: TimeInterval? = nil, deadline: TimeInterval? = nil, thermalConsent: Bool = false, now: TimeInterval, sink: inout S
    ) {
        guard !terminating, !isBusy, !isOn else { return }
        if let deadline = deadline { guard deadline > now else { return } } else if let dur = dur { guard dur > 0 else { return } }
        pendingRestore = nil; pendingTimerDurationOnEnable = deadline == nil ? dur : nil; pendingTimerDeadlineOnEnable = deadline
        op = .enabling(safetyConsent: consent, fromPause: fromPause, silentResume: silentResume, attempt: attempt, allowImmediateResume: immediate, thermalConsent: thermalConsent)
        sink.emit(.setSleepDisabled(true))
    }
    @inline(__always) fileprivate mutating func startDisable<S: StayLidEffectSink>(_ reason: OffReason, sink: inout S) {
        guard !terminating, !isBusy, isOn else { return }
        op = .disabling(reason: reason, thresholdAtStart: batteryThreshold); sink.emit(.setSleepDisabled(false))
    }
    @inline(__always) fileprivate mutating func attemptRestore<S: StayLidEffectSink>(
        attempt: Int, fromPause: PauseReason?, silentResume: Bool, immediate: Bool, notifyIfHeld: Bool = true, now: TimeInterval, sink: inout S
    ) {
        guard !terminating, !isBusy, !isOn, (shouldRestoreOnLaunch || pauseReason != nil) else { return }
        if timerExpired(at: now) { resetIntent(sink: &sink); return }
        if let blocker = blockingSafetyReason(fromPause: fromPause, immediateBattery: immediate) { holdPause(blocker, notify: notifyIfHeld || pauseReason != blocker, sink: &sink); return }
        guard ruleAvailable else { resetIntent(.missingRule, sink: &sink); return }
        startEnable(consent: false, fromPause: fromPause, silentResume: silentResume, attempt: attempt, immediate: immediate, now: now, sink: &sink)
    }
    @inline(__always) fileprivate mutating func checkSafety<S: StayLidEffectSink>(immediateBattery: Bool, now: TimeInterval, sink: inout S) {
        if isOn {
            if thermal != .critical { thermalArmed = true }
            if batteryThreshold == 0 { batteryArmed = true }
            else if let b = battery, (!b.onBattery || (!isAcOnly && b.percent > batteryThreshold)) { batteryArmed = true }
            if thermalGuardEnabled && thermal == .critical && thermalArmed && !isBusy { thermalArmed = false; startDisable(.thermal, sink: &sink); return }
            if batteryThreshold > 0, let b = battery, b.onBattery, (isAcOnly || b.percent <= batteryThreshold), batteryArmed, !isBusy { batteryArmed = false; startDisable(.battery, sink: &sink) }
        } else if let pr = pauseReason, !isBusy, !terminating, pendingRestore == nil {
            if timerExpired(at: now) { resetIntent(sink: &sink); return }
            if let blocker = blockingSafetyReason(fromPause: pr, immediateBattery: immediateBattery) { if blocker != pr { holdPause(blocker, notify: true, sink: &sink) }; return }
            guard ruleAvailable else { resetIntent(.missingRule, sink: &sink); return }
            attemptRestore(attempt: 1, fromPause: pr, silentResume: false, immediate: immediateBattery, now: now, sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func runTimerTick<S: StayLidEffectSink>(now: TimeInterval, sink: inout S) {
        guard !terminating, timerExpired(at: now) else { return }
        if !isOn { if !isBusy { pendingRestore = nil; resetIntent(sink: &sink) } }
        else if timerRetryAt.map({ now >= $0 }) ?? true { startDisable(.timer, sink: &sink) }
    }
    @inline(__always) fileprivate mutating func doExit<S: StayLidEffectSink>(interactive: Bool, beforeCleanup: Bool?, now: TimeInterval, sink: inout S) {
        if interactive { userQuit = true }
        if terminating { if interactive { resetIntent(sink: &sink); if beforeCleanup != false { sink.emit(.syncDisableSleepOnExit(interactive: true)) } }; return }
        let pDur = pendingTimerDurationOnEnable, pDl = pendingTimerDeadlineOnEnable
        terminating = true; pendingRestore = nil; pendingDimAt = nil; pendingTimerDurationOnEnable = nil; pendingTimerDeadlineOnEnable = nil
        timerRetryAt = nil; lidWatcherActive = false; powerWatcherActive = false
        if interactive { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer() }
        if backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: lidClosed != true)) }
        if !interactive {
            if case .disabling(let reason, _) = op {
                if (reason == .battery || reason == .thermal) && !timerExpired(at: now) { pauseReason = reason == .battery ? .battery : .thermal; shouldRestoreOnLaunch = true }
                else { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer() }
            } else if isOn && beforeCleanup == false { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer() }
            else if case .enabling = op, !isOn, beforeCleanup == true {
                shouldRestoreOnLaunch = true; pauseReason = nil
                if let dl = pDl { deadline = dl; timerTotalDuration = max(0, dl - now) }
                else if let dur = pDur, dur > 0 { deadline = now + dur; timerTotalDuration = dur }
            }
        }
        op = nil; isOn = false; sessionStartedAt = nil
        if beforeCleanup != false { sink.emit(.syncDisableSleepOnExit(interactive: interactive)) }
        if idleAssertionHeld { idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) }
        sink.emit(.persistState)
    }
}

enum StayLidEvent: Equatable {
    case launch(sleepDisabled: Bool, backlightDimmed: Bool, lidClosed: Bool?, clamshellCausesSleep: Bool, battery: BatteryReading?, thermal: ThermalLevel = .nominal, ruleAvailable: Bool)
    case requestEnable(safetyConsent: Bool, timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil, thermalConsent: Bool = false), requestDisable, cancelSafetyPause
    case setTimer(duration: TimeInterval, deadline: TimeInterval? = nil), extendTimer(seconds: TimeInterval), cancelTimer
    case setBatteryThreshold(Int), setThermalGuard(Bool), thermalChanged(ThermalLevel, ruleAvailable: Bool)
    case lidChanged(closed: Bool, clamshellCausesSleep: Bool), lidDebounceFired, lidTick(lidClosed: Bool?, clamshellCausesSleep: Bool)
    case backlightDimResult(ok: Bool), backlightRestoreResult(ok: Bool), assertionResult(held: Bool)
    case batteryChanged(BatteryReading?, ruleAvailable: Bool), systemSync(sleepDisabled: Bool?, ruleAvailable: Bool)
    case timerTick, restoreRetryFired(ruleAvailable: Bool), enableCompleted(ok: Bool), disableCompleted(ok: Bool, sleepConfirmedEnabled: Bool)
    case wake(sleepDisabled: Bool?, battery: BatteryReading?, thermal: ThermalLevel = .nominal, lidClosed: Bool?, ruleAvailable: Bool), displayWake(lidClosed: Bool?)
    case powerOffRequested(beforeCleanupSleepDisabled: Bool?), powerOffGraceElapsed(token: Int, sleepDisabled: Bool?, ruleAvailable: Bool)
    case exitCleanup(interactive: Bool, beforeCleanupSleepDisabled: Bool?), uninstallCommit(sleepConfirmedEnabled: Bool, ruleRemoved: Bool)
}

enum URLCommand: Equatable {
    case on(minutes: Int?), off, toggle, timer(minutes: Int)
    static func parse(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == "staylid", let host = url.host?.lowercased() else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.allSatisfy({ ["minutes", "m"].contains($0.name.lowercased()) }), items.count <= 1 else { return nil }
        var mins: Int? = nil
        if let item = items.first { guard let v = item.value.flatMap({ Int($0) }), v >= 1 else { return nil }; mins = min(1440, v) }
        switch host { case "on", "enable": return .on(minutes: mins); case "off", "disable": return .off; case "toggle": return .toggle; case "timer": return mins.map(Self.timer); default: return nil }
    }
}

struct ShortcutSpec: Equatable, Hashable {
    var keyCode: UInt32, modifiers: UInt32
    static let cmdBit: UInt32 = 256, shiftBit: UInt32 = 512, optionBit: UInt32 = 2048, controlBit: UInt32 = 4096
    static let defaultShortcut = ShortcutSpec(keyCode: 37, modifiers: controlBit | optionBit | cmdBit)
    static let validModifierMask: UInt32 = cmdBit | shiftBit | optionBit | controlBit
    var isValid: Bool { ((modifiers & Self.validModifierMask) & (Self.cmdBit | Self.controlBit | Self.optionBit)) != 0 && Self.keyLabels[keyCode] != nil }
    var displayString: String {
        ((modifiers & Self.controlBit) != 0 ? "⌃" : "") + ((modifiers & Self.optionBit) != 0 ? "⌥" : "") + ((modifiers & Self.shiftBit) != 0 ? "⇧" : "") + ((modifiers & Self.cmdBit) != 0 ? "⌘" : "") + (Self.keyLabels[keyCode] ?? "?")
    }
    static let keyLabels: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`", 49: "Space",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]
}

enum StayLidCore {
    @inline(__always) static func clampBatteryThreshold(_ pct: Int) -> Int { pct == StayLidState.acOnlyThreshold ? StayLidState.acOnlyThreshold : max(0, min(80, pct)) }
    static func deadlineForClockTime(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date {
        let time = DateComponents(hour: max(0, min(23, hour)), minute: max(0, min(59, minute)), second: 0)
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward) ?? now.addingTimeInterval(3600)
    }
    static func clampedCustomDuration(hours: Int, minutes: Int) -> TimeInterval { TimeInterval(max(1, min(1440, max(0, hours) * 60 + max(0, minutes))) * 60) }
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded(.up))), h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
    static func formatCompactBadge(_ seconds: TimeInterval) -> String {
        let t = max(0, Int(seconds.rounded(.up)))
        if t >= 3600 { let h = t / 3600, m = (t % 3600) / 60; return m > 0 ? "\(h)h\(m)m" : "\(h)h" }
        return t >= 60 ? "\(t / 60)m" : "\(t)s"
    }
    static func nextTimerWakeDelay(remaining: TimeInterval, retryRemaining: TimeInterval? = nil, panelVisible: Bool, showBadgeInMenuBar: Bool) -> TimeInterval {
        if panelVisible { return 1.0 }
        if remaining <= 0 { return retryRemaining.map { max(0.05, $0) } ?? 0.05 }
        if !showBadgeInMenuBar { return max(0.05, remaining) }
        if remaining <= 60 { return max(0.05, min(1.0, remaining - (remaining.rounded(.up) - 1))) }
        let t = Int(min(remaining, 1e11).rounded(.up))
        let curMin = t / 60, boundary = Double(curMin * 60 - 1)
        return max(0.05, min(remaining, remaining - boundary))
    }
    static func stepCustomMinutes(_ m: Int, up: Bool, fine: Bool = false) -> Int {
        if fine { return max(1, min(1440, m + (up ? 1 : -1))) }
        let v = max(1, min(1440, m)); if !up && v <= 5 { return v }
        let probe = up ? v : v - 1, step = probe < 60 ? 5 : (probe < 240 ? 15 : 30)
        return max(5, min(1440, up ? (v / step + 1) * step : ((v - 1) / step) * step))
    }
    static func stepClockMinute(_ minuteOfDay: Int, up: Bool, fine: Bool = false) -> Int {
        let m = ((minuteOfDay % 1440) + 1440) % 1440, step = fine ? 1 : 15
        return up ? ((m / step + 1) * step) % 1440 : (m % step == 0 ? (m - step + 1440) % 1440 : (m / step) * step)
    }
    static func reduce(_ s: inout StayLidState, event: StayLidEvent, now: TimeInterval) -> [StayLidEffect] {
        var sink = ArrayEffectSink(); reduceInto(&s, event: event, now: now, sink: &sink); return sink.effects
    }

    @inline(__always)
    static func reduceInto<S: StayLidEffectSink>(_ s: inout StayLidState, event: StayLidEvent, now: TimeInterval, sink: inout S) {
        if s.uninstalled { if case .backlightRestoreResult(true) = event { s.backlightDimmed = false }; return }
        switch event {
        case .launch(let on, let dimmed, let lid, let causes, let bat, let therm, let rule):
            s.lidClosed = lid; s.clamshellCausesSleep = causes; s.battery = bat; s.thermal = therm; s.ruleAvailable = rule; s.backlightDimmed = dimmed; s.isOn = on
            if dimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            if on { s.pauseReason = nil; s.shouldRestoreOnLaunch = true; s.sessionStartedAt = now; sink.emit(.persistState); s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink) }
            else if s.shouldRestoreOnLaunch || s.pauseReason != nil { if dimmed { s.lidWatcherActive = true }; s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, now: now, sink: &sink) }
            else { s.clearTimer(); if dimmed { s.lidWatcherActive = true }; sink.emit(.persistState) }
        case .requestEnable(let consent, let dur, let deadline, let thermalConsent):
            s.startEnable(consent: consent, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: dur, deadline: deadline, thermalConsent: thermalConsent, now: now, sink: &sink)
        case .requestDisable: s.startDisable(.user, sink: &sink)
        case .cancelSafetyPause: guard !s.isBusy, !s.terminating, !s.isOn else { return }; s.pendingRestore = nil; s.resetIntent(sink: &sink)
        case .setTimer(let dur, let deadline):
            let end = deadline ?? now + dur; guard !s.isBusy, !s.terminating, end > now else { return }
            if s.isOn { s.deadline = end; s.timerTotalDuration = end - now; s.timerRetryAt = nil; sink.emit(.persistState) }
            else { s.startEnable(consent: false, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: deadline == nil ? dur : nil, deadline: deadline, now: now, sink: &sink) }
        case .extendTimer(let sec):
            guard !s.isBusy, !s.terminating, sec > 0, s.isOn else { return }
            let dl = max(now, s.deadline ?? now) + sec; s.deadline = dl; s.timerTotalDuration = max(s.timerTotalDuration, dl - now); s.timerRetryAt = nil; sink.emit(.persistState)
        case .cancelTimer: guard !s.terminating else { return }; s.clearTimer(); sink.emit(.persistState)
        case .setBatteryThreshold(let pct): guard !s.terminating else { return }; s.batteryThreshold = clampBatteryThreshold(pct); s.batteryArmed = true; sink.emit(.persistState); s.checkSafety(immediateBattery: true, now: now, sink: &sink)
        case .setThermalGuard(let on): guard !s.terminating else { return }; s.thermalGuardEnabled = on; s.thermalArmed = true; sink.emit(.persistState); s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .thermalChanged(let lvl, let rule): s.thermal = lvl; s.ruleAvailable = rule; s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .lidChanged(let closed, let causes):
            s.lidClosed = closed; s.clamshellCausesSleep = causes; s.pendingDimAt = nil
            if closed { if s.isOn && !s.terminating { s.dimFailures = 0; s.pendingDimAt = now + StayLidState.lidDebounceSeconds } }
            else { if s.backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: true)) }; if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false } }
        case .lidDebounceFired: guard let due = s.pendingDimAt, now >= due else { return }; s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }
        case .lidTick(let lid, let causes):
            s.lidClosed = lid; s.clamshellCausesSleep = causes
            if let due = s.pendingDimAt, now >= due { s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }; return }
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            else if s.canDimNow && s.pendingDimAt == nil && s.dimFailures < StayLidState.maxDimFailures { sink.emit(.dimBacklight) }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .backlightDimResult(let ok):
            if ok {
                s.backlightDimmed = true; s.dimFailures = 0
                if s.terminating { sink.emit(.restoreBacklight(wakeDisplay: s.lidClosed != true)) }
                else { s.lidWatcherActive = true; if s.lidClosed != true { sink.emit(.restoreBacklight(wakeDisplay: true)) } }
            } else { s.dimFailures += 1 }
        case .backlightRestoreResult(let ok):
            if ok { s.backlightDimmed = false; if s.lidClosed != true { sink.emit(.reassertBacklightSoon) }; if !s.isOn { s.lidWatcherActive = false } }
            else if s.backlightDimmed && !s.terminating { s.lidWatcherActive = true }
        case .assertionResult(let held):
            if held && (!s.isOn || s.terminating) { s.idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) } else { s.idleAssertionHeld = held }
        case .batteryChanged(let r, let rule): s.battery = r; s.ruleAvailable = rule; s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .systemSync(let actual, let rule):
            s.ruleAvailable = rule; guard !s.isBusy, !s.terminating, let actual = actual else { return }
            if actual == s.isOn {
                if s.isOn { if !s.idleAssertionHeld { sink.emit(.acquireIdleAssertion) }; s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
                else if s.pauseReason != nil { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
                return
            }
            s.pendingRestore = nil; s.isOn = actual; s.shouldRestoreOnLaunch = actual; s.pauseReason = nil; sink.emit(.persistState)
            if actual { s.sessionStartedAt = now; s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink) }
            else { s.sessionStartedAt = nil; s.clearTimer(); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink); sink.emit(.notify(.externallyDisabled)) }
        case .timerTick: s.runTimerTick(now: now, sink: &sink)
        case .restoreRetryFired(let rule):
            s.ruleAvailable = rule; guard let pr = s.pendingRestore, now >= pr.at else { return }
            s.pendingRestore = nil; s.attemptRestore(attempt: pr.attempt, fromPause: pr.fromPause, silentResume: pr.silentResume, immediate: pr.immediate, now: now, sink: &sink)
        case .enableCompleted(let ok):
            guard case .enabling(let consent, let fromPause, let silentResume, let attempt, let immediate, let thermalConsent) = s.op else { return }
            s.op = nil; let dur = s.pendingTimerDurationOnEnable, deadline = s.pendingTimerDeadlineOnEnable
            s.pendingTimerDurationOnEnable = nil; s.pendingTimerDeadlineOnEnable = nil; guard !s.terminating else { return }
            if ok {
                s.isOn = true; s.pauseReason = nil; s.shouldRestoreOnLaunch = true; s.sessionStartedAt = now
                if let dl = deadline { s.deadline = dl; s.timerTotalDuration = max(0, dl - now); s.timerRetryAt = nil }
                else if let dur = dur { s.deadline = now + dur; s.timerTotalDuration = dur; s.timerRetryAt = nil }
                else if attempt == 0, s.timerExpired(at: now) { s.clearTimer() }
                sink.emit(.persistState)
                if let fp = fromPause, !silentResume { sink.emit(.notify(.autoResumed(fromPause: fp, acOnly: s.isAcOnly))) }
                s.startProtection(consent: consent, thermalConsent: thermalConsent, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
            } else if attempt > 0 && attempt < StayLidState.maxRestoreAttempts {
                s.pendingRestore = PendingRestore(at: now + StayLidState.restoreRetrySeconds, attempt: attempt + 1, fromPause: fromPause, silentResume: silentResume, immediate: immediate)
            } else if attempt >= StayLidState.maxRestoreAttempts { s.resetIntent(.autoResumeFailed(fromPause: fromPause), sink: &sink) }
            else { sink.emit(.alert(.enableFailed)) }
        case .disableCompleted(let ok, let confirmed):
            guard case .disabling(let reason, let thresholdAtStart) = s.op else { return }
            s.op = nil; guard !s.terminating else { return }
            if ok || confirmed {
                s.isOn = false; s.sessionStartedAt = nil
                let willSleep = reason != .user && s.lidClosed == true && s.clamshellCausesSleep
                switch reason {
                case .battery, .thermal:
                    let pause: PauseReason = reason == .battery ? .battery : .thermal
                    if s.timerExpired(at: now) { s.resetIntent(reason == .battery ? .lowBatteryOff : .thermalOff, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) } }
                    else {
                        let lowered = reason == .battery && s.batteryThreshold < thresholdAtStart; s.timerRetryAt = nil
                        if let blocker = s.blockingSafetyReason(fromPause: pause, immediateBattery: lowered) {
                            s.holdPause(blocker, notify: true, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: true, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                        } else {
                            s.holdPause(pause, notify: false, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: true, sink: &sink); s.attemptRestore(attempt: 1, fromPause: pause, silentResume: true, immediate: lowered, now: now, sink: &sink)
                        }
                    }
                case .user, .timer: s.resetIntent(reason == .timer ? .timerEnded : nil, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                }
            } else {
                switch reason {
                case .user: sink.emit(.alert(.disableFailed))
                case .timer: if s.timerRetryAt == nil { sink.emit(.notify(.timerOffFailed)) }; s.timerRetryAt = now + StayLidState.timerRetrySeconds
                case .battery: s.batteryArmed = true
                case .thermal: s.thermalArmed = true
                }
            }
        case .wake(let on, let bat, let therm, let lid, let rule):
            s.lidClosed = lid; s.battery = bat; s.thermal = therm; s.ruleAvailable = rule
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            let synced = on != nil && !s.isBusy && !s.terminating
            reduceInto(&s, event: .systemSync(sleepDisabled: on, ruleAvailable: rule), now: now, sink: &sink)
            if !synced { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
        case .displayWake(let lid): s.lidClosed = lid; if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }; if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .powerOffRequested(let before): s.doExit(interactive: false, beforeCleanup: before, now: now, sink: &sink); s.powerOffToken += 1; sink.emit(.schedulePowerOffGrace(token: s.powerOffToken))
        case .powerOffGraceElapsed(let tok, let on, let rule):
            s.ruleAvailable = rule; guard tok == s.powerOffToken, s.terminating, !s.userQuit else { return }
            s.terminating = false; s.op = nil; if s.backlightDimmed { s.lidWatcherActive = true }
            if on == true { reduceInto(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: rule), now: now, sink: &sink) }
            else if s.shouldRestoreOnLaunch || s.pauseReason != nil { s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, notifyIfHeld: s.pauseReason == nil, now: now, sink: &sink) }
        case .exitCleanup(let interactive, let before): s.doExit(interactive: interactive, beforeCleanup: before, now: now, sink: &sink)
        case .uninstallCommit(let confirmed, let removed):
            guard confirmed && removed else { sink.emit(.alert(.uninstallFailedSleep)); return }
            s.uninstalled = true; s.terminating = true; s.op = nil; s.pendingRestore = nil; s.isOn = false; s.sessionStartedAt = nil
            s.resetIntent(sink: &sink); s.stopProtection(restoreWhileClosed: true, keepPowerWatcher: false, sink: &sink); s.lidWatcherActive = false
        }
    }
}
