// StayLid v1.0.1 — Pure-Swift macOS Control-Center Menu Bar App
// Author: H4Ha (MIT License) · Based on: 1073020318-cell/nosleep-mac (MIT, © 2026 龙皇)

import Carbon.HIToolbox
import Cocoa
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement
import SwiftUI
import UserNotifications

enum AppLanguage: String, CaseIterable {
    case system, en, zh
    static let key = "appLanguage"
    static var current: AppLanguage {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .system }
        set { if newValue == .system { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) } }
    }
    static var resolved: AppLanguage { current != .system ? current : ((Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true) ? .zh : .en) }
}
func L(_ en: String, _ zh: String) -> String { AppLanguage.resolved == .zh ? zh : en }

enum Alerts {
    @discardableResult
    static func ask(_ title: String, _ message: String, buttons: [String] = [L("OK", "好的")], style: NSAlert.Style = .informational, checkbox: (String, Bool)? = nil) -> (NSApplication.ModalResponse, Bool) {
        let a = NSAlert(); a.messageText = title; a.informativeText = message; a.alertStyle = style; buttons.forEach { a.addButton(withTitle: $0) }
        if let (t, c) = checkbox { a.showsSuppressionButton = true; a.suppressionButton?.title = t; a.suppressionButton?.state = c ? .on : .off }
        NSApp.activate(ignoringOtherApps: true); return (a.runModal(), a.suppressionButton?.state == .on)
    }
}

enum Log {
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d.appendingPathComponent("StayLid.log")
    }()
    private static let q = DispatchQueue(label: "staylid.log"), fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()
    static var disabled = false
    static func write(_ msg: String) {
        let now = Date()
        q.async {
            guard !disabled else { return }; let fm = FileManager.default
            if let sz = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, sz > 512 * 1024 {
                let old = url.appendingPathExtension("old"); try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
            }
            let data = Data("[\(fmt.string(from: now))] \(msg)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); h.closeFile() } else { try? data.write(to: url, options: .atomic) }
        }
    }
    static func flush() { q.sync {} }
    static func removeAll() { q.sync { disabled = true; try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: url.appendingPathExtension("old")) } }
}

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

enum Power {
    static let rootDomain: io_service_t = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
    private static func boolProp(_ key: String) -> Bool? {
        guard rootDomain != 0, let v = IORegistryEntryCreateCFProperty(rootDomain, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }
    static var lidClosed: Bool? { boolProp("AppleClamshellState") }
    static var clamshellCausesSleep: Bool { boolProp("AppleClamshellCausesSleep") ?? true }
    static var sleepDisabledReading: Bool? {
        if let v = boolProp("SleepDisabled") { return v }
        for line in run("/usr/bin/pmset", ["-g"]).output.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if p.count >= 2, p[0] == "SleepDisabled" { return p[1] == "1" }
        }
        return nil
    }
    static var sleepDisabled: Bool { sleepDisabledReading ?? false }
    static var sleepConfirmedEnabled: Bool { sleepDisabledReading == false }

    enum LegacyTimers { case none, allNever, v16Off }
    static func legacyTimers() -> LegacyTimers {
        var map: [String: [String: String]] = [:], sec = ""
        for raw in run("/usr/bin/pmset", ["-g", "custom"]).output.split(separator: "\n") {
            let s = String(raw); if s.hasSuffix(":") && !s.hasPrefix(" ") { sec = String(s.dropLast()); map[sec] = [:]; continue }
            let p = s.split(whereSeparator: { $0 == " " || $0 == "\t" }); if p.count >= 2, !sec.isEmpty { map[sec]?[String(p[0])] = String(p[1]) }
        }
        guard !map.isEmpty else { return .none }
        let all: (String, String, String) -> Bool = { a, b, c in map.values.allSatisfy { $0["sleep"] == a && $0["displaysleep"] == b && $0["disksleep"] == c } }
        return all("0", "0", "0") ? .allNever : ((map["Battery Power"] != nil && all("1", "10", "10")) ? .v16Off : .none)
    }

    static func battery() -> BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let maxV = d[kIOPSMaxCapacityKey] as? Int, maxV > 0 else { continue }
            return BatteryReading(onBattery: providing == kIOPSBatteryPowerValue, percent: cur * 100 / maxV)
        }
        return nil
    }
}

enum Privileged {
    static let legacyPath = "/etc/sudoers.d/nosleep", legacyRule = "ALL ALL=NOPASSWD: /usr/bin/pmset"
    static var rulePath: String { "/etc/sudoers.d/staylid-\(getuid())" }
    private static var tempPath: String { "/etc/sudoers.d/.staylid-\(getuid()).tmp" }
    static var expectedRule: String { "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1" }
    private static func read(_ path: String) -> String? { guard var t = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }; while t.hasSuffix("\n") { t.removeLast() }; return t }
    static var ownRuleInstalled: Bool { read(rulePath) == expectedRule }
    static var legacyRulePresent: Bool { read(legacyPath) == legacyRule }
    static var anyRuleAvailable: Bool { ownRuleInstalled || legacyRulePresent }

    static func setSleepDisabled(_ on: Bool) -> Bool {
        let r = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
        guard r.status == 0 else { Log.write("pmset \(on ? 1 : 0) failed (\(r.status)): \(r.output)"); return false }
        let until = Date().addingTimeInterval(on ? 2.0 : 3.0); var step = 0.005
        while Power.sleepDisabledReading != on && Date() < until { Thread.sleep(forTimeInterval: step); step = min(0.05, step * 2) }
        return Power.sleepDisabledReading.map { $0 == on } ?? on
    }
    static func appleScriptSource(_ script: String, prompt: String) -> String {
        let q: (String) -> String = { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "do shell script \(q(script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "; "))) with prompt \(q(prompt)) with administrator privileges"
    }
    static func runAsAdmin(_ script: String, prompt: String) -> String? {
        guard let asObj = NSAppleScript(source: appleScriptSource(script, prompt: prompt)) else { return L("Could not create authorization script", "无法创建授权脚本") }
        var err: NSDictionary?; asObj.executeAndReturnError(&err); guard let err = err else { return nil }
        return (err[NSAppleScript.errorNumber] as? Int) == -128 ? "cancel" : ((err[NSAppleScript.errorMessage] as? String) ?? L("Unknown error", "未知错误"))
    }
    private static let defaultTimers = "/usr/bin/pmset -b sleep 1 displaysleep 2 disksleep 10 || true\n/usr/bin/pmset -c sleep 1 displaysleep 10 disksleep 10 || true"
    private static var rmLegacy: String { "if [ \"$(/bin/cat \(legacyPath) 2>/dev/null)\" = '\(legacyRule)' ]; then /bin/rm -f \(legacyPath); fi" }
    static func installScript(restoreTimers: Bool) -> String {
        let s = "set -e\nT=\(tempPath)\n/bin/rm -f \"$T\"\n/usr/bin/printf '%s\\n' '\(expectedRule)' > \"$T\"\n/usr/sbin/chown root:wheel \"$T\"\n/bin/chmod 0444 \"$T\"\nif /usr/sbin/visudo -cf \"$T\" >/dev/null 2>&1; then /bin/mv -f \"$T\" \(rulePath); else /bin/rm -f \"$T\"; exit 1; fi\n\(rmLegacy)"
        return restoreTimers ? s + "\n" + defaultTimers : s
    }
    static func uninstallScript(restoreTimers: Bool) -> String {
        "set -e\n/usr/bin/pmset -a disablesleep 0" + (restoreTimers ? "\n" + defaultTimers : "") + "\n/bin/rm -f \(rulePath) \(tempPath)\n\(rmLegacy)"
    }
    static func install(restoreTimers: Bool, prompt: String) -> String? {
        if let err = runAsAdmin(installScript(restoreTimers: restoreTimers), prompt: prompt) { return err }
        return ownRuleInstalled ? nil : L("Failed to write sudoers configuration file", "配置文件没有写入成功")
    }
}

final class Backlight {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private let getFn: GetFn?, setFn: SetFn?, defaults = UserDefaults.standard
    private var cachedBuiltin: CGDirectDisplayID?, lastRestore: (CGDirectDisplayID, Float)?
    static let savedKey = "dimmedBrightness", savedDisplayKey = "dimmedDisplay"

