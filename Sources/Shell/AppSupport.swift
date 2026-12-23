enum Assets { static let appIcon: NSImage = (Bundle.main.path(forResource: "AppIcon", ofType: "icns").flatMap(NSImage.init(contentsOfFile:))) ?? NSApp.applicationIconImage ?? OwlIcon.menuBarImage(state: .on, desc: "StayLid") }

enum OwlIcon {
    enum State: Equatable, CaseIterable { case on, off, paused }
    static let on24 = render(state: .on, size: 24), off24 = render(state: .off, size: 24), paused24 = render(state: .paused, size: 24)
    private static let menu18: [State: NSImage] = [.on: render(state: .on, size: 18), .off: render(state: .off, size: 18), .paused: render(state: .paused, size: 18)]
    static func glyph(_ s: State) -> NSImage { s == .on ? on24 : (s == .paused ? paused24 : off24) }
    static func menuBarImage(state: State, desc: String) -> NSImage { let img = menu18[state]!; img.accessibilityDescription = desc; return img }
    private static func render(state: State, size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState(); defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.minX, y: rect.minY); ctx.scaleBy(x: rect.width / 18, y: rect.height / 18); ctx.translateBy(x: 0, y: -0.45)
            NSColor.black.set(); let body = NSBezierPath(); body.move(to: NSPoint(x: 9, y: 15.2))
            for (to, c1, c2) in [
                (NSPoint(x: 15, y: 16.4), NSPoint(x: 11.4, y: 15.2), NSPoint(x: 13.6, y: 15.8)), (NSPoint(x: 15.3, y: 11.6), NSPoint(x: 15.7, y: 15), NSPoint(x: 15.6, y: 13)),
                (NSPoint(x: 15.6, y: 6.4), NSPoint(x: 16.2, y: 10.2), NSPoint(x: 16.3, y: 8.2)), (NSPoint(x: 9, y: 1.8), NSPoint(x: 14.8, y: 3.4), NSPoint(x: 12.2, y: 1.8)),
                (NSPoint(x: 2.4, y: 6.4), NSPoint(x: 5.8, y: 1.8), NSPoint(x: 3.2, y: 3.4)), (NSPoint(x: 2.7, y: 11.6), NSPoint(x: 1.7, y: 8.2), NSPoint(x: 1.8, y: 10.2)),
                (NSPoint(x: 3, y: 16.4), NSPoint(x: 2.4, y: 13), NSPoint(x: 2.3, y: 15)), (NSPoint(x: 9, y: 15.2), NSPoint(x: 4.4, y: 15.8), NSPoint(x: 6.6, y: 15.2)),
            ] as [(NSPoint, NSPoint, NSPoint)] { body.curve(to: to, controlPoint1: c1, controlPoint2: c2) }; body.close()
            let beak: (CGFloat, CGFloat) -> Void = { t, w in let b = NSBezierPath(); b.move(to: NSPoint(x: 9, y: t)); b.line(to: NSPoint(x: 9 + w, y: (t + 6.8) / 2)); b.line(to: NSPoint(x: 9, y: 6.8)); b.line(to: NSPoint(x: 9 - w, y: (t + 6.8) / 2)); b.close(); b.fill() }
            if state == .on {
                body.fill(); NSGraphicsContext.current?.compositingOperation = .destinationOut
                for x in [4.2, 9.6] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: x, y: 9, width: 4.2, height: 4.2)).fill() }
                beak(9.4, 1.0); NSGraphicsContext.current?.compositingOperation = .sourceOver
                for x in [5.5, 10.9] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: x, y: 10.3, width: 1.6, height: 1.6)).fill() }
            } else {
                body.lineWidth = 1.4; body.lineJoinStyle = .round; body.stroke(); beak(9.0, 0.9)
                for cx in [6.2, 11.8] as [CGFloat] {
                    let p = NSBezierPath(); p.lineWidth = 1.4; p.lineCapStyle = .round
                    if state == .off { p.move(to: NSPoint(x: cx - 1.7, y: 11.2)); p.curve(to: NSPoint(x: cx + 1.7, y: 11.2), controlPoint1: NSPoint(x: cx - 0.8, y: 9.8), controlPoint2: NSPoint(x: cx + 0.8, y: 9.8)) }
                    else { p.move(to: NSPoint(x: cx - 1.6, y: 10.8)); p.line(to: NSPoint(x: cx + 1.6, y: 10.8)) }
                    p.stroke()
                }
            }; return true
        }; img.isTemplate = true; return img
    }
}

