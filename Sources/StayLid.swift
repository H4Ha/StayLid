// ============================================================
//  StayLid v1.0.0 — Pure-Swift macOS Menu Bar Utility
//
//  Features:
//    - Lightweight menu bar app (LSUIElement, no Dock icon)
//    - Toggle lid-closed awake mode via `pmset disablesleep` + IOPMAssertion
//    - Event-driven IOKit lid watcher + in-process DisplayServices backlight control
//    - Auto-off countdown timers (30m / 1h / 2h / 4h / 8h), persisted across restarts
//    - Low-battery protection: auto-pause on battery, auto-resume on power/recovery (+5% hysteresis)
//    - Auto-restore after macOS restart, logout, or app upgrade
//    - Bilingual UI (English / 简体中文) with system-default & manual switching
//    - Launch at Login (macOS 13+, SMAppService)
//    - Clean one-click Uninstall (restores sleep, removes sudoers/logs/prefs, trashes app)
//
//  Build: ./scripts/build.sh [dmg]
//  Tests: ./scripts/test.sh
//
//  Author: H4Ha (MIT License)
//  Based on: 1073020318-cell/nosleep-mac (MIT License, © 2026 龙皇)
// ============================================================

import Cocoa
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

// ============================================================
// MARK: - Localization (Auto System / English / 简体中文)
// ============================================================

enum AppLanguage: String, CaseIterable {
    case system
    case en
    case zh

    static let key = "appLanguage"

    static var current: AppLanguage {
        get {
            guard let raw = UserDefaults.standard.string(forKey: key),
                  let lang = AppLanguage(rawValue: raw) else { return .system }
            return lang
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: key)
            }
        }
    }

    static var resolved: AppLanguage {
        switch current {
        case .en: return .en
        case .zh: return .zh
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("zh") ? .zh : .en
        }
    }
}

func L(_ en: String, _ zh: String) -> String {
    AppLanguage.resolved == .zh ? zh : en
}

// ============================================================
// MARK: - Logging (~/Library/Logs/StayLid.log, rotates at 512 KB)
// ============================================================

enum Log {
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("StayLid.log")
    }()
    private static let queue = DispatchQueue(label: "staylid.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    static var disabled = false

    static func write(_ message: String) {
        let now = Date()
        queue.async {
            guard !disabled else { return }
            let line = "[\(formatter.string(from: now))] \(message)\n"
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 512 * 1024 {
                let old = url.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            let data = Data(line.utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Synchronously flush pending log entries (call before exit)
    static func flush() { queue.sync {} }

    /// Delete logs and stop further writes during uninstall
    static func removeAll() {
        queue.sync {
            disabled = true
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("old"))
        }
    }
}

// ============================================================
// MARK: - Subprocess Execution
// ============================================================

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return (-1, "\(error)")
    }
    // Drain pipe before waiting to avoid pipe-buffer deadlock
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

// ============================================================
// MARK: - Power & Clamshell State (IOPMrootDomain, in-process)
// ============================================================

enum Power {
    static let rootDomain: io_service_t = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))

    private static func boolProperty(_ key: String) -> Bool? {
        guard rootDomain != 0,
              let value = IORegistryEntryCreateCFProperty(rootDomain, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return nil }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    /// Clamshell lid state; returns nil on desktop Macs without a lid sensor
    static var lidClosed: Bool? { boolProperty("AppleClamshellState") }

    /// Whether closing the lid causes sleep (false in external-display clamshell mode, where macOS turns off the built-in display itself)
    static var clamshellCausesSleep: Bool { boolProperty("AppleClamshellCausesSleep") ?? true }

    /// System SleepDisabled state (`pmset disablesleep`). Returns nil if unreadable via both IOKit and pmset.
    static var sleepDisabledReading: Bool? {
        if let value = boolProperty("SleepDisabled") { return value }
        let out = run("/usr/bin/pmset", ["-g"]).output
        for line in out.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return nil
    }

    static var sleepDisabled: Bool { sleepDisabledReading ?? false }

    /// Confirmed off (nil does not count as confirmed)
    static var sleepConfirmedEnabled: Bool { sleepDisabledReading == false }

    /// Parse `pmset -g custom` into [powerProfile: [key: value]]
    static func customSettings() -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        var section = ""
        for raw in run("/usr/bin/pmset", ["-g", "custom"]).output.split(separator: "\n") {
            let line = String(raw)
            if line.hasSuffix(":") && !line.hasPrefix(" ") {
                section = String(line.dropLast())
                result[section] = [:]
                continue
            }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, !section.isEmpty {
                result[section]?[String(parts[0])] = String(parts[1])
            }
        }
        return result
    }

    enum LegacyTimers { case none, allNever, v16Off }

    /// Detect legacy nosleep-mac (<= v1.6) timer overrides:
    /// enabling set sleep/displaysleep/disksleep to 0/0/0; disabling forced 1/10/10 across all power sources.
    static func legacyTimers() -> LegacyTimers {
        let settings = customSettings()
        guard !settings.isEmpty else { return .none }
        func all(_ sleep: String, _ display: String, _ disk: String) -> Bool {
            settings.values.allSatisfy { $0["sleep"] == sleep && $0["displaysleep"] == display && $0["disksleep"] == disk }
        }
        if all("0", "0", "0") { return .allNever }
        if settings["Battery Power"] != nil && all("1", "10", "10") { return .v16Off }
        return .none
    }

    /// Internal battery status: (running on battery, percentage)
    static func battery() -> (onBattery: Bool, percent: Int)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return (providing == kIOPSBatteryPowerValue, current * 100 / max)
        }
        return nil
    }
}

// ============================================================
// MARK: - Scoped Passwordless Sudoers Rule
// ============================================================

enum Privileged {
    /// Legacy nosleep-mac (<= v1.6) rule allowing any local user to run any pmset command
    static let legacyPath = "/etc/sudoers.d/nosleep"
    static let legacyRule = "ALL ALL=NOPASSWD: /usr/bin/pmset"

    /// One file per UID so multi-user Macs do not overwrite each other. Must not contain '.' or sudo skips it.
    static var rulePath: String { "/etc/sudoers.d/staylid-\(getuid())" }
    private static var tempPath: String { "/etc/sudoers.d/.staylid-\(getuid()).tmp" }

    /// Permits only this UID to run these two fixed pmset commands as root
    static var expectedRule: String {
        "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
    }

    /// Rule file is 0444 so normal users can read and verify its exact contents without sudo
    private static func read(_ path: String) -> String? {
        guard var text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }
    static var ownRuleInstalled: Bool { read(rulePath) == expectedRule }
    static var legacyRulePresent: Bool { read(legacyPath) == legacyRule }

    /// Toggle SleepDisabled via passwordless sudo and confirm by reading back the state.
    static func setSleepDisabled(_ on: Bool) -> Bool {
        let r = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
        guard r.status == 0 else {
            Log.write("pmset disablesleep \(on ? 1 : 0) failed (\(r.status)): \(r.output)")
            return false
        }
        // System property may lag slightly: wait up to 2s on enable, 3s on disable
        for _ in 0..<(on ? 40 : 60) where Power.sleepDisabledReading != on { Thread.sleep(forTimeInterval: 0.05) }
        if let reading = Power.sleepDisabledReading {
            if reading == on { return true }
            Log.write("⚠️ pmset succeeded, but SleepDisabled is still \(reading) (expected \(on))")
            return false
        }
        Log.write("⚠️ pmset succeeded, but SleepDisabled could not be read back")
        return on
    }

    /// Run a shell script via macOS administrator authorization dialog. Returns nil on success, "cancel" if canceled.
    /// Must be called on the main thread.
    static func runAsAdmin(_ script: String, prompt: String) -> String? {
        guard let appleScript = NSAppleScript(source: appleScriptSource(script, prompt: prompt)) else {
            return L("Could not create authorization script", "无法创建授权脚本")
        }
        var error: NSDictionary?
        appleScript.executeAndReturnError(&error)
        guard let error = error else { return nil }
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return "cancel" }
        return (error[NSAppleScript.errorMessage] as? String) ?? L("Unknown error", "未知错误")
    }

    static func appleScriptSource(_ script: String, prompt: String) -> String {
        func quote(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let oneLine = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "; ")
        return "do shell script \(quote(oneLine)) with prompt \(quote(prompt)) with administrator privileges"
    }

    /// Standard macOS laptop defaults: battery display 2m, AC display 10m; system sleep 1; disk 10
    private static let restoreDefaultTimers = """
        /usr/bin/pmset -b sleep 1 displaysleep 2 disksleep 10 || true
        /usr/bin/pmset -c sleep 1 displaysleep 10 disksleep 10 || true
        """

    /// Remove legacy nosleep rule ONLY if its exact contents match the legacy rule (leaves hand-written files untouched)
    private static var removeLegacyRule: String {
        "if [ \"$(/bin/cat \(legacyPath) 2>/dev/null)\" = '\(legacyRule)' ]; then /bin/rm -f \(legacyPath); fi"
    }

    /// Install or tighten sudoers rule: write temp file, validate with `visudo -cf`, then atomically move into place
    static func installScript(restoreTimers: Bool) -> String {
        var script = """
        set -e
        T=\(tempPath)
        /bin/rm -f "$T"
        /usr/bin/printf '%s\\n' '\(expectedRule)' > "$T"
        /usr/sbin/chown root:wheel "$T"
        /bin/chmod 0444 "$T"
        if /usr/sbin/visudo -cf "$T" >/dev/null 2>&1; then /bin/mv -f "$T" \(rulePath); else /bin/rm -f "$T"; exit 1; fi
        \(removeLegacyRule)
        """
        if restoreTimers { script += "\n" + restoreDefaultTimers }
        return script
    }

    /// Uninstall: restore normal sleep and delete this user's sudoers rule (plus legacy rule if exact match)
    static func uninstallScript(restoreTimers: Bool) -> String {
        var script = "set -e\n/usr/bin/pmset -a disablesleep 0"
        if restoreTimers { script += "\n" + restoreDefaultTimers }
        script += "\n/bin/rm -f \(rulePath) \(tempPath)\n\(removeLegacyRule)"
        return script
    }

    /// Install and verify the rule file is in place
    static func install(restoreTimers: Bool, prompt: String) -> String? {
        if let err = runAsAdmin(installScript(restoreTimers: restoreTimers), prompt: prompt) { return err }
        return ownRuleInstalled ? nil : L("Failed to write sudoers configuration file", "配置文件没有写入成功")
    }
}