    init() {
        if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
           let g = dlsym(h, "DisplayServicesGetBrightness"), let s = dlsym(h, "DisplayServicesSetBrightness") {
            getFn = unsafeBitCast(g, to: GetFn.self); setFn = unsafeBitCast(s, to: SetFn.self)
        } else { getFn = nil; setFn = nil; Log.write("⚠️ DisplayServices unavailable") }
    }
    var available: Bool { getFn != nil && setFn != nil }
    var isDimmed: Bool { defaults.object(forKey: Self.savedKey) != nil }
    @discardableResult func builtinDisplay() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), cnt: UInt32 = 0
        if CGGetOnlineDisplayList(UInt32(ids.count), &ids, &cnt) == .success, let id = ids.prefix(Int(cnt)).first(where: { CGDisplayIsBuiltin($0) != 0 }) { cachedBuiltin = id; return id }
        return cachedBuiltin
    }
    func brightness(_ d: CGDirectDisplayID) -> Float? { var v: Float = 0; return getFn?(d, &v) == 0 ? v : nil }
    func markDimmed(saved: Float, display: CGDirectDisplayID) { defaults.set(Double(saved), forKey: Self.savedKey); defaults.set(Int(display), forKey: Self.savedDisplayKey) }
    @discardableResult func dim() -> Bool {
        if isDimmed { return true }; guard let setFn = setFn, let d = builtinDisplay(), let cur = brightness(d) else { return false }
        markDimmed(saved: cur, display: d)
        guard setFn(d, 0) == 0 else { defaults.removeObject(forKey: Self.savedKey); defaults.removeObject(forKey: Self.savedDisplayKey); return false }
        Log.write("Dimmed backlight (\(String(format: "%.2f", cur)))"); return true
    }
    @discardableResult func restore(wakeDisplay: Bool = true) -> Bool {
        guard isDimmed else { return true }; guard let setFn = setFn else { defaults.removeObject(forKey: Self.savedKey); return true }
        let saved = Float(defaults.double(forKey: Self.savedKey)), target = saved.isFinite && saved > 0.02 ? min(saved, 1) : 0.5
        let d = builtinDisplay() ?? CGDirectDisplayID(defaults.integer(forKey: Self.savedDisplayKey))
        guard setFn(d, target) == 0 && (brightness(d) ?? 0) > 0.01 else { return false }
        defaults.removeObject(forKey: Self.savedKey); defaults.removeObject(forKey: Self.savedDisplayKey); lastRestore = (d, target)
        Log.write("Restored backlight (\(String(format: "%.2f", target)))")
        if wakeDisplay { var id: IOPMAssertionID = 0; if IOPMAssertionDeclareUserActivity("StayLid: Lid Opened" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(id) } } }
        return true
    }
    func reassertLastRestore() { guard !isDimmed, let (d, v) = lastRestore, let setFn = setFn else { return }; lastRestore = nil; if let now = brightness(d), now < 0.01 { _ = setFn(d, v) } }
}

final class LidWatcher {
    var onChange: ((Bool) -> Void)?, onTick: (() -> Void)?
    private var lastClosed: Bool?, port: IONotificationPortRef?, notifier: io_object_t = 0, timer: Timer?
    func start() {
        guard timer == nil else { return }; lastClosed = nil
        if Power.rootDomain != 0, let p = IONotificationPortCreate(0) {
            port = p; IONotificationPortSetDispatchQueue(p, .main)
            _ = IOServiceAddInterestNotification(p, Power.rootDomain, kIOGeneralInterest, { ref, _, msg, _ in if msg == 0xE003_4100, let ref = ref { Unmanaged<LidWatcher>.fromOpaque(ref).takeUnretainedValue().check() } }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
        }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.check(); self?.onTick?() }
        t.tolerance = 0.3; RunLoop.main.add(t, forMode: .common); timer = t; check()
    }
    func stop() {
        guard timer != nil else { return }; timer?.invalidate(); timer = nil; lastClosed = nil
        let n = notifier, p = port; notifier = 0; port = nil
        DispatchQueue.main.async { [self] in if n != 0 { IOObjectRelease(n) }; if let p = p { IONotificationPortDestroy(p) }; withExtendedLifetime(self) {} }
    }
    deinit { timer?.invalidate(); if notifier != 0 { IOObjectRelease(notifier) }; if let p = port { IONotificationPortDestroy(p) } }
    func check() { guard timer != nil, let c = Power.lidClosed, c != lastClosed else { return }; lastClosed = c; onChange?(c) }
}

final class PowerSourceWatcher {
    var onChange: (() -> Void)?; private var source: CFRunLoopSource?
    func start() {
        guard source == nil, let src = IOPSNotificationCreateRunLoopSource({ ref in if let ref = ref { Unmanaged<PowerSourceWatcher>.fromOpaque(ref).takeUnretainedValue().onChange?() } }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes); source = src
    }
    func stop() { if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes); CFRunLoopSourceInvalidate(s) }; source = nil }
    deinit { stop() }
}

final class GlobalHotKey {
    var onTrigger: (() -> Void)?; private var hotKeyRef: EventHotKeyRef?, handlerRef: EventHandlerRef?
    @discardableResult func setEnabled(_ on: Bool) -> Bool {
        if let r = hotKeyRef { UnregisterEventHotKey(r) }; if let h = handlerRef { RemoveEventHandler(h) }; hotKeyRef = nil; handlerRef = nil
        guard on else { return false }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)); let target = GetApplicationEventTarget()
        guard InstallEventHandler(target, { _, ev, ud in
            guard let ev = ev, let ud = ud else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID(signature: 0, id: 0)
            guard GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x534C_4944, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKey>.fromOpaque(ud).takeUnretainedValue().onTrigger?(); return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef) == noErr else { return false }
        guard RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x534C_4944, id: 1), target, 0, &hotKeyRef) == noErr, hotKeyRef != nil else { setEnabled(false); return false }
        return true
    }
    deinit { setEnabled(false) }
}

final class ManualEnableGate {
    private(set) var isOpen = false
    func run(canEnable: () -> Bool, prepare: () -> Bool?, submit: (Bool) -> Void) {
        guard !isOpen, canEnable() else { return }; isOpen = true; defer { isOpen = false }
        guard let consent = prepare(), canEnable() else { return }; submit(consent)
    }
}

enum OwlIcon {
    enum State: Equatable { case on, off, paused }
    static func menuBarImage(state: State, desc: String) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set(); let body = NSBezierPath(); body.move(to: NSPoint(x: 9, y: 15.2))
            let segs: [(NSPoint, NSPoint, NSPoint)] = [
                (NSPoint(x: 15, y: 16.4), NSPoint(x: 11.4, y: 15.2), NSPoint(x: 13.6, y: 15.8)), (NSPoint(x: 15.3, y: 11.6), NSPoint(x: 15.7, y: 15), NSPoint(x: 15.6, y: 13)),
                (NSPoint(x: 15.6, y: 6.4), NSPoint(x: 16.2, y: 10.2), NSPoint(x: 16.3, y: 8.2)), (NSPoint(x: 9, y: 1.8), NSPoint(x: 14.8, y: 3.4), NSPoint(x: 12.2, y: 1.8)),
                (NSPoint(x: 2.4, y: 6.4), NSPoint(x: 5.8, y: 1.8), NSPoint(x: 3.2, y: 3.4)), (NSPoint(x: 2.7, y: 11.6), NSPoint(x: 1.7, y: 8.2), NSPoint(x: 1.8, y: 10.2)),
                (NSPoint(x: 3, y: 16.4), NSPoint(x: 2.4, y: 13), NSPoint(x: 2.3, y: 15)), (NSPoint(x: 9, y: 15.2), NSPoint(x: 4.4, y: 15.8), NSPoint(x: 6.6, y: 15.2)),
            ]
            for (to, c1, c2) in segs { body.curve(to: to, controlPoint1: c1, controlPoint2: c2) }; body.close()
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
            }
            return true
        }
        img.isTemplate = true; img.accessibilityDescription = desc; return img
    }
}

