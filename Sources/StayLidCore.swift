// StayLidCore — Pure Functional State Machine & Helpers (Zero IO)
// Compiled directly into StayLid.app, property-based tests, and formal verifier.

import Foundation

struct BatteryReading: Equatable, Hashable {
    var onBattery: Bool; var percent: Int; var isCharging = false; var minutesRemaining: Int? = nil
}
enum ThermalLevel: Int, Equatable, Hashable, CaseIterable { case nominal = 0, fair = 1, serious = 2, critical = 3 }
enum PauseReason: String, Equatable, Hashable { case battery, thermal }
enum OffReason: String, Equatable, Hashable { case user, timer, battery, thermal, lidOpened, schedule, cli }
enum SessionEndReason: String, Equatable, Hashable {
    case user, timer, lidOpened, batteryPaused, batteryOff, thermalPaused, thermalOff, scheduleEnded, cliFinished, external
}
struct LastSessionSummary: Equatable, Hashable {
    var endedAt: TimeInterval; var durationSeconds: TimeInterval; var reason: SessionEndReason
}
struct DailySchedule: Equatable, Hashable {
    var enabled: Bool = false
    var startMinute: Int = 540   // 09:00
    var endMinute: Int = 1080    // 18:00
    var weekdayMask: Int = 0b0111110 // Mon..Fri (bit 0 = Sun ... bit 6 = Sat)
    var acOnly: Bool = true

    static let maskEveryDay = 0b1111111, maskWeekdays = 0b0111110, maskWeekends = 0b1000001
    var clampedStart: Int { ((startMinute % 1440) + 1440) % 1440 }
    var clampedEnd: Int { ((endMinute % 1440) + 1440) % 1440 }
    var clampedMask: Int { weekdayMask & 0x7F }
    var isValid: Bool { enabled && clampedStart != clampedEnd && clampedMask != 0 }

    /// Returns a stable DST-safe window occurrence ID if `date` falls inside an active window.
    func activeWindowID(at date: Date, calendar: Calendar = .current) -> Int? {
        guard isValid else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        guard let h = comps.hour, let m = comps.minute, let wd = comps.weekday, (1...7).contains(wd) else { return nil }
        let mod = h * 60 + m, bit = wd - 1
        let start = clampedStart, end = clampedEnd, mask = clampedMask
        func dayKey(_ d: Date) -> Int {
            let y = calendar.component(.year, from: d)
            let ord = calendar.ordinality(of: .day, in: .year, for: d) ?? 1
            return y * 400 + ord
        }
        if start < end {
            guard (mask & (1 << bit)) != 0, mod >= start, mod < end else { return nil }
            return dayKey(date) * 1440 + start
        } else {
            if mod >= start {
                guard (mask & (1 << bit)) != 0 else { return nil }
                return dayKey(date) * 1440 + start
            } else if mod < end {
                let prevBit = (bit + 6) % 7
                guard (mask & (1 << prevBit)) != 0 else { return nil }
                let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: date)) ?? date.addingTimeInterval(-86400)
                return dayKey(yesterday) * 1440 + start
            }
            return nil
        }
    }

    /// Seconds until the next schedule boundary (start or end of a window), for zero-polling timer scheduling.
    func nextBoundaryDelay(at date: Date, calendar: Calendar = .current) -> TimeInterval? {
        guard isValid else { return nil }
        let targets = [clampedStart, clampedEnd]
        var best: TimeInterval? = nil
        for t in targets {
            let d = StayLidCore.deadlineForClockTime(hour: t / 60, minute: t % 60, now: date, calendar: calendar)
            let delta = max(0.5, d.timeIntervalSince(date))
            if best == nil || delta < best! { best = delta }
        }
        return best
    }
}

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
    case unplugReminder(percent: Int)
}
enum AlertKind: Equatable, Hashable { case enableFailed, disableFailed, sleepStillDisabled, uninstallFailedSleep }
enum StayLidEffect: Equatable {
    case setSleepDisabled(Bool), syncDisableSleepOnExit(interactive: Bool), sleepNow
    case acquireIdleAssertion, releaseIdleAssertion, dimBacklight, restoreBacklight(wakeDisplay: Bool), reassertBacklightSoon
    case lockScreen, dropCliLeases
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

