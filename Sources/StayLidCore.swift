// StayLidCore — Pure Functional State Machine & Helpers (Zero IO)
// Compiled directly into StayLid.app, property-based tests, and formal verifier.

import Foundation

struct BatteryReading: Equatable, Hashable {
    private var _minutes: Int32 // < 0 means nil
    private var _percent: Int16
    var onBattery: Bool
    var isCharging: Bool
    var percent: Int { @inline(__always) get { Int(_percent) } @inline(__always) set { _percent = Int16(clamping: newValue) } }
    var minutesRemaining: Int? {
        @inline(__always) get { _minutes < 0 ? nil : Int(_minutes) }
        @inline(__always) set { _minutes = newValue.map { Int32(clamping: max(0, $0)) } ?? -1 }
    }
    init(onBattery: Bool, percent: Int, isCharging: Bool = false, minutesRemaining: Int? = nil) {
        self._minutes = minutesRemaining.map { Int32(clamping: max(0, $0)) } ?? -1
        self._percent = Int16(clamping: percent)
        self.onBattery = onBattery
        self.isCharging = isCharging
    }
}
enum ThermalLevel: Int, Equatable, Hashable, CaseIterable { case nominal = 0, fair = 1, serious = 2, critical = 3 }
enum PauseReason: String, Equatable, Hashable { case battery, thermal }
enum OffReason: String, Equatable, Hashable { case user, timer, battery, thermal, lidOpened, schedule, cli, wakeHold = "wake_hold" }
enum SessionEndReason: String, Equatable, Hashable {
    case user, timer, lidOpened, batteryPaused, batteryOff, thermalPaused, thermalOff, scheduleEnded, cliFinished, wakeHoldEnded, external
}
struct LastSessionSummary: Equatable, Hashable {
    var endedAt: TimeInterval; var durationSeconds: TimeInterval; var reason: SessionEndReason
}
struct DailySchedule: Equatable, Hashable {
    var enabled: Bool = false
    private var _start: Int16 = 540   // 09:00
    private var _end: Int16 = 1080    // 18:00
    private var _mask: UInt8 = 0b0111110 // Mon..Fri (bit 0 = Sun ... bit 6 = Sat)
    var acOnly: Bool = true

    @inline(__always) private static func normalizeMinute(_ m: Int) -> Int16 { Int16(((m % 1440) + 1440) % 1440) }
    var startMinute: Int {
        @inline(__always) get { Int(_start) }
        @inline(__always) set { _start = Self.normalizeMinute(newValue) }
    }
    var endMinute: Int {
        @inline(__always) get { Int(_end) }
        @inline(__always) set { _end = Self.normalizeMinute(newValue) }
    }
    var weekdayMask: Int {
        @inline(__always) get { Int(_mask) }
        @inline(__always) set { _mask = UInt8(truncatingIfNeeded: newValue & 0x7F) }
    }

    init(enabled: Bool = false, startMinute: Int = 540, endMinute: Int = 1080, weekdayMask: Int = 0b0111110, acOnly: Bool = true) {
        self.enabled = enabled
        self._start = Self.normalizeMinute(startMinute)
        self._end = Self.normalizeMinute(endMinute)
        self._mask = UInt8(truncatingIfNeeded: weekdayMask & 0x7F)
        self.acOnly = acOnly
    }

    static let maskEveryDay = 0b1111111, maskWeekdays = 0b0111110, maskWeekends = 0b1000001
    static let appleEpochOffset: Int64 = 978_307_200 // 2001-01-01 - 1970-01-01
    @inline(__always) var clampedStart: Int { Int(_start) }
    @inline(__always) var clampedEnd: Int { Int(_end) }
    @inline(__always) var clampedMask: Int { Int(_mask) & 0x7F }
    @inline(__always) var isValid: Bool { enabled && clampedStart != clampedEnd && clampedMask != 0 }

    private final class DSTBracketCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tzID: String = ""
        private var startRef: Double = 0
        private var endRef: Double = -1
        private var offset: Int64 = 0
        private var maxHorizon: Int = 0

        @inline(__always)
        func lookup(tz: TimeZone, refSec: Double, horizonDays: Int) -> Int64? {
            let id = tz.identifier
            let date = Date(timeIntervalSinceReferenceDate: refSec)
            let off = Int64(tz.secondsFromGMT(for: date))
            lock.lock()
            if tzID == id && offset == off && horizonDays <= maxHorizon && refSec >= startRef && refSec <= endRef {
                lock.unlock()
                return off
            }
            lock.unlock()

            let probeStart = Date(timeIntervalSinceReferenceDate: refSec - 172_800)
            guard Int64(tz.secondsFromGMT(for: probeStart)) == off else { return nil }
            let horizonSec = Double(horizonDays) * 86_400
            let nextDST = tz.nextDaylightSavingTimeTransition(after: probeStart)
            if let nd = nextDST, nd.timeIntervalSinceReferenceDate <= refSec + horizonSec {
                return nil
            }
            let safeEnd: Double
            if let nd = nextDST {
                safeEnd = nd.timeIntervalSinceReferenceDate - Double(max(horizonDays, 10)) * 86_400
            } else {
                safeEnd = refSec + 315_360_000 // 10 years for fixed-offset/non-DST zones
            }
            if safeEnd >= refSec {
                lock.lock()
                tzID = id; startRef = refSec; endRef = safeEnd; offset = off; maxHorizon = max(horizonDays, 10)
                lock.unlock()
            }
            return off
        }
    }
    private static let dstCache = DSTBracketCache()

    /// O(1) Gregorian fast path when no DST/offset transition exists inside `[date - 2d, date + horizonDays]`.
    @inline(__always)
    static func fastGregorianLocal(at date: Date, calendar: Calendar, horizonDays: Int) -> (dayIndex: Int64, nowRefSec: Double, offset: Int64)? {
        guard calendar.identifier == .gregorian else { return nil }
        let refSec = date.timeIntervalSinceReferenceDate
        guard refSec.isFinite && abs(refSec) < 1e11 else { return nil }
        guard let offset = dstCache.lookup(tz: calendar.timeZone, refSec: refSec, horizonDays: horizonDays),
              offset.isMultiple(of: 60) else { return nil }
        let unixSec = Int64(floor(refSec)) + appleEpochOffset
        let localSec = unixSec + offset
        let dayIdx = localSec >= 0 ? (localSec / 86_400) : ((localSec - 86_399) / 86_400)
        return (dayIdx, refSec, offset)
    }

    private func occurrence(startingOn day: Date, calendar: Calendar) -> (start: Date, end: Date, id: Int)? {
        let weekday = calendar.component(.weekday, from: day)
        guard (1...7).contains(weekday), clampedMask & (1 << (weekday - 1)) != 0 else { return nil }

        func boundary(_ minute: Int, on day: Date) -> Date? {
            let clock = DateComponents(hour: minute / 60, minute: minute % 60, second: 0)
            guard let date = calendar.nextDate(
                after: day.addingTimeInterval(-1), matching: clock,
                matchingPolicy: .nextTime, repeatedTimePolicy: .first
            ), calendar.isDate(date, inSameDayAs: day) else { return nil }
            return date
        }

        let overnight = clampedStart > clampedEnd
        guard let endDay = calendar.date(byAdding: .day, value: overnight ? 1 : 0, to: day),
              let start = boundary(clampedStart, on: day),
              let end = boundary(clampedEnd, on: calendar.startOfDay(for: endDay)),
              end > start else { return nil }

        return (start, end, Int(start.timeIntervalSinceReferenceDate))
    }

    /// Reference Calendar.nextDate implementation (kept for DST weeks & non-Gregorian calendars).
    func activeWindowIDReference(at date: Date, calendar: Calendar = .current) -> Int? {
        guard isValid else { return nil }
        let today = calendar.startOfDay(for: date)
        for offset in [-1, 0] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let window = occurrence(startingOn: calendar.startOfDay(for: day), calendar: calendar)
            else { continue }
            if window.start <= date && date < window.end { return window.id }
        }
        return nil
    }

    /// Reference Calendar.nextDate implementation (kept for DST weeks & non-Gregorian calendars).
    func nextBoundaryDelayReference(at date: Date, calendar: Calendar = .current) -> TimeInterval? {
        guard isValid else { return nil }
        let today = calendar.startOfDay(for: date)
        return (-1...8).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: today)
        }.compactMap { day in
            occurrence(startingOn: calendar.startOfDay(for: day), calendar: calendar)
        }.flatMap { [$0.start, $0.end] }
            .filter { $0 > date }
            .min()
            .map { $0.timeIntervalSince(date) }
    }

    /// Returns a stable DST-safe window occurrence ID if `date` falls inside an active window.
    func activeWindowID(at date: Date, calendar: Calendar = .current) -> Int? {
        guard isValid else { return nil }
        if let f = Self.fastGregorianLocal(at: date, calendar: calendar, horizonDays: 2) {
            let mask = clampedMask, startSec = Int64(clampedStart * 60)
            let endSec = Int64((clampedStart > clampedEnd ? 1440 : 0) * 60 + clampedEnd * 60)
            for dayOffset in (-1 as Int64)...0 {
                let d = f.dayIndex + dayOffset
                let wBit = Int(((d + 4) % 7 + 7) % 7)
                guard mask & (1 << wBit) != 0 else { continue }
                let dayBaseRef = d * 86_400 - f.offset - Self.appleEpochOffset
                let winStart = dayBaseRef + startSec
                let winEnd = dayBaseRef + endSec
                if Double(winStart) <= f.nowRefSec && f.nowRefSec < Double(winEnd) { return Int(winStart) }
            }
            return nil
        }
        return activeWindowIDReference(at: date, calendar: calendar)
    }

    /// Seconds until the next schedule boundary (start or end of a window), for zero-polling timer scheduling.
    func nextBoundaryDelay(at date: Date, calendar: Calendar = .current) -> TimeInterval? {
        guard isValid else { return nil }
        if let f = Self.fastGregorianLocal(at: date, calendar: calendar, horizonDays: 10) {
            let mask = clampedMask, startSec = Int64(clampedStart * 60)
            let endSec = Int64((clampedStart > clampedEnd ? 1440 : 0) * 60 + clampedEnd * 60)
            var best = Double.infinity
            for dayOffset in (-1 as Int64)...8 {
                let d = f.dayIndex + dayOffset
                let wBit = Int(((d + 4) % 7 + 7) % 7)
                guard mask & (1 << wBit) != 0 else { continue }
                let dayBaseRef = d * 86_400 - f.offset - Self.appleEpochOffset
                let ws = Double(dayBaseRef + startSec), we = Double(dayBaseRef + endSec)
                if ws > f.nowRefSec && ws < best { best = ws }
                if we > f.nowRefSec && we < best { best = we }
            }
            return best.isFinite ? (best - f.nowRefSec) : nil
        }
        return nextBoundaryDelayReference(at: date, calendar: calendar)
    }
}

enum DisplayPhase: Equatable { case off, turningOn, on, turningOff, pausedBattery, pausedThermal }

enum PowerOp: Equatable, Hashable {
    case enabling(safetyConsent: Bool, fromPause: PauseReason?, silentResume: Bool, attempt: Int, allowImmediateResume: Bool, thermalConsent: Bool = false, wakeScoped: Bool = false)
    case disabling(reason: OffReason, thresholdAtStart: Int)
}
struct PendingRestore: Equatable, Hashable {
    var at: TimeInterval
    private var _attempt: Int16
    var fromPause: PauseReason?
    var silentResume, immediate: Bool
    var attempt: Int { @inline(__always) get { Int(_attempt) } @inline(__always) set { _attempt = Int16(clamping: newValue) } }
    init(at: TimeInterval, attempt: Int, fromPause: PauseReason?, silentResume: Bool, immediate: Bool) {
        self.at = at; self._attempt = Int16(clamping: attempt); self.fromPause = fromPause
        self.silentResume = silentResume; self.immediate = immediate
    }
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
    case acquireIdleAssertion, releaseIdleAssertion, acquireDisplayAssertion, releaseDisplayAssertion, dimBacklight, restoreBacklight(wakeDisplay: Bool), reassertBacklightSoon
    case lockScreen, dropCliLeases, dropAcScopedWakeLeases
    case notify(NotifyKind), alert(AlertKind), schedulePowerOffGrace(token: Int), persistState
}