// MARK: - AppStore

final class AppStore: NSObject, ObservableObject, NSPopoverDelegate {
    @Published var state = StayLidState(); @Published var now = Date(); @Published var language = AppLanguage.current; @Published var loginItemStatus = 0
    @Published private(set) var hotkeyRegistered = false
    @Published var showBadgeInMenuBar: Bool = UserDefaults.standard.object(forKey: "showMenuBarBadge") as? Bool ?? true { didSet { UserDefaults.standard.set(showBadgeInMenuBar, forKey: "showMenuBarBadge"); refreshStatusBar() } }
    @Published var hotkeyEnabled: Bool = UserDefaults.standard.object(forKey: "hotkeyEnabled") as? Bool ?? true { didSet { UserDefaults.standard.set(hotkeyEnabled, forKey: "hotkeyEnabled"); hotkeyRegistered = hotKey.setEnabled(hotkeyEnabled) } }

    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover(), backlight = Backlight(), lidWatcher = LidWatcher(), powerWatcher = PowerSourceWatcher(), hotKey = GlobalHotKey(), defaults = UserDefaults.standard
    private let workQueue = DispatchQueue(label: "staylid.work"), manualEnable = ManualEnableGate()
    private var idleAssertion: IOPMAssertionID = 0, uiTimer: Timer?, syncTimer: Timer?, debounceWork: DispatchWorkItem?, retryWork: DispatchWorkItem?, lastIconState: OwlIcon.State?, observers: [NSObjectProtocol] = []
    static let releasesURL = "https://github.com/H4Ha/StayLid/releases"