// ============================================================
// MARK: - Backlight Control (DisplayServices, Universal)
// ============================================================

final class Backlight {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private let getFn: GetFn?
    private let setFn: SetFn?
    private let defaults = UserDefaults.standard
    private var cachedBuiltin: CGDirectDisplayID?
    private var restoreFailing = false
    private var lastRestore: (display: CGDirectDisplayID, value: Float)?

    static let savedKey = "dimmedBrightness"
    static let savedDisplayKey = "dimmedDisplay"

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        if let handle = handle,
           let g = dlsym(handle, "DisplayServicesGetBrightness"),
           let s = dlsym(handle, "DisplayServicesSetBrightness") {
            getFn = unsafeBitCast(g, to: GetFn.self)
            setFn = unsafeBitCast(s, to: SetFn.self)
        } else {
            getFn = nil
            setFn = nil
            Log.write("⚠️ Failed to load DisplayServices; lid-closed backlight dimming is unavailable")
        }
    }

    var available: Bool { getFn != nil && setFn != nil }
    var isDimmed: Bool { defaults.object(forKey: Self.savedKey) != nil }

    /// Locate the built-in display (an external monitor may be the main display when the lid is closed)
    @discardableResult
    func builtinDisplay() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        if CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success {
            for id in ids.prefix(Int(count)) where CGDisplayIsBuiltin(id) != 0 {
                cachedBuiltin = id
                return id
            }
        }
        return cachedBuiltin
    }

    func brightness(_ display: CGDirectDisplayID) -> Float? {
        guard let getFn = getFn else { return nil }
        var value: Float = 0
        return getFn(display, &value) == 0 ? value : nil
    }

    func markDimmed(saved: Float, display: CGDirectDisplayID) {
        defaults.set(Double(saved), forKey: Self.savedKey)
        defaults.set(Int(display), forKey: Self.savedDisplayKey)
    }

    /// Dim built-in backlight to 0. Returns true if dimmed (or already dimmed).
    @discardableResult
    func dim() -> Bool {
        if isDimmed { return true }
        guard let setFn = setFn else { return false }
        guard let display = builtinDisplay(), let current = brightness(display) else {
            Log.write("Lid closed -> built-in display or brightness unavailable, skipping dim")
            return false
        }
        markDimmed(saved: current, display: display)
        guard setFn(display, 0) == 0 else {
            Log.write("Lid closed -> failed to dim backlight")
            clearSaved()
            return false
        }
        Log.write("Lid closed -> dimmed backlight (saved \(String(format: "%.2f", current)))")
        return true
    }

    /// Restore backlight and confirm via read-back. Keeps saved state on failure so callers retry.
    /// Pass wakeDisplay = false when the lid is closed so the screen does not light up inside a closed clamshell.
    @discardableResult
    func restore(wakeDisplay: Bool = true) -> Bool {
        guard isDimmed else { return true }
        guard let setFn = setFn else { clearSaved(); return true }
        let saved = Float(defaults.double(forKey: Self.savedKey))
        let target = saved.isFinite && saved > 0.02 ? min(saved, 1) : 0.5
        let display = builtinDisplay() ?? CGDirectDisplayID(defaults.integer(forKey: Self.savedDisplayKey))
        let setOK = setFn(display, target) == 0
        let readBack = brightness(display) ?? 0
        guard setOK && readBack > 0.01 else {
            if !restoreFailing { Log.write("Backlight restore failed (display may not be ready), will retry") }
            restoreFailing = true
            return false
        }
        restoreFailing = false
        clearSaved()
        lastRestore = (display, target)
        Log.write("Restored backlight to \(String(format: "%.2f", target))")
        guard wakeDisplay else { return true }
        var assertion: IOPMAssertionID = 0
        if IOPMAssertionDeclareUserActivity("StayLid: Lid Opened" as CFString, kIOPMUserActiveLocal, &assertion) == kIOReturnSuccess {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(assertion) }
        }
        return true
    }

    /// Re-verify shortly after restore in case macOS resets brightness back to 0
    func reassertLastRestore() {
        guard !isDimmed, let last = lastRestore, let setFn = setFn else { return }
        lastRestore = nil
        if let now = brightness(last.display), now < 0.01 {
            Log.write("Brightness dropped back to 0 after restore, reapplying")
            _ = setFn(last.display, last.value)
        }
    }

    private func clearSaved() {
        defaults.removeObject(forKey: Self.savedKey)
        defaults.removeObject(forKey: Self.savedDisplayKey)
    }
}

// ============================================================
// MARK: - Lid Watcher (IOKit Events + 1s In-Process Fallback)
// ============================================================

/// kIOPMMessageClamshellStateChange = iokit_family_msg(sub_iokit_powermanagement, 0x100)
private let kClamshellStateChangeMessage: UInt32 = 0xE003_4100

final class LidWatcher {
    var onChange: ((_ closed: Bool) -> Void)?
    /// Called every second to retry failed backlight dim/restore attempts
    var onTick: (() -> Void)?
    private(set) var lastClosed: Bool?
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var pollTimer: Timer?

    var isRunning: Bool { pollTimer != nil }

    func start() {
        guard pollTimer == nil else { return }
        lastClosed = nil
        if let port = IONotificationPortCreate(0) {
            self.port = port
            IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let kr = IOServiceAddInterestNotification(port, Power.rootDomain, kIOGeneralInterest, { refcon, _, messageType, _ in
                guard messageType == kClamshellStateChangeMessage, let refcon = refcon else { return }
                Unmanaged<LidWatcher>.fromOpaque(refcon).takeUnretainedValue().check()
            }, refcon, &notifier)
            if kr != KERN_SUCCESS { Log.write("⚠️ Failed to register lid interest notification (\(kr)), using polling fallback") }
        }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.check()
            self?.onTick?()
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        check()
    }

    /// Defer IOKit release to next main runloop turn in case stop() is called from inside our own callback
    func stop() {
        guard pollTimer != nil else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        lastClosed = nil
        let oldNotifier = notifier, oldPort = port
        notifier = 0
        port = nil
        DispatchQueue.main.async { [self] in
            if oldNotifier != 0 { IOObjectRelease(oldNotifier) }
            if let p = oldPort { IONotificationPortDestroy(p) }
            withExtendedLifetime(self) {}
        }
    }

    deinit {
        pollTimer?.invalidate()
        if notifier != 0 { IOObjectRelease(notifier) }
        if let p = port { IONotificationPortDestroy(p) }
    }

    func check() {
        guard pollTimer != nil, let closed = Power.lidClosed, closed != lastClosed else { return }
        lastClosed = closed
        onChange?(closed)
    }
}

// ============================================================
// MARK: - Power Source Watcher (IOKit.ps Callback)
// ============================================================

final class PowerSourceWatcher {
    var onChange: (() -> Void)?
    private var source: CFRunLoopSource?

    var isRunning: Bool { source != nil }

    func start() {
        guard source == nil else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ refcon in
            guard let refcon = refcon else { return }
            Unmanaged<PowerSourceWatcher>.fromOpaque(refcon).takeUnretainedValue().onChange?()
        }, refcon)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        source = src
    }

    func stop() {
        if let src = source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            CFRunLoopSourceInvalidate(src)
        }
        source = nil
    }

    deinit {
        stop()
    }
}

// ============================================================
// MARK: - Menu Bar Controller
// ============================================================

final class MenuBarController: NSObject, NSMenuDelegate {
    enum OffReason: String { case user, timer, battery }

    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let timerSubMenu = NSMenu()
    let batterySubMenu = NSMenu()
    let languageSubMenu = NSMenu()