    // v1.2.0 state
    var manualDimActive = false, pendingManualDimOnEnable = false
    var unplugReminderEnabled = true, lockOnLidClose = false
    var autoOffOnLidOpen = false, lidClosedSeenWhileArmed = false, pendingAutoOffOnEnable = false
    var userHeld = false, cliLeaseCount = 0
    var schedule = DailySchedule()
    var currentScheduleWindowID: Int? = nil, scheduleHeldWindowID: Int? = nil, suppressedScheduleWindowID: Int? = nil
    var lastSession: LastSessionSummary? = nil

    static let acOnlyThreshold = 100, batteryHysteresis = 5, maxRestoreAttempts = 3, maxDimFailures = 5, maxCliLeases = 32
    static let lidDebounceSeconds: TimeInterval = 0.5, timerRetrySeconds: TimeInterval = 30, restoreRetrySeconds: TimeInterval = 2

    @inline(__always) var isBusy: Bool { op != nil }
    @inline(__always) var isEnabling: Bool { if case .enabling = op { return true }; return false }
    @inline(__always) var isPaused: Bool { !isOn && pauseReason != nil }
    @inline(__always) var pausedForLowBattery: Bool { !isOn && pauseReason == .battery }
    @inline(__always) var pausedForThermal: Bool { !isOn && pauseReason == .thermal }
    @inline(__always) var isAcOnly: Bool { batteryThreshold == Self.acOnlyThreshold }
    @inline(__always) var canDimNow: Bool { isOn && !terminating && lidClosed == true && clamshellCausesSleep && !backlightDimmed }
    @inline(__always) var batteryResumePercent: Int { isAcOnly ? 101 : min(100, batteryThreshold + Self.batteryHysteresis) }
    @inline(__always) var wantsAwake: Bool { userHeld || scheduleHeldWindowID != nil || cliLeaseCount > 0 }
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