protocol StayLidEffectSink { mutating func emit(_ effect: StayLidEffect) }
private struct ArrayEffectSink: StayLidEffectSink {
    var effects: [StayLidEffect] = []
    @inline(__always) mutating func emit(_ effect: StayLidEffect) { effects.append(effect) }
}

struct StayLidState: Equatable, Hashable {
    private static let noTime = -Double.greatestFiniteMagnitude
    private static let noWid = Int.min

    // 8-byte aligned fields grouped first (zero padding waste)
    var op: PowerOp? = nil
    var pendingRestore: PendingRestore? = nil
    var lastSession: LastSessionSummary? = nil
    var timerTotalDuration: TimeInterval = 0
    private var _deadline: TimeInterval = noTime
    private var _sessionStartedAt: TimeInterval = noTime
    private var _pendingDimAt: TimeInterval = noTime
    private var _timerRetryAt: TimeInterval = noTime
    private var _pendingTimerDurationOnEnable: TimeInterval = noTime
    private var _pendingTimerDeadlineOnEnable: TimeInterval = noTime
    private var _cliLingerDeadline: TimeInterval = noTime
    private var _disableRetryAt: TimeInterval = noTime
    private var _currentScheduleWindowID: Int = noWid
    private var _scheduleHeldWindowID: Int = noWid
    private var _suppressedScheduleWindowID: Int = noWid
    var battery: BatteryReading? = nil
    var schedule = DailySchedule()

    // 4-byte / 2-byte / 1-byte fields packed densely
    var powerOffToken: Int = 0
    private var _batteryThreshold: Int16 = 20
    private var _dimFailures: Int16 = 0
    private var _cliLeaseCount: Int16 = 0
    private var _acScopedCliLeaseCount: Int16 = 0
    private var _disableRetryAttempt: Int16 = 0
    var pauseReason: PauseReason? = nil
    var thermal: ThermalLevel = .nominal
    var unownedEnableReason: OffReason? = nil
    var ownerlessDisableFailedReason: OffReason? = nil
    var lidClosed: Bool? = false
    var isOn = false, terminating = false, uninstalled = false, userQuit = false
    var shouldRestoreOnLaunch = false, thermalGuardEnabled = true
    var idleAssertionHeld = false, displayAssertionHeld = false, lidWatcherActive = false, powerWatcherActive = false, backlightDimmed = false
    var batteryArmed = true, thermalArmed = true, clamshellCausesSleep = true, ruleAvailable = true
    var manualDimActive = false, pendingManualDimOnEnable = false
    var unplugReminderEnabled = true, lockOnLidClose = false, keepDisplayAwakeWhileOpen = false
    var autoOffOnLidOpen = false, lidClosedSeenWhileArmed = false, pendingAutoOffOnEnable = false
    var lidClosedSeenDuringLinger = false, cliLingerAcScoped = false
    var userHeld = false
    var wakeHoldActive = false, confirmedAC = false

    // Source-compatible computed accessors
    var batteryThreshold: Int { @inline(__always) get { Int(_batteryThreshold) } @inline(__always) set { _batteryThreshold = Int16(clamping: newValue) } }
    var dimFailures: Int { @inline(__always) get { Int(_dimFailures) } @inline(__always) set { _dimFailures = Int16(clamping: newValue) } }
    var cliLeaseCount: Int { @inline(__always) get { Int(_cliLeaseCount) } @inline(__always) set { _cliLeaseCount = Int16(clamping: newValue) } }
    var acScopedCliLeaseCount: Int { @inline(__always) get { Int(_acScopedCliLeaseCount) } @inline(__always) set { _acScopedCliLeaseCount = Int16(clamping: newValue) } }
    var disableRetryAttempt: Int { @inline(__always) get { Int(_disableRetryAttempt) } @inline(__always) set { _disableRetryAttempt = Int16(clamping: newValue) } }
    var deadline: TimeInterval? { @inline(__always) get { _deadline == Self.noTime ? nil : _deadline } @inline(__always) set { _deadline = newValue ?? Self.noTime } }
    var sessionStartedAt: TimeInterval? { @inline(__always) get { _sessionStartedAt == Self.noTime ? nil : _sessionStartedAt } @inline(__always) set { _sessionStartedAt = newValue ?? Self.noTime } }
    var pendingDimAt: TimeInterval? { @inline(__always) get { _pendingDimAt == Self.noTime ? nil : _pendingDimAt } @inline(__always) set { _pendingDimAt = newValue ?? Self.noTime } }
    var timerRetryAt: TimeInterval? { @inline(__always) get { _timerRetryAt == Self.noTime ? nil : _timerRetryAt } @inline(__always) set { _timerRetryAt = newValue ?? Self.noTime } }
    var pendingTimerDurationOnEnable: TimeInterval? { @inline(__always) get { _pendingTimerDurationOnEnable == Self.noTime ? nil : _pendingTimerDurationOnEnable } @inline(__always) set { _pendingTimerDurationOnEnable = newValue ?? Self.noTime } }
    var pendingTimerDeadlineOnEnable: TimeInterval? { @inline(__always) get { _pendingTimerDeadlineOnEnable == Self.noTime ? nil : _pendingTimerDeadlineOnEnable } @inline(__always) set { _pendingTimerDeadlineOnEnable = newValue ?? Self.noTime } }
    var cliLingerDeadline: TimeInterval? { @inline(__always) get { _cliLingerDeadline == Self.noTime ? nil : _cliLingerDeadline } @inline(__always) set { _cliLingerDeadline = newValue ?? Self.noTime } }
    var disableRetryAt: TimeInterval? { @inline(__always) get { _disableRetryAt == Self.noTime ? nil : _disableRetryAt } @inline(__always) set { _disableRetryAt = newValue ?? Self.noTime } }
    var currentScheduleWindowID: Int? { @inline(__always) get { _currentScheduleWindowID == Self.noWid ? nil : _currentScheduleWindowID } @inline(__always) set { _currentScheduleWindowID = newValue ?? Self.noWid } }
    var scheduleHeldWindowID: Int? { @inline(__always) get { _scheduleHeldWindowID == Self.noWid ? nil : _scheduleHeldWindowID } @inline(__always) set { _scheduleHeldWindowID = newValue ?? Self.noWid } }
    var suppressedScheduleWindowID: Int? { @inline(__always) get { _suppressedScheduleWindowID == Self.noWid ? nil : _suppressedScheduleWindowID } @inline(__always) set { _suppressedScheduleWindowID = newValue ?? Self.noWid } }

    static let acOnlyThreshold = 100, batteryHysteresis = 5, maxRestoreAttempts = 3, maxDimFailures = 5, maxCliLeases = 32
    static let lidDebounceSeconds: TimeInterval = 0.5, timerRetrySeconds: TimeInterval = 30, restoreRetrySeconds: TimeInterval = 2
    static let maxCliLingerSeconds: TimeInterval = 600, defaultCliLingerSeconds: TimeInterval = 60
    static let maxOwnerlessDisableRetries = 4
    static let ownerlessDisableBackoff: [TimeInterval] = [2, 5, 15, 30]