    override init() {
        super.init()
        state.shouldRestoreOnLaunch = (defaults.object(forKey: "restoreOnLaunch") as? Bool) ?? false; state.pausedForLowBattery = (defaults.object(forKey: "pausedForLowBattery") as? Bool) ?? false
        let dl = defaults.double(forKey: "autoOffDeadline"); state.deadline = dl > 0 ? dl : nil; state.timerTotalDuration = defaults.double(forKey: "autoOffTotalDuration")
        state.batteryThreshold = max(0, min(80, defaults.object(forKey: "batteryThreshold") as? Int ?? 20)); cleanupLegacyTmp()
        lidWatcher.onChange = { [weak self] c in self?.dispatch(.lidChanged(closed: c, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        lidWatcher.onTick = { [weak self] in self?.dispatch(.lidTick(lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        powerWatcher.onChange = { [weak self] in self?.dispatch(.batteryChanged(Power.battery(), ruleAvailable: Privileged.anyRuleAvailable)) }
        hotKey.onTrigger = { [weak self] in DispatchQueue.main.async { guard let self = self, self.hotkeyRegistered else { return }; self.toggleFromUser() } }; hotkeyRegistered = hotKey.setEnabled(hotkeyEnabled)
        if let btn = statusItem.button { btn.target = self; btn.action = #selector(statusBarClicked(_:)); btn.sendAction(on: [.leftMouseUp, .rightMouseUp]) }
        popover.behavior = .transient; popover.delegate = self
        dispatch(.launch(sleepDisabled: Power.sleepDisabled, backlightDimmed: backlight.isDimmed, lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep, battery: Power.battery(), ruleAvailable: Privileged.anyRuleAvailable))
        refreshLoginStatus(); refreshStatusBar()
        let ws = NSWorkspace.shared.notificationCenter
        observers = [
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.dispatch(.wake(sleepDisabled: Power.sleepDisabledReading, battery: Power.battery(), lidClosed: Power.lidClosed, ruleAvailable: Privileged.anyRuleAvailable)) },
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.dispatch(.displayWake(lidClosed: Power.lidClosed)) },
            ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.workQueue.sync {}; self?.dispatch(.powerOffRequested(beforeCleanupSleepDisabled: Power.sleepDisabledReading)) },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.dispatch(.displayWake(lidClosed: Power.lidClosed)) },
        ]
        if Privileged.legacyRulePresent { let d = defaults.double(forKey: "upgradeDeclinedAt"); if d == 0 || Date().timeIntervalSince1970 - d > 7 * 86400 { DispatchQueue.main.async { [weak self] in self?.offerSecurityUpgrade() } } }
    }

    deinit { observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) } }
    func popoverDidClose(_ n: Notification) { popover.contentViewController = nil; reconcileTimersAndWatchers() }

    func dispatch(_ event: StayLidEvent) {
        let nowDate = Date(); now = nowDate; var next = state
        if !next.uninstalled {
            switch event {
            case .enableCompleted, .disableCompleted, .systemSync, .setBatteryThreshold, .restoreRetryFired, .powerOffGraceElapsed, .exitCleanup, .powerOffRequested, .uninstallCommit:
                next.battery = Power.battery(); next.lidClosed = Power.lidClosed; next.clamshellCausesSleep = Power.clamshellCausesSleep; next.ruleAvailable = Privileged.anyRuleAvailable
            case .lidDebounceFired, .wake, .displayWake:
                next.lidClosed = Power.lidClosed; next.clamshellCausesSleep = Power.clamshellCausesSleep
            default: break
            }
        }
        let fx = StayLidCore.reduce(&next, event: event, now: nowDate.timeIntervalSince1970)
        state = next; reconcileTimersAndWatchers(); fx.forEach(execute); refreshStatusBar()
    }
    private func syncNow() { dispatch(.batteryChanged(Power.battery(), ruleAvailable: Privileged.anyRuleAvailable)); dispatch(.systemSync(sleepDisabled: Power.sleepDisabledReading, ruleAvailable: Privileged.anyRuleAvailable)) }

    private func persistState() {
        let sb: (Bool, String) -> Void = { v, k in if v { self.defaults.set(true, forKey: k) } else { self.defaults.removeObject(forKey: k) } }
        sb(state.shouldRestoreOnLaunch, "restoreOnLaunch"); sb(state.pausedForLowBattery, "pausedForLowBattery")
        if let dl = state.deadline { defaults.set(dl, forKey: "autoOffDeadline"); defaults.set(state.timerTotalDuration, forKey: "autoOffTotalDuration") }
        else { defaults.removeObject(forKey: "autoOffDeadline"); defaults.removeObject(forKey: "autoOffTotalDuration") }
        defaults.set(state.batteryThreshold, forKey: "batteryThreshold")
    }

    private func reconcileTimersAndWatchers() {
        let running = !state.terminating && !state.uninstalled
        if running && syncTimer == nil { let st = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.syncNow() }; st.tolerance = 5; RunLoop.main.add(st, forMode: .common); syncTimer = st }
        else if !running { syncTimer?.invalidate(); syncTimer = nil }
        if state.lidWatcherActive { lidWatcher.start() } else { lidWatcher.stop() }
        if state.powerWatcherActive { powerWatcher.start() } else { powerWatcher.stop() }
        debounceWork?.cancel(); debounceWork = nil
        if let due = state.pendingDimAt { let w = DispatchWorkItem { [weak self] in self?.dispatch(.lidTick(lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep)) }; debounceWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, due - Date().timeIntervalSince1970), execute: w) }
        retryWork?.cancel(); retryWork = nil
        if let pr = state.pendingRestore { let w = DispatchWorkItem { [weak self] in self?.dispatch(.restoreRetryFired(ruleAvailable: Privileged.anyRuleAvailable)) }; retryWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, pr.at - Date().timeIntervalSince1970), execute: w) }
        let needTick = running && (state.deadline != nil || popover.isShown)
        if needTick && uiTimer == nil { let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in guard let self = self else { return }; self.now = Date(); if self.state.deadline != nil { self.dispatch(.timerTick) } else { self.refreshStatusBar() } }; t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); uiTimer = t }
        else if !needTick { uiTimer?.invalidate(); uiTimer = nil }
    }

    private func execute(_ fx: StayLidEffect) {
        switch fx {
        case .persistState: persistState()
        case .setSleepDisabled(let on): workQueue.async { [weak self] in let ok = Privileged.setSleepDisabled(on), confirmed = !on && Power.sleepConfirmedEnabled; DispatchQueue.main.async { self?.dispatch(on ? .enableCompleted(ok: ok) : .disableCompleted(ok: ok, sleepConfirmedEnabled: confirmed)) } }
        case .syncDisableSleepOnExit(let interactive):
            persistState()
            if !Privileged.setSleepDisabled(false) && !Power.sleepConfirmedEnabled, interactive, let err = Privileged.runAsAdmin("/usr/bin/pmset -a disablesleep 0", prompt: L("StayLid needs authorization to restore normal system sleep before quitting.", "StayLid 退出前需要恢复系统的正常休眠。")) { Log.write("⚠️ Admin fallback failed: \(err)"); showKindAlert(.sleepStillDisabled) }
        case .sleepNow: workQueue.async { guard Power.lidClosed == true, Power.clamshellCausesSleep else { return }; run("/usr/bin/pmset", ["sleepnow"]) }
        case .acquireIdleAssertion:
            guard idleAssertion == 0 else { return }; var id: IOPMAssertionID = 0
            let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "StayLid" as CFString, &id) == kIOReturnSuccess && id != 0
            if ok { idleAssertion = id }; dispatch(.assertionResult(held: ok))
        case .releaseIdleAssertion: if idleAssertion != 0 { IOPMAssertionRelease(idleAssertion); idleAssertion = 0 }
        case .dimBacklight: dispatch(.backlightDimResult(ok: backlight.dim()))
        case .restoreBacklight(let wake): dispatch(.backlightRestoreResult(ok: backlight.restore(wakeDisplay: wake)))
        case .reassertBacklightSoon: DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in if Power.lidClosed != true { self?.backlight.reassertLastRestore() } }
        case .schedulePowerOffGrace(let token): DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.dispatch(.powerOffGraceElapsed(token: token, sleepDisabled: Power.sleepDisabledReading, ruleAvailable: Privileged.anyRuleAvailable)) }
        case .notify(let k): sendNotification(k)
        case .alert(let k): showKindAlert(k)
        }
    }

    @objc func statusBarClicked(_ sender: NSStatusBarButton) {
        if let ev = NSApp.currentEvent, ev.type == .rightMouseUp || ev.modifierFlags.contains(.option) { toggleFromUser(); return }
        if popover.isShown { popover.performClose(sender); reconcileTimersAndWatchers() } else {
            now = Date(); syncNow(); refreshLoginStatus(); let hc = NSHostingController(rootView: StayLidPopoverView(store: self))
            if #available(macOS 13.0, *) { hc.sizingOptions = .preferredContentSize }
            popover.contentViewController = hc; popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY); NSApp.activate(ignoringOtherApps: true); reconcileTimersAndWatchers()
        }
    }

    private var canEnableManually: Bool { !state.isBusy && !state.terminating && !state.isOn }
    func toggleFromUser() { guard !manualEnable.isOpen, !state.terminating else { return }; if state.isOn { dispatch(.requestDisable) } else { enableWithChecks(timerDuration: nil) } }
    func startTimer(duration: TimeInterval, deadline: Date? = nil) {
        guard !manualEnable.isOpen, !state.terminating else { return }; let end = deadline?.timeIntervalSince1970
        if state.isOn { dispatch(.setTimer(duration: duration, deadline: end)) } else { enableWithChecks(timerDuration: duration, timerDeadline: end) }
    }
    func setLanguage(_ lang: AppLanguage) { AppLanguage.current = lang; language = lang; lastIconState = nil; refreshStatusBar() }
    func refreshLoginStatus() { if #available(macOS 13.0, *) { loginItemStatus = SMAppService.mainApp.status == .enabled ? 1 : (SMAppService.mainApp.status == .requiresApproval ? 2 : 0) } }
    func quitApp() { popover.performClose(nil); state.userQuit = true; NSApp.terminate(nil) }
    func cleanupForExit(interactive: Bool) { syncTimer?.invalidate(); syncTimer = nil; uiTimer?.invalidate(); uiTimer = nil; workQueue.sync {}; dispatch(.exitCleanup(interactive: interactive, beforeCleanupSleepDisabled: Power.sleepDisabledReading)); Log.flush() }

    private func enableWithChecks(timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil) {
        manualEnable.run(canEnable: { self.canEnableManually }, prepare: {
            if !Privileged.anyRuleAvailable {
                if let err = Privileged.install(restoreTimers: false, prompt: L("StayLid needs one-time administrator authorization so toggling awake mode won't ask for your password again. This rule only allows your account to run 'pmset -a disablesleep 0' and '1'.", "StayLid 需要配置一次管理员授权，以后开关不再需要输入密码。授权只允许你的账户执行 'pmset -a disablesleep 0' 与 '1' 这两条命令。")) {
                    if err != "cancel" { Alerts.ask(L("Authorization Failed", "免密配置失败"), err) }; return nil
                }
            }
            guard self.canEnableManually else { return nil }
            guard let b = Power.battery(), b.onBattery, self.state.batteryThreshold > 0, b.percent <= self.state.batteryThreshold else { return false }
            let (resp, _) = Alerts.ask(L("Battery is at \(b.percent)%", "电量只剩 \(b.percent)%"), L("Low-battery protection is set to \(self.state.batteryThreshold)%. If you enable StayLid anyway, it won't auto-pause for low battery until you plug in or charge above \(self.state.batteryThreshold)%.", "低电量保护设为 \(self.state.batteryThreshold)%。如果仍然开启，这次不会因为电量低而自动暂停，直到接上电源或电量回到 \(self.state.batteryThreshold)% 以上。"), buttons: [L("Enable Anyway", "仍然开启"), L("Cancel", "取消")])
            return resp == .alertFirstButtonReturn ? true : nil
        }, submit: { self.dispatch(.requestEnable(lowBatteryConsent: $0, timerDuration: timerDuration, timerDeadline: timerDeadline)) })
    }
    private var allNeverNotice: String { L("\n\nYour display, system, and disk sleep timers are all set to 'Never', likely left over from a legacy tool (macOS defaults: 2 min on battery, 10 min on AC).", "\n\n检测到显示器、系统和硬盘睡眠时间都是「永不」，很可能是旧版留下的。（macOS 默认：用电池 2 分钟、接电源 10 分钟关显示器。）") }

    func toggleLoginItem() {
        guard #available(macOS 13.0, *) else { return }; let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else {
                if svc.status != .requiresApproval { try svc.register() }
                if svc.status == .requiresApproval { Alerts.ask(L("Approval Required in System Settings", "需要在系统设置里允许"), L("Please allow 'StayLid' under System Settings → General → Login Items.", "请在「系统设置 → 通用 → 登录项」中允许「StayLid」。")); SMAppService.openSystemSettingsLoginItems() }
            }
        } catch { Alerts.ask(L("Failed to Update Launch at Login", "设置开机自动启动失败"), error.localizedDescription) }
        refreshLoginStatus()
    }

    func uninstallApp() {
        popover.performClose(nil); let allNever = Power.legacyTimers() == .allNever
        var msg = L("This will:\n• Disable StayLid and restore normal sleep\n• Remove the sudoers rule (requires admin password)\n• Delete StayLid logs and preferences\n• Move StayLid.app to Trash\n\nThis action cannot be undone.", "将执行以下操作：\n• 关闭 StayLid，恢复系统正常休眠\n• 删除免密配置（需要输入一次管理员密码）\n• 删除本 App 的日志和偏好设置\n• 把 StayLid 移到废纸篓\n\n此操作不可撤销。")
        if allNever { msg += allNeverNotice }
        if Privileged.legacyRulePresent { msg += L("\n\nThe legacy nosleep-mac rule (/etc/sudoers.d/nosleep) will also be removed. If nosleep-mac v1.6 or older is still used on this Mac, it will need to be authorized again.", "\n\n同时会删除旧版 nosleep-mac 的免密配置（/etc/sudoers.d/nosleep）。如果这台 Mac 上还在使用 nosleep-mac v1.6 或更早版本，需要重新授权。") }
        let (resp, restoreTimers) = Alerts.ask(L("Uninstall StayLid?", "确认卸载 StayLid？"), msg, buttons: [L("Uninstall", "确认卸载"), L("Cancel", "取消")], style: .critical, checkbox: allNever ? (L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间"), Privileged.legacyRulePresent) : nil)
        guard resp == .alertFirstButtonReturn else { return }
        workQueue.sync {}; let fm = FileManager.default
        if fm.fileExists(atPath: Privileged.rulePath) || Privileged.legacyRulePresent || !Power.sleepConfirmedEnabled || restoreTimers {
            if let err = Privileged.runAsAdmin(Privileged.uninstallScript(restoreTimers: restoreTimers), prompt: L("StayLid needs authorization to remove its sudoers rule and restore normal sleep.", "StayLid 需要管理员授权以删除免密配置并恢复系统休眠。")) { if err != "cancel" { Alerts.ask(L("Uninstall Failed", "卸载失败"), err) }; return }
        }
        let ruleGone = !fm.fileExists(atPath: Privileged.rulePath)
        guard ruleGone else { Alerts.ask(L("Uninstall Failed", "卸载失败"), L("The sudoers rule file was not removed: \(Privileged.rulePath)", "免密配置文件没有删除：\(Privileged.rulePath)")); return }
        dispatch(.uninstallCommit(sleepConfirmedEnabled: Power.sleepConfirmedEnabled, ruleRemoved: ruleGone)); guard state.uninstalled else { return }
        for i in 1...10 where backlight.isDimmed && !backlight.restore(wakeDisplay: Power.lidClosed != true) { if i < 10 { Thread.sleep(forTimeInterval: 0.3) } }
        if backlight.isDimmed { Alerts.ask(L("Could Not Restore Brightness", "屏幕亮度没能自动恢复"), L("If your built-in display looks dark, press the brightness keys on your keyboard.", "如果屏幕很暗或是黑的，请按键盘上的亮度键调亮。")) }
        if #available(macOS 13.0, *) { try? SMAppService.mainApp.unregister() }
        if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }; Log.removeAll()
        let url = Bundle.main.bundleURL
        NSWorkspace.shared.recycle([url]) { _, err in DispatchQueue.main.async { if err != nil { Alerts.ask(L("Cleanup Complete", "清理完成"), L("System settings were restored. Please drag StayLid.app to Trash manually:\n\(url.path)", "系统设置已恢复，请手动将 StayLid 拖到废纸篓：\n\(url.path)")) }; NSApp.terminate(nil) } }
    }

    private func offerSecurityUpgrade() {
        guard Privileged.legacyRulePresent else { return }; let timers = Power.legacyTimers()
        var msg = L("A legacy sudoers rule (/etc/sudoers.d/nosleep) was found that allows any user on this Mac to run any pmset command without a password.\n\nStayLid uses a scoped per-user rule that allows only your account to toggle 'pmset -a disablesleep 0/1'. Upgrading removes the legacy rule; other accounts on this Mac that still use the old app will need to authorize again.", "检测到旧版免密配置（/etc/sudoers.d/nosleep），它允许这台 Mac 上的任何账户免密执行 pmset 的所有功能。\n\nStayLid 仅允许你的账户执行 'pmset -a disablesleep 0/1' 这两条命令。升级会删除旧版配置；这台 Mac 上其他账户如果还在用旧版，需要各自重新授权。")
        if timers == .allNever { msg += allNeverNotice }
        else if timers == .v16Off { msg += L("\n\nYour battery display sleep timer is set to 10 minutes, possibly overridden by a legacy tool (macOS default: 2 min).", "\n\n检测到用电池时关显示器的时间是 10 分钟，可能是旧版关闭时统一设置的（macOS 默认 2 分钟）。") }
        let (resp, restore) = Alerts.ask(L("Tighten Legacy Sudoers Rule (Recommended)", "收紧旧版免密配置（建议）"), msg,
            buttons: [L("Upgrade", "升级"), L("Later", "以后再说")], checkbox: timers != .none ? (L("Also restore macOS default sleep timers", "同时恢复 macOS 默认睡眠时间"), timers == .allNever) : nil)
        guard resp == .alertFirstButtonReturn else { defaults.set(Date().timeIntervalSince1970, forKey: "upgradeDeclinedAt"); return }
        if let err = Privileged.install(restoreTimers: timers != .none && restore, prompt: L("StayLid will tighten the passwordless sudoers configuration to only the two sleep-toggle commands.", "StayLid 将收紧免密配置，只保留开关所需的两条命令。")) { if err != "cancel" { Alerts.ask(L("Upgrade Failed", "升级失败"), err) } }
        else { defaults.removeObject(forKey: "upgradeDeclinedAt") }
    }

    func refreshStatusBar() {
        guard let btn = statusItem.button else { return }
        let next: OwlIcon.State = state.isOn ? .on : (state.isPaused ? .paused : .off)
        if lastIconState != next {
            lastIconState = next
            btn.image = OwlIcon.menuBarImage(state: next, desc: next == .on ? L("StayLid: Active", "StayLid：已开启") : (next == .paused ? L("StayLid: Paused (Low Battery)", "StayLid：低电量暂停") : L("StayLid: Off", "StayLid：已关闭")))
            btn.imagePosition = .imageLeading
        }
        if showBadgeInMenuBar, state.isOn, let dl = state.deadline {
            let rem = dl - now.timeIntervalSince1970; btn.title = rem > 0 ? " " + StayLidCore.formatCompactBadge(rem) : ""
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else { btn.title = "" }
        btn.toolTip = state.isOn ? L("StayLid — Active", "StayLid — 已开启") : (state.isPaused ? L("StayLid — Paused (Low Battery)", "StayLid — 低电量暂停") : L("StayLid — Off", "StayLid — 已关闭"))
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
        case .lowBatteryPaused(let pct): return (L("Low Battery (Paused)", "电量低（已暂停）"), pct.map { L("Battery is at \($0)%. StayLid is paused and will auto-resume when plugged in or charged.", "当前电量 \($0)%，StayLid 已暂停；接通电源或电量恢复后将自动重新开启") } ?? L("Unable to read battery status. StayLid remains paused until power recovers.", "暂时无法读取电池状态，StayLid 保持暂停；接通电源或电量恢复后将自动重新开启"))
        case .lowBatteryOff: return (L("Low Battery", "电量低"), L("StayLid turned off to protect your battery.", "StayLid 已自动关闭，避免电池耗尽"))
        case .timerEnded: return (L("Timer Ended", "定时已结束"), L("StayLid turned off automatically. Normal sleep restored.", "StayLid 已自动关闭，电脑恢复正常休眠"))
        case .timerOffFailed: return (L("Auto-Off Failed", "定时关闭失败"), L("Will retry every 30 seconds.", "将每 30 秒重试一次"))
        case .missingRule: return (L("StayLid Did Not Auto-Resume", "StayLid 未自动恢复"), L("Authorization rule is missing. Please re-enable StayLid from the menu bar.", "缺少免密配置，请点击菜单栏重新开启"))
        case .autoResumed: return (L("StayLid Auto-Resumed", "StayLid 已自动恢复"), L("Power or battery recovered. StayLid is active again.", "电源或电量已恢复，StayLid 已重新开启"))
        case .autoResumeFailed(let b): return (L("StayLid Failed to Auto-Resume", "StayLid 未能自动恢复"), b ? L("Failed to re-enable after power recovered. Please enable StayLid manually.", "电源恢复后重新开启失败，请点击菜单栏图标手动开启") : L("Failed to restore after restart. Please enable StayLid manually.", "重启后恢复失败，请点击菜单栏图标重新开启"))
        case .externallyDisabled: return (L("StayLid Disabled", "StayLid 已关闭"), L("System sleep settings were restored externally.", "检测到系统休眠设置被外部恢复为正常休眠"))
        } }()
        let c = UNMutableNotificationContent(); c.title = p.0; c.body = p.1
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { _ in }
    }
}

