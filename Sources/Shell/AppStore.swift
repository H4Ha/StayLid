// MARK: - AppStore

final class AppStore: NSObject, ObservableObject {
    @Published var state = StayLidState(); @Published var language = AppLanguage.current; @Published var appearance = AppAppearance.current
    @Published var loginItemStatus = 0; @Published var loginItemBusy = false
    @Published private(set) var notificationAuthState: NotificationAuthState = .unknown
    @Published private(set) var hotkeyRegistered = false; @Published var shortcut: ShortcutSpec? = nil
    @Published private(set) var cliLeaseLabels: [String] = []
    @Published private(set) var cliInstallState: CLIInstallState = .notInstalled
    @Published private(set) var cliStateLoaded = false
    @Published private(set) var cliBusy = false
    @Published private(set) var wakeHelperStatus: WakeHelperVerifyResult = .unavailableInBuild
    @Published private(set) var wakeHelperStatusChecked = false
    @Published private(set) var wakeUIHasRule = false
    @Published private(set) var wakeUIHasBundledHelper = false
    @Published private(set) var ruleState: Privileged.RuleState = .absent
    @Published private(set) var privilegedOpInProgress = false
    @Published private(set) var onboardingChecklistInProgress = false
    @Published private(set) var dismissedUpgradeDigest: String? = UserDefaults.standard.string(forKey: "dismissedUpgradeDigest")
    private var wakeUIRefreshGeneration: UInt64 = 0
    private var onboardingController: OnboardingWindowController?
    private let cliQueue = DispatchQueue(label: "staylid.cli.installer")
    @Published var showBadgeInMenuBar: Bool = UserDefaults.standard.object(forKey: "showMenuBarBadge") as? Bool ?? true { didSet { defaults.set(showBadgeInMenuBar, forKey: "showMenuBarBadge"); reconcileTimersAndWatchers(); refreshStatusBar() } }
    @Published var urlAutomationEnabled: Bool = UserDefaults.standard.object(forKey: "urlAutomationEnabled") as? Bool ?? false { didSet { defaults.set(urlAutomationEnabled, forKey: "urlAutomationEnabled") } }
    @Published var cliDefaultLingerSeconds: Int = max(0, min(Int(StayLidState.maxCliLingerSeconds), UserDefaults.standard.object(forKey: "cliDefaultLingerSeconds") as? Int ?? Int(StayLidState.defaultCliLingerSeconds))) {
        didSet {
            let clamped = max(0, min(Int(StayLidState.maxCliLingerSeconds), cliDefaultLingerSeconds))
            if clamped != cliDefaultLingerSeconds { cliDefaultLingerSeconds = clamped; return }
            defaults.set(clamped, forKey: "cliDefaultLingerSeconds")
            cliServer.defaultLingerSeconds = TimeInterval(clamped)
        }
    }