final class TickClock: ObservableObject { @Published var now = Date() }

enum NotificationAuthState: Equatable {
    case unknown, notDetermined, authorized, denied
}

enum Notifications {
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func shouldPlaySound(_ kind: NotifyKind) -> Bool {
        switch kind {
        case .unplugReminder, .lowBatteryPaused, .lowBatteryOff, .thermalPaused, .thermalOff:
            return true
        case .timerEnded, .timerOffFailed, .missingRule, .autoResumed, .autoResumeFailed, .externallyDisabled:
            return false
        }
    }

    static func makeUnplugCategory() -> UNNotificationCategory {
        let turnOffAct = UNNotificationAction(identifier: CLIProtocol.actionTurnOffID, title: L("Turn Off StayLid", "关闭 StayLid"), options: [])
        let keepAct = UNNotificationAction(identifier: CLIProtocol.actionKeepAwakeID, title: L("Keep Awake", "继续保持"), options: [])
        return UNNotificationCategory(
            identifier: CLIProtocol.unplugCategoryID,
            actions: [turnOffAct, keepAct],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: L("Power disconnected — StayLid is still active", "已拔掉电源 — StayLid 仍在运行"),
            options: [.hiddenPreviewsShowTitle]
        )
    }

    static func registerCategories() {
        guard available else { return }
        UNUserNotificationCenter.current().setNotificationCategories([makeUnplugCategory()])
    }