    let statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let detailMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let toggleMenuItem = NSMenuItem(title: "", action: #selector(toggleFeature), keyEquivalent: "")
    let cancelPauseMenuItem = NSMenuItem(title: "", action: #selector(cancelLowBatteryPause), keyEquivalent: "")
    let timerMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let cancelTimerMenuItem = NSMenuItem(title: "", action: #selector(cancelAutoOff), keyEquivalent: "")
    let batteryMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let loginMenuItem = NSMenuItem(title: "", action: #selector(toggleLoginItem), keyEquivalent: "")
    let languageMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let aboutMenuItem = NSMenuItem(title: "", action: #selector(showAbout), keyEquivalent: "")
    let quitMenuItem = NSMenuItem(title: "", action: #selector(quitApp), keyEquivalent: "q")
    let uninstallMenuItem = NSMenuItem(title: "", action: #selector(uninstallApp), keyEquivalent: "")

    let backlight = Backlight()
    let lidWatcher = LidWatcher()
    let powerWatcher = PowerSourceWatcher()
    let defaults = UserDefaults.standard

    private(set) var isOn = false
    private var busy = false
    private var pendingOffReason: OffReason?
    private var terminating = false
    private var uninstalled = false
    var userQuit = false
    private var idleAssertion: IOPMAssertionID = 0
    private var countdownTimer: Timer?
    private var statusTimer: Timer?
    private var pendingDim: DispatchWorkItem?
    private var pendingRestore: DispatchWorkItem?
    private var dimFailures = 0
    private var batteryArmed = true
    private var timerRetryAt: Date?
    private let workQueue = DispatchQueue(label: "staylid.work")
    private var powerOffRequests = 0

    static let restoreOnLaunchKey = "restoreOnLaunch"
    static let pausedForLowBatteryKey = "pausedForLowBattery"
    static let batteryResumeHysteresis = 5
    static var restoreRetryDelay: TimeInterval = 2.0
    /// How long after a logout/restart request we assume it was canceled if we are still running
    static var powerOffCancelGrace: TimeInterval = 20
    static let releasesURLString = "https://github.com/H4Ha/StayLid/releases"

    private let timerMinutes: [Int] = [30, 60, 120, 240, 480]
    private let batteryPercents: [Int] = [10, 20, 30, 0]

    /// Whether StayLid should automatically re-enable on next launch after a non-manual exit (reboot/logout/upgrade)
    var shouldRestoreOnLaunch: Bool {
        get { (defaults.object(forKey: Self.restoreOnLaunchKey) as? Bool) ?? false }
        set {
            if newValue { defaults.set(true, forKey: Self.restoreOnLaunchKey) }
            else { defaults.removeObject(forKey: Self.restoreOnLaunchKey) }
        }
    }

    /// Temporarily paused by low-battery protection; auto-resumes on AC power or battery recovery
    var pausedForLowBattery: Bool {
        get { (defaults.object(forKey: Self.pausedForLowBatteryKey) as? Bool) ?? false }
        set {
            if newValue { defaults.set(true, forKey: Self.pausedForLowBatteryKey) }
            else { defaults.removeObject(forKey: Self.pausedForLowBatteryKey) }
        }
    }

    var deadline: Date? {
        get {
            let t = defaults.double(forKey: "autoOffDeadline")
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set {
            if let d = newValue { defaults.set(d.timeIntervalSince1970, forKey: "autoOffDeadline") }
            else { defaults.removeObject(forKey: "autoOffDeadline") }
        }
    }

    var batteryThreshold: Int {
        get { defaults.object(forKey: "batteryThreshold") as? Int ?? 20 }
        set { defaults.set(newValue, forKey: "batteryThreshold") }
    }

    // ------------------------------------------------------------
    // MARK: Startup
    // ------------------------------------------------------------

    override init() {
        super.init()
        lidWatcher.onChange = { [weak self] closed in self?.lidChanged(closed: closed) }
        lidWatcher.onTick = { [weak self] in self?.lidTick() }
        powerWatcher.onChange = { [weak self] in self?.checkBattery() }
        setupMenu()
        cleanupLegacy()

        // Restore any dimmed backlight left over from an unexpected crash when the lid is open
        if backlight.isDimmed && Power.lidClosed != true { backlight.restore() }

        // If SleepDisabled is already active (e.g. crash relaunch), adopt it immediately
        isOn = Power.sleepDisabled
        if isOn {
            pausedForLowBattery = false
            shouldRestoreOnLaunch = true
            Log.write("Detected SleepDisabled=1 on launch; adopting active state")
            startProtection()
            if deadline != nil {
                startCountdown()
                tick()
            }
        } else if shouldRestoreOnLaunch || pausedForLowBattery {
            if backlight.isDimmed { lidWatcher.start() }
            if let d = deadline, d.timeIntervalSinceNow <= 0 {
                Log.write("Saved timer already expired on launch; skipping auto-restore")
                deadline = nil
                pausedForLowBattery = false
                shouldRestoreOnLaunch = false
                powerWatcher.stop()
            } else if pausedForLowBattery && !isBatteryRecovered(allowImmediateResume: false) {
                if let b = Power.battery() {
                    Log.write("Battery at \(b.percent)% on launch (needs \(batteryResumePercent)%); keeping low-battery pause")
                    notify(
                        L("Low Battery (Paused)", "电量低（已暂停）"),
                        L("Battery is at \(b.percent)%. StayLid is paused and will auto-resume when plugged in or charged.",
                          "当前电量 \(b.percent)%，StayLid 已暂停；接通电源或电量恢复后将自动重新开启")
                    )
                } else {
                    Log.write("Battery status unavailable on launch; keeping low-battery pause")
                    notify(
                        L("Low Battery (Paused)", "电量低（已暂停）"),
                        L("Unable to read battery status. StayLid remains paused until power recovers.",
                          "暂时无法读取电池状态，StayLid 保持暂停；接通电源或电量恢复后将自动重新开启")
                    )
                }
                pausedForLowBattery = true
                shouldRestoreOnLaunch = true
                powerWatcher.start()
            } else if !pausedForLowBattery, let b = Power.battery(), b.onBattery, batteryThreshold > 0, b.percent <= batteryThreshold {
                Log.write("Battery at \(b.percent)% <= \(batteryThreshold)% on launch; holding in low-battery pause")
                pausedForLowBattery = true
                shouldRestoreOnLaunch = true
                powerWatcher.start()
                notify(
                    L("Low Battery (Paused)", "电量低（已暂停）"),
                    L("Battery is at \(b.percent)%. StayLid is paused and will auto-resume when plugged in or charged.",
                      "当前电量 \(b.percent)%，StayLid 已暂停；接通电源或电量恢复后将自动重新开启")
                )
            } else if !(Privileged.ownRuleInstalled || Privileged.legacyRulePresent) {
                Log.write("Missing sudoers rule on launch; cannot auto-restore")
                deadline = nil
                pausedForLowBattery = false
                shouldRestoreOnLaunch = false
                powerWatcher.stop()
                notify(
                    L("StayLid Did Not Auto-Resume", "StayLid 未自动恢复"),
                    L("Authorization rule is missing. Please re-enable StayLid from the menu bar.",
                      "缺少免密配置，请点击菜单栏重新开启")
                )
            } else {
                let wasPaused = pausedForLowBattery
                Log.write(wasPaused ? "Power/battery recovered on launch; auto-resuming" : "Restoring active state after restart/relaunch")
                restoreOnLaunch(attempt: 1, fromBatteryPause: wasPaused)
            }
        } else {
            deadline = nil
            if backlight.isDimmed { lidWatcher.start() }
        }
        applyLocalization()
        updateUI()

        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.syncWithSystem() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(displayMayBeBack), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(systemWillPowerOff), name: NSWorkspace.willPowerOffNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displayMayBeBack), name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Offer to tighten legacy nosleep-mac (<= v1.6) world-accessible pmset sudoers rule if present
        if Privileged.legacyRulePresent {
            let declined = defaults.double(forKey: "upgradeDeclinedAt")
            if declined == 0 || Date().timeIntervalSince1970 - declined > 7 * 24 * 3600 {
                DispatchQueue.main.async { [weak self] in self?.offerSecurityUpgrade() }
            }
        }
    }

    deinit {
        pendingRestore?.cancel()
        pendingDim?.cancel()
        countdownTimer?.invalidate()
        statusTimer?.invalidate()
        lidWatcher.stop()
        powerWatcher.stop()
        if idleAssertion != 0 { IOPMAssertionRelease(idleAssertion) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    /// Clean up legacy nosleep-mac (<= v1.6) /tmp scripts/files owned by the current user
    private func cleanupLegacy() {
        let fm = FileManager.default
        func ownedByMe(_ path: String) -> Bool {
            ((try? fm.attributesOfItem(atPath: path))?[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        }
        if ownedByMe("/tmp/nosleep_lidwatch.sh") || ownedByMe("/tmp/nosleep_lidwatch.pid") {
            run("/usr/bin/pkill", ["-U", "\(getuid())", "-x", "-f", "/bin/bash /tmp/nosleep_lidwatch.sh"])
            Log.write("Stopped legacy nosleep lidwatch script")
        }
        if ownedByMe("/tmp/nosleep_brightness"), ownedByMe("/tmp/nosleep_brightness_cache"),
           (try? String(contentsOfFile: "/tmp/nosleep_brightness", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "off",
           let cached = try? String(contentsOfFile: "/tmp/nosleep_brightness_cache", encoding: .utf8),
           let value = Float(cached.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite {
            backlight.markDimmed(saved: min(max(value, 0), 1), display: backlight.builtinDisplay() ?? 1)
            Log.write("Adopted legacy dimmed backlight state")
        }
        for path in ["/tmp/nosleep_lidwatch.sh", "/tmp/nosleep_lidwatch.pid", "/tmp/nosleep_lidwatch.lock",
                     "/tmp/nosleep_brightness", "/tmp/nosleep_brightness_cache", "/tmp/nosleep_menulet.log", "/tmp/nosleep_debug.log"]
        where ownedByMe(path) {
            try? fm.removeItem(atPath: path)
        }
    }

    func setupMenu() {
        for m in [menu, timerSubMenu, batterySubMenu, languageSubMenu] { m.autoenablesItems = false }

        statusItem.button?.toolTip = "StayLid"
        setIcon(on: false)

        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        detailMenuItem.isEnabled = false
        detailMenuItem.isHidden = true
        menu.addItem(detailMenuItem)
        menu.addItem(NSMenuItem.separator())

        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        cancelPauseMenuItem.target = self
        cancelPauseMenuItem.isHidden = true
        menu.addItem(cancelPauseMenuItem)

        for minutes in timerMinutes {
            let item = NSMenuItem(title: "", action: #selector(setAutoOff(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = minutes
            timerSubMenu.addItem(item)
        }
        timerSubMenu.addItem(NSMenuItem.separator())
        cancelTimerMenuItem.target = self
        timerSubMenu.addItem(cancelTimerMenuItem)
        timerMenuItem.submenu = timerSubMenu
        menu.addItem(timerMenuItem)

        for percent in batteryPercents {
            let item = NSMenuItem(title: "", action: #selector(setBatteryThreshold(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = percent
            batterySubMenu.addItem(item)
        }
        batteryMenuItem.submenu = batterySubMenu
        menu.addItem(batteryMenuItem)

        menu.addItem(NSMenuItem.separator())
        if #available(macOS 13.0, *) {
            loginMenuItem.target = self
            menu.addItem(loginMenuItem)
        }

        for lang in AppLanguage.allCases {
            let item = NSMenuItem(title: "", action: #selector(setLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            languageSubMenu.addItem(item)
        }
        languageMenuItem.submenu = languageSubMenu
        menu.addItem(languageMenuItem)

        aboutMenuItem.target = self
        menu.addItem(aboutMenuItem)

        quitMenuItem.target = self
        menu.addItem(quitMenuItem)
        menu.addItem(NSMenuItem.separator())

        uninstallMenuItem.target = self
        menu.addItem(uninstallMenuItem)

        menu.delegate = self
        statusItem.menu = menu
    }

    func applyLocalization() {
        cancelPauseMenuItem.title = L("Cancel Auto-Resume (Stay Off)", "取消自动恢复（保持关闭）")
        cancelTimerMenuItem.title = L("Cancel Timer", "取消定时")
        loginMenuItem.title = L("Launch at Login", "开机自动启动")
        languageMenuItem.title = L("Language", "语言 / Language")
        aboutMenuItem.title = L("About StayLid", "关于 StayLid")
        quitMenuItem.title = L("Quit (Restore Normal Sleep)", "退出（恢复正常休眠）")

        let uninstallTitle = L("Uninstall & Quit", "卸载并退出")
        uninstallMenuItem.title = uninstallTitle
        uninstallMenuItem.attributedTitle = NSAttributedString(string: uninstallTitle, attributes: [
            .foregroundColor: NSColor.systemRed,
            .font: NSFont.menuFont(ofSize: 0),
        ])

        for item in timerSubMenu.items {
            guard let mins = item.representedObject as? Int else { continue }
            if mins < 60 {
                item.title = L("\(mins) Minutes", "\(mins) 分钟")
            } else {
                let hrs = mins / 60
                item.title = L(hrs == 1 ? "1 Hour" : "\(hrs) Hours", "\(hrs) 小时")
            }
        }

        for item in batterySubMenu.items {
            guard let pct = item.representedObject as? Int else { continue }
            item.title = pct > 0
                ? L("Auto-pause at \(pct)% or below", "电量降到 \(pct)% 时自动暂停")
                : L("Disabled", "不启用")
        }

        let currentLang = AppLanguage.current
        for item in languageSubMenu.items {
            guard let raw = item.representedObject as? String, let lang = AppLanguage(rawValue: raw) else { continue }
            switch lang {
            case .system: item.title = L("System Default", "跟随系统")
            case .en: item.title = "English"
            case .zh: item.title = "简体中文"
            }
            item.state = (lang == currentLang) ? .on : .off
        }

        // Force accessibility description refresh on next setIcon()
        iconState = nil
    }

    @objc func setLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = AppLanguage(rawValue: raw) else { return }
        AppLanguage.current = lang
        applyLocalization()
        updateUI()
    }

    func menuWillOpen(_ menu: NSMenu) {
        syncWithSystem()
        applyLocalization()
        updateUI()
    }

    // ------------------------------------------------------------
    // MARK: Enable / Disable
    // ------------------------------------------------------------

    @objc func toggleFeature() {
        if isOn { turnOff(reason: .user) } else { turnOn() }
    }

    @objc func cancelLowBatteryPause() {
        guard !busy else { return }
        cancelPendingRestore()
        pausedForLowBattery = false
        shouldRestoreOnLaunch = false
        cancelCountdown()
        powerWatcher.stop()
        Log.write("Canceled low-battery auto-resume (manual)")
        updateUI()
    }

    /// Ensure passwordless sudoers rule is installed; prompts admin dialog once if needed.
    private func ensureSetup() -> Bool {
        if Privileged.ownRuleInstalled || Privileged.legacyRulePresent { return true }
        let err = Privileged.install(
            restoreTimers: false,
            prompt: L(
                "StayLid needs one-time administrator authorization so toggling awake mode won't ask for your password again. This rule only allows your account to run 'pmset -a disablesleep 0' and '1'.",
                "StayLid 需要配置一次管理员授权，以后开关不再需要输入密码。授权只允许你的账户执行 'pmset -a disablesleep 0' 与 '1' 这两条命令。"
            )
        )
        if err == nil { Log.write("Installed scoped sudoers rule"); return true }
        if err != "cancel" { showAlert(L("Authorization Failed", "免密配置失败"), err ?? "") }
        return false
    }

    func turnOn(then completion: (() -> Void)? = nil) {
        guard !terminating, !busy, !isOn else { return }
        cancelPendingRestore()
        guard ensureSetup() else { return }
        guard !terminating, !busy, !isOn else { return }
        var lowBatteryConsent = false
        if let b = Power.battery(), b.onBattery, batteryThreshold > 0, b.percent <= batteryThreshold {
            let alert = NSAlert()
            alert.messageText = L("Battery is at \(b.percent)%", "电量只剩 \(b.percent)%")
            alert.informativeText = L(
                "Low-battery protection is set to \(batteryThreshold)%. If you enable StayLid anyway, it won't auto-pause for low battery until you plug in or charge above \(batteryThreshold)%.",
                "低电量保护设为 \(batteryThreshold)%。如果仍然开启，这次不会因为电量低而自动暂停，直到接上电源或电量回到 \(batteryThreshold)% 以上。"
            )
            alert.addButton(withTitle: L("Enable Anyway", "仍然开启"))
            alert.addButton(withTitle: L("Cancel", "取消"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() != .alertFirstButtonReturn { return }
            lowBatteryConsent = true
        }
        guard !terminating, !busy, !isOn else { return }
        busy = true
        updateUI()
        workQueue.async { [weak self] in
            let ok = Privileged.setSleepDisabled(true)
            DispatchQueue.main.async {
                guard let self = self, !self.terminating else { return }
                self.busy = false
                if ok {
                    self.isOn = true
                    self.pausedForLowBattery = false
                    self.shouldRestoreOnLaunch = true
                    Log.write("Enabled")
                    if completion == nil { self.cancelCountdown() }
                    self.startProtection(lowBatteryConsent: lowBatteryConsent)
                    completion?()
                } else {
                    self.showAlert(
                        L("Failed to Enable", "开启失败"),
                        L("Could not update system sleep settings. Try 'Uninstall & Quit', then reinstall StayLid and authorize once more.\n\nLog: \(Log.url.path)",
                          "无法修改系统休眠设置。请尝试「卸载并退出」后重新安装 StayLid，再授权一次。\n\n日志：\(Log.url.path)")
                    )
                }
                self.updateUI()
            }
        }
    }

    /// Auto-restore after reboot/logout/upgrade or low-battery recovery (up to 3 attempts in case powerd is still starting)
    private func restoreOnLaunch(attempt: Int, fromBatteryPause: Bool = false, allowImmediateResume: Bool = false) {
        guard !terminating, !busy, !isOn, (shouldRestoreOnLaunch || pausedForLowBattery) else { return }
        if let d = deadline, d.timeIntervalSinceNow <= 0 {
            Log.write("Saved timer expired during restore; canceling auto-restore")
            deadline = nil
            pausedForLowBattery = false
            shouldRestoreOnLaunch = false
            powerWatcher.stop()
            updateUI()
            return
        }
        if fromBatteryPause || pausedForLowBattery {
            if !isBatteryRecovered(allowImmediateResume: allowImmediateResume) {
                if let b = Power.battery() {
                    Log.write("Battery at \(b.percent)% during restore (threshold \(batteryThreshold)%); keeping low-battery pause")
                    notify(
                        L("Low Battery (Paused)", "电量低（已暂停）"),
                        L("Battery is at \(b.percent)%. StayLid is paused and will auto-resume when plugged in or charged.",
                          "当前电量 \(b.percent)%，StayLid 已暂停；接通电源或电量恢复后将自动重新开启")
                    )
                } else {
                    Log.write("Battery unreadable during restore; keeping low-battery pause")
                    notify(
                        L("Low Battery (Paused)", "电量低（已暂停）"),
                        L("Unable to read battery status. StayLid remains paused until power recovers.",
                          "暂时无法读取电池状态，StayLid 保持暂停；接通电源或电量恢复后将自动重新开启")
                    )
                }
                pausedForLowBattery = true
                shouldRestoreOnLaunch = true
                powerWatcher.start()
                updateUI()
                return
            }
        } else if let b = Power.battery(), b.onBattery, batteryThreshold > 0, b.percent <= batteryThreshold {
            Log.write("Battery at \(b.percent)% <= \(batteryThreshold)% during restore; keeping low-battery pause")
            pausedForLowBattery = true
            shouldRestoreOnLaunch = true
            powerWatcher.start()
            notify(
                L("Low Battery (Paused)", "电量低（已暂停）"),
                L("Battery is at \(b.percent)%. StayLid is paused and will auto-resume when plugged in or charged.",
                  "当前电量 \(b.percent)%，StayLid 已暂停；接通电源或电量恢复后将自动重新开启")
            )
            updateUI()
            return
        }
        guard Privileged.ownRuleInstalled || Privileged.legacyRulePresent else {
            Log.write("Missing sudoers rule during restore; cannot auto-restore")
            deadline = nil
            pausedForLowBattery = false
            shouldRestoreOnLaunch = false
            powerWatcher.stop()
            notify(
                L("StayLid Did Not Auto-Resume", "StayLid 未自动恢复"),
                L("Authorization rule is missing. Please re-enable StayLid from the menu bar.",
                  "缺少免密配置，请点击菜单栏重新开启")
            )
            updateUI()
            return
        }
        busy = true
        updateUI()
        workQueue.async { [weak self] in
            let ok = Privileged.setSleepDisabled(true)
            DispatchQueue.main.async {
                guard let self = self, !self.terminating else { return }
                self.busy = false
                if ok {
                    self.isOn = true
                    self.pausedForLowBattery = false
                    self.shouldRestoreOnLaunch = true
                    if fromBatteryPause {
                        Log.write("Power/battery recovered; auto-resumed StayLid")
                        self.notify(
                            L("StayLid Auto-Resumed", "StayLid 已自动恢复"),
                            L("Power or battery recovered. StayLid is active again.",
                              "电源或电量已恢复，StayLid 已重新开启")
                        )
                    } else {
                        Log.write("Auto-restored after restart/relaunch")
                    }
                    self.startProtection()
                    if self.deadline != nil {
                        self.startCountdown()
                        self.tick()
                    }
                } else if attempt < 3 {
                    Log.write("⚠️ Auto-restore failed (attempt \(attempt)); retrying")
                    let work = DispatchWorkItem { [weak self] in
                        self?.pendingRestore = nil
                        self?.restoreOnLaunch(attempt: attempt + 1, fromBatteryPause: fromBatteryPause, allowImmediateResume: allowImmediateResume)
                    }
                    self.pendingRestore = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreRetryDelay, execute: work)
                } else {
                    Log.write("⚠️ Auto-restore failed after 3 attempts; giving up")
                    self.deadline = nil
                    self.pausedForLowBattery = false
                    self.shouldRestoreOnLaunch = false
                    self.powerWatcher.stop()
                    self.notify(
                        L("StayLid Failed to Auto-Resume", "StayLid 未能自动恢复"),
                        fromBatteryPause
                            ? L("Failed to re-enable after power recovered. Please enable StayLid manually.",
                                "电源恢复后重新开启失败，请点击菜单栏图标手动开启")
                            : L("Failed to restore after restart. Please enable StayLid manually.",
                                "重启后恢复失败，请点击菜单栏图标重新开启")
                    )
                }
                self.updateUI()
            }
        }
    }

    private func cancelPendingRestore() {
        pendingRestore?.cancel()
        pendingRestore = nil
    }

    func turnOff(reason: OffReason) {
        guard !busy, isOn else { return }
        busy = true
        pendingOffReason = reason
        let thresholdAtStart = batteryThreshold
        updateUI()
        workQueue.async { [weak self] in
            let ok = Privileged.setSleepDisabled(false)
            DispatchQueue.main.async {
                guard let self = self, !self.terminating else { return }
                self.busy = false
                self.pendingOffReason = nil
                if ok || Power.sleepConfirmedEnabled {
                    self.isOn = false
                    if reason == .battery {
                        if let d = self.deadline, d.timeIntervalSinceNow <= 0 {
                            let willSleep = Power.lidClosed == true && Power.clamshellCausesSleep
                            self.cancelCountdown()
                            self.pausedForLowBattery = false
                            self.shouldRestoreOnLaunch = false
                            Log.write("Disabled (low battery, saved timer also expired)")
                            self.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false)
                            self.notify(
                                L("Low Battery", "电量低"),
                                L("StayLid turned off to protect your battery.",
                                  "StayLid 已自动关闭，避免电池耗尽")
                            )
                            if willSleep {
                                Log.write("Lid is closed; putting Mac to sleep")
                                self.workQueue.async { run("/usr/bin/pmset", ["sleepnow"]) }
                            }
                        } else {
                            let thresholdLowered = self.batteryThreshold < thresholdAtStart
                            if self.isBatteryRecovered(allowImmediateResume: thresholdLowered) {
                                self.pauseCountdown()
                                self.pausedForLowBattery = true
                                self.shouldRestoreOnLaunch = true
                                Log.write("Power/battery recovered while pausing; canceling sleep and resuming")
                                self.stopProtection(restoreWhileClosed: false, keepPowerWatcher: true)
                                self.restoreOnLaunch(attempt: 1, fromBatteryPause: false, allowImmediateResume: thresholdLowered)
                            } else {
                                let willSleep = Power.lidClosed == true && Power.clamshellCausesSleep
                                self.pauseCountdown()
                                self.pausedForLowBattery = true
                                self.shouldRestoreOnLaunch = true
                                Log.write("Paused (low battery; will auto-resume when power recovers)")
                                self.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: true)
                                self.notify(
                                    L("Low Battery (Paused)", "电量低（已暂停）"),
                                    L("StayLid paused to protect your battery and will auto-resume when plugged in or charged.",
                                      "StayLid 已临时暂停以保护电池；接通电源或电量恢复后将自动重新开启")
                                )
                                if willSleep {
                                    Log.write("Lid is closed; putting Mac to sleep")
                                    self.workQueue.async { run("/usr/bin/pmset", ["sleepnow"]) }
                                }
                            }
                        }
                    } else {
                        let willSleep = reason != .user && Power.lidClosed == true && Power.clamshellCausesSleep
                        self.pausedForLowBattery = false
                        self.shouldRestoreOnLaunch = false
                        self.cancelCountdown()
                        Log.write("Disabled (\(reason.rawValue))")
                        self.stopProtection(restoreWhileClosed: willSleep, keepPowerWatcher: false)
                        if reason == .timer {
                            self.notify(
                                L("Timer Ended", "定时已结束"),
                                L("StayLid turned off automatically. Normal sleep restored.",
                                  "StayLid 已自动关闭，电脑恢复正常休眠")
                            )
                        }
                        if willSleep {
                            Log.write("Lid is closed; putting Mac to sleep")
                            self.workQueue.async { run("/usr/bin/pmset", ["sleepnow"]) }
                        }
                    }
                } else {
                    switch reason {
                    case .user:
                        self.showAlert(
                            L("Failed to Disable", "关闭失败"),
                            L("Could not restore normal sleep. You can run this in Terminal:\nsudo pmset -a disablesleep 0",
                              "无法恢复系统休眠设置。可以在终端执行：\nsudo pmset -a disablesleep 0")
                        )
                    case .timer:
                        if self.timerRetryAt == nil {
                            self.notify(
                                L("Auto-Off Failed", "定时关闭失败"),
                                L("Will retry every 30 seconds.", "将每 30 秒重试一次")
                            )
                        }
                        self.timerRetryAt = Date().addingTimeInterval(30)
                    case .battery:
                        self.batteryArmed = true
                    }
                }
                self.updateUI()
            }
        }
    }

    private func ensureIdleAssertion() {
        guard idleAssertion == 0 else { return }
        var id: IOPMAssertionID = 0
        let kr = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "StayLid" as CFString, &id)
        if kr == kIOReturnSuccess && id != 0 {
            idleAssertion = id
        } else {
            Log.write("⚠️ Failed to create PreventUserIdleSystemSleep assertion (\(kr))")
        }
    }

    private func startProtection(lowBatteryConsent: Bool = false) {
        ensureIdleAssertion()
        backlight.builtinDisplay()
        lidWatcher.start()
        powerWatcher.start()
        batteryArmed = !lowBatteryConsent
        checkBattery()
    }

    private func stopProtection(restoreWhileClosed: Bool = false, keepPowerWatcher: Bool = false) {
        if idleAssertion != 0 {
            IOPMAssertionRelease(idleAssertion)
            idleAssertion = 0
        }
        if keepPowerWatcher {
            powerWatcher.start()
        } else {
            powerWatcher.stop()
        }
        pendingDim?.cancel()
        pendingDim = nil
        dimFailures = 0
        if backlight.isDimmed {
            let closed = Power.lidClosed == true
            if (closed && !restoreWhileClosed) || !backlight.restore(wakeDisplay: !closed) {
                lidWatcher.start()
                return
            }
        }
        afterRestore()
        lidWatcher.stop()
    }

    private func lidChanged(closed: Bool) {
        pendingDim?.cancel()
        pendingDim = nil
        if closed {
            guard isOn else { return }
            dimFailures = 0
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.pendingDim = nil
                self.tryDim()
            }
            pendingDim = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        } else {
            if backlight.isDimmed && backlight.restore() { afterRestore() }
            if !isOn && !backlight.isDimmed { lidWatcher.stop() }
        }
    }

    private func tryDim() {
        guard isOn, Power.lidClosed == true, Power.clamshellCausesSleep else { return }
        dimFailures = backlight.dim() ? 0 : dimFailures + 1
    }

    private func lidTick() {
        let closed = Power.lidClosed == true
        if backlight.isDimmed && !closed {
            if backlight.restore() { afterRestore() }
        } else if isOn && closed && !backlight.isDimmed && pendingDim == nil && dimFailures < 5 {
            tryDim()
        }
        if !isOn && !backlight.isDimmed { lidWatcher.stop() }
    }

    private func afterRestore() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, Power.lidClosed != true else { return }
            self.backlight.reassertLastRestore()
        }
    }

    @objc private func systemDidWake() {
        displayMayBeBack()
        syncWithSystem()
        if !isOn && pausedForLowBattery { checkBattery() }
    }

    @objc private func systemWillPowerOff() {
        Log.write("System will power off / logout / restart")
        cleanupForExit(interactive: false)
        // A logout/restart can be canceled (another app refuses to quit) and macOS posts no
        // "canceled" notification. If we are still running after the grace period, resume.
        // Only the latest request's timer may resume, so a repeated request restarts the grace period.
        powerOffRequests += 1
        let request = powerOffRequests
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.powerOffCancelGrace) { [weak self] in
            guard let self = self, self.powerOffRequests == request else { return }
            self.recoverFromCanceledPowerOff()
        }
    }

    /// Leave exit mode after a canceled logout/restart and resume from the restore intent
    /// that cleanupForExit(interactive: false) preserved, exactly as a relaunch would.
    private func recoverFromCanceledPowerOff() {
        guard terminating, !uninstalled, !userQuit else { return }
        Log.write("Still running after power-off request; treating it as canceled")
        terminating = false
        busy = false
        pendingOffReason = nil
        if statusTimer == nil {
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.syncWithSystem() }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            statusTimer = timer
        }
        if backlight.isDimmed { lidWatcher.start() }
        if Power.sleepDisabled {
            syncWithSystem()
        } else if shouldRestoreOnLaunch || pausedForLowBattery {
            restoreOnLaunch(attempt: 1, fromBatteryPause: pausedForLowBattery)
        }
        updateUI()
    }

    @objc private func displayMayBeBack() {
        guard backlight.isDimmed, Power.lidClosed != true else { return }
        if backlight.restore() { afterRestore() }
        if !isOn && !backlight.isDimmed { lidWatcher.stop() }
    }

    private func syncWithSystem() {
        guard !busy, !terminating else { return }
        guard let actual = Power.sleepDisabledReading else { return }
        if actual == isOn {
            if isOn {
                ensureIdleAssertion()
                checkBattery()
            } else if pausedForLowBattery {
                checkBattery()
            }
            return
        }
        cancelPendingRestore()
        Log.write("System SleepDisabled out of sync; synced to \(actual ? "on" : "off")")
        isOn = actual
        shouldRestoreOnLaunch = actual
        pausedForLowBattery = false
        if actual {
            startProtection()
            if deadline != nil {
                startCountdown()
                tick()
            }
        } else {
            cancelCountdown()
            stopProtection()
            notify(
                L("StayLid Disabled", "StayLid 已关闭"),
                L("System sleep settings were restored externally.",
                  "检测到系统休眠设置被外部恢复为正常休眠")
            )
        }
        updateUI()
    }

    // ------------------------------------------------------------
    // MARK: Auto-Off Timer
    // ------------------------------------------------------------

    @objc func setAutoOff(_ sender: NSMenuItem) {
        guard !busy, let minutes = sender.representedObject as? Int else { return }
        let apply = { [weak self] in
            guard let self = self, self.isOn else { return }
            self.deadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
            self.timerRetryAt = nil
            self.startCountdown()
            self.updateUI()
        }
        if isOn { apply() } else { turnOn(then: apply) }
    }

    @objc func cancelAutoOff() {
        cancelCountdown()
        updateUI()
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func pauseCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        timerRetryAt = nil
    }

    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        deadline = nil
        timerRetryAt = nil
    }

    private func tick() {
        guard !terminating else { return }
        guard let d = deadline else { cancelCountdown(); updateUI(); return }
        if d.timeIntervalSinceNow <= 0 {
            if !isOn { cancelCountdown(); updateUI(); return }
            if timerRetryAt.map({ Date() >= $0 }) ?? true { turnOff(reason: .timer) }
        }
        updateCountdown()
    }

    func formatRemaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // ------------------------------------------------------------
    // MARK: Low-Battery Protection
    // ------------------------------------------------------------

    private var batteryResumePercent: Int {
        min(100, batteryThreshold + Self.batteryResumeHysteresis)
    }

    /// Whether battery/power state satisfies auto-resume while paused for low battery.
    /// Fails closed (returns false) if threshold > 0 and Power.battery() == nil.
    private func isBatteryRecovered(allowImmediateResume: Bool = false) -> Bool {
        guard batteryThreshold > 0 else { return true }
        guard let b = Power.battery() else { return false }
        if !b.onBattery { return true }
        return allowImmediateResume ? (b.percent > batteryThreshold) : (b.percent >= batteryResumePercent)
    }

    @objc func setBatteryThreshold(_ sender: NSMenuItem) {
        guard let percent = sender.representedObject as? Int else { return }
        batteryThreshold = percent
        batteryArmed = true
        checkBattery(allowImmediateResume: true)
        updateUI()
    }

    private func checkBattery(allowImmediateResume: Bool = false) {
        if isOn {
            guard batteryThreshold > 0, let b = Power.battery() else { return }
            if !b.onBattery || b.percent > batteryThreshold {
                batteryArmed = true
            } else if batteryArmed && !busy {
                Log.write("Battery \(b.percent)% <= \(batteryThreshold)%; auto-pausing")
                batteryArmed = false
                turnOff(reason: .battery)
            }
            return
        }
        guard pausedForLowBattery, !busy, !terminating, pendingRestore == nil else { return }
        if let d = deadline, d.timeIntervalSinceNow <= 0 {
            Log.write("Saved timer expired while paused for low battery; clearing state")
            cancelCountdown()
            pausedForLowBattery = false
            shouldRestoreOnLaunch = false
            powerWatcher.stop()
            updateUI()
            return
        }
        guard isBatteryRecovered(allowImmediateResume: allowImmediateResume) else { return }
        guard Privileged.ownRuleInstalled || Privileged.legacyRulePresent else {
            Log.write("Missing sudoers rule on power recovery; cannot auto-resume")
            cancelCountdown()
            pausedForLowBattery = false
            shouldRestoreOnLaunch = false
            powerWatcher.stop()
            notify(
                L("StayLid Did Not Auto-Resume", "StayLid 未自动恢复"),
                L("Authorization rule is missing. Please re-enable StayLid from the menu bar.",
                  "缺少免密配置，请点击菜单栏重新开启")
            )
            updateUI()
            return
        }
        Log.write("Power/battery recovered; auto-resuming StayLid")
        restoreOnLaunch(attempt: 1, fromBatteryPause: true, allowImmediateResume: allowImmediateResume)
    }

    // ------------------------------------------------------------
    // MARK: Launch at Login
    // ------------------------------------------------------------

    @objc func toggleLoginItem() {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                if service.status != .requiresApproval { try service.register() }
                if service.status == .requiresApproval {
                    showAlert(
                        L("Approval Required in System Settings", "需要在系统设置里允许"),
                        L("Please allow 'StayLid' under System Settings → General → Login Items.",
                          "请在「系统设置 → 通用 → 登录项」中允许「StayLid」。")
                    )
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            showAlert(L("Failed to Update Launch at Login", "设置开机自动启动失败"), error.localizedDescription)
        }
        updateUI()
    }

    // ------------------------------------------------------------
    // MARK: Menu Bar UI
    // ------------------------------------------------------------

    private enum IconState: Equatable { case on, off, paused }
    private var iconState: IconState?

    private static func owlMenuBarImage(state: IconState, accessibilityDescription: String) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.set()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 9.0, y: 15.2))
            body.curve(to: NSPoint(x: 15.0, y: 16.4), controlPoint1: NSPoint(x: 11.4, y: 15.2), controlPoint2: NSPoint(x: 13.6, y: 15.8))
            body.curve(to: NSPoint(x: 15.3, y: 11.6), controlPoint1: NSPoint(x: 15.7, y: 15.0), controlPoint2: NSPoint(x: 15.6, y: 13.0))
            body.curve(to: NSPoint(x: 15.6, y: 6.4), controlPoint1: NSPoint(x: 16.2, y: 10.2), controlPoint2: NSPoint(x: 16.3, y: 8.2))
            body.curve(to: NSPoint(x: 9.0, y: 1.8), controlPoint1: NSPoint(x: 14.8, y: 3.4), controlPoint2: NSPoint(x: 12.2, y: 1.8))
            body.curve(to: NSPoint(x: 2.4, y: 6.4), controlPoint1: NSPoint(x: 5.8, y: 1.8), controlPoint2: NSPoint(x: 3.2, y: 3.4))
            body.curve(to: NSPoint(x: 2.7, y: 11.6), controlPoint1: NSPoint(x: 1.7, y: 8.2), controlPoint2: NSPoint(x: 1.8, y: 10.2))
            body.curve(to: NSPoint(x: 3.0, y: 16.4), controlPoint1: NSPoint(x: 2.4, y: 13.0), controlPoint2: NSPoint(x: 2.3, y: 15.0))
            body.curve(to: NSPoint(x: 9.0, y: 15.2), controlPoint1: NSPoint(x: 4.4, y: 15.8), controlPoint2: NSPoint(x: 6.6, y: 15.2))
            body.close()

            if state == .on {
                body.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                NSBezierPath(ovalIn: NSRect(x: 4.2, y: 9.0, width: 4.2, height: 4.2)).fill()
                NSBezierPath(ovalIn: NSRect(x: 9.6, y: 9.0, width: 4.2, height: 4.2)).fill()
                let beak = NSBezierPath()
                beak.move(to: NSPoint(x: 9.0, y: 9.4))
                beak.line(to: NSPoint(x: 10.0, y: 8.1))
                beak.line(to: NSPoint(x: 9.0, y: 6.8))
                beak.line(to: NSPoint(x: 8.0, y: 8.1))
                beak.close()
                beak.fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 5.5, y: 10.3, width: 1.6, height: 1.6)).fill()
                NSBezierPath(ovalIn: NSRect(x: 10.9, y: 10.3, width: 1.6, height: 1.6)).fill()
            } else {
                body.lineWidth = 1.4
                body.lineJoinStyle = .round
                body.stroke()

                let beak = NSBezierPath()
                beak.move(to: NSPoint(x: 9.0, y: 9.0))
                beak.line(to: NSPoint(x: 9.9, y: 7.9))
                beak.line(to: NSPoint(x: 9.0, y: 6.8))
                beak.line(to: NSPoint(x: 8.1, y: 7.9))
                beak.close()
                beak.fill()

                if state == .off {
                    for cx in [6.2, 11.8] as [CGFloat] {
                        let arc = NSBezierPath()
                        arc.lineWidth = 1.35
                        arc.lineCapStyle = .round
                        arc.move(to: NSPoint(x: cx - 1.7, y: 11.2))
                        arc.curve(to: NSPoint(x: cx + 1.7, y: 11.2),
                                  controlPoint1: NSPoint(x: cx - 0.8, y: 9.8),
                                  controlPoint2: NSPoint(x: cx + 0.8, y: 9.8))
                        arc.stroke()
                    }
                } else {
                    for cx in [6.2, 11.8] as [CGFloat] {
                        let line = NSBezierPath()
                        line.lineWidth = 1.4
                        line.lineCapStyle = .round
                        line.move(to: NSPoint(x: cx - 1.6, y: 10.8))
                        line.line(to: NSPoint(x: cx + 1.6, y: 10.8))
                        line.stroke()
                    }
                }
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    private func setIcon(on: Bool, paused: Bool = false) {
        let next: IconState = on ? .on : (paused ? .paused : .off)
        guard let button = statusItem.button, iconState != next else { return }
        iconState = next
        let desc: String
        switch next {
        case .on: desc = L("StayLid: Active", "StayLid：已开启")
        case .paused: desc = L("StayLid: Paused (Low Battery)", "StayLid：低电量暂停")
        case .off: desc = L("StayLid: Off", "StayLid：已关闭")
        }
        button.image = Self.owlMenuBarImage(state: next, accessibilityDescription: desc)
        button.title = ""
    }

    /// Update countdown text every second
    private func updateCountdown() {
        let remaining = deadline?.timeIntervalSinceNow ?? 0
        let hasTimer = isOn && deadline != nil
        let isPaused = !isOn && pausedForLowBattery
        let hasPausedTimer = isPaused && deadline != nil && remaining > 0

        var details: [String] = []
        if hasTimer {
            details.append(
                remaining > 0
                    ? L("⏱ Turning off in \(formatRemaining(remaining))", "⏱ \(formatRemaining(remaining)) 后自动关闭")
                    : L("⏱ Turning off…", "⏱ 正在自动关闭…")
            )
        } else if hasPausedTimer {
            details.append(
                L("⏱ \(formatRemaining(remaining)) left on timer (still counting while paused)",
                  "⏱ 原定时剩余 \(formatRemaining(remaining))（暂停期间照常计时）")
            )
        }
        if isOn && !backlight.available {
            details.append(L("⚠️ Cannot control display brightness; screen may stay on with lid closed", "⚠️ 无法控制屏幕亮度，合盖后屏幕可能不灭"))
        }
        detailMenuItem.title = details.joined(separator: "  ·  ")
        detailMenuItem.isHidden = details.isEmpty

        timerMenuItem.title = hasTimer && remaining > 0
            ? L("Auto-Off Timer (\(formatRemaining(remaining)) left)", "定时关闭（剩余 \(formatRemaining(remaining))）")
            : L("Auto-Off Timer", "定时关闭")
        cancelTimerMenuItem.isEnabled = (hasTimer || hasPausedTimer) && !busy

        var tip: String
        if isOn {
            tip = L("StayLid — Active", "StayLid — 已开启")
            if hasTimer && remaining > 0 { tip += " ⏱ \(formatRemaining(remaining))" }
        } else if isPaused {
            tip = L("StayLid — Paused (Low Battery, auto-resumes when plugged in or charged)", "StayLid — 低电量暂停（接通电源或充电后自动恢复）")
        } else {
            tip = L("StayLid — Off", "StayLid — 已关闭")
        }
        if statusItem.button?.toolTip != tip { statusItem.button?.toolTip = tip }
    }

    func updateUI() {
        let isPaused = !isOn && pausedForLowBattery
        if busy {
            statusMenuItem.title = isOn
                ? L("⏳ Disabling…", "⏳ 正在关闭…")
                : L("⏳ Enabling…", "⏳ 正在开启…")
        } else if isOn {
            statusMenuItem.title = L("✅ Active — Awake with lid closed, screen off", "✅ 已开启 — 合盖后继续运行，自动关屏")
        } else if isPaused {
            statusMenuItem.title = L("⏸ Paused (Low Battery) — Auto-resumes when plugged in or charged", "⏸ 已因低电量暂停 — 接通电源或充电后自动恢复")
        } else {
            statusMenuItem.title = L("❌ Off — Normal sleep", "❌ 已关闭 — 正常休眠")
        }
        toggleMenuItem.title = isOn
            ? L("Disable StayLid", "关闭 StayLid")
            : (isPaused ? L("Enable StayLid Now", "立即开启 StayLid") : L("Enable StayLid", "开启 StayLid"))
        toggleMenuItem.isEnabled = !busy
        cancelPauseMenuItem.isHidden = !isPaused
        cancelPauseMenuItem.isEnabled = isPaused && !busy
        for item in timerSubMenu.items where item.representedObject != nil { item.isEnabled = !busy }

        batteryMenuItem.title = batteryThreshold > 0
            ? L("Low-Battery Protection (\(batteryThreshold)%)", "低电量保护（\(batteryThreshold)%）")
            : L("Low-Battery Protection (Off)", "低电量保护（未启用）")
        for item in batterySubMenu.items {
            item.state = (item.representedObject as? Int) == batteryThreshold ? .on : .off
        }

        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled: loginMenuItem.state = .on
            case .requiresApproval: loginMenuItem.state = .mixed
            default: loginMenuItem.state = .off
            }
        }

        setIcon(on: isOn, paused: isPaused)
        updateCountdown()
    }

    // ------------------------------------------------------------
    // MARK: Legacy Security Upgrade (nosleep-mac <= v1.6 sudoers)
    // ------------------------------------------------------------

    private func offerSecurityUpgrade() {
        guard Privileged.legacyRulePresent else { return }
        let timers = Power.legacyTimers()
        let alert = NSAlert()
        alert.messageText = L("Tighten Legacy Sudoers Rule (Recommended)", "收紧旧版免密配置（建议）")
        alert.informativeText = L(
            "A legacy sudoers rule (/etc/sudoers.d/nosleep) was found that allows any user on this Mac to run any pmset command without a password.\n\nStayLid uses a scoped per-user rule that allows only your account to toggle 'pmset -a disablesleep 0/1'. Upgrading removes the legacy rule; other accounts on this Mac that still use the old app will need to authorize again.",
            "检测到旧版免密配置（/etc/sudoers.d/nosleep），它允许这台 Mac 上的任何账户免密执行 pmset 的所有功能。\n\nStayLid 仅允许你的账户执行 'pmset -a disablesleep 0/1' 这两条命令。升级会删除旧版配置；这台 Mac 上其他账户如果还在用旧版，需要各自重新授权。"
        )
        alert.addButton(withTitle: L("Upgrade", "升级"))
        alert.addButton(withTitle: L("Later", "以后再说"))
        if timers != .none {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间")
            switch timers {
            case .allNever:
                alert.informativeText += L(
                    "\n\nYour display, system, and disk sleep timers are all set to 'Never', likely left over from a legacy tool (macOS defaults: 2 min on battery, 10 min on AC).",
                    "\n\n检测到显示器、系统和硬盘睡眠时间都是「永不」，很可能是旧版留下的。（macOS 默认：用电池 2 分钟、接电源 10 分钟关显示器。）"
                )
                alert.suppressionButton?.state = .on
            case .v16Off:
                alert.informativeText += L(
                    "\n\nYour battery display sleep timer is set to 10 minutes, possibly overridden by a legacy tool (macOS default: 2 min).",
                    "\n\n检测到用电池时关显示器的时间是 10 分钟，可能是旧版关闭时统一设置的（macOS 默认 2 分钟）。"
                )
                alert.suppressionButton?.state = .off
            case .none:
                break
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            defaults.set(Date().timeIntervalSince1970, forKey: "upgradeDeclinedAt")
            return
        }
        let restore = timers != .none && alert.suppressionButton?.state == .on
        if let err = Privileged.install(
            restoreTimers: restore,
            prompt: L("StayLid will tighten the passwordless sudoers configuration to only the two sleep-toggle commands.",
                      "StayLid 将收紧免密配置，只保留开关所需的两条命令。")
        ) {
            if err != "cancel" { showAlert(L("Upgrade Failed", "升级失败"), err) }
        } else {
            defaults.removeObject(forKey: "upgradeDeclinedAt")
            Log.write("Tightened legacy sudoers rule\(restore ? " and restored default sleep timers" : "")")
        }
    }

    // ------------------------------------------------------------
    // MARK: About / Quit / Uninstall
    // ------------------------------------------------------------

    @objc func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let alert = NSAlert()
        alert.messageText = "StayLid v\(version)"
        alert.informativeText = L(
            """
            Keep your MacBook awake with the lid closed, while turning off the built-in display to save power.

            Author: H4Ha
            License: MIT License (Open Source)
            GitHub: https://github.com/H4Ha/StayLid

            Based on 1073020318-cell/nosleep-mac (MIT, © 2026 龙皇).
            """,
            """
            MacBook 合盖后保持运行，自动关闭内建屏幕省电。

            作者：H4Ha
            开源协议：MIT License
            项目主页：https://github.com/H4Ha/StayLid

            致谢上游：基于 1073020318-cell/nosleep-mac（MIT，© 2026 龙皇）重构而来。
            """
        )
        alert.addButton(withTitle: L("OK", "好的"))
        alert.addButton(withTitle: L("Open Releases Page", "打开发布页面"))
        alert.addButton(withTitle: L("View Log", "查看日志"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            if let url = URL(string: Self.releasesURLString) { NSWorkspace.shared.open(url) }
        case .alertThirdButtonReturn:
            Log.flush()
            NSWorkspace.shared.activateFileViewerSelecting([Log.url])
        default:
            break
        }
    }

    @objc func quitApp() {
        userQuit = true
        NSApp.terminate(nil)
    }

    /// Synchronous exit cleanup for quit / logout / restart / SIGTERM.
    func cleanupForExit(interactive: Bool) {
        guard !uninstalled else { return }
        if terminating {
            // Already cleaned up for a logout/restart request; a manual Quit must still clear the restore intent
            // and, because that non-interactive pass has no admin fallback, must still confirm normal sleep.
            if interactive {
                shouldRestoreOnLaunch = false
                pausedForLowBattery = false
                cancelCountdown()
                if !Power.sleepConfirmedEnabled && !Privileged.setSleepDisabled(false) && !Power.sleepConfirmedEnabled {
                    Log.write("⚠️ Failed to restore normal sleep on exit")
                    restoreSleepWithAdminFallback()
                }
                Log.write("Exit (manual)")
                Log.flush()
            }
            return
        }
        terminating = true
        cancelPendingRestore()
        if interactive {
            shouldRestoreOnLaunch = false
            pausedForLowBattery = false
            cancelCountdown()
        }
        pauseCountdown()
        statusTimer?.invalidate()
        statusTimer = nil
        pendingDim?.cancel()
        pendingDim = nil
        lidWatcher.stop()
        powerWatcher.stop()
        if backlight.isDimmed && !backlight.restore(wakeDisplay: Power.lidClosed != true) { Log.write("⚠️ Failed to restore backlight on exit") }
        workQueue.sync {}
        let beforeCleanup = Power.sleepDisabledReading
        if !interactive {
            if isOn && beforeCleanup == false {
                if pendingOffReason == .battery {
                    if let d = deadline, d.timeIntervalSinceNow <= 0 {
                        pausedForLowBattery = false
                        shouldRestoreOnLaunch = false
                        cancelCountdown()
                    } else {
                        pausedForLowBattery = true
                        shouldRestoreOnLaunch = true
                    }
                } else {
                    shouldRestoreOnLaunch = false
                    pausedForLowBattery = false
                    cancelCountdown()
                }
            } else if busy && !isOn && beforeCleanup == true {
                shouldRestoreOnLaunch = true
                pausedForLowBattery = false
            }
        }
        if beforeCleanup != false && !Privileged.setSleepDisabled(false) && !Power.sleepConfirmedEnabled {
            Log.write("⚠️ Failed to restore normal sleep on exit")
            if interactive { restoreSleepWithAdminFallback() }
        }
        isOn = false
        if idleAssertion != 0 { IOPMAssertionRelease(idleAssertion); idleAssertion = 0 }
        let suffix: String
        if interactive {
            suffix = " (manual)"
        } else if pausedForLowBattery {
            suffix = " (non-manual, low-battery pause preserved)"
        } else if shouldRestoreOnLaunch {
            suffix = " (non-manual, will auto-restore on launch)"
        } else {
            suffix = ""
        }
        Log.write("Exit\(suffix)")
        Log.flush()
    }

    /// Manual-quit fallback: restore normal sleep through the administrator dialog, and tell the user if that fails too.
    private func restoreSleepWithAdminFallback() {
        if let err = Privileged.runAsAdmin(
            "/usr/bin/pmset -a disablesleep 0",
            prompt: L("StayLid needs authorization to restore normal system sleep before quitting.",
                      "StayLid 退出前需要恢复系统的正常休眠。")
        ) {
            Log.write("⚠️ Admin fallback restore failed: \(err)")
            showAlert(
                L("Sleep Is Still Disabled", "电脑仍处于「不休眠」状态"),
                L("Could not restore normal sleep. Relaunch StayLid to turn it off, or run this in Terminal:\nsudo pmset -a disablesleep 0",
                  "没能恢复正常休眠。可以重新打开 StayLid 再关闭，或在终端执行：\nsudo pmset -a disablesleep 0")
            )
        }
    }

    @objc func uninstallApp() {
        let allNever = Power.legacyTimers() == .allNever
        let alert = NSAlert()
        alert.messageText = L("Uninstall StayLid?", "确认卸载 StayLid？")
        alert.informativeText = L(
            "This will:\n• Disable StayLid and restore normal sleep\n• Remove the sudoers rule (requires admin password)\n• Delete StayLid logs and preferences\n• Move StayLid.app to Trash\n\nThis action cannot be undone.",
            "将执行以下操作：\n• 关闭合盖不休眠，恢复系统正常休眠\n• 删除免密配置（需要输入一次管理员密码）\n• 删除本 App 的日志和偏好设置\n• 把 StayLid 移到废纸篓\n\n此操作不可撤销。"
        )
        if allNever {
            alert.informativeText += L(
                "\n\nYour display, system, and disk sleep timers are all set to 'Never', likely left over from a legacy tool (macOS defaults: 2 min on battery, 10 min on AC).",
                "\n\n检测到显示器、系统和硬盘睡眠时间都是「永不」，很可能是旧版留下的。（macOS 默认：用电池 2 分钟、接电源 10 分钟关显示器。）"
            )
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间")
            alert.suppressionButton?.state = Privileged.legacyRulePresent ? .on : .off
        }
        if Privileged.legacyRulePresent {
            alert.informativeText += L(
                "\n\nThe legacy nosleep-mac rule (/etc/sudoers.d/nosleep) will also be removed. If nosleep-mac v1.6 or older is still used on this Mac, it will need to be authorized again.",
                "\n\n同时会删除旧版 nosleep-mac 的免密配置（/etc/sudoers.d/nosleep）。如果这台 Mac 上还在使用 nosleep-mac v1.6 或更早版本，需要重新授权。"
            )
        }
        alert.addButton(withTitle: L("Uninstall", "确认卸载"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        alert.alertStyle = .critical
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let restoreTimers = allNever && alert.suppressionButton?.state == .on

        workQueue.sync {}
        let fm = FileManager.default
        if fm.fileExists(atPath: Privileged.rulePath) || Privileged.legacyRulePresent || !Power.sleepConfirmedEnabled || restoreTimers {
            if let err = Privileged.runAsAdmin(
                Privileged.uninstallScript(restoreTimers: restoreTimers),
                prompt: L("StayLid needs authorization to remove its sudoers rule and restore normal sleep.",
                          "StayLid 需要管理员授权以删除免密配置并恢复系统休眠。")
            ) {
                if err != "cancel" { showAlert(L("Uninstall Failed", "卸载失败"), err) }
                return
            }
            if fm.fileExists(atPath: Privileged.rulePath) {
                showAlert(
                    L("Uninstall Failed", "卸载失败"),
                    L("The sudoers rule file was not removed: \(Privileged.rulePath)",
                      "免密配置文件没有删除：\(Privileged.rulePath)")
                )
                return
            }
        }
        guard Power.sleepConfirmedEnabled else {
            showAlert(
                L("Uninstall Failed", "卸载失败"),
                L("Could not confirm that normal sleep was restored. StayLid is still installed.",
                  "无法确认系统已恢复正常休眠。StayLid 尚未卸载。")
            )
            return
        }
        uninstalled = true
        terminating = true
        cancelPendingRestore()
        pausedForLowBattery = false
        shouldRestoreOnLaunch = false
        cancelCountdown()
        isOn = false
        stopProtection()
        for attempt in 1...10 where backlight.isDimmed && !backlight.restore(wakeDisplay: Power.lidClosed != true) {
            if attempt < 10 { Thread.sleep(forTimeInterval: 0.3) }
        }
        if backlight.isDimmed {
            showAlert(
                L("Could Not Restore Brightness", "屏幕亮度没能自动恢复"),
                L("If your built-in display looks dark, press the brightness keys on your keyboard.",
                  "如果屏幕很暗或是黑的，请按键盘上的亮度键调亮。")
            )
        }
        lidWatcher.stop()

        if #available(macOS 13.0, *) { try? SMAppService.mainApp.unregister() }
        if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }
        Log.removeAll()

        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.recycle([appURL]) { _, error in
            DispatchQueue.main.async {
                if error != nil {
                    self.showAlert(
                        L("Cleanup Complete", "清理完成"),
                        L("System settings were restored, but StayLid could not move itself to Trash automatically. Please drag it to Trash manually:\n\(appURL.path)",
                          "系统设置已恢复。App 本身未能自动移到废纸篓，请手动把它拖到废纸篓：\n\(appURL.path)")
                    )
                }
                NSApp.terminate(nil)
            }
        }
    }

    // ------------------------------------------------------------
    // MARK: Helpers
    // ------------------------------------------------------------

    func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("OK", "好的"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error { Log.write("Notification failed: \(error.localizedDescription)") }
        }
    }
}

// ============================================================
// MARK: - AppDelegate
// ============================================================

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var controller: MenuBarController?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.write("=== Launch StayLid v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") / macOS \(ProcessInfo.processInfo.operatingSystemVersionString) ===")

        guard checkLocation(), replaceOtherInstances() else {
            NSApp.terminate(nil)
            return
        }

        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }

        controller = MenuBarController()

        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.controller?.cleanupForExit(interactive: false)
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Warn if launched directly from a DMG volume or macOS App Translocation path
    private func checkLocation() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return true }
        let key = "locationWarned"
        if UserDefaults.standard.string(forKey: key) == path { return true }
        let alert = NSAlert()
        alert.messageText = L("Move StayLid to Applications First", "请先把「StayLid」拖到「应用程序」文件夹")
        alert.informativeText = L(
            "StayLid is currently running from a disk image or temporary location, which prevents Launch at Login and Uninstall from working properly.\n\nDrag StayLid.app into Applications and open it from there.",
            "现在是直接从安装包（或临时位置）运行的，开机自动启动和卸载功能会不正常。\n\n请把 StayLid 拖到「应用程序」文件夹后，再从那里打开。"
        )
        alert.addButton(withTitle: L("Quit", "退出"))
        alert.addButton(withTitle: L("Run Anyway", "仍然运行"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        UserDefaults.standard.set(path, forKey: key)
        return true
    }

    /// Enforce single running instance; gracefully replace older running copies during upgrades.
    private func replaceOtherInstances() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let id = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return true }