// MARK: - SwiftUI Control-Center UI (macOS 11.0+)

struct VisualEffectBg: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView { let v = NSVisualEffectView(); v.material = .popover; v.blendingMode = .behindWindow; v.state = .active; return v }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct GlassCard<C: View>: View {
    var tint = Color.primary.opacity(0.055), border = Color.primary.opacity(0.10)
    @ViewBuilder var content: () -> C
    var body: some View { content().padding(11).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(border, lineWidth: 0.75)) }
}

struct AccentSwitch: View {
    var isOn: Bool, color: Color, label: String, disabled = false, action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? color : Color.primary.opacity(0.18)).frame(width: 40, height: 22)
                Circle().fill(Color.white).shadow(color: Color.black.opacity(0.22), radius: 2, y: 1).frame(width: 18, height: 18).padding(2)
            }.animation(.spring(response: 0.22, dampingFraction: 0.8), value: isOn)
        }.buttonStyle(PlainButtonStyle()).disabled(disabled).opacity(disabled ? 0.5 : 1)
            .accessibility(label: Text(label)).accessibility(value: Text(isOn ? L("On", "开") : L("Off", "关"))).help(label)
    }
}

struct StayLidPopoverView: View {
    static let emerald = Color(red: 0.20, green: 0.78, blue: 0.55), amber = Color(red: 0.95, green: 0.64, blue: 0.18)
    private static let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    @ObservedObject var store: AppStore
    @State var showAbout = false; @State var showCustomTimer = false; @State var customMode = 0
    @State var customHours = 1; @State var customMinutes = 30; @State var targetClock = Date().addingTimeInterval(3600); @State var showCustomBattery = false