    static var cliServerEnabled = false
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let clock = TickClock(), backlight = Backlight(), lidWatcher = LidWatcher(), powerWatcher = PowerSourceWatcher(), hotKey = GlobalHotKey(), defaults = UserDefaults.standard
    weak var surface: StatusPanelController?; private(set) var panelVisible = false; var now = Date()
    private let workQueue = DispatchQueue(label: "staylid.work"), loginQueue = DispatchQueue(label: "staylid.login", qos: .userInitiated), wakeAdminQueue = DispatchQueue(label: "staylid.wake.admin", qos: .userInitiated), manualEnable = ManualEnableGate(), watchdog = WatchdogController()
    private let manualDimMonitor = ManualDimMonitor(), cliServer = CLIServer()
    private let systemPowerMonitor = SystemPowerWakeMonitor(), wakeCoordinator = ScheduledWakeCoordinator(evaluationPermitted: false)
    private var hasSingleInstanceLock = false
    private var admittedWakeRecordID: String? = nil
    private var pendingWakeEnable: (record: ScheduledWakeRecord, callback: (ScheduledWakeCoordinator.WakeAdmissionResult) -> Void)? = nil
    private var pendingWakeAbortOutcome: ScheduledWakeCoordinator.WakeAdmissionResult? = nil
    private let watchdogGateLock = NSLock()
    private var watchdogDisarmGen: UInt64 = 0
    private var watchdogAllowedToDisarm = false
    private var idleAssertion: IOPMAssertionID = 0, displayAssertion: IOPMAssertionID = 0, uiTimer: Timer?, syncTimer: Timer?, deadlineTimer: DispatchSourceTimer?, scheduleTimer: DispatchSourceTimer?, debounceWork: DispatchWorkItem?, retryWork: DispatchWorkItem?, disableRetryWork: DispatchWorkItem?
    private var lastIconState: OwlIcon.State?, lastBadge: String?, lastTip: String?, uninstallInProgress = false
    private var panelVisVer = 0, sleepSyncVer = 0, sleepSyncInFlight = false, observers: [NSObjectProtocol] = []
    private var appliedCliLeaseGeneration: UInt64 = 0
    private var canUpdateLoginItem: Bool { !uninstallInProgress && !privilegedOpInProgress && !state.terminating && !state.uninstalled }
    var canRunPrivilegedOp: Bool { !privilegedOpInProgress && !onboardingChecklistInProgress && !uninstallInProgress && !manualEnable.isOpen && !state.terminating && !state.uninstalled }
    static let releasesURL = "https://github.com/H4Ha/StayLid/releases", verificationURL = "https://github.com/H4Ha/StayLid/blob/main/docs/VERIFICATION.md"
    private static let badgeAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)]

    override init() {
        super.init()
        state.shouldRestoreOnLaunch = (defaults.object(forKey: "restoreOnLaunch") as? Bool) ?? false
        state.pauseReason = state.shouldRestoreOnLaunch ? (defaults.string(forKey: "pauseReason").flatMap(PauseReason.init) ?? ((defaults.object(forKey: "pausedForLowBattery") as? Bool) == true ? .battery : nil)) : nil
        let dl = defaults.double(forKey: "autoOffDeadline"); state.deadline = (dl.isFinite && dl > 0 && dl < 1e11) ? dl : nil; state.timerTotalDuration = defaults.double(forKey: "autoOffTotalDuration")
        state.batteryThreshold = StayLidCore.clampBatteryThreshold(defaults.object(forKey: "batteryThreshold") as? Int ?? 20)
        state.allowScheduledWakeOnBattery = Self.loadAllowScheduledWakeOnBattery(from: defaults)
        state.scheduledWakeMinBattery = Self.loadScheduledWakeMinBattery(from: defaults)
        state.scheduledWakeStopOnSeriousThermal = Self.loadScheduledWakeStopOnSeriousThermal(from: defaults)
        state.thermalGuardEnabled = defaults.object(forKey: "thermalGuardEnabled") as? Bool ?? true
        state.unplugReminderEnabled = defaults.object(forKey: "unplugReminderEnabled") as? Bool ?? true
        state.lockOnLidClose = defaults.object(forKey: "lockOnLidClose") as? Bool ?? false
        state.keepDisplayAwakeWhileOpen = defaults.object(forKey: "keepDisplayAwakeWhileOpen") as? Bool ?? false
        state.schedule = DailySchedule(
            enabled: defaults.object(forKey: "scheduleEnabled") as? Bool ?? false,
            startMinute: defaults.object(forKey: "scheduleStartMinute") as? Int ?? 540,
            endMinute: defaults.object(forKey: "scheduleEndMinute") as? Int ?? 1080,
            weekdayMask: defaults.object(forKey: "scheduleWeekdayMask") as? Int ?? DailySchedule.maskWeekdays,
            acOnly: defaults.object(forKey: "scheduleAcOnly") as? Bool ?? true
        )
        if let rStr = defaults.string(forKey: "lastSessionReason"), let r = SessionEndReason(rawValue: rStr) {
            let ended = defaults.double(forKey: "lastSessionEndedAt"), dur = defaults.double(forKey: "lastSessionDuration")
            if ended.isFinite && ended > 0 && dur.isFinite && dur >= 0 {
                state.lastSession = LastSessionSummary(endedAt: ended, durationSeconds: dur, reason: r)
            }
        }
        loginItemStatus = defaults.integer(forKey: "loginItemStatusCache")
        if defaults.object(forKey: "shortcutKeyCode") != nil, defaults.object(forKey: "shortcutModifiers") != nil {
            let loaded = ShortcutSpec(keyCode: UInt32(defaults.integer(forKey: "shortcutKeyCode")), modifiers: UInt32(defaults.integer(forKey: "shortcutModifiers")))
            shortcut = loaded.isValid ? loaded : nil
        } else { shortcut = (defaults.object(forKey: "hotkeyEnabled") as? Bool) == false ? nil : .defaultShortcut }

        cleanupLegacyTmp()
        lidWatcher.onChange = { [weak self] c, openToClosed in self?.dispatch(.lidChanged(closed: c, clamshellCausesSleep: Power.clamshellCausesSleep, openToClosed: openToClosed)) }
        lidWatcher.onTick = { [weak self] in self?.dispatch(.lidTick(lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        powerWatcher.onChange = { [weak self] in
            let snap = Power.powerSnapshot()
            self?.dispatch(.batteryChanged(snap.battery, ruleAvailable: Privileged.anyRuleAvailable, confirmedAC: snap.confirmedAC))
        }
        watchdog.onUnexpectedExit = { [weak self] in
            guard let s = self, s.state.hasAcScopedWakeOwnership else { return }
            Log.write("🛡️ Watchdog exited during AC-scoped wake hold; revoking immediately")
            s.dispatch(.wakeHoldRevoked)
        }
        hotKey.onTrigger = { [weak self] in DispatchQueue.main.async { guard let s = self, s.hotkeyRegistered, Alerts.modalDepth == 0 else { return }; s.toggleFromUser() } }
        hotkeyRegistered = hotKey.register(shortcut)
        if let btn = statusItem.button { btn.target = self; btn.action = #selector(statusBarClicked(_:)); btn.sendAction(on: [.leftMouseDown, .rightMouseDown]); btn.imagePosition = .imageLeading; btn.imageHugsTitle = true }
        let launchPower = Power.powerSnapshot()
        dispatch(.launch(sleepDisabled: Power.sleepDisabled, backlightDimmed: backlight.isDimmed, lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep, battery: launchPower.battery, thermal: Power.thermalLevel, ruleAvailable: Privileged.anyRuleAvailable, confirmedAC: launchPower.confirmedAC))
        evaluateScheduleNow()
        wakeCoordinator.powerSnapshotProvider = { Power.powerSnapshot() }
        wakeCoordinator.batteryThreshold = { [weak self] in self?.state.batteryThreshold ?? 20 }
        wakeCoordinator.minWakeBattery = { [weak self] in self?.state.scheduledWakeMinBattery ?? 50 }
        wakeCoordinator.allowWakeOnBattery = { [weak self] in self?.state.allowScheduledWakeOnBattery ?? false }
        wakeCoordinator.stopOnSeriousThermal = { [weak self] in self?.state.scheduledWakeStopOnSeriousThermal ?? true }
        wakeCoordinator.armWatchdog = { [weak self] in
            guard let s = self else { return false }
            _ = s.setWatchdogDisarmGate(allowed: false, bumpGen: true)
            return s.watchdog.arm()
        }
        wakeCoordinator.isAppBusyOrPaused = { [weak self] in
            guard let s = self else { return true }
            return s.state.isPaused || s.state.terminating || s.state.uninstalled || s.state.isBusy
                || s.state.pendingRestore != nil || s.state.wakeHoldActive || s.state.acScopedCliLeaseCount > 0
        }
        wakeCoordinator.onWakeHoldAdmitted = { [weak self] rec, onComplete in
            let run = { [weak self] in
                guard let s = self else { onComplete(.declined("app_gone")); return }
                if let err = s.checkWakeAdmissionWindow(rec, cancelledReason: "cancelled_before_admission") { onComplete(err); return }
                guard !s.state.isBusy, s.state.pendingRestore == nil, !s.state.wakeHoldActive, s.state.acScopedCliLeaseCount == 0,
                      !s.state.isPaused, !s.state.terminating, !s.state.uninstalled,
                      s.cliServer.leaseOwnershipSnapshot().acScopedCount == 0 else {
                    onComplete(.declined("app_busy_or_paused")); return
                }
                let wasOn = s.state.isOn
                s.admittedWakeRecordID = rec.id
                if !wasOn { s.pendingWakeAbortOutcome = nil; s.pendingWakeEnable = (rec, onComplete) }
                s.dispatch(.wakeHoldStarted(ruleAvailable: Privileged.anyRuleAvailable, watchdogArmed: s.watchdog.isArmed))
                if !s.state.wakeHoldActive { s.admittedWakeRecordID = nil }
                if wasOn {
                    onComplete((s.state.wakeHoldActive && s.state.isOn) ? .accepted : .declined("admission_rejected"))
                } else if !s.state.isEnabling {
                    s.resolvePendingWake((s.state.wakeHoldActive && s.state.isOn) ? .accepted : .declined("admission_rejected"))
                }
            }
            if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
        }
        wakeCoordinator.onWakeHoldExpired = { [weak self] rec in
            guard let s = self, s.admittedWakeRecordID == rec.id else { return }
            s.admittedWakeRecordID = nil; s.dispatch(.wakeHoldEnded)
        }
        wakeCoordinator.onWakeHoldRevoked = { [weak self] recID, reason in
            guard let s = self else { return }
            guard s.admittedWakeRecordID == recID else {
                Log.write("🔌 Ignoring stale wake hold revocation for \(recID) (current=\(s.admittedWakeRecordID ?? "none"), reason=\(reason))")
                return
            }
            s.admittedWakeRecordID = nil
            Log.write("🔌 Revoking AC-scoped wake hold \(recID): \(reason)")
            s.dispatch(.wakeHoldRevoked)
        }
        systemPowerMonitor.onSystemHasPoweredOn = { [weak self] in
            guard let s = self, s.hasSingleInstanceLock else { return }
            _ = s.wakeCoordinator.evaluateDueWakes()
        }
        cliServer.defaultLingerSeconds = TimeInterval(cliDefaultLingerSeconds)
        if Self.cliServerEnabled {
            cliServer.onLeasesChanged = { [weak self] labels, generation, acScopedCount, releaseDisposition, lingerDeadlineMono in
                guard let s = self else { return }
                s.cliLeaseLabels = labels
                s.appliedCliLeaseGeneration = generation
                let grantLinger = (releaseDisposition == .explicitClean || releaseDisposition == .legacyCompatEOF) && lingerDeadlineMono != nil
                s.dispatch(
                    .cliLeaseChanged(count: labels.count, ruleAvailable: Privileged.anyRuleAvailable, cleanFinalRelease: grantLinger, lingerSeconds: 0, acScopedCount: acScopedCount),
                    lingerDeadlineMono: grantLinger ? lingerDeadlineMono : nil
                )
            }
            cliServer.onCommand = { [weak self] line, reply in
                guard let s = self else { reply("ERR gone"); return }
                s.handleCLICommand(line, reply: reply)
            }
            if cliServer.start() {
                hasSingleInstanceLock = true
                wakeCoordinator.setSingleInstanceLockAcquired(true)
                wakeCoordinator.store.load()
                _ = wakeCoordinator.reconcileWithOSInventory()
                if !systemPowerMonitor.start() {
                    Log.write("⚠️ SystemPowerWakeMonitor registration failed; wake evaluation degraded to wall-timer path")
                }
                wakeCoordinator.rearmWallTimer()
            } else {
                hasSingleInstanceLock = false
                wakeCoordinator.setSingleInstanceLockAcquired(false)
                Log.write("⚠️ CLIServer single-instance lock unavailable; skipping wake monitor and wake timer startup")
            }
        }
        refreshStatusBar()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshLoginStatusAsync() }
        let ws = NSWorkspace.shared.notificationCenter, nc = NotificationCenter.default
        observers = [
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let s = self else { return }
                s.scheduleTimer?.cancel(); s.scheduleTimer = nil
                s.cliServer.reapExpiredLeases()
                let snap = Power.powerSnapshot()
                let therm = s.state.hasAcScopedWakeOwnership ? Power.wakeThermalLevel : Power.thermalLevel
                s.dispatch(.wake(sleepDisabled: Power.sleepDisabledReading, battery: snap.battery, thermal: therm, lidClosed: Power.lidClosed, ruleAvailable: Privileged.anyRuleAvailable, scheduleWindowID: .some(s.state.schedule.activeWindowID(at: Date())), confirmedAC: snap.confirmedAC))
                if s.hasSingleInstanceLock {
                    _ = s.wakeCoordinator.evaluateDueWakes()
                }
            },
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.dispatch(.displayWake(lidClosed: Power.lidClosed)) },
            ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.workQueue.sync {}; self?.dispatch(.powerOffRequested(beforeCleanupSleepDisabled: Power.sleepDisabledReading)) },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.dispatch(.displayWake(lidClosed: Power.lidClosed)) },
            nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let s = self else { return }
                let therm = s.state.hasAcScopedWakeOwnership ? Power.wakeThermalLevel : Power.thermalLevel
                s.dispatch(.thermalChanged(therm, ruleAvailable: Privileged.anyRuleAvailable))
            },
            nc.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                guard let s = self else { return }
                s.reconcileTimersAndWatchers()
                if s.state.deadline != nil { s.dispatch(.timerTick) }
                if s.state.cliLingerDeadline != nil { s.dispatch(.cliLingerTick) }
                s.evaluateScheduleNow()
                if s.hasSingleInstanceLock {
                    s.wakeCoordinator.rearmWallTimer()
                    _ = s.wakeCoordinator.evaluateDueWakes()
                }
            },
            nc.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in self?.evaluateScheduleNow() },
        ]
        if Privileged.legacyRulePresent { let d = defaults.double(forKey: "upgradeDeclinedAt"); if d == 0 || Date().timeIntervalSince1970 - d > 7 * 86400 { DispatchQueue.main.async { [weak self] in self?.offerSecurityUpgrade() } } }
    }
    @discardableResult
    private func setWatchdogDisarmGate(allowed: Bool, bumpGen: Bool = false) -> UInt64 {
        watchdogGateLock.lock()
        defer { watchdogGateLock.unlock() }
        if bumpGen { watchdogDisarmGen &+= 1 }
        watchdogAllowedToDisarm = allowed
        return watchdogDisarmGen
    }
    private func checkWakeAdmissionWindow(_ rec: ScheduledWakeRecord, cancelledReason: String) -> ScheduledWakeCoordinator.WakeAdmissionResult? {
        guard wakeCoordinator.isCurrentActiveWake(rec.id) else { return .declined(cancelledReason) }
        let wallNow = wakeCoordinator.nowWallSec()
        guard wallNow <= Double(rec.targetEpochSec + ScheduledWakeStore.windowLateSec) else { return .missed("missed_window") }
        guard wallNow >= Double(rec.targetEpochSec - ScheduledWakeStore.windowEarlySec) else { return .declined("before_window") }
        return nil
    }
    private func resolvePendingWake(_ result: ScheduledWakeCoordinator.WakeAdmissionResult) {
        guard let pending = pendingWakeEnable else { return }
        pendingWakeEnable = nil
        pendingWakeAbortOutcome = nil
        pending.callback(result)
    }
    private func syncServerOwnership(isExpiringUserTimerOnly: Bool, evictAcScoped: Bool) -> (labels: [String], generation: UInt64, acScopedCount: Int, ownershipGeneration: UInt64) {
        cliServer.syncAppOwnership(
            isAwake: state.isOn && !state.isBusy,
            hasNonCLIOwner: state.userHeld || state.scheduleHeldWindowID != nil || state.wakeHoldActive,
            isLingering: state.isCliLingering,
            isPaused: state.isPaused,
            isBusy: state.isBusy,
            isExpiringUserTimerOnly: isExpiringUserTimerOnly,
            wakeHoldActive: state.wakeHoldActive,
            hasNonWakeNonCLIOwner: state.userHeld || state.scheduleHeldWindowID != nil,
            lingerAcScoped: state.cliLingerAcScoped,
            evictAcScopedLeases: evictAcScoped
        )
    }
    private func rescheduleWork(_ slot: inout DispatchWorkItem?, delay: TimeInterval, body: @escaping () -> Void) {
        slot?.cancel(); slot = nil
        let w = DispatchWorkItem(block: body)
        slot = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
    private func acquireIOPMAssertion(_ type: String, name: String, slot: inout IOPMAssertionID) -> Bool? {
        guard slot == 0 else { return nil }
        var id: IOPMAssertionID = 0
        let ok = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &id) == kIOReturnSuccess && id != 0
        if ok { slot = id }
        return ok
    }
    private func releaseIOPMAssertion(_ slot: inout IOPMAssertionID) {
        if slot != 0 { IOPMAssertionRelease(slot); slot = 0 }
    }
    deinit {
        releaseIOPMAssertion(&idleAssertion)
        releaseIOPMAssertion(&displayAssertion)
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
    }

    @discardableResult func updateShortcut(_ next: ShortcutSpec?) -> Bool {
        if let spec = next {
            guard spec.isValid else { return false }
            guard hotKey.register(spec) else { hotkeyRegistered = hotKey.register(shortcut); return false }
            shortcut = spec; hotkeyRegistered = true; defaults.set(Int(spec.keyCode), forKey: "shortcutKeyCode"); defaults.set(Int(spec.modifiers), forKey: "shortcutModifiers"); defaults.set(true, forKey: "hotkeyEnabled"); return true
        }
        shortcut = nil; hotkeyRegistered = hotKey.register(nil); defaults.removeObject(forKey: "shortcutKeyCode"); defaults.removeObject(forKey: "shortcutModifiers"); defaults.set(false, forKey: "hotkeyEnabled"); return true
    }
    private var urlQueue: [(cmd: URLCommand, at: Date)] = [], urlRetryPending = false
    func handleURL(_ url: URL) {
        guard urlAutomationEnabled, canUpdateLoginItem, let cmd = URLCommand.parse(url) else { return }
        if urlQueue.count >= 8 { urlQueue.removeFirst() }
        urlQueue.append((cmd, Date())); drainURLQueue()
    }
    static func shouldIgnoreURLCommandWithoutRule(isOn: Bool, anyRuleAvailable: Bool, command: URLCommand) -> Bool {
        guard !isOn, !anyRuleAvailable else { return false }
        if case .off = command { return false }
        return true
    }

    private func drainURLQueue() {
        urlQueue.removeAll { Date().timeIntervalSince($0.at) > 10 }
        guard urlAutomationEnabled, canUpdateLoginItem else { urlQueue.removeAll(); return }
        guard let next = urlQueue.first else { return }
        if state.isBusy || manualEnable.isOpen || Alerts.modalDepth > 0 {
            guard !urlRetryPending else { return }; urlRetryPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.urlRetryPending = false; self?.drainURLQueue() }
            return
        }
        urlQueue.removeFirst()
        // Security spec B11.4: a staylid:// URL never opens an administrator prompt. With no usable rule, commands that would enable are dropped.
        if Self.shouldIgnoreURLCommandWithoutRule(isOn: state.isOn, anyRuleAvailable: Privileged.anyRuleAvailable, command: next.cmd) {
            Log.write("URL command ignored: StayLid is not authorized yet (open StayLid and authorize first)")
            if !urlQueue.isEmpty { DispatchQueue.main.async { [weak self] in self?.drainURLQueue() } }
            return
        }
        switch next.cmd {
        case .on(let m): if let m = m { startTimer(duration: TimeInterval(m * 60), allowRuleInstall: false) } else if !state.isOn { enableWithChecks(timerDuration: nil, allowRuleInstall: false) }
        case .off: if state.isOn { dispatch(.requestDisable) } else { dispatch(.cancelSafetyPause) }
        case .toggle: toggleFromUser(allowRuleInstall: false)
        case .timer(let m): startTimer(duration: TimeInterval(m * 60), allowRuleInstall: false)
        case .dim: dimScreenNow(confirmFirstTime: false, allowRuleInstall: false)
        case .untilOpen: enableUntilLidOpens(allowRuleInstall: false)
        }
        if !urlQueue.isEmpty { DispatchQueue.main.async { [weak self] in self?.drainURLQueue() } }
    }
    func panelVisibilityChanged(_ visible: Bool) {
        guard panelVisible != visible else { return }; panelVisible = visible; panelVisVer &+= 1
        if visible {
            let d = Date(); now = d; clock.now = d; let v = panelVisVer
            DispatchQueue.main.async { [weak self] in
                guard let s = self, s.panelVisible, s.panelVisVer == v else { return }
                s.syncNow()
                s.refreshWakeHelperAndRuleStatus()
            }
        }
        reconcileTimersAndWatchers()
    }
    static func resolveCliLeaseEvent(
        count: Int,
        ruleAvailable: Bool,
        cleanFinalRelease: Bool,
        lingerDeadlineMono: TimeInterval?,
        monoNow: TimeInterval
    ) -> StayLidEvent {
        guard cleanFinalRelease, let deadline = lingerDeadlineMono else {
            return .cliLeaseChanged(count: count, ruleAvailable: ruleAvailable, cleanFinalRelease: false, lingerSeconds: 0)
        }
        let remaining = max(0, min(StayLidState.maxCliLingerSeconds, deadline - monoNow))
        let grant = remaining > 0
        return .cliLeaseChanged(count: count, ruleAvailable: ruleAvailable, cleanFinalRelease: grant, lingerSeconds: grant ? remaining : 0)
    }

    static func handleOffIfIdleCommand(
        parts: [String],
        state: () -> StayLidState,
        cliServer: CLIServer,
        dispatchCancelLinger: () -> Void,
        reply: (String) -> Void
    ) {
        let cur = state()
        guard !cur.isBusy else { reply("ERR busy"); return }
        let expectedGen: UInt64? = parts.count == 3 ? UInt64(parts[2]) : nil
        var activeOwners: [String] = []
        if cur.userHeld || cur.shouldRestoreOnLaunch { activeOwners.append("user") }
        if cur.scheduleHeldWindowID != nil { activeOwners.append("schedule") }
        if cur.wakeHoldActive { activeOwners.append("wake_hold") }
        if cur.cliLeaseCount > 0 { activeOwners.append("cli(\(cur.cliLeaseCount))") }
        let boundary = cliServer.checkIdleBoundary()
        if boundary.activeCount > 0 && cur.cliLeaseCount == 0 { activeOwners.append("cli(\(boundary.activeCount))") }
        let genChanged = expectedGen.map { !cliServer.isIdleAtGeneration($0) } ?? !boundary.idle
        if !activeOwners.isEmpty || genChanged {
            if activeOwners.isEmpty { activeOwners.append("cli") }
            reply("OK busy owners=\(activeOwners.joined(separator: ","))")
            return
        }
        if cur.isCliLingering || (cur.isOn && cur.isRecoveringOwnerlessDisable) {
            guard let expectedGen, cliServer.reserveIdleOff(expectedGeneration: expectedGen) else {
                reply("OK busy owners=active")
                return
            }
            dispatchCancelLinger()
            let after = state()
            if !after.isBusy { cliServer.clearCommitPhase() }
            reply(after.isBusy ? "OK accepted" : "ERR busy")
        } else if !cur.isOn && !cur.isPaused {
            reply("OK off")
        } else {
            reply("OK busy owners=active")
        }
    }

    static func loadAllowScheduledWakeOnBattery(from defaults: UserDefaults) -> Bool {
        guard let value = defaults.object(forKey: "allowScheduledWakeOnBattery") as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    static func loadScheduledWakeMinBattery(from defaults: UserDefaults) -> Int {
        guard let value = defaults.object(forKey: "scheduledWakeMinBattery") as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(), !CFNumberIsFloatType(value as CFNumber),
              StayLidState.scheduledWakeMinBatteryChoices.contains(value.intValue) else { return StayLidState.defaultScheduledWakeMinBattery }
        return value.intValue
    }

    static func loadScheduledWakeStopOnSeriousThermal(from defaults: UserDefaults) -> Bool {
        guard let value = defaults.object(forKey: "scheduledWakeStopOnSeriousThermal") as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
        return value.boolValue
    }

    func setScheduledWakeOnlyWhilePluggedIn(_ onlyPluggedIn: Bool) {
        dispatch(.setAllowScheduledWakeOnBattery(!onlyPluggedIn))
    }

    func setScheduledWakeMinBattery(_ pct: Int) {
        dispatch(.setScheduledWakeMinBattery(pct))
    }

    func setScheduledWakeStopOnSeriousThermal(_ stopOnSerious: Bool) {
        dispatch(.setScheduledWakeStopOnSeriousThermal(stopOnSerious))
    }

    static func evaluateWakePreEnableCheck(
        snap: (battery: BatteryReading?, confirmedAC: Bool, providing: String?),
        allowOnBattery: Bool,
        batteryThreshold: Int,
        minWakeBattery: Int,
        stopOnSerious: Bool,
        thermal: ThermalLevel
    ) -> ScheduledWakeCoordinator.WakeAdmissionResult? {
        let verdict = StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowOnBattery,
            batteryThreshold: batteryThreshold,
            minWakeBattery: minWakeBattery,
            battery: snap.battery
        )
        if let token = ScheduledWakeCoordinator.declineToken(
            for: verdict,
            providing: snap.providing,
            battery: snap.battery,
            lostPhase: "ac_lost_before_enable"
        ) {
            return .declined(token)
        }
        if batteryThreshold > 0 && snap.battery == nil { return .declined("battery_unavailable") }
        if StayLidState.wakeThermalBlocks(thermal, onBatteryPower: verdict == .battery, holding: false, stopOnSerious: stopOnSerious) {
            return .declined("thermal_\(thermal)")
        }
        return nil
    }

    static func evaluateWakePostEnableDecline(
        snap: (battery: BatteryReading?, confirmedAC: Bool, providing: String?),
        allowOnBattery: Bool,
        batteryThreshold: Int,
        minWakeBattery: Int,
        stopOnSerious: Bool,
        thermal: ThermalLevel
    ) -> String? {
        let verdict = StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowOnBattery,
            batteryThreshold: batteryThreshold,
            minWakeBattery: minWakeBattery,
            battery: snap.battery
        )
        if let token = ScheduledWakeCoordinator.declineToken(
            for: verdict,
            providing: snap.providing,
            battery: snap.battery,
            lostPhase: "ac_lost_during_enable"
        ) {
            return token
        }
        if batteryThreshold > 0 && snap.battery == nil { return "battery_unavailable" }
        if StayLidState.wakeThermalBlocks(thermal, onBatteryPower: verdict == .battery, holding: true, stopOnSerious: stopOnSerious) {
            return "thermal_\(thermal)"
        }
        return nil
    }

    static func executeSetSleepDisabledEffect(
        on: Bool,
        disableReason: OffReason?,
        requireWatchdog: Bool = false,
        requireConfirmedAC: Bool = false,
        wakeAdmissionCheck: (() -> ScheduledWakeCoordinator.WakeAdmissionResult?)? = nil,
        postEnableScopeCheck: (() -> Bool)? = nil,
        onWakePreEnableAbort: ((ScheduledWakeCoordinator.WakeAdmissionResult) -> Void)? = nil,
        cliServer: CLIServer,
        workQueue: DispatchQueue,
        acquireEffectOwner: @escaping () -> AnyObject?,
        armWatchdog: @escaping () -> Bool,
        isConfirmedOnAC: @escaping () -> Bool = { Power.isConfirmedOnAC },
        performSetSleepDisabled: @escaping (Bool) -> (ok: Bool, confirmedEnabled: Bool),
        ruleAvailable: @escaping () -> Bool,
        onCommittedAutomaticDisable: @escaping (_ post: (activeCount: Int, labels: [String], leaseGeneration: UInt64, ownershipGeneration: UInt64, acScopedCount: Int), _ ok: Bool, _ confirmed: Bool, _ ruleAvailable: Bool) -> Void,
        onSkippedAutomaticDisable: @escaping (_ latest: (labels: [String], generation: UInt64, acScopedCount: Int), _ ruleAvailable: Bool) -> Void,
        onDirectCompleted: @escaping (_ on: Bool, _ ok: Bool, _ confirmed: Bool) -> Void,
        postEnableDeclineReason: (() -> String?)? = nil
    ) {
        let isAutomaticNonSafetyDisable = !on && (disableReason == .cli || disableReason == .timer || disableReason == .schedule || disableReason == .lidOpened || disableReason == .wakeHold)
        let expectedOwnershipGen = cliServer.currentOwnershipGeneration()
        workQueue.async {
            guard let effectOwner = acquireEffectOwner() else { return }
            defer { withExtendedLifetime(effectOwner) {} }
            func abortWake(_ outcome: ScheduledWakeCoordinator.WakeAdmissionResult, confirmed: Bool = true, log: String) {
                Log.write(log)
                DispatchQueue.main.async {
                    onWakePreEnableAbort?(outcome)
                    onDirectCompleted(true, false, confirmed)
                }
            }
            if on {
                if let abortRes = wakeAdmissionCheck?() {
                    abortWake(abortRes, log: "🔌 Refused wake-scoped SleepDisabled enable before watchdog arming: \(abortRes)"); return
                }
                let armed = armWatchdog()
                if requireWatchdog && !armed {
                    abortWake(.declined("watchdog_unavailable"), log: "🛡️ Refused unattended SleepDisabled enable: watchdog arming failed"); return
                }
                if requireConfirmedAC && !isConfirmedOnAC() {
                    let abortRes = wakeAdmissionCheck?() ?? .declined("ac_lost_before_enable")
                    abortWake(abortRes, log: "🔌 Refused wake-scoped SleepDisabled enable: power gate failed before enable (\(abortRes))"); return
                }
                // Recheck both window bounds, current admission ID, power verdict, battery, and thermal AFTER watchdog arming and AC check, immediately before mutator.
                if let abortRes = wakeAdmissionCheck?() {
                    abortWake(abortRes, log: "🔌 Refused wake-scoped SleepDisabled enable after watchdog arming: \(abortRes)"); return
                }
            }
            if isAutomaticNonSafetyDisable {
                switch cliServer.tryCommitAutomaticDisable(expectedGeneration: expectedOwnershipGen) {
                case .commit:
                    let res = performSetSleepDisabled(false)
                    let post = cliServer.completeAutomaticDisable()
                    DispatchQueue.main.async { onCommittedAutomaticDisable(post, res.ok, res.confirmedEnabled, ruleAvailable()) }
                case .skipDueToAdmission:
                    DispatchQueue.main.async { onSkippedAutomaticDisable(cliServer.leaseOwnershipSnapshot(), ruleAvailable()) }
                }
                return
            }
            let res = performSetSleepDisabled(on)
            if on && requireConfirmedAC {
                let postDecline: String? = {
                    if let reasonFn = postEnableDeclineReason { return reasonFn() }
                    return (isConfirmedOnAC() && (postEnableScopeCheck?() ?? true)) ? nil : "ac_lost_during_enable"
                }()
                if res.ok, let declineReason = postDecline {
                    let rb = performSetSleepDisabled(false)
                    abortWake(.declined(declineReason), confirmed: rb.ok || rb.confirmedEnabled, log: "🔌 Wake scope lost during SleepDisabled enable (\(declineReason)); rolling back immediately")
                    return
                }
                if !res.ok {
                    let rbConfirmed: Bool
                    if !res.confirmedEnabled {
                        Log.write("⚠️ AC-scoped SleepDisabled enable failed without confirmed normal sleep; attempting rollback")
                        let rb = performSetSleepDisabled(false)
                        rbConfirmed = rb.ok || rb.confirmedEnabled
                    } else {
                        rbConfirmed = true
                    }
                    DispatchQueue.main.async {
                        onWakePreEnableAbort?(.declined("enable_failed"))
                        onDirectCompleted(true, false, rbConfirmed)
                    }
                    return
                }
            }
            DispatchQueue.main.async { onDirectCompleted(on, res.ok, res.confirmedEnabled) }
        }
    }

    /// Applies surviving lease ownership from an atomic eviction snapshot into reducer state BEFORE
    /// executing disable commits or lease acknowledgments, preventing a queued regular acquisition
    /// whose `onLeasesChanged` callback was superseded by eviction's generation bump from losing its count.
    static func applyEvictionOwnershipSnapshot(
        state: inout StayLidState,
        cliLeaseLabels: inout [String],
        appliedCliLeaseGeneration: inout UInt64,
        ownershipSnap: (labels: [String], generation: UInt64, acScopedCount: Int, ownershipGeneration: UInt64),
        ruleAvailable: Bool,
        nowEpoch: TimeInterval,
        monoNow: TimeInterval
    ) -> [StayLidEffect] {
        guard ownershipSnap.generation >= appliedCliLeaseGeneration else { return [] }
        cliLeaseLabels = ownershipSnap.labels
        appliedCliLeaseGeneration = ownershipSnap.generation
        guard !state.terminating, !state.uninstalled else { return [] }
        guard ownershipSnap.labels.count != state.cliLeaseCount || ownershipSnap.acScopedCount != state.acScopedCliLeaseCount else {
            return []
        }
        let syncFx = StayLidCore.reduce(
            &state,
            event: .cliLeaseChanged(
                count: ownershipSnap.labels.count,
                ruleAvailable: ruleAvailable,
                cleanFinalRelease: false,
                lingerSeconds: 0,
                acScopedCount: ownershipSnap.acScopedCount
            ),
            now: nowEpoch,
            lingerNow: monoNow
        )
        if !state.canDimNow { state.pendingDimAt = nil }
        return syncFx
    }

    func dispatch(_ event: StayLidEvent, sampleHardware: Bool = true, lingerDeadlineMono: TimeInterval? = nil) {
        switch event { case .wake, .systemSync, .enableCompleted, .disableCompleted, .disableSkippedDueToAdmission, .powerOffRequested, .powerOffGraceElapsed, .exitCleanup, .uninstallCommit: sleepSyncVer &+= 1; default: break }
        let nowDate = Date(); now = nowDate; var next = state
        let priorOp = state.op
        let wasWakeHoldActive = state.wakeHoldActive
        let monoNow = MonotonicClock.continuousNowSeconds()
        let nowEpoch = nowDate.timeIntervalSince1970
        var fx: [StayLidEffect] = []

        // All hardware sampling flows through reducer-owned transitions (zero direct confirmedAC writes).
        if sampleHardware && !next.uninstalled {
            let sampledThermal = (next.hasAcScopedWakeOwnership || { if case .wakeHoldStarted = event { return true }; return false }()) ? Power.wakeThermalLevel : Power.thermalLevel
            func applySample(battery: BatteryReading?, thermal: ThermalLevel, confirmedAC: Bool, lid: Bool?, causes: Bool, rule: Bool) {
                fx.append(contentsOf: StayLidCore.reduce(&next, event: .hardwareSampled(battery: battery, thermal: thermal, confirmedAC: confirmedAC, lidClosed: lid, clamshellCausesSleep: causes, ruleAvailable: rule), now: nowEpoch, lingerNow: monoNow))
            }
            switch event {
            case .enableCompleted, .disableCompleted, .disableSkippedDueToAdmission, .setBatteryThreshold, .setThermalGuard, .setAllowScheduledWakeOnBattery, .setScheduledWakeMinBattery, .setScheduledWakeStopOnSeriousThermal, .restoreRetryFired, .disableRetryFired, .powerOffGraceElapsed:
                let snap = Power.powerSnapshot()
                applySample(battery: snap.battery, thermal: sampledThermal, confirmedAC: snap.confirmedAC, lid: Power.lidClosed, causes: Power.clamshellCausesSleep, rule: Privileged.anyRuleAvailable)
            case .cliLeaseChanged(let count, _, _, _, _) where count > 0 && !next.isOn && !next.isBusy:
                let snap = Power.powerSnapshot()
                applySample(battery: snap.battery, thermal: sampledThermal, confirmedAC: snap.confirmedAC, lid: next.lidClosed, causes: next.clamshellCausesSleep, rule: next.ruleAvailable)
            case .wakeHoldStarted:
                let snap = Power.powerSnapshot()
                applySample(battery: snap.battery, thermal: Power.wakeThermalLevel, confirmedAC: snap.confirmedAC, lid: next.lidClosed, causes: next.clamshellCausesSleep, rule: next.ruleAvailable)
            case .thermalChanged(let lvl, let rule):
                let snap = Power.powerSnapshot()
                applySample(battery: snap.battery, thermal: lvl, confirmedAC: snap.confirmedAC, lid: next.lidClosed, causes: next.clamshellCausesSleep, rule: rule)
            case .batteryChanged:
                applySample(battery: next.battery, thermal: sampledThermal, confirmedAC: next.confirmedAC, lid: next.lidClosed, causes: next.clamshellCausesSleep, rule: next.ruleAvailable)
            case .lidDebounceFired, .wake, .displayWake:
                next.lidClosed = Power.lidClosed; next.clamshellCausesSleep = Power.clamshellCausesSleep
            default: break
            }
        }

        let effectiveEvent: StayLidEvent
        if case .cliLeaseChanged(let count, let ruleAvailable, let cleanFinalRelease, _, let acScopedCount) = event,
           let deadline = lingerDeadlineMono {
            let base = Self.resolveCliLeaseEvent(
                count: count,
                ruleAvailable: ruleAvailable,
                cleanFinalRelease: cleanFinalRelease,
                lingerDeadlineMono: deadline,
                monoNow: monoNow
            )
            if case .cliLeaseChanged(let c, let r, let clean, let ls, _) = base {
                effectiveEvent = .cliLeaseChanged(count: c, ruleAvailable: r, cleanFinalRelease: clean, lingerSeconds: ls, acScopedCount: acScopedCount)
            } else {
                effectiveEvent = base
            }
        } else {
            effectiveEvent = event
        }
        fx.append(contentsOf: StayLidCore.reduce(&next, event: effectiveEvent, now: nowEpoch, lingerNow: monoNow))
        if !next.canDimNow { next.pendingDimAt = nil }
        if next != state { state = next }
        if state.isOn || state.isEnabling { _ = setWatchdogDisarmGate(allowed: false, bumpGen: true) }
        let isRequestDisable: Bool = { if case .requestDisable = event { return true }; return false }()
        if (wasWakeHoldActive && !state.wakeHoldActive) || isRequestDisable {
            let prevID = admittedWakeRecordID
            admittedWakeRecordID = nil
            if isRequestDisable { wakeCoordinator.cancelActiveHoldTimer() }
            else if let prevID = prevID { wakeCoordinator.invalidateActiveHold(forID: prevID) }
        }
        switch event {
        case .enableCompleted(let ok, _):
            let abortRes = pendingWakeAbortOutcome
            resolvePendingWake((ok && state.isOn && state.wakeHoldActive) ? .accepted : (abortRes ?? .declined("enable_failed")))
        case .requestDisable, .wakeHoldRevoked, .wakeHoldEnded:
            if !state.isEnabling { resolvePendingWake(.declined("cancelled")) }
        case .exitCleanup, .powerOffRequested, .uninstallCommit:
            resolvePendingWake(.declined("terminating"))
        default: break
        }
        let isExpiringUserTimerOnly: Bool = {
            if case .disabling(.timer, _)? = state.op { return state.userHeld && state.scheduleHeldWindowID == nil && !state.wakeHoldActive }
            return false
        }()
        let allowPausedOwnersSleep: Bool = {
            guard case .disableCompleted = event, state.isPaused, case .disabling(let reason, _)? = priorOp else { return false }
            return reason == .battery || reason == .thermal
        }()
        let shouldEvictAcScoped = fx.contains(.dropAcScopedWakeLeases)
        let ownershipSnap = syncServerOwnership(isExpiringUserTimerOnly: isExpiringUserTimerOnly, evictAcScoped: shouldEvictAcScoped)
        if shouldEvictAcScoped {
            var synced = state
            let syncFx = Self.applyEvictionOwnershipSnapshot(
                state: &synced,
                cliLeaseLabels: &cliLeaseLabels,
                appliedCliLeaseGeneration: &appliedCliLeaseGeneration,
                ownershipSnap: ownershipSnap,
                ruleAvailable: Privileged.anyRuleAvailable,
                nowEpoch: nowEpoch,
                monoNow: monoNow
            )
            if synced != state {
                state = synced
                _ = syncServerOwnership(isExpiringUserTimerOnly: isExpiringUserTimerOnly, evictAcScoped: false)
            }
            fx.append(contentsOf: syncFx)
        }
        reconcileTimersAndWatchers()
        for effect in fx where effect != .dropAcScopedWakeLeases { execute(effect, allowPausedOwnersSleep: allowPausedOwnersSleep) }
        if !state.isBusy && state.isOn { cliServer.resolvePendingLeases(awake: true, generation: appliedCliLeaseGeneration) }
        else if !state.isBusy && state.isPaused { cliServer.resolvePendingLeases(awake: false, generation: appliedCliLeaseGeneration) }
        applyNotificationOff()
        refreshStatusBar()
    }
    private func syncNow() {
        guard !state.terminating, !state.uninstalled else { return }
        if state.schedule.isValid, state.schedule.activeWindowID(at: Date()) != state.currentScheduleWindowID {
            evaluateScheduleNow()
        }
        let rule = Privileged.anyRuleAvailable
        let snap = Power.powerSnapshot()
        dispatch(.batteryChanged(snap.battery, ruleAvailable: rule, confirmedAC: snap.confirmedAC))
        if let dl = state.deadline, Date().timeIntervalSince1970 >= dl { dispatch(.timerTick) }
        if let ldl = state.cliLingerDeadline, MonotonicClock.continuousNowSeconds() >= ldl { dispatch(.cliLingerTick) }
        if let fast = Power.sleepDisabledFast { dispatch(.systemSync(sleepDisabled: fast, ruleAvailable: rule), sampleHardware: false) }
        else if !sleepSyncInFlight {
            sleepSyncInFlight = true; let v = sleepSyncVer
            workQueue.async { [weak self] in
                let reading = Power.sleepDisabledReading
                DispatchQueue.main.async {
                    guard let s = self else { return }; s.sleepSyncInFlight = false
                    guard s.sleepSyncVer == v, !s.state.terminating, !s.state.uninstalled else { return }
                    s.dispatch(.systemSync(sleepDisabled: reading, ruleAvailable: Privileged.anyRuleAvailable), sampleHardware: false)
                }
            }
        }
    }
    private func persistState() {
        let sb: (Bool, String) -> Void = { v, k in if v { self.defaults.set(true, forKey: k) } else { self.defaults.removeObject(forKey: k) } }
        let persistedPause = state.persistedPauseReason
        sb(state.shouldRestoreOnLaunch, "restoreOnLaunch"); sb(persistedPause == .battery, "pausedForLowBattery")
        if let pr = persistedPause { defaults.set(pr.rawValue, forKey: "pauseReason") } else { defaults.removeObject(forKey: "pauseReason") }
        if let dl = state.deadline { defaults.set(dl, forKey: "autoOffDeadline"); defaults.set(state.timerTotalDuration, forKey: "autoOffTotalDuration") }
        else { defaults.removeObject(forKey: "autoOffDeadline"); defaults.removeObject(forKey: "autoOffTotalDuration") }
        defaults.set(state.batteryThreshold, forKey: "batteryThreshold"); defaults.set(state.thermalGuardEnabled, forKey: "thermalGuardEnabled")
        sb(state.allowScheduledWakeOnBattery, "allowScheduledWakeOnBattery")
        defaults.set(state.scheduledWakeMinBattery, forKey: "scheduledWakeMinBattery")
        defaults.set(state.scheduledWakeStopOnSeriousThermal, forKey: "scheduledWakeStopOnSeriousThermal")
        defaults.set(state.unplugReminderEnabled, forKey: "unplugReminderEnabled"); defaults.set(state.lockOnLidClose, forKey: "lockOnLidClose")
        defaults.set(state.keepDisplayAwakeWhileOpen, forKey: "keepDisplayAwakeWhileOpen")
        defaults.set(state.schedule.enabled, forKey: "scheduleEnabled"); defaults.set(state.schedule.startMinute, forKey: "scheduleStartMinute")
        defaults.set(state.schedule.endMinute, forKey: "scheduleEndMinute"); defaults.set(state.schedule.weekdayMask, forKey: "scheduleWeekdayMask")
        defaults.set(state.schedule.acOnly, forKey: "scheduleAcOnly")
        if let ls = state.lastSession {
            defaults.set(ls.endedAt, forKey: "lastSessionEndedAt"); defaults.set(ls.durationSeconds, forKey: "lastSessionDuration"); defaults.set(ls.reason.rawValue, forKey: "lastSessionReason")
        } else {
            defaults.removeObject(forKey: "lastSessionEndedAt"); defaults.removeObject(forKey: "lastSessionDuration"); defaults.removeObject(forKey: "lastSessionReason")
        }
    }
    private func reconcileTimersAndWatchers() {
        let running = !state.terminating && !state.uninstalled
        if running && syncTimer == nil { let st = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.syncNow() }; st.tolerance = 5; RunLoop.main.add(st, forMode: .common); syncTimer = st }
        else if !running { syncTimer?.invalidate(); syncTimer = nil }
        if running && (state.lidWatcherActive || state.autoOffOnLidOpen || state.pendingAutoOffOnEnable) { lidWatcher.start() } else { lidWatcher.stop() }
        if state.powerWatcherActive { powerWatcher.start() } else { powerWatcher.stop() }
        let nowTs = Date().timeIntervalSince1970
        debounceWork?.cancel(); debounceWork = nil
        if let due = state.pendingDimAt {
            rescheduleWork(&debounceWork, delay: max(0.01, due - nowTs)) { [weak self] in self?.dispatch(.lidTick(lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        }
        retryWork?.cancel(); retryWork = nil
        if let pr = state.pendingRestore {
            rescheduleWork(&retryWork, delay: max(0.05, pr.at - nowTs)) { [weak self] in self?.dispatch(.restoreRetryFired(ruleAvailable: Privileged.anyRuleAvailable)) }
        }
        disableRetryWork?.cancel(); disableRetryWork = nil
        if running, let due = state.disableRetryAt {
            rescheduleWork(&disableRetryWork, delay: max(0.05, due - nowTs)) { [weak self] in self?.dispatch(.disableRetryFired(ruleAvailable: Privileged.anyRuleAvailable)) }
        }
        if running && state.manualDimActive { manualDimMonitor.start { [weak self] in self?.dispatch(.userInputWhileManualDim) } }
        else { manualDimMonitor.stop() }
        if !running {
            scheduleTimer?.cancel(); scheduleTimer = nil
        } else if scheduleTimer == nil, let delay = state.schedule.nextBoundaryDelay(at: Date()) {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(wallDeadline: .now() + delay, leeway: .milliseconds(250))
            t.setEventHandler { [weak self] in self?.evaluateScheduleNow() }
            scheduleTimer = t; t.resume()
        }
        if running && (state.isOn || state.isEnabling) {
            _ = setWatchdogDisarmGate(allowed: false)
            workQueue.async { [weak self] in _ = self?.watchdog.arm() }
        } else if state.uninstalled {
            _ = setWatchdogDisarmGate(allowed: false)
            workQueue.sync { self.watchdog.disarm() }
        } else if !state.terminating && !state.isOn && !state.isEnabling && wakeCoordinator.currentActiveHoldRecordID == nil {
            let disarmGen = setWatchdogDisarmGate(allowed: true)
            workQueue.async { [weak self] in
                guard let s = self, s.watchdog.hasWriter, s.wakeCoordinator.currentActiveHoldRecordID == nil, Power.sleepConfirmedEnabled else { return }
                s.watchdogGateLock.lock()
                defer { s.watchdogGateLock.unlock() }
                guard s.watchdogAllowedToDisarm, s.watchdogDisarmGen == disarmGen,
                      s.wakeCoordinator.currentActiveHoldRecordID == nil else { return }
                s.watchdog.disarm()
            }
        } else {
            _ = setWatchdogDisarmGate(allowed: false)
        }
        deadlineTimer?.cancel(); deadlineTimer = nil
        if running && panelVisible {
            if uiTimer == nil {
                let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                    guard let s = self else { return }; let d = Date(); s.now = d; s.clock.now = d
                    if s.state.deadline != nil { s.dispatch(.timerTick) }
                    if s.state.cliLingerDeadline != nil { s.dispatch(.cliLingerTick) }
                    if s.state.deadline == nil && s.state.cliLingerDeadline == nil { s.refreshStatusBar() }
                }; t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); uiTimer = t
            }
        } else {
            uiTimer?.invalidate(); uiTimer = nil
            if running {
                let nowTs = Date().timeIntervalSince1970
                let monoNow = MonotonicClock.continuousNowSeconds()
                let activeTimer: (rem: TimeInterval, isLinger: Bool)? = {
                    if let dl = state.deadline { return (dl - nowTs, false) }
                    if let ldl = state.cliLingerDeadline { return (ldl - monoNow, true) }
                    return nil
                }()
                if let target = activeTimer {
                    let rem = target.rem
                    if !(rem <= 0 && state.isBusy) {
                        let delay = StayLidCore.nextTimerWakeDelay(remaining: rem, retryRemaining: target.isLinger ? nil : state.timerRetryAt.map { $0 - nowTs }, panelVisible: false, showBadgeInMenuBar: showBadgeInMenuBar)
                        let t = DispatchSource.makeTimerSource(queue: .main)
                        if target.isLinger {
                            t.schedule(deadline: .now() + delay, leeway: .milliseconds(delay > 60 ? 500 : 100))
                        } else {
                            t.schedule(wallDeadline: .now() + delay, leeway: .milliseconds(delay > 60 ? 500 : 100))
                        }
                        t.setEventHandler { [weak self] in
                            guard let s = self else { return }
                            s.now = Date()
                            if s.state.deadline != nil { s.dispatch(.timerTick) }
                            if s.state.cliLingerDeadline != nil { s.dispatch(.cliLingerTick) }
                        }
                        deadlineTimer = t; t.resume()
                    }
                }
            }
        }
    }
    private func execute(_ fx: StayLidEffect, allowPausedOwnersSleep: Bool = false) {
        switch fx {
        case .persistState: persistState()
        case .setSleepDisabled(let on):
            let disableReason: OffReason? = { if case .disabling(let r, _) = state.op { return r }; return nil }()
            let isWakeHoldEnable: Bool = {
                guard on, case .enabling(_, _, _, _, _, _, let wakeScoped) = state.op else { return false }
                return wakeScoped
            }()
            let capturedWakeRecord = isWakeHoldEnable ? pendingWakeEnable?.record : nil
            let capturedThreshold = state.batteryThreshold
            let capturedMinWakeBattery = state.scheduledWakeMinBattery
            let capturedAllowBattery = state.allowScheduledWakeOnBattery
            let capturedStopSerious = state.scheduledWakeStopOnSeriousThermal
            let wakePreCheck: (() -> ScheduledWakeCoordinator.WakeAdmissionResult?)? = isWakeHoldEnable ? { [weak self] in
                guard let self = self, let rec = capturedWakeRecord else { return .declined("cancelled_before_enable") }
                let snap = Power.powerSnapshot()
                if let declined = Self.evaluateWakePreEnableCheck(
                    snap: snap,
                    allowOnBattery: capturedAllowBattery,
                    batteryThreshold: capturedThreshold,
                    minWakeBattery: capturedMinWakeBattery,
                    stopOnSerious: capturedStopSerious,
                    thermal: Power.wakeThermalLevel
                ) {
                    return declined
                }
                return self.checkWakeAdmissionWindow(rec, cancelledReason: "cancelled_before_enable")
            } : nil
            let postScopeCheck: (() -> Bool)? = isWakeHoldEnable ? { [weak self] in
                guard let self = self, let rec = capturedWakeRecord else { return false }
                guard self.wakeCoordinator.isCurrentActiveWake(rec.id) else { return false }
                return Self.evaluateWakePostEnableDecline(
                    snap: Power.powerSnapshot(),
                    allowOnBattery: capturedAllowBattery,
                    batteryThreshold: capturedThreshold,
                    minWakeBattery: capturedMinWakeBattery,
                    stopOnSerious: capturedStopSerious,
                    thermal: Power.wakeThermalLevel
                ) == nil
            } : nil
            let postDeclineCheck: (() -> String?)? = isWakeHoldEnable ? { [weak self] in
                guard let self = self, let rec = capturedWakeRecord else { return "cancelled_during_enable" }
                guard self.wakeCoordinator.isCurrentActiveWake(rec.id) else { return "cancelled_during_enable" }
                return Self.evaluateWakePostEnableDecline(
                    snap: Power.powerSnapshot(),
                    allowOnBattery: capturedAllowBattery,
                    batteryThreshold: capturedThreshold,
                    minWakeBattery: capturedMinWakeBattery,
                    stopOnSerious: capturedStopSerious,
                    thermal: Power.wakeThermalLevel
                )
            } : nil
            Self.executeSetSleepDisabledEffect(
                on: on,
                disableReason: disableReason,
                requireWatchdog: isWakeHoldEnable,
                requireConfirmedAC: isWakeHoldEnable,
                wakeAdmissionCheck: wakePreCheck,
                postEnableScopeCheck: postScopeCheck,
                onWakePreEnableAbort: isWakeHoldEnable ? { [weak self] abortRes in
                    self?.pendingWakeAbortOutcome = abortRes
                } : nil,
                cliServer: cliServer,
                workQueue: workQueue,
                acquireEffectOwner: { [weak self] in self },
                armWatchdog: { [weak self] in self?.watchdog.arm() ?? false },
                isConfirmedOnAC: {
                    let snap = Power.powerSnapshot()
                    return StayLidState.wakePowerVerdict(
                        confirmedAC: snap.confirmedAC,
                        allowOnBattery: capturedAllowBattery,
                        batteryThreshold: capturedThreshold,
                        minWakeBattery: capturedMinWakeBattery,
                        battery: snap.battery
                    ).permitted
                },
                performSetSleepDisabled: { flag in
                    let r = Privileged.setSleepDisabledWithOutcome(flag)
                    return (r.ok, r.sleepConfirmedEnabled)
                },
                ruleAvailable: { Privileged.anyRuleAvailable },
                onCommittedAutomaticDisable: { [weak self] post, ok, confirmed, ruleAvail in
                    guard let self = self else { return }
                    if post.activeCount > 0 && post.leaseGeneration > self.appliedCliLeaseGeneration {
                        self.cliLeaseLabels = post.labels
                        self.appliedCliLeaseGeneration = post.leaseGeneration
                        self.dispatch(.cliLeaseChanged(count: post.activeCount, ruleAvailable: ruleAvail, cleanFinalRelease: false, lingerSeconds: 0, acScopedCount: post.acScopedCount), sampleHardware: false)
                    }
                    self.dispatch(.disableCompleted(ok: ok, sleepConfirmedEnabled: confirmed))
                },
                onSkippedAutomaticDisable: { [weak self] latest, ruleAvail in
                    guard let self = self else { return }
                    if latest.generation >= self.appliedCliLeaseGeneration {
                        self.cliLeaseLabels = latest.labels
                        self.appliedCliLeaseGeneration = latest.generation
                    }
                    self.dispatch(.disableSkippedDueToAdmission(activeCliLeaseCount: latest.labels.count, ruleAvailable: ruleAvail, acScopedCount: latest.acScopedCount))
                },
                onDirectCompleted: { [weak self] flag, ok, confirmed in
                    guard let self = self else { return }
                    self.dispatch(flag ? .enableCompleted(ok: ok, rollbackConfirmed: confirmed) : .disableCompleted(ok: ok, sleepConfirmedEnabled: confirmed))
                    if flag && ok && self.state.unplugReminderEnabled {
                        self.requestNotificationAuthIfNeeded()
                    }
                },
                postEnableDeclineReason: postDeclineCheck
            )
        case .syncDisableSleepOnExit(let interactive):
            persistState()
            if !Privileged.setSleepDisabled(false) && !Power.sleepConfirmedEnabled, interactive {
                let err = Privileged.runAsAdmin("/usr/bin/pmset -a disablesleep 0", prompt: L("StayLid needs authorization to restore normal system sleep before quitting.", "StayLid 退出前需要恢复系统的正常休眠。"))
                if let err = err { Log.write("⚠️ Admin fallback failed: \(err)"); showKindAlert(.sleepStillDisabled) }
                else if !Privileged.waitForSleepDisabled(false, timeout: 2.0) { Log.write("⚠️ Admin fallback returned without confirming sleep enabled"); showKindAlert(.sleepStillDisabled) }
            }
            if Power.sleepConfirmedEnabled { watchdog.disarm() }
        case .sleepNow:
            let expectedSleepGen = cliServer.currentOwnershipGeneration()
            workQueue.async { [weak self] in
                guard let self = self else { return }
                guard Power.lidClosed == true, Power.clamshellCausesSleep else { return }
                guard self.cliServer.tryCommitAutomaticSleep(expectedGeneration: expectedSleepGen, allowPausedOwners: allowPausedOwnersSleep) else { return }
                defer { self.cliServer.clearCommitPhase() }
                run("/usr/bin/pmset", ["sleepnow"])
            }
        case .acquireIdleAssertion:
            if let ok = acquireIOPMAssertion(kIOPMAssertionTypePreventUserIdleSystemSleep, name: "StayLid", slot: &idleAssertion) { dispatch(.assertionResult(held: ok)) }
        case .releaseIdleAssertion: releaseIOPMAssertion(&idleAssertion)
        case .acquireDisplayAssertion:
            if let ok = acquireIOPMAssertion(kIOPMAssertionTypePreventUserIdleDisplaySleep, name: "StayLid Display", slot: &displayAssertion) { dispatch(.displayAssertionResult(held: ok)) }
        case .releaseDisplayAssertion: releaseIOPMAssertion(&displayAssertion)
        case .dimBacklight: dispatch(.backlightDimResult(ok: backlight.dim()))
        case .restoreBacklight(let wake): dispatch(.backlightRestoreResult(ok: backlight.restore(wakeDisplay: wake)))
        case .reassertBacklightSoon: DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in if Power.lidClosed != true { self?.backlight.reassertLastRestore() } }
        case .schedulePowerOffGrace(let token):
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self else { return }
                self.dispatch(.powerOffGraceElapsed(token: token, sleepDisabled: Power.sleepDisabledReading, ruleAvailable: Privileged.anyRuleAvailable, scheduleWindowID: self.state.schedule.activeWindowID(at: Date())))
            }
        case .lockScreen: ScreenLocker.lockNow()
        case .dropCliLeases: cliLeaseLabels = []; cliServer.dropAllLeases()
        case .dropAcScopedWakeLeases: cliServer.dropAcScopedLeases()
        case .notify(let k): sendNotification(k)
        case .alert(let k): showKindAlert(k)
        }
    }

    @objc func statusBarClicked(_ sender: NSStatusBarButton) {
        if let ev = NSApp.currentEvent, ev.type == .rightMouseDown || ev.type == .rightMouseUp || ev.modifierFlags.contains(.option) {
            surface?.clearSuppressedToggle(); RunLoop.main.perform(inModes: [.default]) { [weak self] in if Alerts.modalDepth == 0 { self?.toggleFromUser() } }; return
        }; surface?.toggle()
    }
    private var canEnableManually: Bool { !state.isBusy && !state.terminating && !state.isOn && !privilegedOpInProgress && !onboardingChecklistInProgress && !uninstallInProgress }
    private var notificationOffPending = false
    func toggleFromUser(allowRuleInstall: Bool = true) { guard !manualEnable.isOpen, !state.terminating else { return }; if state.isOn { dispatch(.requestDisable) } else { enableWithChecks(timerDuration: nil, allowRuleInstall: allowRuleInstall) } }
    func disableFromNotification() {
        guard canUpdateLoginItem else { return }
        notificationOffPending = true
        applyNotificationOff()
    }
    private func applyNotificationOff() {
        guard notificationOffPending, canUpdateLoginItem, !state.isBusy else { return }
        notificationOffPending = false
        if state.isOn { dispatch(.requestDisable) }
        else { dispatch(.cancelSafetyPause) }
    }
    func startTimer(duration: TimeInterval, deadline: Date? = nil, allowRuleInstall: Bool = true) {
        guard !manualEnable.isOpen, !state.terminating else { return }; let end = deadline?.timeIntervalSince1970
        if state.isOn { dispatch(.setTimer(duration: duration, deadline: end)) } else { enableWithChecks(timerDuration: deadline == nil ? duration : nil, timerDeadline: end, allowRuleInstall: allowRuleInstall) }
    }
    func enableUntilLidOpens(allowRuleInstall: Bool = true) {
        guard !manualEnable.isOpen, !state.terminating else { return }
        if state.isOn { dispatch(.setAutoOffOnLidOpen(true)) } else { enableWithChecks(timerDuration: nil, autoOffOnLidOpen: true, allowRuleInstall: allowRuleInstall) }
    }
    func dimScreenNow(confirmFirstTime: Bool = true, allowRuleInstall: Bool = true) {
        guard !manualEnable.isOpen, !state.terminating, !state.isBusy, Alerts.modalDepth == 0, backlight.available else { return }
        if confirmFirstTime && !defaults.bool(forKey: "manualDimConfirmed") {
            let (resp, dontAsk) = Alerts.ask(
                L("Turn Off Built-In Screen Now?", "立即熄灭内建屏幕？"),
                L("Your Mac will stay awake and keep running while the built-in display goes completely black.\n\nMove your trackpad or press any key at any time to wake the screen right back up.", "电脑将继续保持运行不休眠，仅把内建屏幕完全熄灭。\n\n随时移动触控板或按任意键，屏幕都会立刻恢复亮起。"),
                buttons: [L("Turn Off Screen", "确认熄屏"), L("Cancel", "取消")],
                checkbox: (L("Don't show this tip again", "以后直接熄屏，不再提示"), true)
            )
            guard resp == .alertFirstButtonReturn,
                  !manualEnable.isOpen, !state.terminating, !state.isBusy,
                  Alerts.modalDepth == 0, state.isOn,
                  state.lidClosed != true, Power.lidClosed != true,
                  !state.backlightDimmed, backlight.available,
                  !state.timerExpired(at: Date().timeIntervalSince1970) else { return }
            if dontAsk { defaults.set(true, forKey: "manualDimConfirmed") }
        }
        surface?.dismiss(animated: false)
        if state.isOn { dispatch(.requestManualDim) } else { enableWithChecks(timerDuration: nil, manualDim: true, allowRuleInstall: allowRuleInstall) }
    }
    func updateSchedule(_ sched: DailySchedule) {
        scheduleTimer?.cancel(); scheduleTimer = nil
        dispatch(.setSchedule(sched, windowID: sched.activeWindowID(at: Date())))
    }
    func evaluateScheduleNow() {
        scheduleTimer?.cancel(); scheduleTimer = nil
        guard !state.terminating, !state.uninstalled else { return }
        dispatch(.scheduleTick(windowID: state.schedule.activeWindowID(at: Date())))
    }
    func refreshCLIInstallState() {
        cliQueue.async { [weak self] in
            let latest = CLIInstaller.detectState()
            DispatchQueue.main.async {
                guard let s = self else { return }
                if s.cliInstallState != latest { s.cliInstallState = latest }
                if !s.cliStateLoaded { s.cliStateLoaded = true }
            }
        }
    }
    func installCLI() {
        guard !cliBusy else { return }
        cliBusy = true
        cliQueue.async { [weak self] in
            let res = CLIInstaller.install()
            let latest = CLIInstaller.detectState()
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.cliStateLoaded = true
                if let err = res.error {
                    s.cliBusy = false
                    s.cliInstallState = latest
                    Alerts.ask(L("CLI Install Failed", "命令行工具安装失败"), err)
                    return
                }
                guard let path = res.path else {
                    s.cliBusy = false
                    s.cliInstallState = latest
                    return
                }
                s.surface?.dismiss(animated: false)
                s.cliInstallState = latest
                let displayPath = path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
                let prompt = CLIInstaller.agentPrompt
                DispatchQueue.main.async {
                    defer { s.cliBusy = false }
                    let choice = Alerts.askWithCopyableText(
                        L("staylid CLI Installed", "staylid 命令行已安装"),
                        L("Installed at \(displayPath).\n\nUsing an AI coding agent (Claude Code, Codex, Cursor, Gemini)? Copy this prompt so it automatically uses StayLid task leases:", "已安装到 \(displayPath)。\n\n如果你使用 AI 编程助手（Claude Code、Codex、Cursor、Gemini），可复制下方提示词发给它，让它自动使用 StayLid 任务级保活："),
                        copyableText: prompt,
                        buttons: [L("Copy AI Agent Prompt", "复制 AI Agent 提示词"), L("Done", "完成")]
                    )
                    if choice == .alertFirstButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(prompt, forType: .string)
                    }
                }
            }
        }
    }
    func uninstallCLI() {
        guard !cliBusy else { return }
        cliBusy = true
        cliQueue.async { [weak self] in
            CLIInstaller.uninstall()
            let latest = CLIInstaller.detectState()
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.cliBusy = false
                s.cliStateLoaded = true
                s.cliInstallState = latest
            }
        }
    }
    private func cliEnableError() -> String? {
        if !state.isOn && onboardingChecklistInProgress { return "ERR busy" }
        guard Privileged.anyRuleAvailable else { return "ERR missing_rule" }
        var sampled = state
        sampled.battery = Power.battery()
        sampled.thermal = Power.thermalLevel
        if sampled.needsThermalConsent() || (sampled.pausedForThermal && !sampled.isThermalRecovered()) {
            return "ERR thermal"
        }
        if sampled.batteryThreshold > 0 && sampled.battery == nil {
            return "ERR battery_unavailable"
        }
        if sampled.needsLowBatteryConsent() || (sampled.pausedForLowBattery && !sampled.isBatteryRecovered()) {
            return "ERR battery"
        }
        return nil
    }
    static func handleWakeWireCommand(
        _ line: String,
        coordinator: ScheduledWakeCoordinator,
        reply: @escaping (String) -> Void
    ) {
        if line == "WAKE_LIST" { reply(coordinator.listPlainText()); return }
        if line == "WAKE_LIST JSON" { reply(coordinator.listJSON()); return }
        func replyError(_ err: WakeScheduleError, json: Bool) {
            reply(json ? FastJSONWriter.object(capacity: 96) { $0.field("error", err.wireCode); $0.field("ok", false) } : err.wireCode)
        }
        if line.hasPrefix("WAKE_ADD ") {
            var epochVal: Int64? = nil, holdVal = ScheduledWakeStore.defaultHoldSec, wantJSON = false
            let parsed = CLIProtocol.parseWireKV(line.dropFirst("WAKE_ADD ".count), allowLabel: true, rejectDuplicates: true) { k, v in
                switch k {
                case "epoch":
                    guard let e = Int64(v) else { return "ERR invalid_timestamp" }
                    epochVal = e
                case "hold":
                    guard let h = Int(v) else { return "ERR invalid_hold" }
                    holdVal = h
                case "json":
                    guard v == "1" else { return "ERR usage" }
                    wantJSON = true
                default: return "ERR usage"
                }
                return nil
            }
            if let err = parsed.error { reply(err); return }
            guard let targetEpoch = epochVal else { reply("ERR invalid_timestamp"); return }
            switch coordinator.scheduleWake(targetEpochSec: targetEpoch, holdSec: holdVal, label: String(parsed.label)) {
            case .success(let rec):
                reply(wantJSON
                    ? FastJSONWriter.object(capacity: 256) { w in w.field("ok", true); w.key("wake"); rec.writeJSON(to: &w, osPresent: true) }
                    : "OK WAKE id=\(rec.id) at=\(ScheduledWakeStore.formatISO8601UTC(rec.targetEpochSec)) hold=\(rec.holdSec)s")
            case .failure(let err):
                replyError(err, json: wantJSON)
            }
            return
        }
        if line.hasPrefix("WAKE_CANCEL ") {
            var idVal: String? = nil, cancelAll = false, wantJSON = false
            let parsed = CLIProtocol.parseWireKV(line.dropFirst("WAKE_CANCEL ".count), rejectDuplicates: true) { k, v in
                switch k {
                case "id":
                    let s = String(v); guard ScheduledWakeStore.isValidWakeID(s) else { return "ERR usage" }
                    idVal = s
                case "all":
                    guard v == "1" else { return "ERR usage" }
                    cancelAll = true
                case "json":
                    guard v == "1" else { return "ERR usage" }
                    wantJSON = true
                default: return "ERR usage"
                }
                return nil
            }
            if let err = parsed.error { reply(err); return }
            guard cancelAll != (idVal != nil) else { reply("ERR usage"); return }
            if cancelAll {
                switch coordinator.cancelAllWakes() {
                case .success(let cancelled):
                    reply(wantJSON
                        ? FastJSONWriter.object(capacity: 64 + cancelled.count * 24) { w in
                            w.key("cancelled"); w.beginArray(); for r in cancelled { w.string(r.id) }; w.endArray()
                            w.field("ok", true)
                        }
                        : "OK CANCELLED count=\(cancelled.count)")
                case .failure(let err):
                    replyError(err, json: wantJSON)
                }
                return
            }
            guard let id = idVal else { reply("ERR usage"); return }
            switch coordinator.cancelWake(id: id) {
            case .success(let rec):
                reply(wantJSON
                    ? FastJSONWriter.object(capacity: 64) { $0.field("id", rec.id); $0.field("ok", true) }
                    : "OK CANCELLED id=\(rec.id)")
            case .failure(let err):
                replyError(err, json: wantJSON)
            }
            return
        }
        reply("ERR unknown_command")
    }

    static func formatPlainStatusLine(
        state: StayLidState,
        cliLeaseLabels: [String],
        nowTs: TimeInterval,
        monoNow: TimeInterval
    ) -> String {
        let phase = state.isOn ? "active" : (state.pausedForLowBattery ? "paused:battery" : (state.pausedForThermal ? "paused:thermal" : "off"))
        let rem = state.deadline.map { max(0, Int(($0 - nowTs).rounded(.up))) } ?? 0
        let lingerRem = state.cliLingerDeadline.map { max(0, Int(($0 - monoNow).rounded(.up))) } ?? 0
        let bat = state.battery.map { "\($0.percent)%" } ?? "none"
        let extra = (rem > 0 ? " timer=\(StayLidCore.formatCompactBadge(TimeInterval(rem)))" : "")
            + (lingerRem > 0 ? " linger=\(StayLidCore.formatCompactBadge(TimeInterval(lingerRem)))" : "")
            + (state.autoOffOnLidOpen ? " until_open=1" : "")
            + (cliLeaseLabels.isEmpty ? "" : " leases=\(cliLeaseLabels.count)(\(cliLeaseLabels.joined(separator: ",")))")
        return "OK status=\(phase) battery=\(bat)\(extra)"
    }

    /// Routes wake CLI wire commands using the exact production dispatch policy:
    /// read-only `WAKE_LIST` executes directly; mutating `WAKE_ADD`/`WAKE_CANCEL` execute off-main on `wakeAdminQueue`.
    @discardableResult
    static func routeWakeCommand(
        cmd: String,
        line: String,
        coordinator: ScheduledWakeCoordinator,
        wakeAdminQueue: DispatchQueue,
        reply: @escaping (String) -> Void
    ) -> Bool {
        switch cmd {
        case "WAKE_LIST":
            handleWakeWireCommand(line, coordinator: coordinator, reply: reply)
            return true
        case "WAKE_ADD", "WAKE_CANCEL":
            wakeAdminQueue.async {
                handleWakeWireCommand(line, coordinator: coordinator, reply: reply)
            }
            return true
        default:
            return false
        }
    }

    private func handleCLICommand(_ line: String, reply: @escaping (String) -> Void) {
        let parts = line.split(separator: " ").map(String.init)
        guard let cmd = parts.first?.uppercased() else { reply("ERR empty"); return }
        let isOffIfIdle = (cmd == "OFF" && parts.count >= 2 && parts[1].uppercased() == "IF_IDLE")
        let isPlainOff = (cmd == "OFF" && parts.count == 1)
        let isReadOnly = (cmd == "STATUS" || cmd == "WAKE_LIST")
        if !isReadOnly {
            let allowWhileBusy = isPlainOff || cmd == "WAKE_ADD" || cmd == "WAKE_CANCEL"
            guard canUpdateLoginItem, (allowWhileBusy || !state.isBusy), !manualEnable.isOpen, Alerts.modalDepth == 0 else {
                reply("ERR busy")
                return
            }
        }
        if Self.routeWakeCommand(cmd: cmd, line: line, coordinator: wakeCoordinator, wakeAdminQueue: wakeAdminQueue, reply: reply) {
            return
        }
        switch cmd {
        case "STATUS":
            if parts.count == 2 && parts[1].uppercased() == "JSON" {
                let snap = cliServer.snapshotStatusLeases()
                let json = StatusJSONBuilder.encode(
                    state: state,
                    leases: snap.leases,
                    admissionGeneration: snap.generation,
                    confirmedAC: Power.isConfirmedOnAC,
                    scheduledWakeRecords: wakeCoordinator.reconciledRecords(),
                    now: Date().timeIntervalSince1970,
                    lingerNow: MonotonicClock.continuousNowSeconds()
                )
                reply(json)
                return
            }
            guard parts.count == 1 else { reply("ERR usage"); return }
            reply(Self.formatPlainStatusLine(
                state: state,
                cliLeaseLabels: cliLeaseLabels,
                nowTs: Date().timeIntervalSince1970,
                monoNow: MonotonicClock.continuousNowSeconds()
            ))
        case "ON":
            guard parts.count <= 2 else { reply("ERR usage"); return }
            if let error = cliEnableError() { reply(error); return }
            let onCmd: (whenOn: StayLidEvent, whenOnReply: String, whenOff: StayLidEvent)? = {
                if parts.count == 1 { return (.claimManualHold, "OK on", .requestEnable(safetyConsent: false, timerDuration: nil)) }
                if parts[1].uppercased() == "UNTIL_OPEN" { return (.setAutoOffOnLidOpen(true), "OK until_open", .requestEnable(safetyConsent: false, timerDuration: nil, autoOffOnLidOpen: true)) }
                if let minutes = Int(parts[1]), minutes > 0 {
                    let clamped = min(1440, minutes), dur = TimeInterval(clamped * 60)
                    return (.setTimer(duration: dur), "OK timer=\(clamped)m", .requestEnable(safetyConsent: false, timerDuration: dur))
                }
                return nil
            }()
            guard let spec = onCmd else { reply("ERR usage"); return }
            let wasOn = state.isOn
            dispatch(wasOn ? spec.whenOn : spec.whenOff)
            reply(wasOn ? spec.whenOnReply : "OK accepted")
        case "OFF" where isOffIfIdle:
            Self.handleOffIfIdleCommand(
                parts: parts,
                state: { self.state },
                cliServer: cliServer,
                dispatchCancelLinger: { self.dispatch(.cancelCliLinger) },
                reply: reply
            )
        case "OFF",
             "TOGGLE" where state.isOn:
            guard parts.count == 1 else { reply("ERR usage"); return }
            cliServer.clearCleanGrace()
            if state.isOn || state.isBusy {
                dispatch(.requestDisable)
                reply("OK accepted")
            } else {
                dispatch(.cancelSafetyPause)
                reply("OK off")
            }
        case "TOGGLE":
            guard parts.count == 1 else { reply("ERR usage"); return }
            if let error = cliEnableError() { reply(error); return }
            dispatch(.requestEnable(safetyConsent: false, timerDuration: nil))
            reply("OK accepted")
        case "DIM":
            guard parts.count == 1 else { reply("ERR usage"); return }
            guard backlight.available, Power.lidClosed == false else {
                reply("ERR backlight_unavailable")
                return
            }
            if state.isOn {
                dispatch(.requestManualDim)
                reply(state.manualDimActive && state.backlightDimmed ? "OK dim" : "ERR dim_failed")
            } else {
                if let error = cliEnableError() { reply(error); return }
                dispatch(.requestEnable(safetyConsent: false, timerDuration: nil, manualDim: true))
                reply("OK accepted")
            }
        default: reply("ERR unknown_command")
        }
    }
    func setLanguage(_ lang: AppLanguage) { AppLanguage.current = lang; language = lang; lastIconState = nil; lastTip = nil; refreshStatusBar(); Notifications.registerCategories() }
    private var notificationAuthRequestInFlight = false
    private var notificationAuthRevision: UInt64 = 0

    func refreshNotificationAuthStatus() {
        guard !notificationAuthRequestInFlight else { return }
        notificationAuthRevision &+= 1
        let revision = notificationAuthRevision
        Notifications.queryStatus { [weak self] status in
            guard let self = self, self.notificationAuthRevision == revision,
                  self.notificationAuthState != status else { return }
            self.notificationAuthState = status
        }
    }

    func requestNotificationAuthIfNeeded() {
        guard !notificationAuthRequestInFlight else { return }
        notificationAuthRequestInFlight = true
        notificationAuthRevision &+= 1
        Notifications.requestIfNotDetermined { [weak self] status in
            guard let self = self else { return }
            self.notificationAuthRequestInFlight = false
            if self.notificationAuthState != status { self.notificationAuthState = status }
        }
    }
    private func openSystemSettings(extensionID: String, fallbackURL: String? = nil, fallbackPane: String) {
        surface?.dismiss(animated: false)
        if #available(macOS 13.0, *),
           let url = URL(string: "x-apple.systempreferences:\(extensionID)"),
           NSWorkspace.shared.open(url) { return }
        if let fb = fallbackURL, let url = URL(string: fb), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/\(fallbackPane)"))
    }
    func openNotificationSettings() {
        openSystemSettings(extensionID: "com.apple.Notifications-Settings.extension", fallbackPane: "Notifications.prefPane")
    }
    func openLockScreenSettings() {
        openSystemSettings(extensionID: "com.apple.Lock-Screen-Settings.extension", fallbackURL: "x-apple.systempreferences:com.apple.preference.battery", fallbackPane: "EnergySaver.prefPane")
    }
    func setAppearance(_ mode: AppAppearance) { AppAppearance.current = mode; appearance = mode; NSApp?.appearance = mode.nsAppearance; surface?.applyAppearance(mode); onboardingController?.applyAppearance(mode) }
    func openLoginItemsSettings() {
        surface?.dismiss(animated: false)
        if #available(macOS 13.0, *) { SMAppService.openSystemSettingsLoginItems() }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/Accounts.prefPane")) }
    }

    static func shouldAutoShowOnboarding(onboardingCompleted: Bool, anyRuleAvailable: Bool) -> Bool {
        !onboardingCompleted && !anyRuleAvailable
    }

    static func shouldShowHelperUpgradeCard(
        anyRuleAvailable: Bool,
        expectedDigest: String?,
        hasBundledHelper: Bool,
        helperStatusChecked: Bool,
        helperStatus: WakeHelperVerifyResult,
        dismissedDigest: String?
    ) -> Bool {
        guard anyRuleAvailable, let digest = expectedDigest, hasBundledHelper, helperStatusChecked else { return false }
        switch helperStatus {
        case .verified, .unavailableInBuild: return false
        case .missing, .outdated, .unsafePermissions: return dismissedDigest != digest
        }
    }

    var shouldShowHelperUpgradeCard: Bool {
        Self.shouldShowHelperUpgradeCard(
            anyRuleAvailable: wakeUIHasRule,
            expectedDigest: WakeHelperBuild.expectedSHA256,
            hasBundledHelper: wakeUIHasBundledHelper,
            helperStatusChecked: wakeHelperStatusChecked,
            helperStatus: wakeHelperStatus,
            dismissedDigest: dismissedUpgradeDigest
        )
    }

    func dismissHelperUpgradeCard() {
        guard let digest = WakeHelperBuild.expectedSHA256 else { return }
        dismissedUpgradeDigest = digest
        defaults.set(digest, forKey: "dismissedUpgradeDigest")
    }

    func openOnboarding() {
        guard !privilegedOpInProgress, !onboardingChecklistInProgress, !uninstallInProgress else { return }
        surface?.dismiss(animated: false)
        if let existing = onboardingController {
            existing.show()
            return
        }
        refreshLoginStatusAsync()
        refreshCLIInstallState()
        refreshNotificationAuthStatus()
        wakeUIHasBundledHelper = Privileged.bundledHelperPath != nil
        refreshWakeHelperAndRuleStatus()
        let ctrl = OnboardingWindowController(store: self) { [weak self] in
            self?.defaults.set(true, forKey: "onboardingCompleted")
            self?.onboardingController = nil
        }
        onboardingController = ctrl
        ctrl.show()
    }

    func runOnboardingPreferences(
        requestNotifications: Bool,
        registerLogin: Bool,
        installCLI: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard let controller = onboardingController, canRunPrivilegedOp else {
            completion(false)
            return
        }
        onboardingChecklistInProgress = true
        controller.checklistCompletion = completion

        let finish: (Bool) -> Void = { [weak self, weak controller] succeeded in
            self?.onboardingChecklistInProgress = false
            controller?.finishChecklist(succeeded)
        }
        let runCLI: (Bool) -> Void = { [weak self, weak controller] loginOK in
            guard let self = self, let controller = controller,
                  self.onboardingController === controller else { finish(false); return }
            if installCLI {
                self.installCLIForOnboarding { finish(loginOK && $0.isInstalled) }
            } else {
                finish(loginOK)
            }
        }
        let runLogin: () -> Void = { [weak self, weak controller] in
            guard let self = self, let controller = controller,
                  self.onboardingController === controller else { finish(false); return }
            if registerLogin {
                self.registerLoginItemForOnboarding { runCLI($0 == 1 || $0 == 2) }
            } else {
                runCLI(true)
            }
        }
        if requestNotifications {
            Notifications.requestIfNotDetermined { [weak self] _ in
                self?.refreshNotificationAuthStatus()
                runLogin()
            }
        } else {
            runLogin()
        }
    }

    func completeOnboarding(openPanel: Bool) {
        defaults.set(true, forKey: "onboardingCompleted")
        onboardingController?.close()
        onboardingController = nil
        if openPanel {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.surface?.show()
            }
        }
    }

    func registerLoginItemForOnboarding(completion: @escaping (Int) -> Void) {
        guard #available(macOS 13.0, *), canUpdateLoginItem, !loginItemBusy else {
            completion(loginItemStatus); return
        }
        loginItemBusy = true
        loginQueue.async { [weak self] in
            let svc = SMAppService.mainApp
            let st0 = svc.status
            if st0 != .enabled && st0 != .requiresApproval {
                try? svc.register()
            }
            let st = svc.status
            let m = st == .enabled ? 1 : (st == .requiresApproval ? 2 : 0)
            DispatchQueue.main.async {
                guard let s = self else { completion(m); return }
                s.loginItemBusy = false
                s.loginItemStatus = m
                s.defaults.set(m, forKey: "loginItemStatusCache")
                completion(m)
            }
        }
    }

    func installCLIForOnboarding(completion: @escaping (CLIInstallState) -> Void) {
        guard !cliBusy else { completion(cliInstallState); return }
        cliBusy = true
        cliQueue.async { [weak self] in
            _ = CLIInstaller.install()
            let latest = CLIInstaller.detectState()
            DispatchQueue.main.async {
                guard let s = self else { completion(latest); return }
                s.cliBusy = false
                s.cliStateLoaded = true
                s.cliInstallState = latest
                completion(latest)
            }
        }
    }

    func installOrUpdateWakeHelper(passwordlessWake: Bool? = nil) -> Bool {
        let effectiveMode2 = passwordlessWake ?? (Privileged.passwordlessWakeDigest != nil)
        if let err = runPrivilegedInstall(
            restoreTimers: false,
            passwordlessWake: passwordlessWake,
            installHelper: true,
            prompt: Self.helperInstallAdminPrompt(passwordlessWake: effectiveMode2)
        ) {
            if err != "cancel" { Alerts.ask(L("Wake Helper Setup Failed", "唤醒 Helper 安装失败"), err) }
            return false
        }
        return true
    }

    func setPasswordlessWake(_ enabled: Bool) {
        if let err = runPrivilegedInstall(
            restoreTimers: false,
            passwordlessWake: enabled,
            installHelper: true,
            prompt: Self.helperInstallAdminPrompt(passwordlessWake: enabled)
        ) {
            if err != "cancel" { Alerts.ask(L("Authorization Failed", "授权失败"), err) }
        }
    }
    func quitApp() { surface?.dismiss(animated: false); state.userQuit = true; NSApp.terminate(nil) }
    func cleanupForExit(interactive: Bool) { syncTimer?.invalidate(); syncTimer = nil; uiTimer?.invalidate(); uiTimer = nil; deadlineTimer?.cancel(); deadlineTimer = nil; scheduleTimer?.cancel(); scheduleTimer = nil; disableRetryWork?.cancel(); disableRetryWork = nil; manualDimMonitor.stop(); systemPowerMonitor.stop(); wakeCoordinator.stop(); cliServer.stop(); workQueue.sync {}; dispatch(.exitCleanup(interactive: interactive, beforeCleanupSleepDisabled: Power.sleepDisabledReading)); if Power.sleepConfirmedEnabled { watchdog.disarm() }; Log.flush() }

    func refreshLoginStatusAsync() {
        guard #available(macOS 13.0, *), canUpdateLoginItem, !loginItemBusy else { return }
        loginQueue.async { [weak self] in
            let st = SMAppService.mainApp.status, m = st == .enabled ? 1 : (st == .requiresApproval ? 2 : 0)
            DispatchQueue.main.async { guard let s = self, s.canUpdateLoginItem, !s.loginItemBusy, s.loginItemStatus != m else { return }; s.loginItemStatus = m; s.defaults.set(m, forKey: "loginItemStatusCache") }
        }
    }
    func toggleLoginItem() {
        guard #available(macOS 13.0, *), canUpdateLoginItem, !loginItemBusy else { return }; loginItemBusy = true
        loginQueue.async { [weak self] in
            let svc = SMAppService.mainApp; var needsApproval = false, errMsg: String? = nil
            do { let st = svc.status; if st == .enabled { try svc.unregister() } else { if st != .requiresApproval { try svc.register() }; needsApproval = svc.status == .requiresApproval } } catch { errMsg = error.localizedDescription }
            let st = svc.status, m = st == .enabled ? 1 : (st == .requiresApproval ? 2 : 0)
            DispatchQueue.main.async {
                guard let s = self else { return }; defer { s.loginItemBusy = false }; guard s.canUpdateLoginItem else { return }
                s.loginItemStatus = m; s.defaults.set(m, forKey: "loginItemStatusCache")
                if let e = errMsg { Alerts.ask(L("Failed to Update Launch at Login", "设置开机自动启动失败"), e) }
                else if needsApproval { Alerts.ask(L("Approval Required in System Settings", "需要在系统设置里允许"), L("Please allow 'StayLid' under System Settings → General → Login Items.", "请在「系统设置 → 通用 → 登录项」中允许「StayLid」。")); s.surface?.dismiss(animated: false); SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }
    func refreshWakeHelperAndRuleStatus() {
        wakeUIRefreshGeneration &+= 1
        let generation = wakeUIRefreshGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let bundled = Privileged.bundledHelperPath != nil
            let helper = WakeHelperVerifier.verifyInstalled()
            let rule = Privileged.ruleState
            let hasRule = Privileged.anyRuleAvailable
            DispatchQueue.main.async {
                guard let self = self, self.wakeUIRefreshGeneration == generation else { return }
                if self.ruleState != rule { self.ruleState = rule }
                if self.wakeUIHasRule != hasRule { self.wakeUIHasRule = hasRule }
                if self.wakeUIHasBundledHelper != bundled { self.wakeUIHasBundledHelper = bundled }
                if self.wakeHelperStatus != helper { self.wakeHelperStatus = helper }
                if !self.wakeHelperStatusChecked { self.wakeHelperStatusChecked = true }
            }
        }
    }

    static func firstEnableAdminPrompt(includesHelper: Bool) -> String {
        if includesHelper {
            return L(
                "StayLid needs one-time administrator authorization to install your scoped sleep-toggle sudoers rule ('pmset -a disablesleep 0' and '1' only) and its root-owned Wake Helper at \(WakeHelperShared.helperInstallPath) for scheduled wake or power-on events (2 minutes to 30 days ahead, up to 8 active per account). Scheduled wakes still ask for administrator confirmation unless you turn on passwordless wake in Settings.",
                "StayLid 需要一次管理员授权，以写入仅限你账户的防休眠规则（仅允许 'pmset -a disablesleep 0' 与 '1'）并安装位于 \(WakeHelperShared.helperInstallPath) 的归 root 所有的唤醒 Helper，用于定时唤醒或开机事件（提前 2 分钟至 30 天，单账户最多 8 条活跃预约）。除非你在设置中明确开启免密预约，否则每次预约唤醒仍会要求管理员确认。"
            )
        }
        return L(
            "StayLid needs one-time administrator authorization so toggling awake mode won't ask for your password again. This rule only allows your account to run 'pmset -a disablesleep 0' and '1'.",
            "StayLid 需要配置一次管理员授权，以后开关不再需要输入密码。授权只允许你的账户执行 'pmset -a disablesleep 0' 与 '1' 这两条命令。"
        )
    }

    static func helperInstallAdminPrompt(passwordlessWake: Bool) -> String {
        if passwordlessWake {
            return L(
                "StayLid needs administrator authorization to write your scoped sudoers rule (passwordless 'pmset -a disablesleep 0' and '1'), install or update its root-owned Wake Helper at \(WakeHelperShared.helperInstallPath), and enable passwordless scheduling for wake or power-on events (2 minutes to 30 days ahead, up to 8 active per account). With passwordless wake on, any program running under this account — not only StayLid — can schedule and cancel StayLid wakes without a password.",
                "StayLid 需要管理员授权，以写入仅限你账户的免密规则（免密执行 'pmset -a disablesleep 0' 与 '1'）、安装或更新位于 \(WakeHelperShared.helperInstallPath) 的归 root 所有的唤醒 Helper，并开启免密预约唤醒或开机事件（提前 2 分钟至 30 天，单账户最多 8 条活跃预约）。开启后，当前账户下运行的任何程序（不仅限 StayLid）均可免密预约和取消 StayLid 唤醒。"
            )
        }
        return L(
            "StayLid needs administrator authorization to install or update its root-owned Wake Helper at \(WakeHelperShared.helperInstallPath) for scheduled wake or power-on events (2 minutes to 30 days ahead, up to 8 active per account). After this, your sudoers rule allows only 'pmset -a disablesleep 0' and '1', and each scheduled wake asks for administrator confirmation.",
            "StayLid 需要管理员授权，以安装或更新位于 \(WakeHelperShared.helperInstallPath) 的归 root 所有的唤醒 Helper，用于定时唤醒或开机事件（提前 2 分钟至 30 天，单账户最多 8 条活跃预约）。完成后，免密规则仅允许 'pmset -a disablesleep 0' 与 '1'，每次预约唤醒都会请求管理员确认。"
        )
    }

    @discardableResult
    func runPrivilegedInstall(
        restoreTimers: Bool = false,
        passwordlessWake: Bool? = nil,
        installHelper: Bool = true,
        prompt: String,
        allowInsideManualEnable: Bool = false
    ) -> String? {
        guard !privilegedOpInProgress, !onboardingChecklistInProgress, !uninstallInProgress, !state.terminating, !state.uninstalled,
              (allowInsideManualEnable || !manualEnable.isOpen) else {
            return L("Another authorization operation is already in progress.", "另一项授权操作正在进行中。")
        }
        privilegedOpInProgress = true
        defer {
            let latestRule = Privileged.ruleState
            if ruleState != latestRule { ruleState = latestRule }
            privilegedOpInProgress = false
            refreshWakeHelperAndRuleStatus()
        }
        return Privileged.install(
            restoreTimers: restoreTimers,
            passwordlessWake: passwordlessWake,
            installHelper: installHelper,
            prompt: prompt
        )
    }

    private func enableWithChecks(timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil, autoOffOnLidOpen: Bool = false, manualDim: Bool = false, allowRuleInstall: Bool = true) {
        manualEnable.run(canEnable: { self.canEnableManually }, prepare: { () -> (battery: Bool, thermal: Bool)? in
            if !Privileged.anyRuleAvailable {
                guard allowRuleInstall else { return nil }
                self.surface?.dismiss(animated: false)
                let includesHelper = WakeHelperBuild.expectedSHA256 != nil && Privileged.bundledHelperPath != nil
                if let err = self.runPrivilegedInstall(restoreTimers: false, passwordlessWake: nil, installHelper: true, prompt: Self.firstEnableAdminPrompt(includesHelper: includesHelper), allowInsideManualEnable: true) {
                    if err != "cancel" { Alerts.ask(L("Authorization Failed", "免密配置失败"), err) }; return nil
                }
            }
            guard self.canEnableManually else { return nil }
            var thermalConsent = false
            if self.state.thermalGuardEnabled && Power.thermalLevel == .critical {
                let (r, _) = Alerts.ask(L("Mac Is Critically Hot", "Mac 温度过高"), L("Thermal pressure is currently critical. If you enable StayLid anyway, Overheat Pause won't trigger again until your Mac cools below Critical.", "当前系统温度处于「过热」状态。如果仍然开启，过热暂停将在温度降至「过热」以下后才会重新生效。"), buttons: [L("Enable Anyway", "仍然开启"), L("Cancel", "取消")], style: .warning)
                guard r == .alertFirstButtonReturn, self.canEnableManually else { return nil }; thermalConsent = true
            }
            guard let b = Power.battery(), b.onBattery, self.state.batteryThreshold > 0, (self.state.isAcOnly || b.percent <= self.state.batteryThreshold) else { return (false, thermalConsent) }
            let title = self.state.isAcOnly ? L("Running on Battery (AC Only)", "当前未接电源（仅插电模式）") : L("Battery is at \(b.percent)%", "电量只剩 \(b.percent)%")
            let body = self.state.isAcOnly ? L("StayLid is set to AC Only. If you enable it anyway, it won't auto-pause on battery until you reconnect power.", "StayLid 当前设为仅插电运行。如果仍然开启，这次不会因使用电池而自动暂停，直到重新接通电源。")
                : L("Low-battery protection is set to \(self.state.batteryThreshold)%. If you enable StayLid anyway, it won't auto-pause for low battery until you plug in or charge above \(self.state.batteryThreshold)%.", "低电量保护设为 \(self.state.batteryThreshold)%。如果仍然开启，这次不会因为电量低而自动暂停，直到接上电源或电量回到 \(self.state.batteryThreshold)% 以上。")
            guard Alerts.ask(title, body, buttons: [L("Enable Anyway", "仍然开启"), L("Cancel", "取消")]).0 == .alertFirstButtonReturn else { return nil }
            return (true, thermalConsent)
        }, submit: { self.dispatch(.requestEnable(safetyConsent: $0.battery, timerDuration: timerDuration, timerDeadline: timerDeadline, thermalConsent: $0.thermal, autoOffOnLidOpen: autoOffOnLidOpen, manualDim: manualDim)) })
    }
    private var allNeverNotice: String { L("\n\nYour display, system, and disk sleep timers are all set to 'Never', likely left over from a legacy tool (macOS defaults: 2 min on battery, 10 min on AC).", "\n\n检测到显示器、系统和硬盘睡眠时间都是「永不」，很可能是旧版留下的。（macOS 默认：用电池 2 分钟、接电源 10 分钟关显示器。）") }
    static func needsUninstallHelperRecovery(verifyResult: WakeHelperVerifyResult, ruleState: Privileged.RuleState) -> Bool {
        if case .verified(let installedDigest) = verifyResult {
            // B10: a Mode 2 rule pinned to another digest fails closed (wake_rule_outdated); one reinstall re-pins it.
            if case .pmsetPlusWake(let ruleDigest) = ruleState, ruleDigest != installedDigest { return true }
            return false
        }
        return true
    }

    func uninstallApp() {
        guard canUpdateLoginItem, !loginItemBusy, !manualEnable.isOpen, !onboardingChecklistInProgress else { return }; uninstallInProgress = true
        surface?.dismiss(animated: false); let allNever = Power.legacyTimers() == .allNever
        var msg = L("This will:\n• Disable StayLid and restore normal sleep\n• Cancel your scheduled StayLid wakes (in the default mode, one administrator prompt per wake)\n• Remove your sudoers rule, and the Wake Helper if no other account on this Mac still uses it (requires admin password)\n• Delete StayLid logs and preferences\n• Move StayLid.app to Trash\n\nThis action cannot be undone.", "将执行以下操作：\n• 关闭 StayLid，恢复系统正常休眠\n• 取消你已预约的 StayLid 唤醒（默认模式下每条预约需要一次管理员确认）\n• 删除你的免密配置，并在本机没有其他账户使用时删除唤醒 Helper（需要管理员密码）\n• 删除本 App 的日志和偏好设置\n• 把 StayLid 移到废纸篓\n\n此操作不可撤销。")
        if allNever { msg += allNeverNotice }
        if Privileged.legacyRulePresent { msg += L("\n\nThe legacy nosleep-mac rule (/etc/sudoers.d/nosleep) will also be removed. If nosleep-mac v1.6 or older is still used on this Mac, it will need to be authorized again.", "\n\n同时会删除旧版 nosleep-mac 的免密配置（/etc/sudoers.d/nosleep）。如果这台 Mac 上还在使用 nosleep-mac v1.6 或更早版本，需要重新授权。") }
        let (resp, restoreTimers) = Alerts.ask(L("Uninstall StayLid?", "确认卸载 StayLid？"), msg, buttons: [L("Uninstall", "确认卸载"), L("Cancel", "取消")], style: .critical, checkbox: allNever ? (L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间"), Privileged.legacyRulePresent) : nil)
        guard resp == .alertFirstButtonReturn else { uninstallInProgress = false; return }
        startUninstallWakeCancel(restoreTimers: restoreTimers, allowHelperRecovery: true)
    }

    private func startUninstallWakeCancel(restoreTimers: Bool, allowHelperRecovery: Bool) {
        // Run wake inventory check & interactive wake cancellation off-main so AC loss, thermal, and expiry callbacks never stall.
        wakeAdminQueue.async { [weak self] in
            guard let self = self else { return }
            if allowHelperRecovery,
               self.wakeCoordinator.hasOwnedWakesToCancel(),
               WakeHelperBuild.expectedSHA256 != nil,
               Privileged.bundledHelperPath != nil {
                if Self.needsUninstallHelperRecovery(verifyResult: WakeHelperVerifier.verifyInstalled(), ruleState: Privileged.ruleState) {
                    DispatchQueue.main.async {
                        self.offerUninstallHelperRecovery(restoreTimers: restoreTimers)
                    }
                    return
                }
            }
            let wakeRes = self.wakeCoordinator.cancelAllWakes()
            DispatchQueue.main.async {
                self.continueUninstallAfterWakeCancel(wakeRes, restoreTimers: restoreTimers)
            }
        }
    }

    /// Security spec B10: if scheduled wakes exist for this account and the Wake Helper is missing/outdated,
    /// offer a single-prompt helper reinstall so uninstall never dead-ends.
    private func offerUninstallHelperRecovery(restoreTimers: Bool) {
        guard !state.terminating, !state.uninstalled else { uninstallInProgress = false; return }
        let (resp, _) = Alerts.ask(
            L("Wake Helper Needed to Cancel Scheduled Wakes", "需要先恢复唤醒 Helper 以取消定时唤醒"),
            L("StayLid found scheduled wake event(s) for your account, but the root Wake Helper at \(WakeHelperShared.helperInstallPath) is missing, outdated, or no longer matches your passwordless rule. Reinstall the helper once so StayLid can cancel those wakes before uninstalling.", "检测到当前账户仍有待触发的定时唤醒事件，但位于 \(WakeHelperShared.helperInstallPath) 的 root 唤醒 Helper 缺失、版本过旧，或与你的免密规则不再匹配。请先重新安装一次该 Helper，以便卸载前安全取消这些唤醒。"),
            buttons: [L("Reinstall Helper & Continue", "重新安装并继续卸载"), L("Cancel", "取消")],
            style: .warning
        )
        guard resp == .alertFirstButtonReturn else { uninstallInProgress = false; return }
        if let err = Privileged.install(
            restoreTimers: false,
            passwordlessWake: nil,
            installHelper: true,
            prompt: Self.helperInstallAdminPrompt(passwordlessWake: Privileged.passwordlessWakeDigest != nil)
        ) {
            uninstallInProgress = false
            if err != "cancel" { Alerts.ask(L("Uninstall Failed", "卸载失败"), err) }
            return
        }
        startUninstallWakeCancel(restoreTimers: restoreTimers, allowHelperRecovery: false)
    }

    private func continueUninstallAfterWakeCancel(_ wakeRes: Result<[ScheduledWakeRecord], WakeScheduleError>, restoreTimers: Bool) {
        defer { uninstallInProgress = false }
        guard !state.terminating, !state.uninstalled else { return }
        if case .failure(let error) = wakeRes {
            Alerts.ask(L("Uninstall Failed", "卸载失败"), error.wireCode)
            return
        }
        workQueue.sync {}; let fm = FileManager.default
        if fm.fileExists(atPath: Privileged.rulePath) || Privileged.legacyRulePresent || fm.fileExists(atPath: WakeHelperShared.helperInstallPath) || !Power.sleepConfirmedEnabled || restoreTimers {
            if let err = Privileged.runAsAdmin(Privileged.uninstallScript(restoreTimers: restoreTimers), prompt: L("StayLid needs authorization to remove its sudoers rule, clean up the Wake Helper if no other user needs it, and restore normal sleep.", "StayLid 需要管理员授权以删除免密配置、在无其他账户使用时清理唤醒 Helper，并恢复系统休眠。")) { if err != "cancel" { Alerts.ask(L("Uninstall Failed", "卸载失败"), err) }; return }
            Privileged.invalidateRuleCache()
        }
        let ruleGone = !fm.fileExists(atPath: Privileged.rulePath)
        guard ruleGone else { Alerts.ask(L("Uninstall Failed", "卸载失败"), L("The sudoers rule file was not removed: \(Privileged.rulePath)", "免密配置文件没有删除：\(Privileged.rulePath)")); return }
        dispatch(.uninstallCommit(sleepConfirmedEnabled: Power.sleepConfirmedEnabled, ruleRemoved: ruleGone)); guard state.uninstalled else { return }
        for i in 1...10 where backlight.isDimmed && !backlight.restore(wakeDisplay: Power.lidClosed != true) { if i < 10 { Thread.sleep(forTimeInterval: 0.3) } }
        if backlight.isDimmed { Alerts.ask(L("Could Not Restore Brightness", "屏幕亮度没能自动恢复"), L("If your built-in display looks dark, press the brightness keys on your keyboard.", "如果屏幕很暗或是黑的，请按键盘上的亮度键调亮。")) }
        let finish = { [self] in
            surface?.dismiss(animated: false); cliServer.stop(); cliQueue.sync { CLIInstaller.uninstall() }
            if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }; Log.removeAll()
            _ = unlink(CLIProtocol.supportDir.appendingPathComponent(".cli.sock.lock").path)
            _ = unlink(ScheduledWakeStore.defaultStoreURL.path)
            _ = rmdir(CLIProtocol.supportDir.path)
            let url = Bundle.main.bundleURL
            NSWorkspace.shared.recycle([url]) { _, err in DispatchQueue.main.async { if err != nil { Alerts.ask(L("Cleanup Complete", "清理完成"), L("System settings were restored. Please drag StayLid.app to Trash manually:\n\(url.path)", "系统设置已恢复，请手动将 StayLid 拖到废纸篓：\n\(url.path)")) }; NSApp.terminate(nil) } }
        }
        if #available(macOS 13.0, *) { loginQueue.async { try? SMAppService.mainApp.unregister(); DispatchQueue.main.async(execute: finish) } } else { finish() }
    }
    private func offerSecurityUpgrade() {
        guard Privileged.legacyRulePresent, canRunPrivilegedOp else { return }; let timers = Power.legacyTimers()
        let includesHelper = WakeHelperBuild.expectedSHA256 != nil && Privileged.bundledHelperPath != nil
        var msg = L("A legacy sudoers rule (/etc/sudoers.d/nosleep) was found that allows any user on this Mac to run any pmset command without a password.\n\nStayLid uses a scoped per-user rule that allows only your account to toggle 'pmset -a disablesleep 0/1'. Upgrading removes the legacy rule; other accounts on this Mac that still use the old app will need to authorize again.", "检测到旧版免密配置（/etc/sudoers.d/nosleep），它允许这台 Mac 上的任何账户免密执行 pmset 的所有功能。\n\nStayLid 仅允许你的账户执行 'pmset -a disablesleep 0/1' 这两条命令。升级会删除旧版配置；这台 Mac 上其他账户如果还在用旧版，需要各自重新授权。")
        if timers == .allNever { msg += allNeverNotice } else if timers == .v16Off { msg += L("\n\nYour battery display sleep timer is set to 10 minutes, possibly overridden by a legacy tool (macOS default: 2 min).", "\n\n检测到用电池时关显示器的时间是 10 分钟，可能是旧版关闭时统一设置的（macOS 默认 2 分钟）。") }
        let (resp, restore) = Alerts.ask(L("Tighten Legacy Sudoers Rule (Recommended)", "收紧旧版免密配置（建议）"), msg, buttons: [L("Upgrade", "升级"), L("Later", "以后再说")], checkbox: timers != .none ? (L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间"), timers == .allNever) : nil)
        guard resp == .alertFirstButtonReturn else { defaults.set(Date().timeIntervalSince1970, forKey: "upgradeDeclinedAt"); return }
        if let err = runPrivilegedInstall(restoreTimers: timers != .none && restore, passwordlessWake: nil, installHelper: true, prompt: (includesHelper && Privileged.passwordlessWakeDigest != nil) ? Self.helperInstallAdminPrompt(passwordlessWake: true) : Self.firstEnableAdminPrompt(includesHelper: includesHelper)) { if err != "cancel" { Alerts.ask(L("Upgrade Failed", "升级失败"), err) } }
        else { defaults.removeObject(forKey: "upgradeDeclinedAt") }
    }
    func refreshStatusBar() {
        guard let btn = statusItem.button else { return }
        let next: OwlIcon.State = state.isOn ? .on : (state.isPaused ? .paused : .off)
        let line1 = state.isOn ? (state.deadline.map { let t = Pal.clockFmt.string(from: Date(timeIntervalSince1970: $0)); return L("StayLid: Active (off at \(t))", "StayLid：运行中（\(t) 关闭）") } ?? L("StayLid: Active", "StayLid：运行中"))
            : (state.pausedForThermal ? L("StayLid: Paused (overheating)", "StayLid：已暂停（过热）") : (state.pausedForLowBattery ? (state.isAcOnly ? L("StayLid: Paused (unplugged)", "StayLid：已暂停（未接电源）") : L("StayLid: Paused (low battery)", "StayLid：已暂停（电量低）")) : L("StayLid: Off", "StayLid：已关闭")))
        let tip = line1 + "\n" + L("Right-click or ⌥-click to toggle", "右键或 ⌥ 点按可快速开关")
        if lastIconState != next { lastIconState = next; btn.image = OwlIcon.menuBarImage(state: next, desc: line1) }
        if lastTip != tip { lastTip = tip; btn.toolTip = tip; btn.image?.accessibilityDescription = line1 }
        let badge: String = {
            guard showBadgeInMenuBar && state.isOn else { return "" }
            if let dl = state.deadline {
                let r = dl - now.timeIntervalSince1970
                return r > 0 ? " " + StayLidCore.formatCompactBadge(r) : ""
            }
            if let ldl = state.cliLingerDeadline {
                let r = ldl - MonotonicClock.continuousNowSeconds()
                return r > 0 ? " " + StayLidCore.formatCompactBadge(r) : ""
            }
            return ""
        }()
        if lastBadge != badge { lastBadge = badge; btn.attributedTitle = NSAttributedString(string: badge, attributes: Self.badgeAttrs) }
    }
    private func cleanupLegacyTmp() {
        let fm = FileManager.default, owned: (String) -> Bool = { ((try? fm.attributesOfItem(atPath: $0))?[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() }
        if owned("/tmp/nosleep_lidwatch.sh") || owned("/tmp/nosleep_lidwatch.pid") { run("/usr/bin/pkill", ["-U", "\(getuid())", "-x", "-f", "/bin/bash /tmp/nosleep_lidwatch.sh"]) }
        if owned("/tmp/nosleep_brightness"), owned("/tmp/nosleep_brightness_cache"), (try? String(contentsOfFile: "/tmp/nosleep_brightness", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "off",
           let c = try? String(contentsOfFile: "/tmp/nosleep_brightness_cache", encoding: .utf8), let v = Float(c.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite { backlight.markDimmed(saved: min(max(v, 0), 1), display: backlight.builtinDisplay() ?? 1) }
        for p in ["/tmp/nosleep_lidwatch.sh", "/tmp/nosleep_lidwatch.pid", "/tmp/nosleep_lidwatch.lock", "/tmp/nosleep_brightness", "/tmp/nosleep_brightness_cache", "/tmp/nosleep_menulet.log", "/tmp/nosleep_debug.log"] where owned(p) { try? fm.removeItem(atPath: p) }
    }
    private func showKindAlert(_ k: AlertKind) {
        let p: (String, String) = { switch k {
        case .enableFailed: return (L("Failed to Enable", "开启失败"), L("Could not update system sleep settings. Try 'Uninstall', then reinstall StayLid and authorize once more.\n\nLog: \(Log.url.path)", "无法修改系统休眠设置。请尝试「卸载」后重新安装 StayLid，再授权一次。\n\n日志：\(Log.url.path)"))
        case .disableFailed: return (L("Failed to Disable", "关闭失败"), L("Could not restore normal sleep. You can run this in Terminal:\nsudo pmset -a disablesleep 0", "无法恢复系统休眠设置。可以在终端执行：\nsudo pmset -a disablesleep 0"))
        case .sleepStillDisabled: return (L("Sleep Is Still Disabled", "电脑仍处于「不休眠」状态"), L("Could not restore normal sleep. Relaunch StayLid to turn it off, or run this in Terminal:\nsudo pmset -a disablesleep 0", "没能恢复正常休眠。可以重新打开 StayLid 再关闭，或在终端执行：\nsudo pmset -a disablesleep 0"))
        case .uninstallFailedSleep: return (L("Uninstall Failed", "卸载失败"), L("Could not confirm that normal sleep was restored. StayLid is still installed.", "无法确认系统已恢复正常休眠。StayLid 尚未卸载。"))
        } }(); Alerts.ask(p.0, p.1)
    }
    private func sendNotification(_ k: NotifyKind) {
        let p: (String, String) = { switch k {
        case .lowBatteryPaused(let pct, let ac): return ac ? (L("Paused — Power Disconnected", "已断开电源，已暂停"), L("StayLid is set to run only while plugged in. It resumes when you reconnect power.", "StayLid 设为仅插电运行，重新接通电源后会自动恢复。")) : (L("Low Battery (Paused)", "电量低（已暂停）"), pct.map { L("Battery is at \($0)%. StayLid is paused and auto-resumes when plugged in or charged to \(self.state.batteryResumePercent)%.", "当前电量 \($0)%，StayLid 已暂停；接通电源或电量回到 \(self.state.batteryResumePercent)% 后将自动重新开启") } ?? L("Unable to read battery status. StayLid remains paused until power recovers.", "暂时无法读取电池状态，StayLid 保持暂停；接通电源或电量恢复后将自动重新开启"))
        case .lowBatteryOff: return (L("Low Battery", "电量低"), L("StayLid turned off to protect your battery.", "StayLid 已自动关闭，避免电池耗尽"))
        case .thermalPaused: return (L("Paused — Mac Is Overheating", "过热，已暂停"), L("StayLid paused because thermal pressure is Critical. It resumes automatically once thermal pressure drops to Fair or lower.", "系统温度达到「过热」，StayLid 已暂停；降到「偏热」或更低后会自动重新开启。"))
        case .thermalOff: return (L("Mac Overheating", "Mac 过热"), L("StayLid turned off to let your Mac cool down.", "StayLid 已自动关闭，让 Mac 降温。"))
        case .timerEnded: return (L("Timer Ended", "定时已结束"), L("StayLid turned off automatically. Normal sleep restored.", "StayLid 已自动关闭，电脑恢复正常休眠"))
        case .timerOffFailed: return (L("Auto-Off Failed", "定时关闭失败"), L("Will retry every 30 seconds.", "将每 30 秒重试一次"))
        case .missingRule: return (L("StayLid Did Not Auto-Resume", "StayLid 未自动恢复"), L("Authorization rule is missing. Please re-enable StayLid from the menu bar.", "缺少免密配置，请点击菜单栏重新开启"))
        case .autoResumed(let fp, _): return fp == .thermal ? (L("StayLid Resumed", "StayLid 已恢复"), L("Overheat Pause has cleared. StayLid is active again.", "过热暂停已解除，StayLid 已重新开启。")) : (L("StayLid Auto-Resumed", "StayLid 已自动恢复"), L("Low-Battery Pause has cleared. StayLid is active again.", "低电量暂停已解除，StayLid 已重新开启。"))
        case .autoResumeFailed(let fp): return (L("StayLid Failed to Auto-Resume", "StayLid 未能自动恢复"), fp == .thermal ? L("Overheat Pause cleared, but StayLid failed to re-enable. Please enable it manually.", "过热暂停已解除，但重新开启失败，请点击菜单栏图标手动开启。") : (fp == .battery ? L("Low-Battery Pause cleared, but StayLid failed to re-enable. Please enable it manually.", "低电量暂停已解除，但重新开启失败，请点击菜单栏图标手动开启。") : L("Could not turn StayLid back on automatically. Please enable StayLid manually.", "自动恢复失败，请点击菜单栏图标重新开启。")))
        case .externallyDisabled: return (L("StayLid Disabled", "StayLid 已关闭"), L("System sleep settings were restored externally.", "检测到系统休眠设置被外部恢复为正常休眠"))
        case .unplugReminder(let pct): return (L("StayLid Is Still Active (\(pct)%)", "StayLid 仍在运行（电量 \(pct)%）"), L("Power adapter disconnected. Turn off StayLid before putting your Mac in a bag.", "已拔掉电源。装包出门前记得关闭 StayLid，避免合盖在包内发热。"))
        } }()
        guard Notifications.available else { return }
        let c = UNMutableNotificationContent(); c.title = p.0; c.body = p.1
        if Notifications.shouldPlaySound(k) { c.sound = .default }
        if case .unplugReminder = k { c.categoryIdentifier = CLIProtocol.unplugCategoryID }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { _ in }
    }
}