        func ctime(_ path: String?) -> Date? {
            guard let path = path else { return nil }
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec) + TimeInterval(st.st_ctimespec.tv_nsec) / 1e9)
        }
        let exeChanged = [ctime(Bundle.main.executablePath), ctime(Bundle.main.bundlePath)].compactMap { $0 }.max()
        let olderRunning = others.contains { other in
            guard other.bundleURL == Bundle.main.bundleURL, let changed = exeChanged, let launched = other.launchDate else { return true }
            return launched < changed
        }
        guard olderRunning else {
            Log.write("Another instance of the same version is already running; exiting")
            return false
        }

        let alert = NSAlert()
        alert.messageText = L("Another StayLid Is Already Running", "另一个「StayLid」正在菜单栏运行")
        alert.informativeText = L(
            "This may be an older version before an upgrade. Click 'Switch to This Version' to quit the running instance and start this one.",
            "可能是升级前的旧版本。点「改用这个版本」会先让正在运行的那个退出，再启动当前这个。"
        )
        alert.addButton(withTitle: L("Switch to This Version", "改用这个版本"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let wasSleepDisabled = Power.sleepDisabled
        if wasSleepDisabled {
            UserDefaults.standard.set(true, forKey: MenuBarController.restoreOnLaunchKey)
        }
        others.forEach { $0.terminate() }
        let until = Date().addingTimeInterval(8)
        while others.contains(where: { !$0.isTerminated }) && Date() < until {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard !others.contains(where: { !$0.isTerminated }) else {
            Log.write("Older instance did not quit in time; aborting takeover")
            let timeout = NSAlert()
            timeout.messageText = L("Previous Version Still Running", "旧版尚未退出")
            timeout.informativeText = L("Please wait for the previous version to quit, then open StayLid again.",
                                        "请等旧版退出后，再打开 StayLid。")
            timeout.addButton(withTitle: L("OK", "好的"))
            timeout.runModal()
            return false
        }
        Log.write("Replaced older running instance")
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.cleanupForExit(interactive: controller?.userQuit ?? false)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