    static func mapStatus(_ status: UNAuthorizationStatus) -> NotificationAuthState {
        switch status {
        case .authorized, .provisional: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    static func queryStatus(_ completion: @escaping (NotificationAuthState) -> Void) {
        guard available else { DispatchQueue.main.async { completion(.unknown) }; return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let mapped = mapStatus(settings.authorizationStatus)
            DispatchQueue.main.async { completion(mapped) }
        }
    }

    static func requestIfNotDetermined(_ completion: ((NotificationAuthState) -> Void)? = nil) {
        guard available else { DispatchQueue.main.async { completion?(.unknown) }; return }
        let nc = UNUserNotificationCenter.current()
        nc.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            if status == .notDetermined {
                nc.requestAuthorization(options: [.alert, .sound]) { _, _ in
                    queryStatus { completion?($0) }
                }
            } else {
                let mapped = mapStatus(status)
                DispatchQueue.main.async { completion?(mapped) }
            }
        }
    }
}

enum StatusJSONBuilder {
    static func encode(
        state: StayLidState,
        leases: [CLIServer.LeaseSnapshot],
        admissionGeneration: UInt64,
        confirmedAC: Bool,
        scheduledWakes: [[String: Any]] = [],
        scheduledWakeRecords: [(record: ScheduledWakeRecord, osPresent: Bool?)]? = nil,
        version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0",
        now: TimeInterval = Date().timeIntervalSince1970,
        lingerNow: TimeInterval? = nil
    ) -> String {
        let legacyWakes: Data?
        if scheduledWakeRecords == nil && !scheduledWakes.isEmpty {
            guard JSONSerialization.isValidJSONObject(scheduledWakes),
                  let data = try? JSONSerialization.data(withJSONObject: scheduledWakes, options: [.sortedKeys]) else {
                return #"{"error":"encode_failed","schema_version":1}"#
            }
            legacyWakes = data
        } else {
            legacyWakes = nil
        }
        let statusStr = state.isOn ? "active" : (state.pausedForLowBattery ? "paused:battery" : (state.pausedForThermal ? "paused:thermal" : "off"))
        let displayPhaseStr: String
        switch state.displayPhase {
        case .off: displayPhaseStr = "off"; case .turningOn: displayPhaseStr = "turning_on"; case .on: displayPhaseStr = "on"
        case .turningOff: displayPhaseStr = "turning_off"; case .pausedBattery: displayPhaseStr = "paused_battery"; case .pausedThermal: displayPhaseStr = "paused_thermal"
        }
        let thermalStr: String
        switch state.thermal { case .nominal: thermalStr = "nominal"; case .fair: thermalStr = "fair"; case .serious: thermalStr = "serious"; case .critical: thermalStr = "critical" }
        func remainingSeconds(_ deadline: TimeInterval, since clock: TimeInterval) -> Int? {
            let delta = (deadline - clock).rounded(.up)
            guard delta.isFinite else { return nil }
            return Int(exactly: max(0, delta))
        }
        let lingerRem = state.cliLingerDeadline.flatMap { remainingSeconds($0, since: lingerNow ?? now) } ?? 0
        let timerRem = state.deadline.flatMap { remainingSeconds($0, since: now) }
        let wantsAwake = state.userHeld || state.scheduleHeldWindowID != nil || !leases.isEmpty || state.isCliLingering || state.wakeHoldCanKeepAwake
        let wakeCap = (scheduledWakeRecords?.count ?? scheduledWakes.count) * 220
        return FastJSONWriter.object(capacity: 512 + leases.count * 160 + wakeCap) { w in
            w.field("admission_generation", admissionGeneration)
            w.key("battery"); w.beginObject()
            w.field("ac_only", state.isAcOnly); w.field("confirmed_ac", confirmedAC)
            w.field("is_charging", state.battery?.isCharging); w.field("on_battery", state.battery?.onBattery)
            w.field("percent", state.battery?.percent); w.field("threshold", state.batteryThreshold)
            w.endObject()
            w.field("clamshell_causes_sleep", state.clamshellCausesSleep)
            w.field("coverage_incomplete", leases.contains(where: { $0.coverageIncomplete }))
            w.key("disable_recovery")
            if let reason = state.ownerlessDisableFailedReason {
                w.beginObject()
                w.field("attempt", state.disableRetryAttempt); w.field("reason", reason.rawValue)
                w.field("retry_in_sec", state.disableRetryAt.flatMap { remainingSeconds($0, since: now) })
                w.endObject()
            } else { w.null() }
            w.field("display_phase", displayPhaseStr)
            w.key("leases"); w.beginArray(); for s in leases { s.writeJSON(to: &w) }; w.endArray()
            w.field("lid_closed", state.lidClosed)
            w.field("linger_remaining_sec", lingerRem)
            w.key("owners"); w.beginObject()
            w.field("cli_leases", leases.count); w.field("cli_lingering", state.isCliLingering)
            w.field("schedule_active", state.scheduleHeldWindowID != nil)
            w.field("user_held", state.userHeld); w.field("wake_hold", state.wakeHoldActive)
            w.endObject()
            w.field("rule_available", state.ruleAvailable)
            w.field("safety_pause", state.pauseReason?.rawValue)
            w.field("scheduled_wake_allow_battery", state.allowScheduledWakeOnBattery)
            w.field("scheduled_wake_min_battery", state.scheduledWakeMinBattery)
            w.field("scheduled_wake_stop_on_serious_thermal", state.scheduledWakeStopOnSeriousThermal)
            w.key("scheduled_wakes")
            if let legacyWakes = legacyWakes {
                w.writeSerializedJSON(legacyWakes)
            } else {
                w.beginArray()
                if let records = scheduledWakeRecords {
                    for item in records { item.record.writeJSON(to: &w, osPresent: item.osPresent) }
                }
                w.endArray()
            }
            w.field("schema_version", 1)
            w.field("status", statusStr)
            w.key("thermal"); w.beginObject()
            w.field("guard_enabled", state.thermalGuardEnabled); w.field("level", thermalStr)
            w.endObject()
            w.field("timer_remaining_sec", timerRem)
            w.field("until_open", state.autoOffOnLidOpen)
            w.field("version", version)
            w.field("wants_awake", wantsAwake)
        }
    }
}