    @inline(__always) var isBusy: Bool { op != nil }
    @inline(__always) var isEnabling: Bool { if case .enabling = op { return true }; return false }
    @inline(__always) var isPaused: Bool { !isOn && pauseReason != nil }
    @inline(__always) var pausedForLowBattery: Bool { !isOn && pauseReason == .battery }
    @inline(__always) var pausedForThermal: Bool { !isOn && pauseReason == .thermal }
    @inline(__always) var isAcOnly: Bool { batteryThreshold == Self.acOnlyThreshold }
    @inline(__always) var canDimNow: Bool { isOn && !terminating && lidClosed == true && clamshellCausesSleep && !backlightDimmed }
    @inline(__always) var shouldHoldDisplayAssertion: Bool { isOn && !terminating && !uninstalled && keepDisplayAwakeWhileOpen && lidClosed != true && !manualDimActive && !backlightDimmed }
    @inline(__always) var batteryResumePercent: Int { isAcOnly ? 101 : min(100, batteryThreshold + Self.batteryHysteresis) }
    @inline(__always) var isCliLingering: Bool { cliLingerDeadline != nil }
    @inline(__always) var isRecoveringOwnerlessDisable: Bool { ownerlessDisableFailedReason != nil }
    @inline(__always) var wakeHoldCanKeepAwake: Bool { wakeHoldActive && confirmedAC && !isPaused }
    @inline(__always) var hasAcScopedWakeOwnership: Bool { wakeHoldActive || acScopedCliLeaseCount > 0 || cliLingerAcScoped }
    @inline(__always) var wantsAwake: Bool { userHeld || scheduleHeldWindowID != nil || cliLeaseCount > 0 || cliLingerDeadline != nil || wakeHoldCanKeepAwake }
    @inline(__always) var persistedPauseReason: PauseReason? { shouldRestoreOnLaunch ? pauseReason : nil }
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
    @inline(__always) fileprivate mutating func clearTimer() { deadline = nil; timerTotalDuration = 0; timerRetryAt = nil; pendingTimerDurationOnEnable = nil; pendingTimerDeadlineOnEnable = nil }
    @inline(__always) fileprivate mutating func clearOneShot() { autoOffOnLidOpen = false; lidClosedSeenWhileArmed = false; pendingAutoOffOnEnable = false }
    @inline(__always) fileprivate mutating func clearLinger() { cliLingerDeadline = nil; lidClosedSeenDuringLinger = false; cliLingerAcScoped = false }
    @inline(__always) fileprivate mutating func clearOwnerlessDisableRecovery() { ownerlessDisableFailedReason = nil; disableRetryAt = nil; disableRetryAttempt = 0 }
    @inline(__always) fileprivate func resolveConfirmedAC(explicit: Bool?, battery: BatteryReading?) -> Bool {
        explicit == true && battery?.onBattery != true
    }
    @inline(__always) fileprivate mutating func clearWakeHoldScope<S: StayLidEffectSink>(sink: inout S) -> Bool {
        let hadWakeHold = wakeHoldActive
        let hadAcLeases = acScopedCliLeaseCount > 0
        let hadAcLinger = cliLingerAcScoped
        wakeHoldActive = false
        if hadAcLeases {
            cliLeaseCount = max(0, cliLeaseCount - acScopedCliLeaseCount)
            acScopedCliLeaseCount = 0
        }
        if hadAcLinger { clearLinger() }
        let hadScope = hadWakeHold || hadAcLeases || hadAcLinger
        if hadScope {
            sink.emit(.dropAcScopedWakeLeases)
        }
        return hadScope
    }
    @inline(__always) fileprivate mutating func revokeWakeHoldAndReleaseIfLast<S: StayLidEffectSink>(reason: OffReason = .wakeHold, sink: inout S) {
        guard clearWakeHoldScope(sink: &sink) else { return }
        if !wantsAwake {
            releaseLastOwner(reason: reason, sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func enforceAcScopedSafety<S: StayLidEffectSink>(sink: inout S) {
        if hasAcScopedWakeOwnership && (thermal == .critical || !confirmedAC || (batteryThreshold > 0 && battery == nil)) {
            revokeWakeHoldAndReleaseIfLast(reason: thermal == .critical ? .thermal : .wakeHold, sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func resetIntent<S: StayLidEffectSink>(_ notify: NotifyKind? = nil, sink: inout S) {
        clearTimer(); clearOneShot(); clearLinger(); clearOwnerlessDisableRecovery(); pauseReason = nil; shouldRestoreOnLaunch = false; powerWatcherActive = !terminating && schedule.isValid
        userHeld = false; scheduleHeldWindowID = nil; wakeHoldActive = false; manualDimActive = false; pendingManualDimOnEnable = false
        if cliLeaseCount > 0 { cliLeaseCount = 0; acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases) }
        else { acScopedCliLeaseCount = 0 }
        sink.emit(.persistState); if let n = notify { sink.emit(.notify(n)) }
    }
    @inline(__always) fileprivate mutating func holdPause<S: StayLidEffectSink>(_ reason: PauseReason, notify: Bool, sink: inout S) {
        _ = clearWakeHoldScope(sink: &sink)
        let nextRestore = shouldRestoreOnLaunch && userHeld && !autoOffOnLidOpen
        guard wantsAwake || nextRestore else { resetIntent(sink: &sink); return }
        pauseReason = reason; shouldRestoreOnLaunch = nextRestore
        if !userHeld { clearTimer() }
        powerWatcherActive = true; sink.emit(.persistState)
        if notify { sink.emit(.notify(reason == .battery ? .lowBatteryPaused(percent: battery?.percent, acOnly: isAcOnly) : .thermalPaused)) }
    }
    @inline(__always) fileprivate mutating func releaseLastOwner<S: StayLidEffectSink>(reason: OffReason, sink: inout S) {
        guard !wantsAwake else { return }
        shouldRestoreOnLaunch = false; clearTimer()
        if isEnabling {
            unownedEnableReason = reason
        } else if isOn {
            startDisable(reason, sink: &sink)
        } else if !isBusy {
            pendingRestore = nil
            resetIntent(sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func expireTimer<S: StayLidEffectSink>(sink: inout S) {
        userHeld = false; shouldRestoreOnLaunch = false; clearTimer(); clearOneShot()
        if wantsAwake {
            sink.emit(.persistState)
        } else {
            pendingRestore = nil
            resetIntent(sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func observeOneShotLid<S: StayLidEffectSink>(_ lid: Bool?, sink: inout S) {
        guard !terminating, autoOffOnLidOpen || pendingAutoOffOnEnable, let lid = lid else { return }
        if lid { lidClosedSeenWhileArmed = true; return }
        guard lidClosedSeenWhileArmed else { return }
        clearOneShot(); clearTimer(); userHeld = false; shouldRestoreOnLaunch = false
        releaseLastOwner(reason: .lidOpened, sink: &sink)
        sink.emit(.persistState)
    }
    @inline(__always) fileprivate mutating func observeLingerLid<S: StayLidEffectSink>(_ lid: Bool?, sink: inout S) {
        guard !terminating, cliLingerDeadline != nil, let lid = lid else { return }
        if lid { lidClosedSeenDuringLinger = true; return }
        guard lidClosedSeenDuringLinger else { return }
        clearLinger()
        releaseLastOwner(reason: .lidOpened, sink: &sink)
        sink.emit(.persistState)
    }
    @inline(__always) fileprivate mutating func runCliLingerTick<S: StayLidEffectSink>(now: TimeInterval, sink: inout S) {
        guard !terminating, !isBusy, let dl = cliLingerDeadline, now >= dl else { return }
        clearLinger()
        releaseLastOwner(reason: .cli, sink: &sink)
    }
    @inline(__always) fileprivate func blockingSafetyReason(fromPause: PauseReason?, immediateBattery: Bool) -> PauseReason? {
        if (fromPause == .thermal || pauseReason == .thermal) ? !isThermalRecovered() : needsThermalConsent() { return .thermal }
        if batteryThreshold > 0 && battery == nil { return .battery }
        if (fromPause == .battery || pauseReason == .battery) ? !isBatteryRecovered(allowImmediateResume: immediateBattery) : needsLowBatteryConsent() { return .battery }
        return nil
    }
    @inline(__always) fileprivate mutating func syncDisplayAssertion<S: StayLidEffectSink>(sink: inout S) {
        if shouldHoldDisplayAssertion {
            if !displayAssertionHeld && !isBusy { sink.emit(.acquireDisplayAssertion) }
        } else if displayAssertionHeld {
            displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion)
        }
    }
    @inline(__always) fileprivate mutating func startProtection<S: StayLidEffectSink>(consent: Bool, thermalConsent: Bool = false, skipDisplayAssertion: Bool = false, now: TimeInterval, sink: inout S) {
        if !idleAssertionHeld { sink.emit(.acquireIdleAssertion) }
        lidWatcherActive = true; powerWatcherActive = true; batteryArmed = !consent; thermalArmed = !thermalConsent
        if autoOffOnLidOpen && lidClosed == true { lidClosedSeenWhileArmed = true }
        if canDimNow && pendingDimAt == nil { dimFailures = 0; pendingDimAt = now + Self.lidDebounceSeconds }
        checkSafety(immediateBattery: false, now: now, sink: &sink)
        if !skipDisplayAssertion { syncDisplayAssertion(sink: &sink) }
    }
    @inline(__always) fileprivate mutating func stopProtection<S: StayLidEffectSink>(restoreWhileClosed: Bool, keepPowerWatcher: Bool, sink: inout S) {
        if idleAssertionHeld { idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) }
        if displayAssertionHeld { displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion) }
        powerWatcherActive = keepPowerWatcher || schedule.isValid; pendingDimAt = nil; dimFailures = 0; manualDimActive = false
        if backlightDimmed { let closed = lidClosed == true; if !(closed && !restoreWhileClosed) { sink.emit(.restoreBacklight(wakeDisplay: !closed)) }; lidWatcherActive = true }
        else { lidWatcherActive = false }
    }
    @inline(__always) fileprivate mutating func startEnable<S: StayLidEffectSink>(
        consent: Bool, fromPause: PauseReason?, silentResume: Bool, attempt: Int, immediate: Bool,
        dur: TimeInterval? = nil, deadline: TimeInterval? = nil, thermalConsent: Bool = false,
        autoOffOnLidOpen: Bool = false, manualDim: Bool = false, asUser: Bool = false, wakeScoped: Bool = false, now: TimeInterval, sink: inout S
    ) {
        guard !terminating, !isBusy, !isOn else { return }
        if let deadline = deadline { guard deadline > now else { return } } else if let dur = dur { guard dur > 0 else { return } }
        clearLinger(); clearOwnerlessDisableRecovery()
        if asUser { userHeld = true; suppressedScheduleWindowID = nil }
        pendingRestore = nil; pendingTimerDurationOnEnable = deadline == nil ? dur : nil; pendingTimerDeadlineOnEnable = deadline
        pendingAutoOffOnEnable = autoOffOnLidOpen; pendingManualDimOnEnable = manualDim
        if autoOffOnLidOpen { lidClosedSeenWhileArmed = (lidClosed == true) }
        unownedEnableReason = nil
        op = .enabling(safetyConsent: consent, fromPause: fromPause, silentResume: silentResume, attempt: attempt, allowImmediateResume: immediate, thermalConsent: thermalConsent, wakeScoped: wakeScoped)
        sink.emit(.setSleepDisabled(true))
    }
    @inline(__always) fileprivate mutating func startDisable<S: StayLidEffectSink>(_ reason: OffReason, sink: inout S) {
        guard !terminating, !isBusy, isOn else { return }
        disableRetryAt = nil
        if ownerlessDisableFailedReason != nil { ownerlessDisableFailedReason = reason }
        op = .disabling(reason: reason, thresholdAtStart: batteryThreshold); sink.emit(.setSleepDisabled(false))
    }
    @inline(__always) fileprivate mutating func attemptRestore<S: StayLidEffectSink>(
        attempt: Int, fromPause: PauseReason?, silentResume: Bool, immediate: Bool, notifyIfHeld: Bool = true, now: TimeInterval, sink: inout S
    ) {
        guard !terminating, !isBusy, !isOn, (shouldRestoreOnLaunch || pauseReason != nil || wantsAwake) else { return }
        if timerExpired(at: now) { expireTimer(sink: &sink); guard wantsAwake else { return } }
        if let blocker = blockingSafetyReason(fromPause: fromPause, immediateBattery: immediate) { holdPause(blocker, notify: notifyIfHeld || pauseReason != blocker, sink: &sink); return }
        guard ruleAvailable else { resetIntent(.missingRule, sink: &sink); return }
        startEnable(consent: false, fromPause: fromPause, silentResume: silentResume, attempt: attempt, immediate: immediate, now: now, sink: &sink)
    }
    @inline(__always) fileprivate mutating func checkSafety<S: StayLidEffectSink>(immediateBattery: Bool, now: TimeInterval, sink: inout S) {
        if isOn {
            if thermal != .critical { thermalArmed = true }
            if batteryThreshold == 0 { batteryArmed = true }
            else if let b = battery, (!b.onBattery || (!isAcOnly && b.percent > batteryThreshold)) { batteryArmed = true }
            if ownerlessDisableFailedReason == .thermal || ownerlessDisableFailedReason == .battery { return }
            if thermalGuardEnabled && thermal == .critical && thermalArmed && !isBusy {
                thermalArmed = false; clearLinger(); _ = clearWakeHoldScope(sink: &sink); startDisable(.thermal, sink: &sink); return
            }
            if batteryThreshold > 0, let b = battery, b.onBattery,
               (isAcOnly || b.percent <= batteryThreshold), batteryArmed, !isBusy {
                batteryArmed = false; clearLinger(); _ = clearWakeHoldScope(sink: &sink); startDisable(.battery, sink: &sink)
            }
        } else if let pr = pauseReason, !isBusy, !terminating, pendingRestore == nil {
            if timerExpired(at: now) { expireTimer(sink: &sink); guard wantsAwake else { return } }
            if let blocker = blockingSafetyReason(fromPause: pr, immediateBattery: immediateBattery) { if blocker != pr { holdPause(blocker, notify: true, sink: &sink) }; return }
            guard ruleAvailable else { resetIntent(.missingRule, sink: &sink); return }
            attemptRestore(attempt: 1, fromPause: pr, silentResume: false, immediate: immediateBattery, now: now, sink: &sink)
        }
    }
    @inline(__always) fileprivate mutating func evaluateSchedule<S: StayLidEffectSink>(windowID: Int?, now: TimeInterval, sink: inout S) {
        guard !terminating, !uninstalled else { return }
        currentScheduleWindowID = schedule.isValid ? windowID : nil
        if !schedule.isValid || windowID == nil { suppressedScheduleWindowID = nil }
        if schedule.isValid { powerWatcherActive = true }

        let previous = scheduleHeldWindowID
        let acAllowed = !schedule.acOnly || battery?.onBattery == false
        scheduleHeldWindowID = acAllowed && currentScheduleWindowID != suppressedScheduleWindowID ? currentScheduleWindowID : nil

        if scheduleHeldWindowID == nil {
            if previous != nil { releaseLastOwner(reason: .schedule, sink: &sink) }
            return
        }
        clearLinger()
        clearOwnerlessDisableRecovery()
        guard previous != scheduleHeldWindowID, !isOn, !isBusy else { return }
        runTimerTick(now: now, sink: &sink)
        if let blocker = blockingSafetyReason(fromPause: nil, immediateBattery: false) {
            holdPause(blocker, notify: pauseReason != blocker, sink: &sink)
        } else if ruleAvailable {
            startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, now: now, sink: &sink)
        } else {
            scheduleHeldWindowID = nil
        }
    }
    @inline(__always) fileprivate mutating func runTimerTick<S: StayLidEffectSink>(now: TimeInterval, sink: inout S) {
        guard !terminating, !isBusy, timerExpired(at: now) else { return }
        if isOn && cliLeaseCount == 0 && scheduleHeldWindowID == nil && cliLingerDeadline == nil && !wakeHoldActive {
            if timerRetryAt.map({ now >= $0 }) ?? true { startDisable(.timer, sink: &sink) }
            return
        }
        expireTimer(sink: &sink)
    }
    @inline(__always) fileprivate mutating func doExit<S: StayLidEffectSink>(interactive: Bool, beforeCleanup: Bool?, now: TimeInterval, sink: inout S) {
        if interactive { userQuit = true }
        if terminating { if interactive { resetIntent(sink: &sink); if beforeCleanup != false { sink.emit(.syncDisableSleepOnExit(interactive: true)) } }; return }
        let pDur = pendingTimerDurationOnEnable, pDl = pendingTimerDeadlineOnEnable
        let hadCli = cliLeaseCount > 0
        let restorableUser = (userHeld || (!isOn && !isBusy && shouldRestoreOnLaunch)) && !autoOffOnLidOpen && !pendingAutoOffOnEnable
        terminating = true; pendingRestore = nil; pendingDimAt = nil; dimFailures = 0; pendingTimerDurationOnEnable = nil; pendingTimerDeadlineOnEnable = nil
        pendingAutoOffOnEnable = false; pendingManualDimOnEnable = false; manualDimActive = false; cliLeaseCount = 0; acScopedCliLeaseCount = 0; wakeHoldActive = false; unownedEnableReason = nil
        clearLinger(); clearOwnerlessDisableRecovery()
        scheduleHeldWindowID = nil
        timerRetryAt = nil; lidWatcherActive = false; powerWatcherActive = false
        if hadCli { sink.emit(.dropCliLeases) }
        if interactive { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer(); clearOneShot(); userHeld = false }
        if backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: lidClosed != true)) }
        if !interactive {
            if !restorableUser {
                shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer(); clearOneShot()
            } else if case .disabling(let reason, _) = op {
                if shouldRestoreOnLaunch && (reason == .battery || reason == .thermal) && !timerExpired(at: now) { pauseReason = reason == .battery ? .battery : .thermal; shouldRestoreOnLaunch = true }
                else { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer() }
            } else if isOn && beforeCleanup == false { shouldRestoreOnLaunch = false; pauseReason = nil; clearTimer() }
            else if case .enabling = op, !isOn, beforeCleanup == true {
                shouldRestoreOnLaunch = true; pauseReason = nil
                if let dl = pDl { deadline = dl; timerTotalDuration = max(0, dl - now) }
                else if let dur = pDur, dur > 0 { deadline = now + dur; timerTotalDuration = dur }
            }
            if !shouldRestoreOnLaunch && pauseReason == nil { clearTimer(); clearOneShot(); userHeld = false }
        }
        op = nil; isOn = false; sessionStartedAt = nil
        if displayAssertionHeld { displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion) }
        if beforeCleanup != false { sink.emit(.syncDisableSleepOnExit(interactive: interactive)) }
        if idleAssertionHeld { idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) }
        sink.emit(.persistState)
    }
}

enum StayLidEvent: Equatable {
    case launch(sleepDisabled: Bool, backlightDimmed: Bool, lidClosed: Bool?, clamshellCausesSleep: Bool, battery: BatteryReading?, thermal: ThermalLevel = .nominal, ruleAvailable: Bool, confirmedAC: Bool = false)
    case requestEnable(safetyConsent: Bool, timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil, thermalConsent: Bool = false, autoOffOnLidOpen: Bool = false, manualDim: Bool = false)
    case requestDisable, cancelSafetyPause, claimManualHold
    case setTimer(duration: TimeInterval, deadline: TimeInterval? = nil), extendTimer(seconds: TimeInterval), cancelTimer
    case setAutoOffOnLidOpen(Bool), requestManualDim, userInputWhileManualDim
    case setUnplugReminder(Bool), setLockOnLidClose(Bool), setKeepDisplayAwakeWhileOpen(Bool)
    case setSchedule(DailySchedule, windowID: Int?), scheduleTick(windowID: Int?)
    case cliLeaseChanged(count: Int, ruleAvailable: Bool, cleanFinalRelease: Bool = false, lingerSeconds: TimeInterval = 0, acScopedCount: Int = 0)
    case cliLingerTick, cancelCliLinger, disableRetryFired(ruleAvailable: Bool)
    case disableSkippedDueToAdmission(activeCliLeaseCount: Int? = nil, ruleAvailable: Bool? = nil, acScopedCount: Int? = nil)
    case wakeHoldStarted(ruleAvailable: Bool, watchdogArmed: Bool), wakeHoldEnded, wakeHoldRevoked, powerConfirmationChanged(confirmedAC: Bool)
    case hardwareSampled(battery: BatteryReading?, thermal: ThermalLevel, confirmedAC: Bool, lidClosed: Bool?, clamshellCausesSleep: Bool, ruleAvailable: Bool)
    case setBatteryThreshold(Int), setThermalGuard(Bool), thermalChanged(ThermalLevel, ruleAvailable: Bool)
    case lidChanged(closed: Bool, clamshellCausesSleep: Bool, openToClosed: Bool = false), lidDebounceFired, lidTick(lidClosed: Bool?, clamshellCausesSleep: Bool)
    case backlightDimResult(ok: Bool), backlightRestoreResult(ok: Bool), assertionResult(held: Bool), displayAssertionResult(held: Bool)
    case batteryChanged(BatteryReading?, ruleAvailable: Bool, confirmedAC: Bool? = nil), systemSync(sleepDisabled: Bool?, ruleAvailable: Bool)
    case timerTick, restoreRetryFired(ruleAvailable: Bool), enableCompleted(ok: Bool, rollbackConfirmed: Bool = true), disableCompleted(ok: Bool, sleepConfirmedEnabled: Bool)
    case wake(sleepDisabled: Bool?, battery: BatteryReading?, thermal: ThermalLevel = .nominal, lidClosed: Bool?, ruleAvailable: Bool, scheduleWindowID: Int?? = nil, confirmedAC: Bool? = nil), displayWake(lidClosed: Bool?)
    case powerOffRequested(beforeCleanupSleepDisabled: Bool?), powerOffGraceElapsed(token: Int, sleepDisabled: Bool?, ruleAvailable: Bool, scheduleWindowID: Int? = nil)
    case exitCleanup(interactive: Bool, beforeCleanupSleepDisabled: Bool?), uninstallCommit(sleepConfirmedEnabled: Bool, ruleRemoved: Bool)
}

enum URLCommand: Equatable {
    case on(minutes: Int?), off, toggle, timer(minutes: Int), dim, untilOpen
    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 { (b >= 65 && b <= 90) ? (b &+ 32) : b }

    private enum FastParse { case hit(URLCommand?), fallback }

    static func parse(_ url: URL) -> URLCommand? {
        if url.baseURL != nil {
            guard url.scheme?.lowercased() == "staylid", let host = url.host else { return nil }
            return parseViaComponents(url, host: host)
        }
        let abs = url.absoluteString
        let fast: FastParse = abs.utf8.withContiguousStorageIfAvailable { buf -> FastParse in
            let n = buf.count
            guard n > 10 else { return .hit(nil) }
            if asciiLower(buf[0]) != 115 || asciiLower(buf[1]) != 116 || asciiLower(buf[2]) != 97 ||
               asciiLower(buf[3]) != 121 || asciiLower(buf[4]) != 108 || asciiLower(buf[5]) != 105 ||
               asciiLower(buf[6]) != 100 || buf[7] != 58 || buf[8] != 47 || buf[9] != 47 {
                return .hit(nil)
            }
            var qIdx = n
            for i in 10..<n {
                let c = buf[i]
                if c == 63 { qIdx = i; break }
                if c == 47 || c == 35 || c == 64 || c == 58 || c == 37 || c == 91 { return .fallback }
            }
            let hostLen = qIdx - 10
            guard hostLen > 0 else { return .hit(nil) }
            var mins: Int? = nil
            var hasItems = false
            if qIdx < n {
                let qStart = qIdx + 1
                if qStart < n {
                    hasItems = true
                    var eqIdx = -1
                    for i in qStart..<n {
                        let c = buf[i]
                        if c == 37 || c == 35 || c == 43 { return .fallback }
                        if c == 38 { return .hit(nil) }
                        if c == 61 && eqIdx < 0 { eqIdx = i }
                    }
                    guard eqIdx > qStart else { return .hit(nil) }
                    let kLen = eqIdx - qStart
                    let isM = kLen == 1 && asciiLower(buf[qStart]) == 109
                    let isMinutes = kLen == 7 &&
                        asciiLower(buf[qStart]) == 109 && asciiLower(buf[qStart + 1]) == 105 &&
                        asciiLower(buf[qStart + 2]) == 110 && asciiLower(buf[qStart + 3]) == 117 &&
                        asciiLower(buf[qStart + 4]) == 116 && asciiLower(buf[qStart + 5]) == 101 &&
                        asciiLower(buf[qStart + 6]) == 115
                    guard isM || isMinutes else { return .hit(nil) }
                    let vStart = eqIdx + 1, vLen = n - vStart
                    guard vLen >= 1 else { return .hit(nil) }
                    if vLen > 18 { return .fallback }
                    var v = 0
                    for i in vStart..<n {
                        let c = buf[i]
                        guard c >= 48 && c <= 57 else { return .hit(nil) }
                        v = v * 10 + Int(c - 48)
                    }
                    guard v >= 1 else { return .hit(nil) }
                    mins = min(1440, v)
                }
            }
            @inline(__always) func eqHost(_ s: StaticString) -> Bool {
                guard hostLen == s.utf8CodeUnitCount else { return false }
                return s.withUTF8Buffer { sb in
                    for i in 0..<hostLen { if asciiLower(buf[10 + i]) != sb[i] { return false } }
                    return true
                }
            }
            if eqHost("on") || eqHost("enable") { return .hit(.on(minutes: mins)) }
            if eqHost("off") || eqHost("disable") { return .hit(hasItems ? nil : .off) }
            if eqHost("toggle") { return .hit(hasItems ? nil : .toggle) }
            if eqHost("timer") { return .hit(mins.map(Self.timer)) }
            if eqHost("dim") || eqHost("blackout") { return .hit(hasItems ? nil : .dim) }
            if eqHost("until-open") || eqHost("oneshot") { return .hit(hasItems ? nil : .untilOpen) }
            return .hit(nil)
        } ?? .fallback
        switch fast {
        case .hit(let cmd): return cmd
        case .fallback:
            guard url.scheme?.lowercased() == "staylid", let host = url.host else { return nil }
            return parseViaComponents(url, host: host)
        }
    }
    private static func parseViaComponents(_ url: URL, host: String) -> URLCommand? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.allSatisfy({ ["minutes", "m"].contains($0.name.lowercased()) }), items.count <= 1 else { return nil }
        var mins: Int? = nil
        if let item = items.first { guard let v = item.value.flatMap({ Int($0) }), v >= 1 else { return nil }; mins = min(1440, v) }
        return mapHost(host, mins: mins, hasItems: !items.isEmpty)
    }
    @inline(__always)
    private static func mapHost(_ host: String, mins: Int?, hasItems: Bool) -> URLCommand? {
        let h = host.lowercased()
        switch h {
        case "on", "enable": return .on(minutes: mins)
        case "off", "disable": return hasItems ? nil : .off
        case "toggle": return hasItems ? nil : .toggle
        case "timer": return mins.map(Self.timer)
        case "dim", "blackout": return hasItems ? nil : .dim
        case "until-open", "oneshot": return hasItems ? nil : .untilOpen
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
    /// Reference Calendar.nextDate implementation (kept for DST weeks & non-Gregorian calendars).
    static func deadlineForClockTimeReference(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date {
        let time = DateComponents(hour: max(0, min(23, hour)), minute: max(0, min(59, minute)), second: 0)
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward) ?? now.addingTimeInterval(3600)
    }
    static func deadlineForClockTime(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date {
        let h = max(0, min(23, hour)), m = max(0, min(59, minute))
        if let f = DailySchedule.fastGregorianLocal(at: now, calendar: calendar, horizonDays: 2) {
            let dayStartUnix = f.dayIndex * 86_400 - f.offset
            let todayCand = Double(dayStartUnix - DailySchedule.appleEpochOffset + Int64(h * 3600 + m * 60))
            return Date(timeIntervalSinceReferenceDate: todayCand > f.nowRefSec ? todayCand : todayCand + 86_400)
        }
        return deadlineForClockTimeReference(hour: h, minute: m, now: now, calendar: calendar)
    }
    static func clampedCustomDuration(hours: Int, minutes: Int) -> TimeInterval { TimeInterval(max(1, min(1440, max(0, hours) * 60 + max(0, minutes))) * 60) }
    static func parseDurationMinutesReference(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if let mins = Int(s), mins >= 1 { return min(1440, mins) }
        var total = 0, num = 0, hasDigit = false, usedUnit = false
        for ch in s {
            if let d = ch.wholeNumberValue { num = min(100_000, num * 10 + d); hasDigit = true }
            else if ch == "h" && hasDigit { total = min(100_000, total + num * 60); num = 0; hasDigit = false; usedUnit = true }
            else if ch == "m" && hasDigit { total = min(100_000, total + num); num = 0; hasDigit = false; usedUnit = true }
            else { return nil }
        }
        guard usedUnit && !hasDigit && total >= 1 else { return nil }
        return min(1440, total)
    }
    static func parseDurationMinutes(_ raw: String) -> Int? {
        if let outer = raw.utf8.withContiguousStorageIfAvailable({ buf -> Int?? in
            var lo = 0, hi = buf.count
            while lo < hi {
                let b = buf[lo]
                if b >= 0x80 { return nil }
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) { lo &+= 1 } else { break }
            }
            while hi > lo {
                let b = buf[hi &- 1]
                if b >= 0x80 { return nil }
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) { hi &-= 1 } else { break }
            }
            guard lo < hi else { return .some(nil) }
            if buf[lo] == 0x2B {
                var i = lo &+ 1, val = 0
                guard i < hi else { return .some(nil) }
                while i < hi {
                    let b = buf[i]
                    if b >= 0x80 { return nil }
                    guard b >= 48 && b <= 57 else { return .some(nil) }
                    let (m, ov1) = val.multipliedReportingOverflow(by: 10)
                    let (a, ov2) = m.addingReportingOverflow(Int(b &- 48))
                    guard !ov1 && !ov2 else { return .some(nil) }
                    val = a; i &+= 1
                }
                return val >= 1 ? .some(min(1440, val)) : .some(nil)
            }
            var plainVal = 0, plainOverflow = false
            var total = 0, num = 0, hasDigit = false, usedUnit = false
            var i = lo
            while i < hi {
                let b = buf[i]
                if b >= 0x80 { return nil }
                if b >= 48 && b <= 57 {
                    let d = Int(b &- 48)
                    num = min(100_000, num * 10 + d); hasDigit = true
                    if !usedUnit && !plainOverflow {
                        let (m, ov1) = plainVal.multipliedReportingOverflow(by: 10)
                        let (a, ov2) = m.addingReportingOverflow(d)
                        if ov1 || ov2 { plainOverflow = true } else { plainVal = a }
                    }
                } else if (b == 104 || b == 72) && hasDigit {
                    total = min(100_000, total + num * 60); num = 0; hasDigit = false; usedUnit = true
                } else if (b == 109 || b == 77) && hasDigit {
                    total = min(100_000, total + num); num = 0; hasDigit = false; usedUnit = true
                } else { return .some(nil) }
                i &+= 1
            }
            if !usedUnit { return (!plainOverflow && hasDigit && plainVal >= 1) ? .some(min(1440, plainVal)) : .some(nil) }
            return (!hasDigit && total >= 1) ? .some(min(1440, total)) : .some(nil)
        }), let fast = outer { return fast }
        return parseDurationMinutesReference(raw)
    }
    static func parseDurationSecondsReference(_ raw: String, maxSeconds: Int = 86_400) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, maxSeconds >= 0 else { return nil }
        if !s.hasPrefix("-"), let secs = Int(s), secs >= 0 { return min(maxSeconds, secs) }
        var total = 0, num = 0, hasDigit = false, usedUnit = false
        for ch in s {
            if let d = ch.wholeNumberValue { num = min(100_000_000, num * 10 + d); hasDigit = true }
            else if ch == "h" && hasDigit { total = min(100_000_000, total + num * 3600); num = 0; hasDigit = false; usedUnit = true }
            else if ch == "m" && hasDigit { total = min(100_000_000, total + num * 60); num = 0; hasDigit = false; usedUnit = true }
            else if ch == "s" && hasDigit { total = min(100_000_000, total + num); num = 0; hasDigit = false; usedUnit = true }
            else { return nil }
        }
        guard usedUnit && !hasDigit && total >= 0 else { return nil }
        return min(maxSeconds, total)
    }
    static func parseDurationSeconds(_ raw: String, maxSeconds: Int = 86_400) -> Int? {
        guard maxSeconds >= 0 else { return nil }
        if let outer = raw.utf8.withContiguousStorageIfAvailable({ buf -> Int?? in
            var lo = 0, hi = buf.count
            while lo < hi {
                let b = buf[lo]
                if b >= 0x80 { return nil }
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) { lo &+= 1 } else { break }
            }
            while hi > lo {
                let b = buf[hi &- 1]
                if b >= 0x80 { return nil }
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) { hi &-= 1 } else { break }
            }
            guard lo < hi else { return .some(nil) }
            if buf[lo] == 0x2B {
                var i = lo &+ 1, val = 0
                guard i < hi else { return .some(nil) }
                while i < hi {
                    let b = buf[i]
                    if b >= 0x80 { return nil }
                    guard b >= 48 && b <= 57 else { return .some(nil) }
                    let (m, ov1) = val.multipliedReportingOverflow(by: 10)
                    let (a, ov2) = m.addingReportingOverflow(Int(b &- 48))
                    guard !ov1 && !ov2 else { return .some(nil) }
                    val = a; i &+= 1
                }
                return .some(min(maxSeconds, val))
            }
            var plainVal = 0, plainOverflow = false
            var total = 0, num = 0, hasDigit = false, usedUnit = false
            var i = lo
            while i < hi {
                let b = buf[i]
                if b >= 0x80 { return nil }
                if b >= 48 && b <= 57 {
                    let d = Int(b &- 48)
                    num = min(100_000_000, num * 10 + d); hasDigit = true
                    if !usedUnit && !plainOverflow {
                        let (m, ov1) = plainVal.multipliedReportingOverflow(by: 10)
                        let (a, ov2) = m.addingReportingOverflow(d)
                        if ov1 || ov2 { plainOverflow = true } else { plainVal = a }
                    }
                } else if (b == 104 || b == 72) && hasDigit {
                    total = min(100_000_000, total + num * 3600); num = 0; hasDigit = false; usedUnit = true
                } else if (b == 109 || b == 77) && hasDigit {
                    total = min(100_000_000, total + num * 60); num = 0; hasDigit = false; usedUnit = true
                } else if (b == 115 || b == 83) && hasDigit {
                    total = min(100_000_000, total + num); num = 0; hasDigit = false; usedUnit = true
                } else { return .some(nil) }
                i &+= 1
            }
            if !usedUnit { return (!plainOverflow && hasDigit && plainVal >= 0) ? .some(min(maxSeconds, plainVal)) : .some(nil) }
            return (!hasDigit && total >= 0) ? .some(min(maxSeconds, total)) : .some(nil)
        }), let fast = outer { return fast }
        return parseDurationSecondsReference(raw, maxSeconds: maxSeconds)
    }
    static func isValidLeaseKey(_ raw: String) -> Bool {
        let bytes = raw.utf8
        guard !bytes.isEmpty && bytes.count <= 64 else { return false }
        for b in bytes {
            let ok = (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
                || b == 45 || b == 46 || b == 58 || b == 95
            if !ok { return false }
        }
        return true
    }
    static func isValidIncarnationToken(_ raw: String) -> Bool {
        let bytes = raw.utf8
        guard !bytes.isEmpty && bytes.count <= 64 else { return false }
        for b in bytes {
            let ok = (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
                || b == 45 || b == 95
            if !ok { return false }
        }
        return true
    }
    static func sanitizeLeaseLabelReference(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var remaining = 32
        for character in clean {
            let size = character.utf8.count
            guard size <= remaining else { break }
            result.append(character)
            remaining -= size
        }
        return result.isEmpty ? "task" : result
    }
    static func sanitizeLeaseLabel(_ raw: String) -> String {
        if let outer = raw.utf8.withContiguousStorageIfAvailable({ buf -> String? in
            var storage: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
            return withUnsafeMutableBytes(of: &storage) { p -> String? in
                var len = 0, trimmedLen = 0, sawNonSpaceAfter32 = false
                for b in buf {
                    if b >= 0x80 { return nil }
                    if b < 0x20 || b == 0x7F { continue }
                    if len == 0 && b == 0x20 { continue }
                    if len < 32 {
                        p[len] = b; len &+= 1
                        if b != 0x20 { trimmedLen = len }
                    } else if b != 0x20 {
                        sawNonSpaceAfter32 = true
                    }
                }
                let finalLen = sawNonSpaceAfter32 ? len : trimmedLen
                return finalLen == 0 ? "task" : String(decoding: p.prefix(finalLen), as: UTF8.self)
            }
        }), let fast = outer { return fast }
        return sanitizeLeaseLabelReference(raw)
    }
    @inline(__always)
    private static func writeASCIIInt(_ v: Int, into p: UnsafeMutableRawBufferPointer, at i: inout Int) {
        var n = v
        var tmp: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &tmp) { tp in
            var k = 0
            repeat { tp[k] = 48 &+ UInt8(n % 10); n /= 10; k &+= 1 } while n > 0
            while k > 0 { k &-= 1; p[i] = tp[k]; i &+= 1 }
        }
    }
    @inline(__always)
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        let t = seconds > 0 ? (Int(exactly: seconds.rounded(.up)) ?? Int.max) : 0, h = t / 3600, m = (t % 3600) / 60, s = t % 60
        guard h < 10_000_000 else { return "\(h):\(m < 10 ? "0" : "")\(m):\(s < 10 ? "0" : "")\(s)" }
        var buf: (UInt64, UInt64) = (0, 0)
        return withUnsafeMutableBytes(of: &buf) { p in
            var i = 0
            if h > 0 {
                writeASCIIInt(h, into: p, at: &i); p[i] = 58; i &+= 1
                p[i] = 48 &+ UInt8(m / 10); p[i &+ 1] = 48 &+ UInt8(m % 10); p[i &+ 2] = 58; i &+= 3
            } else {
                writeASCIIInt(m, into: p, at: &i); p[i] = 58; i &+= 1
            }
            p[i] = 48 &+ UInt8(s / 10); p[i &+ 1] = 48 &+ UInt8(s % 10); i &+= 2
            return String(decoding: p.prefix(i), as: UTF8.self)
        }
    }
    @inline(__always)
    static func formatCompactBadge(_ seconds: TimeInterval) -> String {
        let t = seconds > 0 ? (Int(exactly: seconds.rounded(.up)) ?? Int.max) : 0
        let h = t / 3600
        guard h < 10_000_000 else { let m = (t % 3600) / 60; return m > 0 ? "\(h)h\(m)m" : "\(h)h" }
        var buf: (UInt64, UInt64) = (0, 0)
        return withUnsafeMutableBytes(of: &buf) { p in
            var i = 0
            if t >= 3600 {
                writeASCIIInt(h, into: p, at: &i); p[i] = 104; i &+= 1
                let m = (t % 3600) / 60
                if m > 0 { writeASCIIInt(m, into: p, at: &i); p[i] = 109; i &+= 1 }
            } else if t >= 60 {
                writeASCIIInt(t / 60, into: p, at: &i); p[i] = 109; i &+= 1
            } else {
                writeASCIIInt(t, into: p, at: &i); p[i] = 115; i &+= 1
            }
            return String(decoding: p.prefix(i), as: UTF8.self)
        }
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
    static func reduce(_ s: inout StayLidState, event: StayLidEvent, now: TimeInterval, lingerNow: TimeInterval? = nil) -> [StayLidEffect] {
        var sink = ArrayEffectSink(); reduceInto(&s, event: event, now: now, lingerNow: lingerNow, sink: &sink); return sink.effects
    }

    @inline(__always)
    static func reduceInto<S: StayLidEffectSink>(_ s: inout StayLidState, event: StayLidEvent, now: TimeInterval, lingerNow: TimeInterval? = nil, sink: inout S) {
        let cooldownNow = lingerNow ?? now
        defer {
            if !s.shouldHoldDisplayAssertion && s.displayAssertionHeld {
                s.displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion)
            }
        }
        if s.uninstalled {
            switch event {
            case .backlightRestoreResult(true): s.backlightDimmed = false
            case .assertionResult(true): s.idleAssertionHeld = false; sink.emit(.releaseIdleAssertion)
            case .displayAssertionResult(true): s.displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion)
            default: break
            }
            return
        }
        switch event {
        case .launch(let on, let dimmed, let lid, let causes, let bat, let therm, let rule, let confirmedAC):
            s.lidClosed = lid; s.clamshellCausesSleep = causes; s.battery = bat; s.thermal = therm; s.ruleAvailable = rule; s.backlightDimmed = dimmed; s.isOn = on
            s.confirmedAC = confirmedAC && (bat?.onBattery != true)
            s.wakeHoldActive = false; s.acScopedCliLeaseCount = 0
            s.manualDimActive = false; s.clearOneShot(); s.clearLinger(); s.clearOwnerlessDisableRecovery()
            if dimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            if on {
                s.pauseReason = nil; s.shouldRestoreOnLaunch = true; s.userHeld = true; s.sessionStartedAt = now; sink.emit(.persistState)
                s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
            } else if s.shouldRestoreOnLaunch || s.pauseReason != nil {
                s.userHeld = true; if s.pauseReason != nil { s.shouldRestoreOnLaunch = true }; if dimmed { s.lidWatcherActive = true }
                s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, now: now, sink: &sink)
            } else {
                s.clearTimer(); s.powerWatcherActive = s.schedule.isValid; if dimmed { s.lidWatcherActive = true }; sink.emit(.persistState)
            }
        case .requestEnable(let consent, let dur, let deadline, let thermalConsent, let autoOffOnLidOpen, let manualDim):
            s.startEnable(consent: consent, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: dur, deadline: deadline, thermalConsent: thermalConsent, autoOffOnLidOpen: autoOffOnLidOpen, manualDim: manualDim, asUser: true, now: now, sink: &sink)
        case .requestDisable:
            guard !s.terminating else { return }
            _ = s.clearWakeHoldScope(sink: &sink)
            if s.isOn && !s.isBusy {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                s.manualDimActive = false
                s.startDisable(.user, sink: &sink)
            } else if case .enabling = s.op {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                s.pauseReason = nil
                s.manualDimActive = false; s.pendingManualDimOnEnable = false
                s.userHeld = false; s.shouldRestoreOnLaunch = false
                s.clearTimer(); s.clearOneShot()
                if let wid = s.currentScheduleWindowID { s.suppressedScheduleWindowID = wid }
                s.scheduleHeldWindowID = nil
                if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases) }
                else { s.acScopedCliLeaseCount = 0 }
                s.unownedEnableReason = .user
                sink.emit(.persistState)
            } else if case .disabling(let reason, let th) = s.op, reason != .user {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                s.manualDimActive = false
                if reason == .battery { s.batteryArmed = true }
                if reason == .thermal { s.thermalArmed = true }
                s.op = .disabling(reason: .user, thresholdAtStart: th)
            }
        case .cancelSafetyPause:
            guard !s.isBusy, !s.terminating, !s.isOn else { return }
            s.pendingRestore = nil
            if let wid = s.currentScheduleWindowID { s.suppressedScheduleWindowID = wid }
            s.cliLeaseCount = 0; sink.emit(.dropCliLeases)
            s.resetIntent(sink: &sink)
        case .claimManualHold:
            guard s.isOn, !s.isBusy, !s.terminating else { return }
            s.clearLinger(); s.clearOwnerlessDisableRecovery()
            s.userHeld = true; s.suppressedScheduleWindowID = nil
            s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen
            sink.emit(.persistState)
        case .setTimer(let dur, let deadline):
            let end = deadline ?? now + dur; guard !s.isBusy, !s.terminating, end > now else { return }
            s.clearLinger(); s.clearOwnerlessDisableRecovery()
            s.userHeld = true; s.suppressedScheduleWindowID = nil
            if s.isOn { s.deadline = end; s.timerTotalDuration = end - now; s.timerRetryAt = nil; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen; sink.emit(.persistState) }
            else { s.startEnable(consent: false, fromPause: nil, silentResume: false, attempt: 0, immediate: false, dur: deadline == nil ? dur : nil, deadline: deadline, now: now, sink: &sink) }
        case .extendTimer(let sec):
            guard !s.isBusy, !s.terminating, sec > 0, s.isOn else { return }
            s.clearLinger(); s.clearOwnerlessDisableRecovery()
            s.userHeld = true; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen
            let dl = max(now, s.deadline ?? now) + sec; s.deadline = dl; s.timerTotalDuration = max(s.timerTotalDuration, dl - now); s.timerRetryAt = nil; sink.emit(.persistState)
        case .cancelTimer: guard !s.terminating else { return }; s.clearTimer(); sink.emit(.persistState)
        case .setAutoOffOnLidOpen(let on):
            guard !s.terminating, !s.isBusy else { return }
            if on {
                guard s.isOn else { return }
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                s.userHeld = true; s.autoOffOnLidOpen = true; s.lidClosedSeenWhileArmed = (s.lidClosed == true); s.shouldRestoreOnLaunch = false
            } else {
                s.clearOneShot()
                if (s.isOn || s.isPaused) && s.userHeld { s.shouldRestoreOnLaunch = true }
            }
            sink.emit(.persistState)
        case .requestManualDim:
            guard s.isOn, !s.terminating, !s.isBusy, s.lidClosed != true, !s.backlightDimmed else { return }
            s.manualDimActive = true; s.dimFailures = 0; s.syncDisplayAssertion(sink: &sink); sink.emit(.dimBacklight)
        case .userInputWhileManualDim:
            guard s.manualDimActive else { return }
            s.manualDimActive = false
            if s.backlightDimmed { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            s.syncDisplayAssertion(sink: &sink)
        case .setUnplugReminder(let on):
            guard !s.terminating else { return }; s.unplugReminderEnabled = on; sink.emit(.persistState)
        case .setLockOnLidClose(let on):
            guard !s.terminating else { return }; s.lockOnLidClose = on; sink.emit(.persistState)
        case .setKeepDisplayAwakeWhileOpen(let on):
            guard !s.terminating else { return }; s.keepDisplayAwakeWhileOpen = on; sink.emit(.persistState)
            s.syncDisplayAssertion(sink: &sink)
        case .setSchedule(let sched, let wid):
            guard !s.terminating else { return }
            let changed = sched != s.schedule; s.schedule = sched
            if changed { s.suppressedScheduleWindowID = nil }
            sink.emit(.persistState)
            s.evaluateSchedule(windowID: wid, now: now, sink: &sink)
        case .scheduleTick(let wid):
            s.evaluateSchedule(windowID: wid, now: now, sink: &sink)
        case .cliLeaseChanged(let rawCount, let rule, let cleanFinalRelease, let lingerSeconds, let rawAcScopedCount):
            s.ruleAvailable = rule
            let nextCount = max(0, min(StayLidState.maxCliLeases, rawCount))
            let reqAcScoped = max(0, min(nextCount, rawAcScopedCount))
            guard !s.terminating else { return }
            let prevCount = s.cliLeaseCount
            let prevAcScoped = s.acScopedCliLeaseCount
            let acScopedAllowed = s.confirmedAC && !s.isPaused && s.thermal != .critical && !(s.batteryThreshold > 0 && s.battery == nil)
            if reqAcScoped > 0 && !acScopedAllowed {
                let keptCount = nextCount - reqAcScoped
                s.cliLeaseCount = keptCount
                s.acScopedCliLeaseCount = 0
                sink.emit(.dropAcScopedWakeLeases)
                if keptCount > 0 {
                    s.clearLinger(); s.clearOwnerlessDisableRecovery()
                    if !s.isOn && !s.isBusy {
                        s.runTimerTick(now: now, sink: &sink)
                        if let blocker = s.blockingSafetyReason(fromPause: nil, immediateBattery: false) { s.holdPause(blocker, notify: s.pauseReason != blocker && (s.userHeld || s.scheduleHeldWindowID != nil), sink: &sink) }
                        else if s.ruleAvailable { s.startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, now: now, sink: &sink) }
                        else {
                            s.cliLeaseCount = 0; sink.emit(.dropCliLeases)
                            if !s.wantsAwake && !s.shouldRestoreOnLaunch {
                                s.resetIntent(.missingRule, sink: &sink)
                            } else {
                                sink.emit(.notify(.missingRule))
                            }
                        }
                    }
                } else if prevCount > 0 {
                    s.clearLinger()
                    s.releaseLastOwner(reason: .wakeHold, sink: &sink)
                }
                return
            }
            s.cliLeaseCount = nextCount
            s.acScopedCliLeaseCount = reqAcScoped
            if nextCount > 0 {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                if !s.isOn && !s.isBusy {
                    s.runTimerTick(now: now, sink: &sink)
                    if let blocker = s.blockingSafetyReason(fromPause: nil, immediateBattery: false) {
                        s.holdPause(blocker, notify: s.pauseReason != blocker && (s.userHeld || s.scheduleHeldWindowID != nil), sink: &sink)
                    } else if s.ruleAvailable {
                        if reqAcScoped > 0 { s.powerWatcherActive = true }
                        s.startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, now: now, sink: &sink)
                    } else {
                        s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases)
                        if !s.wantsAwake && !s.shouldRestoreOnLaunch {
                            s.resetIntent(.missingRule, sink: &sink)
                        } else {
                            sink.emit(.notify(.missingRule))
                        }
                    }
                } else if reqAcScoped > 0 {
                    s.powerWatcherActive = true
                }
            } else if prevCount > 0 {
                let wasOnlyAcScoped = prevAcScoped > 0 && prevAcScoped == prevCount
                let clampedLinger = lingerSeconds.isFinite ? min(StayLidState.maxCliLingerSeconds, lingerSeconds) : 0
                let canCreateLinger = cleanFinalRelease && clampedLinger > 0
                    && s.isOn && !s.isBusy && !s.terminating && !s.isPaused
                    && !s.userHeld && s.scheduleHeldWindowID == nil && !s.wakeHoldActive
                    && (!wasOnlyAcScoped || s.confirmedAC)
                    && !s.needsLowBatteryConsent() && !s.needsThermalConsent()
                    && !(s.batteryThreshold > 0 && s.battery == nil)
                if canCreateLinger {
                    s.cliLingerDeadline = cooldownNow + clampedLinger
                    s.lidClosedSeenDuringLinger = (s.lidClosed == true)
                    s.cliLingerAcScoped = wasOnlyAcScoped
                    s.unownedEnableReason = nil
                    s.clearOwnerlessDisableRecovery()
                } else {
                    s.clearLinger()
                    s.releaseLastOwner(reason: wasOnlyAcScoped ? .wakeHold : .cli, sink: &sink)
                }
            }
        case .cliLingerTick:
            s.runCliLingerTick(now: cooldownNow, sink: &sink)
        case .cancelCliLinger:
            guard !s.isBusy, !s.terminating, s.isOn,
                  (s.isCliLingering || s.isRecoveringOwnerlessDisable),
                  s.cliLeaseCount == 0, !s.userHeld, s.scheduleHeldWindowID == nil, !s.wakeHoldActive else { return }
            s.clearLinger()
            s.startDisable(.cli, sink: &sink)
        case .disableRetryFired(let rule):
            s.ruleAvailable = rule
            guard !s.terminating, !s.isBusy, s.isOn,
                  let reason = s.ownerlessDisableFailedReason,
                  let due = s.disableRetryAt, now >= due else { return }
            s.disableRetryAt = nil
            if s.wantsAwake { s.clearOwnerlessDisableRecovery(); return }
            s.startDisable(reason, sink: &sink)
        case .disableSkippedDueToAdmission(let activeCliCount, let rule, let acScopedCount):
            if let rule = rule { s.ruleAvailable = rule }
            guard case .disabling(let reason, _) = s.op else { return }
            s.op = nil
            if reason == .battery { s.batteryArmed = true }
            if reason == .thermal { s.thermalArmed = true }
            guard !s.terminating else { return }
            if reason == .user { s.startDisable(.user, sink: &sink); return }
            if let count = activeCliCount {
                let clampedCount = min(StayLidState.maxCliLeases, max(0, count))
                s.cliLeaseCount = clampedCount
                if let scoped = acScopedCount {
                    s.acScopedCliLeaseCount = min(clampedCount, max(0, scoped))
                } else {
                    s.acScopedCliLeaseCount = min(s.acScopedCliLeaseCount, clampedCount)
                }
                if clampedCount > 0 { s.clearLinger(); s.clearOwnerlessDisableRecovery() }
            }
            if s.hasAcScopedWakeOwnership && (!s.confirmedAC || s.thermal == .critical || (s.batteryThreshold > 0 && s.battery == nil)) {
                _ = s.clearWakeHoldScope(sink: &sink)
            }
            if s.wantsAwake {
                s.clearOwnerlessDisableRecovery()
                s.checkSafety(immediateBattery: false, now: now, sink: &sink)
                s.runTimerTick(now: now, sink: &sink)
                s.syncDisplayAssertion(sink: &sink)
            } else {
                s.startDisable(reason, sink: &sink)
            }
        case .wakeHoldStarted(let rule, let watchdogArmed):
            s.ruleAvailable = rule
            guard !s.terminating, !s.uninstalled, !s.isPaused, !s.isBusy, !s.wakeHoldActive,
                  s.confirmedAC, watchdogArmed, s.ruleAvailable,
                  s.thermal == .nominal || s.thermal == .fair,
                  s.batteryThreshold == 0 || s.battery != nil,
                  !s.needsLowBatteryConsent() else { return }
            s.clearLinger(); s.clearOwnerlessDisableRecovery()
            s.wakeHoldActive = true
            s.powerWatcherActive = true
            if !s.isOn {
                s.startEnable(consent: false, fromPause: nil, silentResume: true, attempt: 0, immediate: false, wakeScoped: true, now: now, sink: &sink)
            }
        case .wakeHoldEnded, .wakeHoldRevoked:
            guard !s.terminating else { return }
            s.revokeWakeHoldAndReleaseIfLast(reason: .wakeHold, sink: &sink)
        case .powerConfirmationChanged(let confirmed):
            guard !s.terminating else { return }
            s.confirmedAC = s.resolveConfirmedAC(explicit: confirmed, battery: s.battery)
            if !s.confirmedAC {
                s.revokeWakeHoldAndReleaseIfLast(reason: .wakeHold, sink: &sink)
            }
        case .hardwareSampled(let bat, let therm, let confirmedAC, let lid, let causes, let rule):
            guard !s.terminating else { return }
            s.battery = bat
            s.thermal = therm
            s.lidClosed = lid
            s.clamshellCausesSleep = causes
            s.ruleAvailable = rule
            s.confirmedAC = s.resolveConfirmedAC(explicit: confirmedAC, battery: bat)
            if lid == true && s.manualDimActive { s.manualDimActive = false }
            if !s.canDimNow { s.pendingDimAt = nil }
            s.checkSafety(immediateBattery: false, now: now, sink: &sink)
            s.enforceAcScopedSafety(sink: &sink)
            if s.schedule.isValid { s.evaluateSchedule(windowID: s.currentScheduleWindowID, now: now, sink: &sink) }
            s.syncDisplayAssertion(sink: &sink)
        case .setBatteryThreshold(let pct):
            guard !s.terminating else { return }
            s.batteryThreshold = clampBatteryThreshold(pct); s.batteryArmed = true; sink.emit(.persistState)
            s.checkSafety(immediateBattery: true, now: now, sink: &sink)
            s.enforceAcScopedSafety(sink: &sink)
        case .setThermalGuard(let on): guard !s.terminating else { return }; s.thermalGuardEnabled = on; s.thermalArmed = true; sink.emit(.persistState); s.checkSafety(immediateBattery: false, now: now, sink: &sink)
        case .thermalChanged(let lvl, let rule):
            s.thermal = lvl; s.ruleAvailable = rule
            s.checkSafety(immediateBattery: false, now: now, sink: &sink)
            s.enforceAcScopedSafety(sink: &sink)
        case .lidChanged(let closed, let causes, let openToClosed):
            let wasClosed = s.lidClosed == true
            s.lidClosed = closed; s.clamshellCausesSleep = causes; s.pendingDimAt = nil
            s.observeOneShotLid(closed, sink: &sink)
            s.observeLingerLid(closed, sink: &sink)
            if closed {
                if s.manualDimActive { s.manualDimActive = false } // hand off to clamshell dimming
                if s.isOn && !s.terminating {
                    if openToClosed && s.lockOnLidClose { sink.emit(.lockScreen) }
                    s.dimFailures = 0; if s.canDimNow { s.pendingDimAt = now + StayLidState.lidDebounceSeconds }
                }
            } else {
                if wasClosed { s.manualDimActive = false }
                if s.backlightDimmed && !s.manualDimActive { sink.emit(.restoreBacklight(wakeDisplay: true)) }
                if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
            }
            s.syncDisplayAssertion(sink: &sink)
        case .lidDebounceFired: guard let due = s.pendingDimAt, now >= due else { return }; s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }
        case .lidTick(let lid, let causes):
            s.lidClosed = lid; s.clamshellCausesSleep = causes
            if !s.canDimNow { s.pendingDimAt = nil }
            if lid == true && s.manualDimActive { s.manualDimActive = false }
            s.observeOneShotLid(lid, sink: &sink)
            s.observeLingerLid(lid, sink: &sink)
            s.syncDisplayAssertion(sink: &sink)
            if let due = s.pendingDimAt, now >= due { s.pendingDimAt = nil; if s.canDimNow { sink.emit(.dimBacklight) }; return }
            if s.backlightDimmed && lid != true && !s.manualDimActive { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            else if s.canDimNow && s.pendingDimAt == nil && s.dimFailures < StayLidState.maxDimFailures { sink.emit(.dimBacklight) }
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .backlightDimResult(let ok):
            if ok {
                s.backlightDimmed = true; s.dimFailures = 0; s.pendingDimAt = nil
                if s.terminating { s.manualDimActive = false; sink.emit(.restoreBacklight(wakeDisplay: s.lidClosed != true)) }
                else {
                    s.lidWatcherActive = true
                    if s.lidClosed != true && !s.manualDimActive { sink.emit(.restoreBacklight(wakeDisplay: true)) }
                }
            } else {
                if s.isOn && !s.terminating { s.dimFailures = min(StayLidState.maxDimFailures, s.dimFailures + 1) }
                if s.manualDimActive { s.manualDimActive = false }
            }
            s.syncDisplayAssertion(sink: &sink)
        case .backlightRestoreResult(let ok):
            if ok { s.backlightDimmed = false; s.manualDimActive = false; if s.lidClosed != true { sink.emit(.reassertBacklightSoon) }; if !s.isOn { s.lidWatcherActive = false } }
            else if s.backlightDimmed && !s.terminating { s.lidWatcherActive = true }
            s.syncDisplayAssertion(sink: &sink)
        case .assertionResult(let held):
            if held && (!s.isOn || s.terminating) { s.idleAssertionHeld = false; sink.emit(.releaseIdleAssertion) } else { s.idleAssertionHeld = held }
        case .displayAssertionResult(let held):
            if held && !s.shouldHoldDisplayAssertion { s.displayAssertionHeld = false; sink.emit(.releaseDisplayAssertion) } else { s.displayAssertionHeld = held }
        case .batteryChanged(let r, let rule, let explicitConfirmedAC):
            let wasOnAC = (s.battery?.onBattery == false)
            let nowOnBattery = (r?.onBattery == true)
            let unplugEdge = s.unplugReminderEnabled && s.isOn && !s.isBusy && !s.terminating && !s.isAcOnly && wasOnAC && nowOnBattery
            s.battery = r; s.ruleAvailable = rule
            s.confirmedAC = s.resolveConfirmedAC(explicit: explicitConfirmedAC, battery: r)
            s.checkSafety(immediateBattery: false, now: now, sink: &sink)
            if s.hasAcScopedWakeOwnership && (!s.confirmedAC || (s.batteryThreshold > 0 && s.battery == nil)) {
                s.revokeWakeHoldAndReleaseIfLast(reason: .wakeHold, sink: &sink)
            }
            if s.schedule.isValid { s.evaluateSchedule(windowID: s.currentScheduleWindowID, now: now, sink: &sink) }
            if unplugEdge, !s.isBusy, s.isOn, let pct = r?.percent { sink.emit(.notify(.unplugReminder(percent: pct))) }
        case .systemSync(let actual, let rule):
            s.ruleAvailable = rule; guard !s.isBusy, !s.terminating, let actual = actual else { return }
            if actual == s.isOn {
                if s.isOn {
                    if !s.idleAssertionHeld && !s.isRecoveringOwnerlessDisable { sink.emit(.acquireIdleAssertion) }
                    s.checkSafety(immediateBattery: false, now: now, sink: &sink)
                    s.runCliLingerTick(now: cooldownNow, sink: &sink)
                    s.syncDisplayAssertion(sink: &sink)
                } else if s.pauseReason != nil { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
                return
            }
            s.pendingRestore = nil; s.isOn = actual; s.pauseReason = nil; s.clearLinger(); s.clearOwnerlessDisableRecovery()
            if actual {
                s.userHeld = true; s.shouldRestoreOnLaunch = !s.autoOffOnLidOpen; s.sessionStartedAt = now; sink.emit(.persistState)
                s.startProtection(consent: false, now: now, sink: &sink); s.runTimerTick(now: now, sink: &sink)
            } else {
                if let wid = s.currentScheduleWindowID, s.schedule.isValid { s.suppressedScheduleWindowID = wid }
                s.recordSessionEnd(.external, now: now); s.sessionStartedAt = nil; s.shouldRestoreOnLaunch = false
                s.userHeld = false; s.scheduleHeldWindowID = nil; s.wakeHoldActive = false; s.clearOneShot(); s.clearTimer()
                s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases)
                s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink); sink.emit(.persistState); sink.emit(.notify(.externallyDisabled))
            }
        case .timerTick: s.runTimerTick(now: now, sink: &sink)
        case .restoreRetryFired(let rule):
            s.ruleAvailable = rule; guard let pr = s.pendingRestore, now >= pr.at else { return }
            s.pendingRestore = nil; s.attemptRestore(attempt: pr.attempt, fromPause: pr.fromPause, silentResume: pr.silentResume, immediate: pr.immediate, now: now, sink: &sink)
        case .enableCompleted(let ok, let rollbackConfirmed):
            guard case .enabling(let consent, let fromPause, let silentResume, let attempt, let immediate, let thermalConsent, let wakeScoped) = s.op else { return }
            s.op = nil
            let dur = s.pendingTimerDurationOnEnable, deadline = s.pendingTimerDeadlineOnEnable
            let wantOneShot = s.pendingAutoOffOnEnable, wantDim = s.pendingManualDimOnEnable
            let unownedReason = s.unownedEnableReason; s.unownedEnableReason = nil
            s.pendingTimerDurationOnEnable = nil; s.pendingTimerDeadlineOnEnable = nil
            s.pendingAutoOffOnEnable = false; s.pendingManualDimOnEnable = false
            if !(ok && wantOneShot) && !s.autoOffOnLidOpen { s.lidClosedSeenWhileArmed = false }
            guard !s.terminating else { return }
            if ok {
                s.isOn = true; s.pauseReason = nil; s.sessionStartedAt = now
                if wantOneShot { s.autoOffOnLidOpen = true }
                s.shouldRestoreOnLaunch = s.userHeld && !s.autoOffOnLidOpen
                if let dl = deadline { s.deadline = dl; s.timerTotalDuration = max(0, dl - now); s.timerRetryAt = nil }
                else if let dur = dur { s.deadline = now + dur; s.timerTotalDuration = dur; s.timerRetryAt = nil }
                else if !s.userHeld || (attempt == 0 && !silentResume && s.timerExpired(at: now)) { s.clearTimer() }
                sink.emit(.persistState)
                if !s.wantsAwake && (unownedReason == .user || unownedReason == .lidOpened || unownedReason == .wakeHold || unownedReason == .thermal) {
                    if !s.idleAssertionHeld { sink.emit(.acquireIdleAssertion) }
                    s.lidWatcherActive = true; s.powerWatcherActive = true; s.batteryArmed = true; s.thermalArmed = true
                    s.startDisable(unownedReason!, sink: &sink)
                } else {
                    if let fp = fromPause, !silentResume { sink.emit(.notify(.autoResumed(fromPause: fp, acOnly: s.isAcOnly))) }
                    let willManualDim = wantDim && s.lidClosed != true && !s.backlightDimmed
                    s.startProtection(consent: consent, thermalConsent: thermalConsent, skipDisplayAssertion: willManualDim, now: now, sink: &sink)
                    s.enforceAcScopedSafety(sink: &sink)
                    s.runTimerTick(now: now, sink: &sink)
                    if wantDim && s.isOn && !s.isBusy && s.lidClosed != true && !s.backlightDimmed { s.manualDimActive = true; s.dimFailures = 0; sink.emit(.dimBacklight) }
                    else if willManualDim && !s.isBusy { s.syncDisplayAssertion(sink: &sink) }
                    if !s.wantsAwake && !s.isBusy && s.isOn { s.startDisable(unownedReason ?? (wakeScoped ? .wakeHold : .cli), sink: &sink) }
                }
            } else if !rollbackConfirmed {
                // Enable may have left SleepDisabled=1 and rollback was not confirmed.
                // Enter ownerless disable recovery with watchdog retained; never adopt as userHeld.
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                _ = s.clearWakeHoldScope(sink: &sink)
                if let wid = s.scheduleHeldWindowID {
                    s.suppressedScheduleWindowID = wid
                    s.scheduleHeldWindowID = nil
                }
                s.pendingRestore = nil
                s.pauseReason = nil
                s.userHeld = false; s.shouldRestoreOnLaunch = false
                s.clearTimer(); s.clearOneShot()
                if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases) }
                else { s.acScopedCliLeaseCount = 0 }
                s.isOn = true
                s.lidWatcherActive = true
                s.powerWatcherActive = true
                s.batteryArmed = true
                s.thermalArmed = true
                s.ownerlessDisableFailedReason = wakeScoped ? .wakeHold : (unownedReason ?? .user)
                s.disableRetryAttempt = 1
                s.disableRetryAt = now + StayLidState.ownerlessDisableBackoff[0]
                sink.emit(.alert(.disableFailed))
                sink.emit(.persistState)
            } else if attempt > 0 && attempt < StayLidState.maxRestoreAttempts {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                _ = s.clearWakeHoldScope(sink: &sink)
                if s.wantsAwake || s.shouldRestoreOnLaunch {
                    s.pendingRestore = PendingRestore(at: now + StayLidState.restoreRetrySeconds, attempt: attempt + 1, fromPause: fromPause, silentResume: silentResume, immediate: immediate)
                } else {
                    s.resetIntent(sink: &sink)
                }
            } else if attempt >= StayLidState.maxRestoreAttempts { s.resetIntent(.autoResumeFailed(fromPause: fromPause), sink: &sink) }
            else {
                s.clearLinger(); s.clearOwnerlessDisableRecovery()
                _ = s.clearWakeHoldScope(sink: &sink)
                if let wid = s.scheduleHeldWindowID {
                    s.suppressedScheduleWindowID = wid
                    s.scheduleHeldWindowID = nil
                }
                if !s.isOn {
                    if s.isPaused {
                        if !s.shouldRestoreOnLaunch && !s.autoOffOnLidOpen { s.userHeld = false; s.clearTimer() }
                        if !s.wantsAwake && !s.shouldRestoreOnLaunch { s.resetIntent(sink: &sink) }
                    } else {
                        s.userHeld = false; s.scheduleHeldWindowID = nil; if !s.shouldRestoreOnLaunch { s.clearTimer() }; s.clearOneShot()
                        if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases) }
                        else { s.acScopedCliLeaseCount = 0 }
                    }
                }
                sink.emit(.alert(.enableFailed))
            }
        case .disableCompleted(let ok, let confirmed):
            guard case .disabling(let reason, let thresholdAtStart) = s.op else { return }
            s.op = nil; guard !s.terminating else { return }
            if ok || confirmed {
                s.isOn = false; s.manualDimActive = false; s.clearLinger(); s.clearOwnerlessDisableRecovery()
                let willSleep = reason != .user && reason != .lidOpened && s.lidClosed == true && s.clamshellCausesSleep
                switch reason {
                case .battery, .thermal:
                    let pause: PauseReason = reason == .battery ? .battery : .thermal
                    if s.timerExpired(at: now) { s.userHeld = false; s.shouldRestoreOnLaunch = false; s.clearTimer(); s.clearOneShot() }
                    if !s.wantsAwake && !s.shouldRestoreOnLaunch {
                        s.recordSessionEnd(reason == .battery ? .batteryOff : .thermalOff, now: now); s.sessionStartedAt = nil
                        s.resetIntent(reason == .battery ? .lowBatteryOff : .thermalOff, sink: &sink)
                        s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                    } else {
                        let lowered = reason == .battery && s.batteryThreshold < thresholdAtStart; s.timerRetryAt = nil
                        s.recordSessionEnd(reason == .battery ? .batteryPaused : .thermalPaused, now: now); s.sessionStartedAt = nil
                        if let blocker = s.blockingSafetyReason(fromPause: pause, immediateBattery: lowered) {
                            s.holdPause(blocker, notify: true, sink: &sink); s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: true, sink: &sink); if willSleep { sink.emit(.sleepNow) }
                        } else {
                            s.holdPause(pause, notify: false, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: true, sink: &sink)
                            s.attemptRestore(attempt: 1, fromPause: pause, silentResume: true, immediate: lowered, now: now, sink: &sink)
                        }
                    }
                case .user:
                    if let wid = s.currentScheduleWindowID { s.suppressedScheduleWindowID = wid }
                    s.recordSessionEnd(.user, now: now); s.sessionStartedAt = nil
                    s.wakeHoldActive = false
                    s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases)
                    s.resetIntent(nil, sink: &sink); s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: false, sink: &sink)
                case .timer, .lidOpened, .schedule, .cli, .wakeHold:
                    let ended: SessionEndReason
                    switch reason {
                    case .timer:
                        ended = .timer; s.userHeld = false; s.clearTimer(); s.clearOneShot()
                    case .lidOpened: ended = .lidOpened
                    case .schedule: ended = .scheduleEnded
                    case .wakeHold: ended = .wakeHoldEnded
                    default: ended = .cliFinished
                    }
                    s.recordSessionEnd(ended, now: now); s.sessionStartedAt = nil
                    if s.wantsAwake {
                        s.shouldRestoreOnLaunch = s.userHeld && !s.autoOffOnLidOpen
                        s.stopProtection(restoreWhileClosed: false, keepPowerWatcher: true, sink: &sink)
                        sink.emit(.persistState)
                        s.attemptRestore(attempt: 1, fromPause: nil, silentResume: true, immediate: false, now: now, sink: &sink)
                    } else {
                        s.resetIntent(reason == .timer ? .timerEnded : nil, sink: &sink)
                        s.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false, sink: &sink)
                        if willSleep { sink.emit(.sleepNow) }
                    }
                }
            } else {
                switch reason {
                case .battery: s.batteryArmed = true
                case .thermal: s.thermalArmed = true
                case .timer:
                    if s.timerExpired(at: now) && s.userHeld {
                        if s.timerRetryAt == nil { sink.emit(.notify(.timerOffFailed)) }
                        s.timerRetryAt = now + StayLidState.timerRetrySeconds
                    } else { s.timerRetryAt = nil }
                case .user, .lidOpened, .schedule, .cli, .wakeHold: break
                }
                if s.wantsAwake {
                    s.clearOwnerlessDisableRecovery()
                    if reason == .user { sink.emit(.alert(.disableFailed)) }
                    s.runCliLingerTick(now: cooldownNow, sink: &sink)
                } else {
                    let prevAttempt = s.disableRetryAttempt
                    s.ownerlessDisableFailedReason = reason
                    s.shouldRestoreOnLaunch = false
                    if prevAttempt < StayLidState.maxOwnerlessDisableRetries {
                        let nextAttempt = prevAttempt + 1
                        s.disableRetryAttempt = nextAttempt
                        let backoff = StayLidState.ownerlessDisableBackoff[min(nextAttempt - 1, StayLidState.ownerlessDisableBackoff.count - 1)]
                        s.disableRetryAt = now + backoff
                    } else {
                        s.disableRetryAt = nil
                    }
                    if prevAttempt == 0 {
                        sink.emit(.alert(.disableFailed))
                    }
                    sink.emit(.persistState)
                }
                s.syncDisplayAssertion(sink: &sink)
            }
        case .wake(let on, let bat, let therm, let lid, let rule, let scheduleWindowID, let explicitConfirmedAC):
            let wasOnAC = (s.battery?.onBattery == false)
            let nowOnBattery = (bat?.onBattery == true)
            let unplugEdge = s.unplugReminderEnabled && s.isOn && !s.isBusy && !s.terminating && !s.isAcOnly && wasOnAC && nowOnBattery
            let adoptPausedOneShot = (on == true && s.isPaused && s.autoOffOnLidOpen && !s.isBusy && !s.terminating)
            let wakeWindowID = scheduleWindowID ?? s.currentScheduleWindowID
            s.lidClosed = lid; s.battery = bat; s.thermal = therm; s.ruleAvailable = rule; s.manualDimActive = false
            s.confirmedAC = s.resolveConfirmedAC(explicit: explicitConfirmedAC, battery: bat)
            if s.isOn && !s.isBusy && !s.terminating {
                s.checkSafety(immediateBattery: false, now: now, sink: &sink)
            }
            s.enforceAcScopedSafety(sink: &sink)
            if !s.canDimNow { s.pendingDimAt = nil }
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            if !adoptPausedOneShot { s.observeOneShotLid(lid, sink: &sink) }
            if on != false { s.observeLingerLid(lid, sink: &sink) }
            if s.schedule.isValid && s.isPaused && !s.isBusy && !s.terminating && s.scheduleHeldWindowID != nil {
                let acBlocked = s.schedule.acOnly && (s.battery?.onBattery != false)
                let windowSuppressed = (wakeWindowID != nil && wakeWindowID == s.suppressedScheduleWindowID)
                if wakeWindowID == nil || acBlocked || windowSuppressed { s.evaluateSchedule(windowID: wakeWindowID, now: now, sink: &sink) }
            }
            let synced = on != nil && !s.isBusy && !s.terminating
            reduceInto(&s, event: .systemSync(sleepDisabled: on, ruleAvailable: rule), now: now, lingerNow: lingerNow, sink: &sink)
            if adoptPausedOneShot { s.observeOneShotLid(lid, sink: &sink) }
            if !synced { s.checkSafety(immediateBattery: false, now: now, sink: &sink) }
            if !synced { s.runCliLingerTick(now: cooldownNow, sink: &sink) }
            if s.schedule.isValid { s.evaluateSchedule(windowID: wakeWindowID, now: now, sink: &sink) }
            if !synced { s.syncDisplayAssertion(sink: &sink) }
            if unplugEdge, !s.isBusy, s.isOn, let pct = bat?.percent { sink.emit(.notify(.unplugReminder(percent: pct))) }
        case .displayWake(let lid):
            s.lidClosed = lid; s.manualDimActive = false
            if !s.canDimNow { s.pendingDimAt = nil }
            if s.backlightDimmed && lid != true { sink.emit(.restoreBacklight(wakeDisplay: true)) }
            s.observeOneShotLid(lid, sink: &sink)
            s.observeLingerLid(lid, sink: &sink)
            s.syncDisplayAssertion(sink: &sink)
            if !s.isOn && !s.backlightDimmed { s.lidWatcherActive = false }
        case .powerOffRequested(let before): s.doExit(interactive: false, beforeCleanup: before, now: now, sink: &sink); s.powerOffToken += 1; sink.emit(.schedulePowerOffGrace(token: s.powerOffToken))
        case .powerOffGraceElapsed(let tok, let on, let rule, let scheduleWindowID):
            s.ruleAvailable = rule; guard tok == s.powerOffToken, s.terminating, !s.userQuit else { return }
            s.terminating = false; s.op = nil; if s.backlightDimmed { s.lidWatcherActive = true }; if s.schedule.isValid { s.powerWatcherActive = true }
            if on == true { reduceInto(&s, event: .systemSync(sleepDisabled: true, ruleAvailable: rule), now: now, lingerNow: lingerNow, sink: &sink) }
            else if s.shouldRestoreOnLaunch || s.pauseReason != nil { if s.shouldRestoreOnLaunch { s.userHeld = true }; s.attemptRestore(attempt: 1, fromPause: s.pauseReason, silentResume: false, immediate: false, notifyIfHeld: s.pauseReason == nil, now: now, sink: &sink) }
            else { s.userHeld = false; s.clearTimer(); s.clearOneShot(); sink.emit(.persistState) }
            if s.schedule.isValid { s.evaluateSchedule(windowID: scheduleWindowID, now: now, sink: &sink) }
        case .exitCleanup(let interactive, let before): s.doExit(interactive: interactive, beforeCleanup: before, now: now, sink: &sink)
        case .uninstallCommit(let confirmed, let removed):
            guard confirmed && removed else { sink.emit(.alert(.uninstallFailedSleep)); return }
            s.uninstalled = true; s.terminating = true; s.op = nil; s.pendingRestore = nil; s.isOn = false; s.sessionStartedAt = nil; s.lastSession = nil
            s.unownedEnableReason = nil; s.pendingAutoOffOnEnable = false; s.pendingManualDimOnEnable = false
            s.wakeHoldActive = false; s.confirmedAC = false
            s.clearLinger(); s.clearOwnerlessDisableRecovery()
            if s.cliLeaseCount > 0 { s.cliLeaseCount = 0; s.acScopedCliLeaseCount = 0; sink.emit(.dropCliLeases) }
            else { s.acScopedCliLeaseCount = 0 }
            s.schedule.enabled = false; s.keepDisplayAwakeWhileOpen = false; s.resetIntent(sink: &sink); s.stopProtection(restoreWhileClosed: true, keepPowerWatcher: false, sink: &sink); s.lidWatcherActive = false
        }
    }
}