    private var accent: Color { store.state.isOn ? Self.emerald : (store.state.isPaused ? Self.amber : .secondary) }
    private var backlightWarning: Bool { !store.backlight.available || store.state.dimFailures >= StayLidState.maxDimFailures }
    private var appIcon: NSImage { (Bundle.main.path(forResource: "AppIcon", ofType: "icns").flatMap(NSImage.init(contentsOfFile:))) ?? NSApp.applicationIconImage ?? OwlIcon.menuBarImage(state: .on, desc: "StayLid") }

    var body: some View {
        ZStack { VisualEffectBg().edgesIgnoringSafeArea(.all); if showAbout { aboutPane } else { mainPane } }
            .frame(width: 328).animation(.easeInOut(duration: 0.16), value: showAbout).animation(.easeInOut(duration: 0.16), value: showCustomTimer)
            .animation(.easeInOut(duration: 0.16), value: showCustomBattery).animation(.easeInOut(duration: 0.16), value: customMode)
            .animation(.easeInOut(duration: 0.16), value: store.state.deadline != nil).animation(.easeInOut(duration: 0.16), value: store.state.isPaused)
    }

    var mainPane: some View {
        VStack(spacing: 10) {
            GlassCard(tint: (store.state.isOn || store.state.isPaused) ? accent.opacity(0.12) : Color.primary.opacity(0.055), border: (store.state.isOn || store.state.isPaused) ? accent.opacity(0.35) : Color.primary.opacity(0.10)) {
                VStack(spacing: 9) {
                    HStack(spacing: 10) {
                        Image(nsImage: appIcon).resizable().interpolation(.high).frame(width: 38, height: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("StayLid").font(.system(size: 15, weight: .bold, design: .rounded))
                                Text(store.state.isBusy ? L("Updating…", "切换中…") : (store.state.isOn ? L("Active", "运行中") : (store.state.isPaused ? L("Paused", "已暂停") : L("Off", "已关闭")))).font(.system(size: 10, weight: .semibold, design: .rounded)).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(accent.opacity(0.18))).foregroundColor(accent)
                            }
                            Text(store.state.isOn ? (backlightWarning ? L("Stays awake with lid closed", "合盖保持运行") : L("Lid closed · display dims", "合盖运行 · 自动熄屏省电")) : (store.state.isPaused ? L("Low battery · resumes on power", "低电量暂停 · 接电后自动恢复") : L("Normal macOS sleep behavior", "系统默认正常休眠"))).font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4); AccentSwitch(isOn: store.state.isOn, color: Self.emerald, label: L("Keep awake with lid closed", "合盖保持运行"), disabled: store.state.isBusy) { store.toggleFromUser() }
                    }
                    HStack(spacing: 6) {
                        if let b = store.state.battery { chip(b.onBattery ? "battery.75" : "bolt.fill", b.onBattery ? "\(b.percent)%" : L("\(b.percent)% AC", "\(b.percent)% 接电源"), (b.onBattery && store.state.batteryThreshold > 0 && b.percent <= store.state.batteryThreshold) ? .orange : .secondary) }
                        if let c = store.state.lidClosed { chip("laptopcomputer", c ? L("Lid Closed", "已合盖") : L("Lid Open", "已开盖"), .secondary) }
                        if store.state.isOn, let st = store.state.sessionStartedAt { chip("clock.fill", StayLidCore.formatCompactBadge(max(0, store.now.timeIntervalSince1970 - st)), accent) }
                        Spacer()
                    }
                    if store.state.isOn && backlightWarning {
                        HStack(alignment: .top, spacing: 6) { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundColor(Self.amber); Text(L("Cannot control display brightness; screen may stay on with lid closed", "无法控制屏幕亮度，合盖后屏幕可能不灭")).font(.system(size: 10.5, weight: .medium)).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    }
                    if store.state.isPaused { HStack(spacing: 8) { pill(L("Resume Now", "立即恢复"), true, accent) { if store.state.isPaused { store.toggleFromUser() } }; pill(L("Cancel Auto-Resume", "取消自动恢复"), false, .secondary) { if store.state.isPaused { store.dispatch(.cancelLowBatteryPause) } } } }
                }
            }
            if let dl = store.state.deadline {
                let dlDate = Date(timeIntervalSince1970: dl), rem = max(0, dl - store.now.timeIntervalSince1970), prog = min(1, max(0, rem / max(1, store.state.timerTotalDuration > 0 ? store.state.timerTotalDuration : rem)))
                GlassCard(tint: Color.blue.opacity(0.08), border: Color.blue.opacity(0.24)) {
                    VStack(spacing: 7) {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "timer").font(.system(size: 13, weight: .semibold)).foregroundColor(.blue); Text(StayLidCore.formatRemaining(rem)).font(.system(size: 20, weight: .bold, design: .monospaced)); Spacer()
                            Text(untilLabel(dlDate)).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                        }
                        GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Color.primary.opacity(0.10)); Capsule().fill(Color.blue.opacity(0.85)).frame(width: g.size.width * CGFloat(prog)) } }.frame(height: 4).accessibility(label: Text(L("Timer progress", "定时进度"))).accessibility(value: Text("\(Int(prog * 100))%"))
                        HStack(spacing: 6) {
                            if store.state.isOn { pill("+15m", false, .blue) { store.dispatch(.extendTimer(seconds: 900)) }; pill("+30m", false, .blue) { store.dispatch(.extendTimer(seconds: 1800)) }; pill(L("Cancel Timer", "取消定时"), false, .red) { store.dispatch(.cancelTimer) } }
                            else { Text(L("Still counting while paused", "暂停期间照常计时")).font(.system(size: 10.5)).foregroundColor(.secondary); Spacer(); pill(L("Cancel Timer", "取消定时"), false, .red, expand: false) { store.dispatch(.cancelTimer) } }
                        }
                    }
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(L("Auto-Off Timer", "定时关闭"), systemImage: "hourglass").font(.system(size: 12, weight: .semibold)); Spacer()
                        Button(action: { showCustomTimer.toggle() }) { HStack(spacing: 4) { Image(systemName: showCustomTimer ? "chevron.up" : "slider.horizontal.3").font(.system(size: 10, weight: .semibold)); Text(L("Custom", "自定义")).font(.system(size: 11, weight: .medium)) }.padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(showCustomTimer ? Color.blue.opacity(0.18) : Color.primary.opacity(0.08))).foregroundColor(showCustomTimer ? .blue : .primary) }.buttonStyle(PlainButtonStyle()).accessibility(label: Text(L("Custom timer", "自定义定时"))).accessibility(value: Text(showCustomTimer ? L("Expanded", "已展开") : L("Collapsed", "已收起")))
                    }
                    HStack(spacing: 5) { ForEach([(30, "30m"), (60, "1h"), (120, "2h"), (240, "4h"), (480, "8h")], id: \.0) { mins, lbl in pill(lbl, false, .blue) { store.startTimer(duration: TimeInterval(mins * 60)); showCustomTimer = false }.disabled(store.state.isBusy) } }
                    if showCustomTimer {
                        Divider().opacity(0.4)
                        HStack(spacing: 4) { pill(L("Duration", "按时长"), customMode == 0, .blue) { customMode = 0 }; pill(L("Until Time", "到指定时刻"), customMode == 1, .blue) { customMode = 1 } }
                        if customMode == 0 {
                            HStack(spacing: 8) { stepperBox(L("Hours", "小时"), $customHours, 0...24); stepperBox(L("Minutes", "分钟"), $customMinutes, 0...59) }.onChange(of: customHours) { if $0 >= 24 { customMinutes = 0 } }.onChange(of: customMinutes) { if customHours >= 24 && $0 > 0 { customMinutes = 0 } }
                            HStack(spacing: 5) { ForEach([(0, 15, "15m"), (0, 45, "45m"), (1, 30, "1.5h"), (3, 0, "3h"), (6, 0, "6h")], id: \.2) { h, m, lbl in Button(lbl) { customHours = h; customMinutes = m }.font(.system(size: 10, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(Color.primary.opacity(0.07))).buttonStyle(PlainButtonStyle()) } }
                        } else {
                            HStack { Text(L("Stop awake mode at", "定时关闭时刻")).font(.system(size: 11)).foregroundColor(.secondary); Spacer(); DatePicker(L("Stop awake mode at", "定时关闭时刻"), selection: $targetClock, displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(StepperFieldDatePickerStyle()).frame(width: 96) }.padding(.vertical, 2)
                        }
                        let preview = computedCustomDeadline(), startDisabled = store.state.isBusy || (customMode == 0 && customHours == 0 && customMinutes == 0)
                        HStack {
                            Text(preview.summary).font(.system(size: 10.5, weight: .medium)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true); Spacer()
                            Button(action: {
                                if customMode == 0 { store.startTimer(duration: StayLidCore.clampedCustomDuration(hours: customHours, minutes: customMinutes)) }
                                else { let c = Calendar.current.dateComponents([.hour, .minute], from: targetClock); store.startTimer(duration: 0, deadline: StayLidCore.deadlineForClockTime(hour: c.hour ?? 0, minute: c.minute ?? 0, now: Date())) }
                                showCustomTimer = false
                            }) { Text(L("Start Timer", "开始定时")).font(.system(size: 11, weight: .semibold)).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.blue)) }.buttonStyle(PlainButtonStyle()).keyboardShortcut(.defaultAction).disabled(startDisabled).opacity(startDisabled ? 0.45 : 1)
                        }
                    }
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack { Label(L("Low-Battery Protection", "低电量保护"), systemImage: "battery.25").font(.system(size: 12, weight: .semibold)); Spacer(); Text(store.state.batteryThreshold > 0 ? "≤ \(store.state.batteryThreshold)%" : L("Off", "关闭")).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundColor(.secondary) }
                    HStack(spacing: 5) {
                        ForEach([(0, L("Off", "关")), (10, "10%"), (20, "20%"), (30, "30%")], id: \.0) { pct, lbl in pill(lbl, store.state.batteryThreshold == pct && !showCustomBattery, .orange) { showCustomBattery = false; store.dispatch(.setBatteryThreshold(pct)) } }
                        pill(L("Custom", "自定义"), showCustomBattery || ![0, 10, 20, 30].contains(store.state.batteryThreshold), .orange) { showCustomBattery.toggle() }
                    }
                    if showCustomBattery {
                        HStack {
                            Text(L("Pause at or below", "电量 ≤ 此值时暂停")).font(.system(size: 11)).foregroundColor(.secondary); Spacer()
                            stepBtn("−", 24, false, L("Decrease threshold", "降低阈值")) { let t = store.state.batteryThreshold; if t > 0 { store.dispatch(.setBatteryThreshold(max(5, t - 5))) } }
                            Text(store.state.batteryThreshold > 0 ? "\(store.state.batteryThreshold)%" : L("Off", "关")).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 40)
                            stepBtn("+", 24, false, L("Increase threshold", "提高阈值")) { let t = store.state.batteryThreshold; store.dispatch(.setBatteryThreshold(min(80, t == 0 ? 5 : t + 5))) }
                        }
                    }
                    if store.state.batteryThreshold > 0 { Text(L("Auto-pauses at ≤\(store.state.batteryThreshold)% on battery; resumes on AC or ≥\(store.state.batteryResumePercent)%.", "使用电池且电量 ≤\(store.state.batteryThreshold)% 时自动暂停；接通电源或电量回升至 ≥\(store.state.batteryResumePercent)% 时自动恢复。")).font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            GlassCard {
                VStack(spacing: 7) {
                    rowToggle(L("Show Countdown in Menu Bar", "菜单栏显示倒计时"), store.showBadgeInMenuBar) { store.showBadgeInMenuBar.toggle() }
                    rowToggle(L("Global Shortcut (⌃⌥⌘L)", "全局快捷键（⌃⌥⌘L）"), store.hotkeyEnabled) { store.hotkeyEnabled.toggle() }
                    if store.hotkeyEnabled && !store.hotkeyRegistered { Text(L("Shortcut unavailable", "快捷键不可用")).font(.system(size: 10.5)).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    if #available(macOS 13.0, *) {
                        HStack { Text(L("Launch at Login", "开机自动启动")).font(.system(size: 11.5)); if store.loginItemStatus == 2 { Text(L("Needs Approval", "待允许")).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.orange).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Color.orange.opacity(0.16))) }; Spacer(); AccentSwitch(isOn: store.loginItemStatus == 1, color: Self.emerald, label: L("Launch at Login", "开机自动启动")) { store.toggleLoginItem() } }
                    } else { Text(L("To launch at login, add StayLid under System Preferences → Users & Groups → Login Items.", "如需登录时自动启动，请在「系统偏好设置 → 用户与群组 → 登录项」中手动添加 StayLid。")).font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                    HStack { Text(L("Language", "语言")).font(.system(size: 11.5)); Spacer(); HStack(spacing: 3) { ForEach([(AppLanguage.system, L("Auto", "自动")), (.en, "EN"), (.zh, "中文")], id: \.0) { lang, lbl in pill(lbl, store.language == lang, .blue, expand: false) { store.setLanguage(lang) } } } }
                }
            }
            HStack(spacing: 10) { footerBtn("info.circle", L("About", "关于"), .secondary) { showAbout = true }; Spacer(); footerBtn("power", L("Quit", "退出"), .secondary) { store.quitApp() }; footerBtn("trash", L("Uninstall", "卸载"), .red.opacity(0.85)) { store.uninstallApp() } }.padding(.horizontal, 4)
        }.padding(12)
    }

    var aboutPane: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
        return VStack(spacing: 12) {
            HStack {
                Button(action: { showAbout = false }) { HStack(spacing: 4) { Image(systemName: "chevron.left"); Text(L("Back", "返回")) }.font(.system(size: 12, weight: .medium)) }.buttonStyle(PlainButtonStyle())
                Spacer(); Text(L("About StayLid", "关于 StayLid")).font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary); Spacer(); Color.clear.frame(width: 44, height: 1).accessibility(hidden: true)
            }
            Image(nsImage: appIcon).resizable().interpolation(.high).frame(width: 72, height: 72).shadow(color: Color.black.opacity(0.25), radius: 8, y: 4)
            VStack(spacing: 3) {
                Text("StayLid v\(ver)").font(.system(size: 17, weight: .bold, design: .rounded))
                Text(L("Keep your MacBook awake with the lid closed,\nwhile turning off the built-in display.", "MacBook 合盖后保持运行，\n自动关闭内建屏幕省电。")).font(.system(size: 11.5)).foregroundColor(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Author: H4Ha · MIT License", "作者：H4Ha · MIT 开源协议")).font(.system(size: 11.5, weight: .semibold))
                    Text("https://github.com/H4Ha/StayLid").font(.system(size: 10.5, design: .monospaced)).foregroundColor(.secondary)
                    Divider().opacity(0.4)
                    Text(L("Upstream credit: based on 1073020318-cell/nosleep-mac (MIT, © 2026 龙皇).", "致谢上游：基于 1073020318-cell/nosleep-mac（MIT，© 2026 龙皇）重构而来。")).font(.system(size: 10.5)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                pill(L("Open Releases Page", "打开发布页面"), true, .blue) { if let u = URL(string: AppStore.releasesURL) { NSWorkspace.shared.open(u) } }
                pill(L("View Log", "查看日志"), false, .secondary) { Log.flush(); NSWorkspace.shared.activateFileViewerSelecting([Log.url]) }
            }
            Spacer(minLength: 0)
        }.padding(14)
    }

    private func computedCustomDeadline(at when: Date? = nil) -> (duration: TimeInterval, summary: String) {
        let now = when ?? store.now
        if customMode == 0 {
            guard customHours > 0 || customMinutes > 0 else { return (60, L("Set at least 1 minute", "请至少设置 1 分钟")) }
            let dur = StayLidCore.clampedCustomDuration(hours: customHours, minutes: customMinutes), end = now.addingTimeInterval(dur)
            return (dur, L("Ends \(Calendar.current.isDate(end, inSameDayAs: now) ? "" : "tomorrow ")at \(clockLabel(end))", "将于\(Calendar.current.isDate(end, inSameDayAs: now) ? "" : "明天 ")\(clockLabel(end))关闭"))
        }
        let c = Calendar.current.dateComponents([.hour, .minute], from: targetClock)
        let end = StayLidCore.deadlineForClockTime(hour: c.hour ?? 0, minute: c.minute ?? 0, now: now), dur = max(1, end.timeIntervalSince(now))
        return (dur, "\(Calendar.current.isDate(end, inSameDayAs: now) ? L("Today", "今天") : L("Tomorrow", "明天")) \(clockLabel(end)) · \(StayLidCore.formatCompactBadge(dur))")
    }
    private func clockLabel(_ date: Date) -> String { Self.clockFmt.string(from: date) }
    private func untilLabel(_ date: Date) -> String {
        let cal = Calendar.current, days = cal.dateComponents([.day], from: cal.startOfDay(for: store.now), to: cal.startOfDay(for: date)).day ?? 0, t = clockLabel(date)
        return days <= 0 ? L("Until \(t)", "至 \(t)") : (days == 1 ? L("Until tomorrow \(t)", "至 明天 \(t)") : L("Until \(t) in \(days) days", "至 \(days) 天后 \(t)"))
    }
    private func chip(_ icon: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 3) { Image(systemName: icon).font(.system(size: 9.5)); Text(text).font(.system(size: 10, weight: .medium, design: .monospaced)) }.foregroundColor(color).padding(.horizontal, 6).padding(.vertical, 2.5).background(Capsule().fill(Color.primary.opacity(0.06))).accessibilityElement(children: .combine)
    }
    private func pill(_ title: String, _ active: Bool, _ color: Color, expand: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: active ? .semibold : .medium)).padding(.horizontal, expand ? 4 : 9).padding(.vertical, 4.5).frame(maxWidth: expand ? .infinity : nil)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? color.opacity(0.20) : Color.primary.opacity(0.065)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(active ? color.opacity(0.55) : Color.clear, lineWidth: 0.8)).foregroundColor(active ? color : .primary)
        }.buttonStyle(PlainButtonStyle()).accessibility(addTraits: active ? .isSelected : [])
    }
    private func stepBtn(_ title: String, _ w: CGFloat, _ circle: Bool, _ a11y: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PlainButtonStyle()).frame(width: w, height: 20).background(RoundedRectangle(cornerRadius: circle ? 10 : 5).fill(Color.primary.opacity(0.08))).accessibility(label: Text(a11y))
    }
    private func stepperBox(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10.5)).foregroundColor(.secondary); Spacer()
            stepBtn("−", 20, true, L("Decrease \(label)", "减少\(label)")) { value.wrappedValue = max(range.lowerBound, value.wrappedValue - 1) }
            Text("\(value.wrappedValue)").font(.system(size: 12.5, weight: .bold, design: .monospaced)).frame(width: 22)
            stepBtn("+", 20, true, L("Increase \(label)", "增加\(label)")) { value.wrappedValue = min(range.upperBound, value.wrappedValue + 1) }
        }.padding(.horizontal, 8).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
    private func rowToggle(_ title: String, _ isOn: Bool, action: @escaping () -> Void) -> some View { HStack { Text(title).font(.system(size: 11.5)); Spacer(); AccentSwitch(isOn: isOn, color: Self.emerald, label: title, action: action) } }
    private func footerBtn(_ icon: String, _ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 11)); Text(label).font(.system(size: 11, weight: .medium)) }.foregroundColor(color) }.buttonStyle(PlainButtonStyle())
    }
}