    @inline(__always) fileprivate mutating func recordSessionEnd(_ reason: SessionEndReason, now: TimeInterval) {
        guard let started = sessionStartedAt else { return }
        let dur = max(0, now - started)
        lastSession = LastSessionSummary(endedAt: now, durationSeconds: dur, reason: reason)
    }
    @inline(__always) fileprivate mutating func clearTimer() { deadline = nil; timerTotalDuration = 0; timerRetryAt = nil }
    @inline(__always) fileprivate mutating func clearOneShot() { autoOffOnLidOpen = false; lidClosedSeenWhileArmed = false; pendingAutoOffOnEnable = false }
    @inline(__always) fileprivate mutating func resetIntent<S: StayLidEffectSink>(_ notify: NotifyKind? = nil, sink: inout S) {
        clearTimer(); clearOneShot(); pauseReason = nil; shouldRestoreOnLaunch = false; powerWatcherActive = schedule.isValid
        userHeld = false; scheduleHeldWindowID = nil; manualDimActive = false; pendingManualDimOnEnable = false
        if cliLeaseCount > 0 { cliLeaseCount = 0; sink.emit(.dropCliLeases) }
        sink.emit(.persistState); if let n = notify { sink.emit(.notify(n)) }
    }
    @inline(__always) fileprivate mutating func holdPause<S: StayLidEffectSink>(_ reason: PauseReason, notify: Bool, sink: inout S) {
        pauseReason = reason; shouldRestoreOnLaunch = !autoOffOnLidOpen && !(cliLeaseCount > 0 && !userHeld && scheduleHeldWindowID == nil); powerWatcherActive = true; sink.emit(.persistState)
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
        if autoOffOnLidOpen && lidClosed == true { lidClosedSeenWhileArmed = true }
        if canDimNow && pendingDimAt == nil { dimFailures = 0; pendingDimAt = now + Self.lidDebounceSeconds }
        checkSafety(immediateBattery: false, now: now, sink: &sink)
    }
    @inline(__always) fileprivate mutating func stopProtection<S: StayLidEffectSink>(restoreWhileClosed: Bool, keepPowerWatcher: Bool, sink: inout S) {
        if idleAssertionHeld { idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) }
        powerWatcherActive = keepPowerWatcher || schedule.isValid; pendingDimAt = nil; dimFailures = 0; manualDimActive = false
        if backlightDimmed { let closed = lidClosed == true; if !(closed && !restoreWhileClosed) { sink.emit(.restoreBacklight(wakeDisplay: !closed)) }; lidWatcherActive = true }
        else { lidWatcherActive = false }
    }
    @inline(__always) fileprivate mutating func startEnable<S: StayLidEffectSink>(
        consent: Bool, fromPause: PauseReason?, silentResume: Bool, attempt: Int, immediate: Bool,
        dur: TimeInterval? = nil, deadline: TimeInterval? = nil, thermalConsent: Bool = false,
        autoOffOnLidOpen: Bool = false, manualDim: Bool = false, asUser: Bool = false, now: TimeInterval, sink: inout S
    ) {
        guard !terminating, !isBusy, !isOn else { return }
        if let deadline = deadline { guard deadline > now else { return } } else if let dur = dur { guard dur > 0 else { return } }
        if asUser { userHeld = true; suppressedScheduleWindowID = nil }
        pendingRestore = nil; pendingTimerDurationOnEnable = deadline == nil ? dur : nil; pendingTimerDeadlineOnEnable = deadline
        pendingAutoOffOnEnable = autoOffOnLidOpen; pendingManualDimOnEnable = manualDim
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
        guard !terminating, !isBusy, !isOn, (shouldRestoreOnLaunch || pauseReason != nil || wantsAwake) else { return }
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
    @inline(__always) fileprivate mutating func evaluateSchedule<S: StayLidEffectSink>(windowID: Int?, now: TimeInterval, sink: inout S) {
        currentScheduleWindowID = windowID
        guard !terminating, !uninstalled else { return }
        if !schedule.isValid {
            suppressedScheduleWindowID = nil
            if scheduleHeldWindowID != nil {
                scheduleHeldWindowID = nil
                if !userHeld && cliLeaseCount == 0 {
                    if isOn && !isBusy { startDisable(.schedule, sink: &sink) }
                    else if isPaused && !isBusy { resetIntent(sink: &sink) }
                }
            }
            return
        }
        powerWatcherActive = true
        if let wid = windowID {
            let acBlocked = schedule.acOnly && (battery?.onBattery != false)
            if acBlocked {
                if scheduleHeldWindowID == wid {
                    scheduleHeldWindowID = nil
                    if !userHeld && cliLeaseCount == 0 {
                        if isOn && !isBusy { startDisable(.schedule, sink: &sink) }
                        else if isPaused && !isBusy { resetIntent(sink: &sink) }
                    }
                }
                return
            }
            if suppressedScheduleWindowID != wid && scheduleHeldWindowID != wid {
                scheduleHeldWindowID = wid
                if !isOn && !isBusy {
                    if timerExpired(at: now) { clearTimer(); userHeld = false; pauseReason = nil }
                    if let blocker = blockingSafetyReason(fromPause: nil, immediateBattery: false) {
                        holdPause(blocker, notify: true, sink: &sink)
                    } else if ruleAvailable {
                        startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, now: now, sink: &sink)
                    } else {
                        scheduleHeldWindowID = nil
                    }
                }
            }
        } else {
            suppressedScheduleWindowID = nil
            if scheduleHeldWindowID != nil {
                scheduleHeldWindowID = nil
                if !userHeld && cliLeaseCount == 0 {
                    if isOn && !isBusy { startDisable(.schedule, sink: &sink) }
                    else if isPaused && !isBusy { resetIntent(sink: &sink) }
                }
            }
        }
    }
    @inline(__always) fileprivate mutating func runTimerTick<S: StayLidEffectSink>(now: TimeInterval, sink: inout S) {
        guard !terminating, timerExpired(at: now) else { return }
        if !isOn { if !isBusy { pendingRestore = nil; resetIntent(sink: &sink) } }
        else if cliLeaseCount > 0 { clearTimer(); userHeld = false; sink.emit(.persistState) }
        else if timerRetryAt.map({ now >= $0 }) ?? true { startDisable(.timer, sink: &sink) }
    }
    @inline(__always) fileprivate mutating func doExit<S: StayLidEffectSink>(interactive: Bool, beforeCleanup: Bool?, now: TimeInterval, sink: inout S) {
        if interactive { userQuit = true }
        if terminating { if interactive { resetIntent(sink: &sink); if beforeCleanup != false { sink.emit(.syncDisableSleepOnExit(interactive: true)) } }; return }
        let pDur = pendingTimerDurationOnEnable, pDl = pendingTimerDeadlineOnEnable
        let hadCli = cliLeaseCount > 0, cliOnly = hadCli && !userHeld && scheduleHeldWindowID == nil && !shouldRestoreOnLaunch
        terminating = true; pendingRestore = nil; pendingDimAt = nil; pendingTimerDurationOnEnable = nil; pendingTimerDeadlineOnEnable = nil
        pendingAutoOffOnEnable = false; pendingManualDimOnEnable = false; manualDimActive = false; cliLeaseCount = 0
        timerRetryAt = nil; lidWatcherActive = false; powerWatcherActive = false
        if hadCli { sink.emit(.dropCliLeases) }
        if interactive { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer(); clearOneShot(); userHeld = false; scheduleHeldWindowID = nil }
        if backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: lidClosed != true)) }
        if !interactive {
            if autoOffOnLidOpen || cliOnly {
                shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer(); clearOneShot()
            } else if case .disabling(let reason, _) = op {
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
    case requestEnable(safetyConsent: Bool, timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil, thermalConsent: Bool = false, autoOffOnLidOpen: Bool = false, manualDim: Bool = false)
    case requestDisable, cancelSafetyPause
    case setTimer(duration: TimeInterval, deadline: TimeInterval? = nil), extendTimer(seconds: TimeInterval), cancelTimer
    case setAutoOffOnLidOpen(Bool), requestManualDim, userInputWhileManualDim
    case setUnplugReminder(Bool), setLockOnLidClose(Bool)
    case setSchedule(DailySchedule, windowID: Int?), scheduleTick(windowID: Int?)
    case cliLeaseChanged(count: Int, ruleAvailable: Bool)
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
    case on(minutes: Int?), off, toggle, timer(minutes: Int), dim, untilOpen
    static func parse(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == "staylid", let host = url.host?.lowercased() else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.allSatisfy({ ["minutes", "m"].contains($0.name.lowercased()) }), items.count <= 1 else { return nil }
        var mins: Int? = nil
        if let item = items.first { guard let v = item.value.flatMap({ Int($0) }), v >= 1 else { return nil }; mins = min(1440, v) }
        switch host {
        case "on", "enable": return .on(minutes: mins)
        case "off", "disable": return items.isEmpty ? .off : nil
        case "toggle": return items.isEmpty ? .toggle : nil
        case "timer": return mins.map(Self.timer)
        case "dim", "blackout": return items.isEmpty ? .dim : nil
        case "until-open", "oneshot": return items.isEmpty ? .untilOpen : nil
        default: return nil
        }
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
    static func parseDurationMinutes(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if let mins = Int(s), mins >= 1 { return min(1440, mins) }
        var total = 0, num = 0, hasDigit = false, usedUnit = false
        for ch in s {
            if let d = ch.wholeNumberValue { num = min(100_000, num * 10 + d); hasDigit = true }
            else if ch == "h" && hasDigit { total += num * 60; num = 0; hasDigit = false; usedUnit = true }
            else if ch == "m" && hasDigit { total += num; num = 0; hasDigit = false; usedUnit = true }
            else { return nil }
        }
        guard usedUnit && !hasDigit && total >= 1 else { return nil }
        return min(1440, total)
    }
    static func sanitizeLeaseLabel(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.map(Character.init)
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "task" }
        return String(trimmed.prefix(32))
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
            s.manualDimActive = false; s.clearOneShot()
            if dimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            if on {
                s.pauseReason = nil; s.shouldRestoreOnLaunch = true; s.userHeld = true; s.sessionStartedAt = now; sink.emit(.persistState)
                s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
            } else if s.shouldRestoreOnLaunch || s.pauseReason != nil {
                s.userHeld = true; if dimmed { s.lidWatcherActive = true }
                s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, now: now, sink: &sink)
            } else {
                s.clearTimer(); s.powerWatcherActive = s.schedule.isValid; if dimmed { s.lidWatcherActive = true }; sink.emit(.persistState)
            }
        case .requestEnable(let consent, let dur, let deadline, let thermalConsent, let autoOffOnLidOpen, let manualDim):
            s.startEnable(consent: consent, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: dur, deadline: deadline, thermalConsent: thermalConsent, autoOffOnLidOpen: autoOffOnLidOpen, manualDim: manualDim, asUser: true, now: now, sink: &sink)
        case .requestDisable:
            guard !s.terminating, !s.isBusy, s.isOn else { return }
            s.manualDimActive = false
            s.startDisable(.user, sink: &sink)
        case .cancelSafetyPause:
            guard !s.isBusy, !s.terminating, !s.isOn else { return }
            s.pendingRestore = nil
            if let wid = s.currentScheduleWindowID { s.suppressedScheduleWindowID = wid }
            if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; sink.emit(.dropCliLeases) }
            s.resetIntent(sink: &sink)
        case .setTimer(let dur, let deadline):
            let end = deadline ?? now + dur; guard !s.isBusy, !s.terminating, end > now else { return }
            s.userHeld = true; s.suppressedScheduleWindowID = nil
            if s.isOn { s.deadline = end; s.timerTotalDuration = end - now; s.timerRetryAt = nil; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen; sink.emit(.persistState) }
            else { s.startEnable(consent: false, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: deadline == nil ? dur : nil, deadline: deadline, now: now, sink: &sink) }
        case .extendTimer(let sec):
            guard !s.isBusy, !s.terminating, sec > 0, s.isOn else { return }
            s.userHeld = true; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen
            let dl = max(now, s.deadline ?? now) + sec; s.deadline = dl; s.timerTotalDuration = max(s.timerTotalDuration, dl - now); s.timerRetryAt = nil; sink.emit(.persistState)
        case .cancelTimer: guard !s.terminating else { return }; s.clearTimer(); sink.emit(.persistState)
        case .setAutoOffOnLidOpen(let on):
            guard !s.terminating else { return }
            if on {
                guard s.isOn else { return }
                s.userHeld = true; s.autoOffOnLidOpen = true; s.lidClosedSeenWhileArmed = (s.lidClosed == true); s.shouldRestoreOnLaunch = false
            } else {
                s.clearOneShot()
                if s.isOn && (s.userHeld || s.scheduleHeldWindowID != nil) { s.shouldRestoreOnLaunch = true }
            }
            sink.emit(.persistState)
        case .requestManualDim:
            guard s.isOn, !s.terminating, !s.isBusy, s.lidClosed != true, !s.backlightDimmed else { return }
            s.manualDimActive = true; s.dimFailures = 0; sink.emit(.dimBacklight)
        case .userInputWhileManualDim:
            guard s.manualDimActive else { return }
            s.manualDimActive = false
            if s.backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: true)) }
        case .setUnplugReminder(let on):
            guard !s.terminating else { return }; s.unplugReminderEnabled = on; sink.emit(.persistState)
        case .setLockOnLidClose(let on):
            guard !s.terminating else { return }; s.lockOnLidClose = on; sink.emit(.persistState)
        case .setSchedule(let sched, let wid):
            guard !s.terminating else { return }
            let changed = sched != s.schedule; s.schedule = sched
            if changed { s.suppressedScheduleWindowID = nil }
            sink.emit(.persistState)
            s.evaluateSchedule(windowID: wid, now: now, sink: &sink)
        case .scheduleTick(let wid):
            s.evaluateSchedule(windowID: wid, now: now, sink: &sink)
        case .cliLeaseChanged(let rawCount, let rule):
            s.ruleAvailable = rule
            let nextCount = max(0, min(StayLidState.maxCliLeases, rawCount))
            guard !s.terminating else { return }
            let prevCount = s.cliLeaseCount; s.cliLeaseCount = nextCount
            if nextCount > 0 {
                if !s.isOn && !s.isBusy {
                    if s.timerExpired(at: now) { s.clearTimer(); s.userHeld = false; s.pauseReason = nil }
                    if let blocker = s.blockingSafetyReason(fromPause: nil, immediateBattery: false) { s.holdPause(blocker, notify: true, sink: &sink) }
                    else if s.ruleAvailable { s.startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, now: now, sink: &sink) }
                    else { s.cliLeaseCount = 0; sink.emit(.dropCliLeases); sink.emit(.notify(.missingRule)) }
                }
            } else if prevCount > 0 && !s.userHeld && s.scheduleHeldWindowID == nil {
                if s.isOn && !s.isBusy { s.startDisable(.cli, sink: &sink) }
                else if s.isPaused && !s.isBusy { s.resetIntent(sink: &sink) }
            }
        case .setBatteryThreshold(let pct): guard !s.terminating else { return }; s.batteryThreshold = clampBatteryThreshold(pct); s.batteryArmed = true; sink.emit(.persistState); s.checkSafety(immediateBattery: true, now: now, sink: &sink)
        case .setThermalGuard(let on): guard !s.terminating else { return }; s.thermalGuardEnabled = on; s.thermalArmed = true; sink.emit(.persistState); s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .thermalChanged(let lvl, let rule): s.thermal = lvl; s.ruleAvailable = rule; s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .lidChanged(let closed, let causes):
            let wasClosed = (s.lidClosed == true)
            s.lidClosed = closed; s.clamshellCausesSleep = causes; s.pendingDimAt = nil
            if closed {
                if s.manualDimActive { s.manualDimActive = false } // hand off to clamshell dimming
                if s.isOn && !s.terminating {
                    if s.autoOffOnLidOpen { s.lidClosedSeenWhileArmed = true }
                    if !wasClosed && s.lockOnLidClose { sink.emit(.lockScreen) }
                    s.dimFailures = 0; if !s.backlightDimmed { s.pendingDimAt = now + StayLidState.lidDebounceSeconds }
                }
            } else {
                s.manualDimActive = false
                if s.backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: true)) }
                if s.isOn && !s.isBusy && !s.terminating && s.autoOffOnLidOpen && s.lidClosedSeenWhileArmed {
                    s.clearOneShot(); s.userHeld = false
                    if s.cliLeaseCount == 0 && s.scheduleHeldWindowID == nil { s.startDisable(.lidOpened, sink: &sink) }
                    else { sink.emit(.persistState) }
                }
                if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
            }
        case .lidDebounceFired: guard let due = s.pendingDimAt, now >= due else { return }; s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }
        case .lidTick(let lid, let causes):
            s.lidClosed = lid; s.clamshellCausesSleep = causes
            if lid == true && s.manualDimActive { s.manualDimActive = false }
            if lid == true && s.isOn && s.autoOffOnLidOpen { s.lidClosedSeenWhileArmed = true }
            if let due = s.pendingDimAt, now >= due { s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }; return }
            if s.backlightDimmed && lid != true && !s.manualDimActive { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            else if s.canDimNow && s.pendingDimAt == nil && s.dimFailures < StayLidState.maxDimFailures { sink.emit(.dimBacklight) }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .backlightDimResult(let ok):
            if ok {
                s.backlightDimmed = true; s.dimFailures = 0
                if s.terminating { s.manualDimActive = false; sink.emit(.restoreBacklight(wakeDisplay: s.lidClosed != true)) }
                else {
                    s.lidWatcherActive = true
                    if s.lidClosed != true && !s.manualDimActive { sink.emit(.restoreBacklight(wakeDisplay: true)) }
                }
            } else {
                s.dimFailures += 1
                if s.manualDimActive { s.manualDimActive = false }
            }
        case .backlightRestoreResult(let ok):
            if ok { s.backlightDimmed = false; s.manualDimActive = false; if s.lidClosed != true { sink.emit(.reassertBacklightSoon) }; if !s.isOn { s.lidWatcherActive = false } }
            else if s.backlightDimmed && !s.terminating { s.lidWatcherActive = true }
        case .assertionResult(let held):
            if held && (!s.isOn || s.terminating) { s.idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) } else { s.idleAssertionHeld = held }
        case .batteryChanged(let r, let rule):
            let wasOnAC = (s.battery?.onBattery == false)
            let nowOnBattery = (r?.onBattery == true)
            let unplugEdge = s.unplugReminderEnabled && s.isOn && !s.isBusy && !s.terminating && !s.isAcOnly && wasOnAC && nowOnBattery
            s.battery = r; s.ruleAvailable = rule
            s.checkSafety(immediateBattery: false, now: now, sink: &sink)
            if unplugEdge, !s.isBusy, s.isOn, let pct = r?.percent { sink.emit(.notify(.unplugReminder(percent: pct))) }
            if s.schedule.isValid { s.evaluateSchedule(windowID: s.currentScheduleWindowID, now: now, sink: &sink) }
        case .systemSync(let actual, let rule):
            s.ruleAvailable = rule; guard !s.isBusy, !s.terminating, let actual = actual else { return }
            if actual == s.isOn {
                if s.isOn { if !s.idleAssertionHeld { sink.emit(.acquireIdleAssertion) }; s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
                else if s.pauseReason != nil { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
                return
            }
            s.pendingRestore = nil; s.isOn = actual; s.pauseReason = nil
            if actual {
                s.shouldRestoreOnLaunch = true; s.userHeld = true; s.sessionStartedAt = now; sink.emit(.persistState)
                s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
            } else {
                s.recordSessionEnd(.external, now: now); s.sessionStartedAt = nil; s.shouldRestoreOnLaunch = false
                s.userHeld = false; s.scheduleHeldWindowID = nil; s.clearOneShot(); s.clearTimer()
                if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; sink.emit(.dropCliLeases) }
                s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink); sink.emit(.persistState); sink.emit(.notify(.externallyDisabled))
            }
        case .timerTick: s.runTimerTick(now: now, sink: &sink)
        case .restoreRetryFired(let rule):
            s.ruleAvailable = rule; guard let pr = s.pendingRestore, now >= pr.at else { return }
            s.pendingRestore = nil; s.attemptRestore(attempt: pr.attempt, fromPause: pr.fromPause, silentResume: pr.silentResume, immediate: pr.immediate, now: now, sink: &sink)
        case .enableCompleted(let ok):
            guard case .enabling(let consent, let fromPause, let silentResume, let attempt, let immediate, let thermalConsent) = s.op else { return }
            s.op = nil
            let dur = s.pendingTimerDurationOnEnable, deadline = s.pendingTimerDeadlineOnEnable
            let wantOneShot = s.pendingAutoOffOnEnable, wantDim = s.pendingManualDimOnEnable
            s.pendingTimerDurationOnEnable = nil; s.pendingTimerDeadlineOnEnable = nil
            s.pendingAutoOffOnEnable = false; s.pendingManualDimOnEnable = false
            guard !s.terminating else { return }
            if ok {
                let wasRestoring = s.shouldRestoreOnLaunch || fromPause != nil
                s.isOn = true; s.pauseReason = nil; s.sessionStartedAt = now
                if wasRestoring && !s.userHeld && s.scheduleHeldWindowID == nil && s.cliLeaseCount == 0 { s.userHeld = true }
                if wantOneShot { s.autoOffOnLidOpen = true; s.lidClosedSeenWhileArmed = (s.lidClosed == true) }
                s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen && !(s.cliLeaseCount > 0 && !s.userHeld && s.scheduleHeldWindowID == nil)
                if let dl = deadline { s.deadline = dl; s.timerTotalDuration = max(0, dl - now); s.timerRetryAt = nil }
                else if let dur = dur { s.deadline = now + dur; s.timerTotalDuration = dur; s.timerRetryAt = nil }
                else if attempt == 0, s.timerExpired(at: now) { s.clearTimer() }
                sink.emit(.persistState)
                if let fp = fromPause, !silentResume { sink.emit(.notify(.autoResumed(fromPause: fp, acOnly: s.isAcOnly))) }
                s.startProtection(consent: consent, thermalConsent: thermalConsent, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
                if wantDim && s.isOn && !s.isBusy && s.lidClosed != true && !s.backlightDimmed { s.manualDimActive = true; s.dimFailures = 0; sink.emit(.dimBacklight) }
                if !s.wantsAwake && !wasRestoring && !s.isBusy && s.isOn { s.startDisable(.cli, sink: &sink) }
            } else if attempt > 0 && attempt < StayLidState.maxRestoreAttempts {
                s.pendingRestore = PendingRestore(at: now + StayLidState.restoreRetrySeconds, attempt: attempt + 1, fromPause: fromPause, silentResume: silentResume, immediate: immediate)
            } else if attempt >= StayLidState.maxRestoreAttempts { s.resetIntent(.autoResumeFailed(fromPause: fromPause), sink: &sink) }
            else {
                if !s.isOn {
                    s.userHeld = false; s.scheduleHeldWindowID = nil
                    if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; sink.emit(.dropCliLeases) }
                }
                sink.emit(.alert(.enableFailed))
            }
        case .disableCompleted(let ok, let confirmed):
            guard case .disabling(let reason, let thresholdAtStart) = s.op else { return }
            s.op = nil; guard !s.terminating else { return }
            if ok || confirmed {
                s.isOn = false; s.manualDimActive = false
                let willSleep = reason != .user && reason != .lidOpened && s.lidClosed == true && s.clamshellCausesSleep
                switch reason {
                case .battery, .thermal:
                    let pause: PauseReason = reason == .battery ? .battery : .thermal
                    if s.timerExpired(at: now) || (!s.wantsAwake && !s.shouldRestoreOnLaunch) {
                        s.recordSessionEnd(reason == .battery ? .batteryOff : .thermalOff, now: now); s.sessionStartedAt = nil
                        s.resetIntent(reason == .battery ? .lowBatteryOff : .thermalOff, sink: &sink)
                        s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                    } else {
                        let lowered = reason == .battery && s.batteryThreshold < thresholdAtStart; s.timerRetryAt = nil
                        if let blocker = s.blockingSafetyReason(fromPause: pause, immediateBattery: lowered) {
                            s.recordSessionEnd(reason == .battery ? .batteryPaused : .thermalPaused, now: now); s.sessionStartedAt = nil
                            s.holdPause(blocker, notify: true, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: true, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                        } else {
                            s.sessionStartedAt = nil
                            s.holdPause(pause, notify: false, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: true, sink: &sink)
                            s.attemptRestore(attempt: 1, fromPause: pause, silentResume: true, immediate: lowered, now: now, sink: &sink)
                        }
                    }
                case .user:
                    if let wid = s.currentScheduleWindowID { s.suppressedScheduleWindowID = wid }
                    s.recordSessionEnd(.user, now: now); s.sessionStartedAt = nil
                    s.resetIntent(nil, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink)
                case .timer:
                    s.recordSessionEnd(.timer, now: now); s.sessionStartedAt = nil
                    s.resetIntent(.timerEnded, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                case .lidOpened:
                    s.recordSessionEnd(.lidOpened, now: now); s.sessionStartedAt = nil
                    s.resetIntent(nil, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink)
                case .schedule:
                    s.recordSessionEnd(.scheduleEnded, now: now); s.sessionStartedAt = nil
                    s.resetIntent(nil, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                case .cli:
                    s.recordSessionEnd(.cliFinished, now: now); s.sessionStartedAt = nil
                    s.resetIntent(nil, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                }
            } else {
                switch reason {
                case .user: sink.emit(.alert(.disableFailed))
                case .timer: if s.timerRetryAt == nil { sink.emit(.notify(.timerOffFailed)) }; s.timerRetryAt = now + StayLidState.timerRetrySeconds
                case .battery: s.batteryArmed = true
                case .thermal: s.thermalArmed = true
                case .lidOpened, .schedule, .cli:
                    s.userHeld = true; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen; sink.emit(.persistState)
                    sink.emit(.alert(.disableFailed))
                }
            }
        case .wake(let on, let bat, let therm, let lid, let rule):
            s.lidClosed = lid; s.battery = bat; s.thermal = therm; s.ruleAvailable = rule; s.manualDimActive = false
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            let synced = on != nil && !s.isBusy && !s.terminating
            reduceInto(&s, event: .systemSync(sleepDisabled: on, ruleAvailable: rule), now: now, sink: &sink)
            if !synced { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
            if lid == false && s.isOn && !s.isBusy && !s.terminating && s.autoOffOnLidOpen && s.lidClosedSeenWhileArmed {
                s.clearOneShot(); s.userHeld = false
                if s.cliLeaseCount == 0 && s.scheduleHeldWindowID == nil { s.startDisable(.lidOpened, sink: &sink) }
                else { sink.emit(.persistState) }
            }
        case .displayWake(let lid):
            s.lidClosed = lid; s.manualDimActive = false
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            if lid == false && s.isOn && !s.isBusy && !s.terminating && s.autoOffOnLidOpen && s.lidClosedSeenWhileArmed {
                s.clearOneShot(); s.userHeld = false
                if s.cliLeaseCount == 0 && s.scheduleHeldWindowID == nil { s.startDisable(.lidOpened, sink: &sink) }
                else { sink.emit(.persistState) }
            }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .powerOffRequested(let before): s.doExit(interactive: false, beforeCleanup: before, now: now, sink: &sink); s.powerOffToken += 1; sink.emit(.schedulePowerOffGrace(token: s.powerOffToken))
        case .powerOffGraceElapsed(let tok, let on, let rule):
            s.ruleAvailable = rule; guard tok == s.powerOffToken, s.terminating, !s.userQuit else { return }
            s.terminating = false; s.op = nil; if s.backlightDimmed { s.lidWatcherActive = true }
            if on == true { reduceInto(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: rule), now: now, sink: &sink) }
            else if s.shouldRestoreOnLaunch || s.pauseReason != nil { s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, notifyIfHeld: s.pauseReason == nil, now: now, sink: &sink) }
        case .exitCleanup(let interactive, let before): s.doExit(interactive: interactive, beforeCleanup: before, now: now, sink: &sink)
        case .uninstallCommit(let confirmed, let removed):
            guard confirmed && removed else { sink.emit(.alert(.uninstallFailedSleep)); return }
            s.uninstalled = true; s.terminating = true; s.op = nil; s.pendingRestore = nil; s.isOn = false; s.sessionStartedAt = nil; s.lastSession = nil
            if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; sink.emit(.dropCliLeases) }
            s.schedule.enabled = false; s.resetIntent(sink: &sink); s.stopProtection(restoreWhileClosed: true, keepPowerWatcher: false, sink: &sink); s.lidWatcherActive = false
        }
    }
}