// MARK: - AppDelegate

@main
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static func main() { let app = NSApplication.shared; let d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.accessory); app.run() }
    var store: AppStore?; private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.write("=== Launch StayLid v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") / macOS \(ProcessInfo.processInfo.operatingSystemVersionString) ===")
        guard checkLocation(), replaceOtherInstances() else { NSApp.terminate(nil); return }
        UNUserNotificationCenter.current().delegate = self; UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        store = AppStore()
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN); let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.store?.cleanupForExit(interactive: false); exit(0) }; src.resume(); signals.append(src)
        }
    }

    private func checkLocation() -> Bool {
        let p = Bundle.main.bundlePath; guard p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") else { return true }
        if UserDefaults.standard.string(forKey: "locationWarned") == p { return true }
        let (r, _) = Alerts.ask(L("Move StayLid to Applications First", "请先把「StayLid」拖到「应用程序」文件夹"), L("StayLid is running from a disk image or temporary location, which prevents Launch at Login and Uninstall from working properly.\n\nDrag StayLid.app into Applications and open it from there.", "现在是直接从安装包（或临时位置）运行的，开机自动启动和卸载功能会不正常。\n\n请把 StayLid 拖到「应用程序」文件夹后，再从那里打开。"), buttons: [L("Quit", "退出"), L("Run Anyway", "仍然运行")])
        guard r == .alertSecondButtonReturn else { return false }; UserDefaults.standard.set(p, forKey: "locationWarned"); return true
    }

    private func replaceOtherInstances() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier; guard let id = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }; guard !others.isEmpty else { return true }
        let ctime: (String?) -> Date? = { path in guard let path = path else { return nil }; var st = stat(); return stat(path, &st) == 0 ? Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec) + TimeInterval(st.st_ctimespec.tv_nsec) / 1e9) : nil }
        let changed = [ctime(Bundle.main.executablePath), ctime(Bundle.main.bundlePath)].compactMap { $0 }.max()
        guard others.contains(where: { o in guard o.bundleURL == Bundle.main.bundleURL, let c = changed, let l = o.launchDate else { return true }; return l < c }) else { return false }
        let (r, _) = Alerts.ask(L("Another StayLid Is Already Running", "另一个「StayLid」正在菜单栏运行"), L("Click 'Switch to This Version' to quit the running instance and start this one.", "点「改用这个版本」会先让正在运行的那个退出，再启动当前这个。"), buttons: [L("Switch to This Version", "改用这个版本"), L("Cancel", "取消")])
        guard r == .alertFirstButtonReturn else { return false }
        if Power.sleepDisabled { UserDefaults.standard.set(true, forKey: "restoreOnLaunch") }
        others.forEach { $0.terminate() }; let until = Date().addingTimeInterval(8)
        while others.contains(where: { !$0.isTerminated }) && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        guard !others.contains(where: { !$0.isTerminated }) else { Alerts.ask(L("Previous Version Still Running", "旧版尚未退出"), L("Please wait for the previous version to quit, then open StayLid again.", "请等旧版退出后，再打开 StayLid。")); return false }
        return true
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h([.banner]) }
    func applicationWillTerminate(_ n: Notification) { store?.cleanupForExit(interactive: store?.state.userQuit ?? false) }
}
