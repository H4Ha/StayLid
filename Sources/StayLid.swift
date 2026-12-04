// StayLid v1.0.2 — Pure-Swift macOS Control-Center Menu Bar App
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
    static var dismissSurface: (() -> Void)?
    private(set) static var modalDepth = 0
    static func withSurfaceDismissed<T>(_ body: () -> T) -> T {
        modalDepth += 1; defer { modalDepth -= 1 }; dismissSurface?(); return body()
    }
    @discardableResult
    static func ask(_ title: String, _ message: String, buttons: [String] = [L("OK", "好的")], style: NSAlert.Style = .informational, checkbox: (String, Bool)? = nil) -> (NSApplication.ModalResponse, Bool) {
        let a = NSAlert(); a.messageText = title; a.informativeText = message; a.alertStyle = style; buttons.forEach { a.addButton(withTitle: $0) }
        if let (t, c) = checkbox { a.showsSuppressionButton = true; a.suppressionButton?.title = t; a.suppressionButton?.state = c ? .on : .off }
        return withSurfaceDismissed { NSApp.activate(ignoringOtherApps: true); return (a.runModal(), a.suppressionButton?.state == .on) }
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
    static var sleepDisabledFast: Bool? { boolProp("SleepDisabled") }
    static var sleepDisabledReading: Bool? {
        if let v = sleepDisabledFast { return v }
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
        Alerts.withSurfaceDismissed {
            guard let asObj = NSAppleScript(source: appleScriptSource(script, prompt: prompt)) else { return L("Could not create authorization script", "无法创建授权脚本") }
            var err: NSDictionary?; asObj.executeAndReturnError(&err); guard let err = err else { return nil }
            return (err[NSAppleScript.errorNumber] as? Int) == -128 ? "cancel" : ((err[NSAppleScript.errorMessage] as? String) ?? L("Unknown error", "未知错误"))
        }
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

enum Perf { static var enabled: Bool { UserDefaults.standard.bool(forKey: "perfLog") } }

enum Assets {
    static let appIcon: NSImage = (Bundle.main.path(forResource: "AppIcon", ofType: "icns").flatMap(NSImage.init(contentsOfFile:)))
        ?? NSApp.applicationIconImage ?? OwlIcon.menuBarImage(state: .on, desc: "StayLid")
}

enum OwlIcon {
    enum State: Equatable { case on, off, paused }
    static let on24 = render(state: .on, size: 24, desc: ""), off24 = render(state: .off, size: 24, desc: ""), paused24 = render(state: .paused, size: 24, desc: "")
    static func glyph(_ state: State) -> NSImage { state == .on ? on24 : (state == .paused ? paused24 : off24) }
    static func menuBarImage(state: State, desc: String) -> NSImage { render(state: state, size: 18, desc: desc) }
    private static func render(state: State, size: CGFloat, desc: String) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.minX, y: rect.minY)
            ctx.scaleBy(x: rect.width / 18, y: rect.height / 18)
            ctx.translateBy(x: 0, y: -0.45) // optical vertical centering for wide-top/tapered-bottom silhouette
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

final class TickClock: ObservableObject { @Published var now = Date() }

// MARK: - AppStore

final class AppStore: NSObject, ObservableObject {
    @Published var state = StayLidState()
    @Published var language = AppLanguage.current
    @Published var loginItemStatus = 0
    @Published var loginItemBusy = false
    @Published private(set) var hotkeyRegistered = false
    @Published var showBadgeInMenuBar: Bool = UserDefaults.standard.object(forKey: "showMenuBarBadge") as? Bool ?? true { didSet { UserDefaults.standard.set(showBadgeInMenuBar, forKey: "showMenuBarBadge"); refreshStatusBar() } }
    @Published var hotkeyEnabled: Bool = UserDefaults.standard.object(forKey: "hotkeyEnabled") as? Bool ?? true { didSet { UserDefaults.standard.set(hotkeyEnabled, forKey: "hotkeyEnabled"); hotkeyRegistered = hotKey.setEnabled(hotkeyEnabled) } }

    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let clock = TickClock(), backlight = Backlight(), lidWatcher = LidWatcher(), powerWatcher = PowerSourceWatcher(), hotKey = GlobalHotKey(), defaults = UserDefaults.standard
    weak var surface: StatusPanelController?
    private(set) var panelVisible = false
    var now = Date()
    private let workQueue = DispatchQueue(label: "staylid.work"), loginQueue = DispatchQueue(label: "staylid.login", qos: .userInitiated), manualEnable = ManualEnableGate()
    private var idleAssertion: IOPMAssertionID = 0, uiTimer: Timer?, syncTimer: Timer?, debounceWork: DispatchWorkItem?, retryWork: DispatchWorkItem?
    private var lastIconState: OwlIcon.State?, lastBadge: String?, loginStatusInFlight = false, loginRefreshPending = false, uninstallInProgress = false
    private var panelVisibilityVersion = 0, sleepSyncVersion = 0, sleepSyncInFlight = false, observers: [NSObjectProtocol] = []
    private var canUpdateLoginItem: Bool { !uninstallInProgress && !state.terminating && !state.uninstalled }
    private func publishLoginItemStatus(_ status: Int) { guard loginItemStatus != status else { return }; loginItemStatus = status; defaults.set(status, forKey: "loginItemStatusCache") }
    static let releasesURL = "https://github.com/H4Ha/StayLid/releases"

    override init() {
        super.init()
        state.shouldRestoreOnLaunch = (defaults.object(forKey: "restoreOnLaunch") as? Bool) ?? false; state.pausedForLowBattery = (defaults.object(forKey: "pausedForLowBattery") as? Bool) ?? false
        let dl = defaults.double(forKey: "autoOffDeadline"); state.deadline = dl > 0 ? dl : nil; state.timerTotalDuration = defaults.double(forKey: "autoOffTotalDuration")
        state.batteryThreshold = max(0, min(80, defaults.object(forKey: "batteryThreshold") as? Int ?? 20))
        loginItemStatus = defaults.integer(forKey: "loginItemStatusCache")
        cleanupLegacyTmp()
        lidWatcher.onChange = { [weak self] c in self?.dispatch(.lidChanged(closed: c, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        lidWatcher.onTick = { [weak self] in self?.dispatch(.lidTick(lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep)) }
        powerWatcher.onChange = { [weak self] in self?.dispatch(.batteryChanged(Power.battery(), ruleAvailable: Privileged.anyRuleAvailable)) }
        hotKey.onTrigger = { [weak self] in DispatchQueue.main.async { guard let self = self, self.hotkeyRegistered else { return }; self.toggleFromUser() } }
        hotkeyRegistered = hotKey.setEnabled(hotkeyEnabled)
        if let btn = statusItem.button {
            btn.target = self; btn.action = #selector(statusBarClicked(_:)); btn.sendAction(on: [.leftMouseDown, .rightMouseDown])
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        }
        dispatch(.launch(sleepDisabled: Power.sleepDisabled, backlightDimmed: backlight.isDimmed, lidClosed: Power.lidClosed, clamshellCausesSleep: Power.clamshellCausesSleep, battery: Power.battery(), ruleAvailable: Privileged.anyRuleAvailable))
        refreshStatusBar()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshLoginStatusAsync() }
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

    func panelVisibilityChanged(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible; panelVisibilityVersion &+= 1
        if visible {
            let d = Date(); now = d; clock.now = d; let v = panelVisibilityVersion
            DispatchQueue.main.async { [weak self] in guard let self = self, self.panelVisible, self.panelVisibilityVersion == v else { return }; self.syncNow() }
        }
        reconcileTimersAndWatchers()
    }

    func dispatch(_ event: StayLidEvent) {
        switch event {
        case .wake, .systemSync, .enableCompleted, .disableCompleted, .powerOffRequested, .powerOffGraceElapsed, .exitCleanup, .uninstallCommit: sleepSyncVersion &+= 1
        default: break
        }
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
        if next != state { state = next }
        reconcileTimersAndWatchers(); fx.forEach(execute); refreshStatusBar()
    }

    private func syncNow() {
        guard !state.terminating, !state.uninstalled else { return }
        let t0 = CACurrentMediaTime()
        dispatch(.batteryChanged(Power.battery(), ruleAvailable: Privileged.anyRuleAvailable))
        if let fast = Power.sleepDisabledFast {
            dispatch(.systemSync(sleepDisabled: fast, ruleAvailable: Privileged.anyRuleAvailable))
            if Perf.enabled { Log.write(String(format: "perf sync=%.3fms", (CACurrentMediaTime() - t0) * 1000)) }
        } else if !sleepSyncInFlight {
            sleepSyncInFlight = true; let v = sleepSyncVersion
            workQueue.async { [weak self] in
                let reading = Power.sleepDisabledReading
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.sleepSyncInFlight = false
                    guard self.sleepSyncVersion == v, !self.state.terminating, !self.state.uninstalled else { return }
                    self.dispatch(.systemSync(sleepDisabled: reading, ruleAvailable: Privileged.anyRuleAvailable))
                    if Perf.enabled { Log.write(String(format: "perf sync(pmset)=%.3fms", (CACurrentMediaTime() - t0) * 1000)) }
                }
            }
        }
    }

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
        let needTick = running && (state.deadline != nil || panelVisible)
        if needTick && uiTimer == nil {
            let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                let d = Date(); self.now = d
                if self.panelVisible { self.clock.now = d }
                if self.state.deadline != nil { self.dispatch(.timerTick) } else { self.refreshStatusBar() }
            }
            t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); uiTimer = t
        } else if !needTick { uiTimer?.invalidate(); uiTimer = nil }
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
        if let ev = NSApp.currentEvent, ev.type == .rightMouseDown || ev.type == .rightMouseUp || ev.modifierFlags.contains(.option) {
            surface?.clearSuppressedToggle()
            RunLoop.main.perform(inModes: [.default]) { [weak self] in guard Alerts.modalDepth == 0 else { return }; self?.toggleFromUser() }
            return
        }
        surface?.toggle()
    }

    private var canEnableManually: Bool { !state.isBusy && !state.terminating && !state.isOn }
    func toggleFromUser() { guard !manualEnable.isOpen, !state.terminating else { return }; if state.isOn { dispatch(.requestDisable) } else { enableWithChecks(timerDuration: nil) } }
    func startTimer(duration: TimeInterval, deadline: Date? = nil) {
        guard !manualEnable.isOpen, !state.terminating else { return }; let end = deadline?.timeIntervalSince1970
        if state.isOn { dispatch(.setTimer(duration: duration, deadline: end)) } else { enableWithChecks(timerDuration: duration, timerDeadline: end) }
    }
    func setLanguage(_ lang: AppLanguage) { AppLanguage.current = lang; language = lang; lastIconState = nil; refreshStatusBar() }
    func quitApp() { surface?.dismiss(animated: false); state.userQuit = true; NSApp.terminate(nil) }
    func cleanupForExit(interactive: Bool) { syncTimer?.invalidate(); syncTimer = nil; uiTimer?.invalidate(); uiTimer = nil; workQueue.sync {}; dispatch(.exitCleanup(interactive: interactive, beforeCleanupSleepDisabled: Power.sleepDisabledReading)); Log.flush() }

    func refreshLoginStatusAsync() {
        guard #available(macOS 13.0, *), canUpdateLoginItem, !loginItemBusy else { return }
        if loginStatusInFlight { loginRefreshPending = true; return }
        loginStatusInFlight = true
        loginQueue.async { [weak self] in
            let st = SMAppService.mainApp.status
            let mapped = st == .enabled ? 1 : (st == .requiresApproval ? 2 : 0)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loginStatusInFlight = false
                let again = self.loginRefreshPending; self.loginRefreshPending = false
                guard self.canUpdateLoginItem, !self.loginItemBusy else { return }
                self.publishLoginItemStatus(mapped)
                if again { self.refreshLoginStatusAsync() }
            }
        }
    }

    func openLoginItemsSettings() {
        if #available(macOS 13.0, *) { surface?.dismiss(animated: false); SMAppService.openSystemSettingsLoginItems() }
    }

    private func enableWithChecks(timerDuration: TimeInterval?, timerDeadline: TimeInterval? = nil) {
        manualEnable.run(canEnable: { self.canEnableManually }, prepare: {
            if !Privileged.anyRuleAvailable {
                self.surface?.dismiss(animated: false)
                if let err = Privileged.install(restoreTimers: false, prompt: L("StayLid needs one-time administrator authorization so toggling awake mode won't ask for your password again. This rule only allows your account to run 'pmset -a disablesleep 0' and '1'.", "StayLid 需要配置一次管理员授权，以后开关不再需要输入密码。授权只允许你的账户执行 'pmset -a disablesleep 0' 与 '1' 这两条命令。")) {
                    if err != "cancel" { Alerts.ask(L("Authorization Failed", "免密配置失败"), err) }; return nil
                }
            }
            guard self.canEnableManually else { return nil }
            guard let b = Power.battery(), b.onBattery, self.state.batteryThreshold > 0, b.percent <= self.state.batteryThreshold else { return false }
            self.surface?.dismiss(animated: false)
            let (resp, _) = Alerts.ask(L("Battery is at \(b.percent)%", "电量只剩 \(b.percent)%"), L("Low-battery protection is set to \(self.state.batteryThreshold)%. If you enable StayLid anyway, it won't auto-pause for low battery until you plug in or charge above \(self.state.batteryThreshold)%.", "低电量保护设为 \(self.state.batteryThreshold)%。如果仍然开启，这次不会因为电量低而自动暂停，直到接上电源或电量回到 \(self.state.batteryThreshold)% 以上。"), buttons: [L("Enable Anyway", "仍然开启"), L("Cancel", "取消")])
            return resp == .alertFirstButtonReturn ? true : nil
        }, submit: { self.dispatch(.requestEnable(lowBatteryConsent: $0, timerDuration: timerDuration, timerDeadline: timerDeadline)) })
    }
    private var allNeverNotice: String { L("\n\nYour display, system, and disk sleep timers are all set to 'Never', likely left over from a legacy tool (macOS defaults: 2 min on battery, 10 min on AC).", "\n\n检测到显示器、系统和硬盘睡眠时间都是「永不」，很可能是旧版留下的。（macOS 默认：用电池 2 分钟、接电源 10 分钟关显示器。）") }

    func toggleLoginItem() {
        guard #available(macOS 13.0, *), canUpdateLoginItem, !loginItemBusy else { return }
        loginItemBusy = true
        loginQueue.async { [weak self] in
            let svc = SMAppService.mainApp
            var needsApproval = false, errMsg: String? = nil
            do {
                let st = svc.status
                if st == .enabled { try svc.unregister() } else {
                    if st != .requiresApproval { try svc.register() }
                    if svc.status == .requiresApproval { needsApproval = true }
                }
            } catch { errMsg = error.localizedDescription }
            let finalSt = svc.status
            let mapped = finalSt == .enabled ? 1 : (finalSt == .requiresApproval ? 2 : 0)
            DispatchQueue.main.async {
                guard let self = self else { return }
                defer { self.loginItemBusy = false }
                guard self.canUpdateLoginItem else { return }
                self.publishLoginItemStatus(mapped)
                if let e = errMsg { Alerts.ask(L("Failed to Update Launch at Login", "设置开机自动启动失败"), e) }
                else if needsApproval {
                    Alerts.ask(L("Approval Required in System Settings", "需要在系统设置里允许"), L("Please allow 'StayLid' under System Settings → General → Login Items.", "请在「系统设置 → 通用 → 登录项」中允许「StayLid」。"))
                    self.openLoginItemsSettings()
                }
            }
        }
    }

    func uninstallApp() {
        guard canUpdateLoginItem, !loginItemBusy else { return }
        uninstallInProgress = true; defer { uninstallInProgress = false }
        surface?.dismiss(animated: false); let allNever = Power.legacyTimers() == .allNever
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
        if #available(macOS 13.0, *) {
            loginQueue.async { try? SMAppService.mainApp.unregister(); DispatchQueue.main.async { self.finishUninstall() } }
        } else { finishUninstall() }
    }

    private func finishUninstall() {
        surface?.dismiss(animated: false)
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
            btn.toolTip = state.isOn ? L("StayLid — Active", "StayLid — 已开启") : (state.isPaused ? L("StayLid — Paused (Low Battery)", "StayLid — 低电量暂停") : L("StayLid — Off", "StayLid — 已关闭"))
        }
        let badge: String
        if showBadgeInMenuBar, state.isOn, let dl = state.deadline {
            let rem = dl - now.timeIntervalSince1970; badge = rem > 0 ? " " + StayLidCore.formatCompactBadge(rem) : ""
        } else { badge = "" }
        if lastBadge != badge { lastBadge = badge; btn.title = badge }
    }

    private func cleanupLegacyTmp() {
        let fm = FileManager.default, owned: (String) -> Bool = { ((try? fm.attributesOfItem(atPath: $0))?[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() }
        if owned("/tmp/nosleep_lidwatch.sh") || owned("/tmp/nosleep_lidwatch.pid") { run("/usr/bin/pkill", ["-U", "\(getuid())", "-x", "-f", "/bin/bash /tmp/nosleep_lidwatch.sh"]) }
        if owned("/tmp/nosleep_brightness"), owned("/tmp/nosleep_brightness_cache"), (try? String(contentsOfFile: "/tmp/nosleep_brightness", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "off",
           let c = try? String(contentsOfFile: "/tmp/nosleep_brightness_cache", encoding: .utf8), let v = Float(c.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite { backlight.markDimmed(saved: min(max(v, 0), 1), display: backlight.builtinDisplay() ?? 1) }
        for p in ["/tmp/nosleep_lidwatch.sh", "/tmp/nosleep_lidwatch.pid", "/tmp/nosleep_lidwatch.lock", "/tmp/nosleep_brightness", "/tmp/nosleep_brightness_cache", "/tmp/nosleep_menulet.log", "/tmp/nosleep_debug.log"] where owned(p) { try? fm.removeItem(atPath: p) }
    }

    private func showKindAlert(_ k: AlertKind) {
        surface?.dismiss(animated: false)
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

// MARK: - Tokens

enum Tok {
    static let panelWidth: CGFloat = 300, windowRadius: CGFloat = 14, groupRadius: CGFloat = 10, ctrlRadius: CGFloat = 7
    static let menuGap: CGFloat = 6, edgeMargin: CGFloat = 8
    static func dynNS(_ l: NSColor, _ d: NSColor) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l } }
    static func dyn(_ l: NSColor, _ d: NSColor) -> Color { Color(dynNS(l, d)) }
    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }

    static let primary = Color(NSColor.labelColor)
    static let secondary = dyn(NSColor.black.withAlphaComponent(0.62), NSColor.white.withAlphaComponent(0.62))
    static let fillGroup = dyn(NSColor.black.withAlphaComponent(0.04), NSColor.white.withAlphaComponent(0.06))
    static let fillControl = dyn(NSColor.black.withAlphaComponent(0.06), NSColor.white.withAlphaComponent(0.09))
    static let fillHover = dyn(NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.13))
    static let fillKnob = dyn(NSColor.white, NSColor.white.withAlphaComponent(0.22))
    static let hairline = dyn(NSColor.black.withAlphaComponent(0.08), NSColor.white.withAlphaComponent(0.10))
    static let windowStrokeNS = dynNS(NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.14))

    static let awakeFill = dyn(hex(0x0E9A63), hex(0x13A36A))
    static let awakeTint = dyn(hex(0x0E9A63, 0.10), hex(0x13A36A, 0.16))
    static let awakeStroke = dyn(hex(0x0E9A63, 0.28), hex(0x13A36A, 0.35))
    static let awakeText = dyn(hex(0x066B43), hex(0x3DDC97))
    static let awakeButton = Color(hex(0x0B7F52))
    static let awakeButtonHover = Color(hex(0x096D46))

    static let pausedFill = Color(hex(0xF2A93B))
    static let pausedTint = dyn(hex(0xF2A93B, 0.14), hex(0xF2A93B, 0.16))
    static let pausedStroke = dyn(hex(0xF2A93B, 0.35), hex(0xF2A93B, 0.40))
    static let pausedText = dyn(hex(0x8A5000), hex(0xFFC060))
    static let pausedGlyph = Color(hex(0x1D1D1F))

    static let dangerText = dyn(hex(0xB42318), hex(0xFF8074))
    static let accent = Color(NSColor.controlAccentColor)
    static let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((max(0, seconds) / 60).rounded())), h = mins / 60, m = mins % 60
        return h > 0 ? L("\(h) \(h == 1 ? "hour" : "hours") \(m) \(m == 1 ? "minute" : "minutes")", "\(h) 小时 \(m) 分钟") : L("\(m) \(m == 1 ? "minute" : "minutes")", "\(m) 分钟")
    }
}

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let morph: Double = 0.24
    static var morphAnim: Animation { reduce ? .easeInOut(duration: 0.15) : .timingCurve(0.25, 0.9, 0.3, 1.0, duration: morph) }
    static var switchOn: Animation { reduce ? .easeInOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.82) }
    static var switchOff: Animation { reduce ? .easeInOut(duration: 0.14) : .timingCurve(0.25, 0.1, 0.25, 1.0, duration: 0.24) }
    static var pressSpring: Animation { reduce ? .easeOut(duration: 0.08) : .spring(response: 0.18, dampingFraction: 0.82) }
    static var knobSpring: Animation { reduce ? .easeInOut(duration: 0.12) : .spring(response: 0.26, dampingFraction: 0.84) }
    static func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
    static func pageTransition(forward: Bool) -> AnyTransition {
        if reduce { return .opacity }
        let enter: CGFloat = forward ? 18 : -18, exit: CGFloat = forward ? -18 : 18
        return .asymmetric(insertion: AnyTransition.offset(x: enter).combined(with: .opacity), removal: AnyTransition.offset(x: exit).combined(with: .opacity))
    }
}

// MARK: - Panel (AppKit)

enum PanelPage: Equatable { case home, settings, about }

final class PanelUI: ObservableObject {
    @Published var page: PanelPage = .home
    @Published var navForward = true
    @Published var drawerOpen = false
    @Published var customMode = 0
    @Published var customMinutes: Int { didSet { UserDefaults.standard.set(customMinutes, forKey: "customDurationMinutes") } }
    @Published var untilMinuteOfDay: Int { didSet { UserDefaults.standard.set(untilMinuteOfDay, forKey: "customUntilMinuteOfDay") } }
    @Published var needsScroll = false
    var onHeight: ((CGFloat) -> Void)?

    init() {
        let d = UserDefaults.standard
        let savedDur = d.object(forKey: "customDurationMinutes") as? Int ?? 90
        customMinutes = max(1, min(1440, savedDur))
        if let savedUntil = d.object(forKey: "customUntilMinuteOfDay") as? Int {
            untilMinuteOfDay = ((savedUntil % 1440) + 1440) % 1440
        } else {
            let cal = Calendar.current, next = cal.date(byAdding: .hour, value: 2, to: Date()) ?? Date()
            untilMinuteOfDay = (cal.component(.hour, from: next) * 60) % 1440
        }
    }

    func reportHeight(_ h: CGFloat, for sourcePage: PanelPage) {
        guard sourcePage == page, h > 10 else { return }
        onHeight?(h)
    }

    func openSettings() { navForward = true; withAnimation(Motion.morphAnim) { drawerOpen = false; page = .settings } }
    func openAbout() { navForward = true; withAnimation(Motion.morphAnim) { page = .about } }
    func goBack() { navForward = false; withAnimation(Motion.morphAnim) { page = (page == .about ? .settings : .home) } }
    func toggleDrawer() { withAnimation(Motion.morphAnim) { drawerOpen.toggle() } }
    func closeDrawer() { guard drawerOpen else { return }; withAnimation(Motion.morphAnim) { drawerOpen = false } }
    func resetForNextOpen() { drawerOpen = false; page = .home; navForward = true; needsScroll = false }
}

final class StatusPanel: NSPanel {
    var onEscape: (() -> Void)?, onCommandKey: ((String) -> Bool)?
    init(width: CGFloat) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 225), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; level = .statusBar; hidesOnDeactivate = false; becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = true; isMovable = false; isReleasedWhenClosed = false; animationBehavior = .none
        setAccessibilityLabel("StayLid")
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, let c = e.charactersIgnoringModifiers?.lowercased(), onCommandKey?(c) == true { return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class WindowBorderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Tok.windowStrokeNS.setStroke()
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Tok.windowRadius - 0.5, yRadius: Tok.windowRadius - 0.5)
        p.lineWidth = 1; p.stroke()
    }
}

final class StatusPanelController {
    private let panel: StatusPanel, hosting: FirstMouseHostingView<PanelRoot>, statusItem: NSStatusItem
    private weak var store: AppStore?
    let ui = PanelUI()
    private var globalMon: Any?, localMon: Any?, observers: [NSObjectProtocol] = []
    private var generation = 0, closing = false, contentHeight: CGFloat = 225, panelMaxHeight: CGFloat = 720
    private var suppressedToggleEventNumber: Int?, suppressedToggleAt: CFTimeInterval = 0
    var isShown: Bool { panel.isVisible && !closing }

    init(store: AppStore) {
        self.store = store; self.statusItem = store.statusItem
        panel = StatusPanel(width: Tok.panelWidth)
        let vev = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: Tok.panelWidth, height: 225))
        vev.material = .popover; vev.blendingMode = .behindWindow; vev.state = .active; vev.maskImage = Self.roundedMask(Tok.windowRadius)
        hosting = FirstMouseHostingView(rootView: PanelRoot(store: store, ui: ui, clock: store.clock))
        hosting.wantsLayer = true
        hosting.frame = vev.bounds; hosting.autoresizingMask = [.width, .height]
        let border = WindowBorderView(frame: vev.bounds); border.autoresizingMask = [.width, .height]
        vev.addSubview(hosting); vev.addSubview(border); panel.contentView = vev

        ui.onHeight = { [weak self] h in self?.contentHeightDidChange(h) }
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onCommandKey = { [weak self] k in self?.handleCommandKey(k) ?? false }
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers = [
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
                guard let self = self, self.isShown else { return }
                self.noteStatusButtonDismissIfHit(eventNumber: NSApp.currentEvent?.eventNumber)
                self.dismiss(animated: true)
            },
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
        ]
    }

    deinit { removeMonitors(); observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    func prewarm() {
        guard generation == 0, !panel.isVisible else { return }
        hosting.layoutSubtreeIfNeeded()
        panel.alphaValue = 0; panel.setFrame(NSRect(x: -10000, y: -10000, width: Tok.panelWidth, height: contentHeight), display: false)
        panel.orderFrontRegardless(); panel.displayIfNeeded(); panel.orderOut(nil); panel.alphaValue = 1
    }

    func commitFieldEditing() -> Bool { panel.makeFirstResponder(nil) }
    func clearSuppressedToggle() { suppressedToggleEventNumber = nil; suppressedToggleAt = 0 }

    func toggle() {
        if isShown { dismiss(animated: true); return }
        if shouldSuppressReopen() { return }
        show()
    }

    private func isMouseInStatusButton() -> Bool {
        guard let btn = statusItem.button, let win = btn.window else { return false }
        let rect = win.convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -2, dy: -2)
        return rect.contains(NSEvent.mouseLocation)
    }

    private func noteStatusButtonDismissIfHit(eventNumber: Int?) {
        guard isMouseInStatusButton() else { return }
        suppressedToggleEventNumber = eventNumber
        suppressedToggleAt = CACurrentMediaTime()
    }

    private func shouldSuppressReopen() -> Bool {
        guard suppressedToggleAt > 0 else { return false }
        let curNum = NSApp.currentEvent?.eventNumber, savedNum = suppressedToggleEventNumber
        let age = CACurrentMediaTime() - suppressedToggleAt
        clearSuppressedToggle()
        if let s = savedNum, s != 0, let c = curNum, c != 0 { return s == c }
        return age < 0.25
    }

    func show() {
        guard !isShown, Alerts.modalDepth == 0 else { return }
        let t0 = CACurrentMediaTime()
        clearSuppressedToggle()
        generation &+= 1; let gen = generation; closing = false; panel.ignoresMouseEvents = false
        let targetFrame = frameForPanel(height: contentHeight)
        let scroll = contentHeight > panelMaxHeight + 0.5
        if ui.needsScroll != scroll { ui.needsScroll = scroll }
        hosting.layer?.removeAnimation(forKey: "staylidSlide")
        hosting.layer?.transform = CATransform3DIdentity
        let animate = !Motion.reduce
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0
            panel.animator().alphaValue = animate ? 0 : 1
            panel.animator().setFrame(targetFrame, display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        guard generation == gen, isShown else { return }
        if animate {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.11; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().alphaValue = 1
            }
            if let layer = hosting.layer {
                let slide = CABasicAnimation(keyPath: "transform")
                slide.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 3, 0))
                slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                slide.duration = 0.14
                slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                layer.add(slide, forKey: "staylidSlide")
            }
        }
        panel.invalidateShadow(); installMonitors(); store?.panelVisibilityChanged(true)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self = self, self.generation == gen, self.isShown else { return }
            self.statusItem.button?.highlight(true)
        }
        if Perf.enabled { Log.write(String(format: "perf open handler=%.3fms", (CACurrentMediaTime() - t0) * 1000)) }
    }

    func dismiss(animated: Bool = true) {
        guard panel.isVisible || closing else { return }
        guard !closing || !animated else { return }
        generation &+= 1; let gen = generation; closing = true; panel.ignoresMouseEvents = true
        removeMonitors(); statusItem.button?.highlight(false); store?.panelVisibilityChanged(false)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self = self, !self.isShown else { return }
            self.statusItem.button?.highlight(false)
        }
        let finish = { [weak self] in
            guard let self = self, self.generation == gen else { return }
            self.panel.orderOut(nil)
            self.hosting.layer?.removeAnimation(forKey: "staylidSlide")
            self.hosting.layer?.transform = CATransform3DIdentity
            NSAnimationContext.runAnimationGroup { c in c.duration = 0; self.panel.animator().alphaValue = 1 }
            self.ui.resetForNextOpen(); self.closing = false
        }
        if animated && !Motion.reduce {
            if let layer = hosting.layer {
                let tuck = CABasicAnimation(keyPath: "transform")
                tuck.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
                tuck.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 2, 0))
                tuck.duration = 0.10
                tuck.timingFunction = CAMediaTimingFunction(name: .easeIn)
                layer.add(tuck, forKey: "staylidSlide")
            }
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.10; c.timingFunction = CAMediaTimingFunction(name: .easeIn); panel.animator().alphaValue = 0 }, completionHandler: finish)
        } else { finish() }
    }

    private func handleEscape() {
        guard isShown else { return }
        if ui.drawerOpen { ui.closeDrawer() } else if ui.page != .home { ui.goBack() } else { dismiss(animated: true) }
    }

    private func handleCommandKey(_ key: String) -> Bool {
        guard isShown else { return false }
        switch key {
        case "w": dismiss(animated: true); return true
        case "q": store?.quitApp(); return true
        case ",": if ui.page != .settings { ui.openSettings() }; return true
        default: return false
        }
    }

    private func contentHeightDidChange(_ raw: CGFloat) {
        let target = max(180, ceil(raw))
        let f = frameForPanel(height: target)
        let scroll = target > panelMaxHeight + 0.5
        if ui.needsScroll != scroll { ui.needsScroll = scroll }
        guard abs(target - contentHeight) > 0.5 || abs(f.height - panel.frame.height) > 0.5 else { return }
        contentHeight = target
        guard isShown else { return }
        guard abs(f.height - panel.frame.height) > 0.5 || abs(f.origin.y - panel.frame.origin.y) > 0.5 else { return }
        let gen = generation
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Motion.reduce ? 0 : Motion.morph; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1.0)
            panel.animator().setFrame(f, display: true)
        }, completionHandler: { [weak self] in guard let self = self, self.generation == gen, self.isShown else { return }; self.panel.invalidateShadow() })
    }

    private func frameForPanel(height preferredHeight: CGFloat) -> NSRect {
        let btn = statusItem.button
        let rawAnchor = btn.flatMap { v in v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) } }
        let anchorScreen = rawAnchor.flatMap { r in r.width > 0 && r.height > 0 ? NSScreen.screens.first { $0.frame.intersects(r) } : nil }
        guard let screen = anchorScreen ?? btn?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return panel.frame }
        let vf = screen.visibleFrame, w = min(Tok.panelWidth, max(1, vf.width - 2 * Tok.edgeMargin))
        let bottom = vf.minY + Tok.edgeMargin
        let validAnchor = rawAnchor.flatMap { $0.height > 0 && $0.minY > vf.minY + 180 ? $0 : nil }
        let top = max(bottom + 1, min(vf.maxY, (validAnchor?.minY ?? vf.maxY) - Tok.menuGap))
        panelMaxHeight = max(180, top - bottom)
        let h = min(preferredHeight, panelMaxHeight), cx = validAnchor?.midX ?? vf.maxX - Tok.edgeMargin - w / 2
        let x = min(max((cx - w / 2).rounded(), vf.minX + Tok.edgeMargin), vf.maxX - w - Tok.edgeMargin)
        return NSRect(x: x, y: top - h, width: w, height: h)
    }

    private func installMonitors() {
        removeMonitors(); let gen = generation
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMon = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] e in
            guard let self = self, self.generation == gen, self.isShown else { return }
            self.noteStatusButtonDismissIfHit(eventNumber: e.eventNumber)
            self.dismiss(animated: true)
        }
        localMon = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] e in
            guard let self = self, self.generation == gen, self.isShown else { return e }
            if e.window !== self.panel && e.window !== self.statusItem.button?.window { self.dismiss(animated: true) }
            return e
        }
    }
    private func removeMonitors() {
        if let g = globalMon { NSEvent.removeMonitor(g); globalMon = nil }
        if let l = localMon { NSEvent.removeMonitor(l); localMon = nil }
    }

    static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill(); return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); img.resizingMode = .stretch; return img
    }
}

// MARK: - Components

private struct PageHeightProbe: NSViewRepresentable {
    let page: PanelPage; let activePage: PanelPage; let onMeasure: (CGFloat) -> Void
    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView(); v.update(page: page, activePage: activePage, onMeasure: onMeasure); return v
    }
    func updateNSView(_ v: ProbeView, context: Context) {
        v.update(page: page, activePage: activePage, onMeasure: onMeasure)
    }
    final class ProbeView: NSView {
        private var page: PanelPage = .home, activePage: PanelPage = .home, onMeasure: ((CGFloat) -> Void)?
        private var lastReported: CGFloat = 0
        func update(page: PanelPage, activePage: PanelPage, onMeasure: @escaping (CGFloat) -> Void) {
            let becameActive = (self.activePage != page && activePage == page)
            self.page = page; self.activePage = activePage; self.onMeasure = onMeasure
            if becameActive { lastReported = 0 }
            report()
        }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); report() }
        override func layout() { super.layout(); report() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }
        private func report() {
            guard page == activePage else { return }
            let h = bounds.height
            guard h >= 180, abs(h - lastReported) > 0.5 else { return }
            lastReported = h
            let cb = onMeasure
            DispatchQueue.main.async { cb?(h) }
        }
    }
}

private struct BatteryBoltShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.62, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.14, y: r.minY + r.height * 0.54))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.50, y: r.minY + r.height * 0.54))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.86, y: r.minY + r.height * 0.46))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.50, y: r.minY + r.height * 0.46))
        p.closeSubpath()
        return p
    }
}

struct BatteryGlyph: View {
    let percent: Int; let onBattery: Bool; let color: Color
    var body: some View {
        let pct = max(0, min(100, percent))
        let maxFill: CGFloat = 12.6
        let fillW: CGFloat = pct == 0 ? 0 : max(1.6, maxFill * CGFloat(pct) / 100.0)
        ZStack(alignment: .center) {
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2.3, style: .continuous)
                        .strokeBorder(color.opacity(0.82), lineWidth: 1.0)
                        .frame(width: 16.6, height: 9.4)
                    if fillW > 0 {
                        RoundedRectangle(cornerRadius: 1.1, style: .continuous)
                            .fill(color)
                            .frame(width: fillW, height: 5.4)
                            .padding(.leading, 2.0)
                            .animation(Motion.reduce ? nil : .easeOut(duration: 0.2), value: pct)
                    }
                }
                RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                    .fill(color.opacity(0.68))
                    .frame(width: 1.4, height: 3.6)
            }
            if !onBattery {
                BatteryBoltShape()
                    .stroke(Color.black, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 5.2, height: 8.4)
                    .offset(x: -1.1)
                    .blendMode(.destinationOut)
                BatteryBoltShape()
                    .fill(color)
                    .frame(width: 5.2, height: 8.4)
                    .offset(x: -1.1)
            }
        }
        .compositingGroup()
        .frame(width: 19, height: 11)
        .accessibility(hidden: true)
    }
}

struct PressStyle: ButtonStyle {
    enum Kind { case neutral, primary, text, circle, accentTint }
    var kind: Kind = .neutral, radius: CGFloat = Tok.ctrlRadius
    func makeBody(configuration: Configuration) -> some View { Inner(cfg: configuration, kind: kind, radius: radius) }
    private struct Inner: View {
        let cfg: Configuration; let kind: Kind; let radius: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        private var bg: Color {
            switch kind {
            case .neutral: return hovering ? Tok.fillHover : Tok.fillControl
            case .primary: return hovering ? Tok.awakeButtonHover : Tok.awakeButton
            case .text: return hovering ? Tok.fillControl : .clear
            case .circle: return hovering ? Tok.fillHover : Tok.fillControl
            case .accentTint: return Tok.accent.opacity(hovering ? 0.24 : 0.18)
            }
        }
        var body: some View {
            cfg.label
                .foregroundColor(kind == .primary ? .white : (kind == .accentTint ? Tok.accent : Tok.primary))
                .background(Group { if kind == .circle { Circle().fill(bg) } else { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(bg) } })
                .scaleEffect(cfg.isPressed && !Motion.reduce ? 0.97 : 1)
                .opacity(enabled ? 1 : 0.45)
                .animation(Motion.reduce ? nil : .easeOut(duration: 0.08), value: cfg.isPressed)
                .animation(Motion.reduce ? nil : .easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct Segmented<T: Hashable>: View {
    let items: [(T, String)]; let selection: T?; let height: CGFloat; let onSelect: (T) -> Void
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { val, lbl in
                let sel = selection == val
                Button(action: { onSelect(val) }) {
                    Text(lbl).font(.system(size: 12, weight: sel ? .semibold : .medium).monospacedDigit())
                        .foregroundColor(sel ? Tok.primary : Tok.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ZStack {
                            if sel {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Tok.fillKnob)
                                    .shadow(color: Color.black.opacity(0.15), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "knob", in: ns)
                            }
                        })
                        .contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle()).accessibility(addTraits: sel ? .isSelected : [])
            }
        }
        .padding(2).frame(height: height)
        .background(RoundedRectangle(cornerRadius: Tok.ctrlRadius, style: .continuous).fill(Tok.fillControl))
        .animation(Motion.knobSpring, value: selection)
    }
}

struct PillSwitch: View {
    let isOn: Bool; var busy = false; var pressed = false; let label: String
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Tok.accent : Color.primary.opacity(0.18))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(isOn ? 0 : 0.08), lineWidth: 0.5))
                .frame(width: 34, height: 20)
            Capsule().fill(Color.white)
                .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.8)
                .frame(width: (pressed && !busy && !Motion.reduce) ? 19 : 16, height: 16)
                .padding(2)
        }
        .opacity(busy ? 0.5 : 1)
        .animation(Motion.reduce ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isOn)
        .animation(Motion.pressSpring, value: pressed)
        .accessibility(label: Text(label)).accessibility(value: Text(isOn ? L("On", "开") : L("Off", "关")))
    }
}

struct SettingsGroup<C: View>: View {
    @ViewBuilder var content: () -> C
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).fill(Tok.fillGroup))
            .overlay(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).strokeBorder(Tok.hairline, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous))
    }
}

struct SettingsRow<C: View>: View {
    var minHeight: CGFloat = 32
    @ViewBuilder var content: () -> C
    var body: some View { HStack(spacing: 8) { content() }.padding(.horizontal, 12).frame(minHeight: minHeight).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
}

struct HoverRowButton<C: View>: View {
    let action: () -> Void; var disabled = false; @ViewBuilder var content: () -> C
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            content().background(hovering && !disabled ? Tok.fillControl : Color.clear)
        }.buttonStyle(PlainButtonStyle()).disabled(disabled).onHover { hovering = $0 }
    }
}

private struct SwitchRowButton: View {
    let action: () -> Void; var disabled = false; var minHeight: CGFloat = 32; let isOn: Bool; var busy = false; let label: String; let titleContent: AnyView
    @State private var hovering = false
    @State private var pressed = false
    var body: some View {
        Button(action: { Motion.haptic(.alignment); action() }) {
            HStack(spacing: 8) {
                titleContent
                Spacer()
                PillSwitch(isOn: isOn, busy: busy, pressed: pressed, label: label)
            }
            .padding(.horizontal, 12).frame(minHeight: minHeight).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .background(hovering && !disabled ? Tok.fillControl : Color.clear)
        }
        .buttonStyle(RowPressTrackingStyle(pressed: $pressed))
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

private struct RowPressTrackingStyle: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { pressed = $0 }
    }
}

struct TelemetryItem: View {
    let symbol: String; let text: String; var color: Color = Tok.secondary; let a11y: String
    var body: some View {
        HStack(spacing: 3.5) {
            Image(systemName: symbol).font(.system(size: 10.5))
            Text(text).font(.system(size: 11, weight: .regular).monospacedDigit())
        }.foregroundColor(color).accessibilityElement(children: .combine).accessibility(label: Text(a11y))
    }
}

struct UntilTimeField: NSViewRepresentable {
    @Binding var minuteOfDay: Int
    func makeCoordinator() -> Coord { Coord(self) }
    func makeNSView(context: Context) -> NSDatePicker {
        let p = NSDatePicker(); p.datePickerStyle = .textField; p.datePickerElements = .hourMinute
        p.calendar = Self.pickerCalendar; p.timeZone = Self.pickerCalendar.timeZone; p.locale = .autoupdatingCurrent; p.isContinuous = true
        p.isBezeled = false; p.isBordered = false; p.drawsBackground = false; p.focusRingType = .none
        p.textColor = NSColor.labelColor
        if let desc = NSFont.systemFont(ofSize: 26, weight: .semibold).fontDescriptor.withDesign(.rounded) {
            p.font = NSFont(descriptor: desc, size: 26) ?? NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        } else { p.font = NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold) }
        p.alignment = .center; p.target = context.coordinator; p.action = #selector(Coord.changed(_:))
        p.setAccessibilityLabel(L("Stop awake mode at", "定时关闭时刻"))
        p.dateValue = dateFor(minuteOfDay); return p
    }
    func updateNSView(_ p: NSDatePicker, context: Context) {
        let c = context.coordinator; c.parent = self; guard c.lastMinute != minuteOfDay else { return }
        c.lastMinute = minuteOfDay
        if Self.minute(for: p.dateValue) != minuteOfDay { p.dateValue = dateFor(minuteOfDay) }
    }
    private static var pickerCalendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private func dateFor(_ m: Int) -> Date { Date(timeIntervalSince1970: TimeInterval((((m % 1440) + 1440) % 1440) * 60)) }
    private static func minute(for date: Date) -> Int { let p = pickerCalendar.dateComponents([.hour, .minute], from: date); return (p.hour ?? 0) * 60 + (p.minute ?? 0) }
    final class Coord: NSObject {
        var parent: UntilTimeField; var lastMinute: Int
        init(_ p: UntilTimeField) { parent = p; lastMinute = p.minuteOfDay }
        @objc func changed(_ sender: NSDatePicker) {
            let m = UntilTimeField.minute(for: sender.dateValue); lastMinute = m
            if parent.minuteOfDay != m { parent.minuteOfDay = m }
        }
    }
}

struct DelayedSpinner: View {
    let active: Bool
    @State private var visible = false
    var body: some View {
        Group { if active && visible { ProgressView().scaleEffect(0.55).frame(width: 16, height: 16) } }
            .onAppear { schedule() }.onChange(of: active) { _ in schedule() }
    }
    private func schedule() {
        visible = false; guard active else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if active { visible = true } }
    }
}

// Isolated 1 Hz tick leaf views (prevent full-tree re-renders)

struct TimerRing: View {
    @ObservedObject var clock: TickClock; let state: StayLidState
    var body: some View {
        if let frac = state.timerFractionRemaining(now: clock.now.timeIntervalSince1970) {
            let col = state.isPaused ? Tok.pausedFill : Tok.awakeFill
            ZStack {
                Circle().stroke(Color.primary.opacity(0.10), lineWidth: 2.5)
                Circle().trim(from: 0, to: CGFloat(frac)).stroke(col, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            .frame(width: 50, height: 50)
            .accessibility(label: Text(L("Timer progress", "定时进度"))).accessibility(value: Text("\(Int(frac * 100))%"))
        }
    }
}

struct CountdownText: View {
    @ObservedObject var clock: TickClock; let deadline: TimeInterval; let paused: Bool
    var body: some View {
        let rem = max(0, deadline - clock.now.timeIntervalSince1970)
        Text(StayLidCore.formatRemaining(rem))
            .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundColor(paused ? Tok.pausedText : Tok.primary)
            .fixedSize(horizontal: true, vertical: false)
            .accessibility(label: Text(L("Time remaining", "剩余时间"))).accessibility(value: Text(Tok.spokenDuration(rem)))
    }
}

struct ElapsedLabel: View {
    @ObservedObject var clock: TickClock; let startedAt: TimeInterval
    var body: some View {
        let secs = max(0, clock.now.timeIntervalSince1970 - startedAt), txt = StayLidCore.formatCompactBadge(secs)
        TelemetryItem(symbol: "clock", text: txt, color: Tok.secondary, a11y: L("Active for \(Tok.spokenDuration(secs))", "已运行 \(Tok.spokenDuration(secs))"))
    }
}

struct UntilLabelText: View {
    @ObservedObject var clock: TickClock; let deadline: TimeInterval
    var body: some View {
        let dlDate = Date(timeIntervalSince1970: deadline), cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: clock.now), to: cal.startOfDay(for: dlDate)).day ?? 0
        let t = Tok.clockFmt.string(from: dlDate)
        let str = days <= 0 ? L("Until \(t)", "至 \(t)") : (days == 1 ? L("Until tomorrow \(t)", "至 明天 \(t)") : L("Until \(t) in \(days) days", "至 \(days) 天后 \(t)"))
        Text(str).font(.system(size: 11, weight: .regular).monospacedDigit()).foregroundColor(Tok.secondary)
    }
}

struct DrawerSummary: View {
    @ObservedObject var clock: TickClock; let customMode: Int; let customMinutes: Int; let untilMinuteOfDay: Int
    var body: some View {
        let now = clock.now
        let text: String = {
            if customMode == 0 {
                let dur = TimeInterval(max(1, min(1440, customMinutes)) * 60), end = now.addingTimeInterval(dur), t = Tok.clockFmt.string(from: end)
                return Calendar.current.isDate(end, inSameDayAs: now) ? L("Ends at \(t)", "将于 \(t) 关闭") : L("Ends tomorrow at \(t)", "将于明天 \(t) 关闭")
            }
            let end = StayLidCore.deadlineForClockTime(hour: untilMinuteOfDay / 60, minute: untilMinuteOfDay % 60, now: now)
            let dur = max(1, end.timeIntervalSince(now)), t = Tok.clockFmt.string(from: end)
            return "\(Calendar.current.isDate(end, inSameDayAs: now) ? L("Today", "今天") : L("Tomorrow", "明天")) \(t) · \(StayLidCore.formatCompactBadge(dur))"
        }()
        Text(text).font(.system(size: 11, weight: .regular).monospacedDigit()).foregroundColor(Tok.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Pages

struct PanelRoot: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    var body: some View {
        let _ = store.language // subscribe to live language switches
        Group {
            if ui.needsScroll {
                ScrollView(.vertical, showsIndicators: false) { pageStack }
            } else {
                pageStack
            }
        }
        .frame(width: Tok.panelWidth, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
    }
    private var pageStack: some View {
        ZStack(alignment: .top) {
            switch ui.page {
            case .home:
                HomePage(store: store, ui: ui, clock: clock)
                    .background(PageHeightProbe(page: .home, activePage: ui.page) { ui.reportHeight($0, for: .home) })
                    .transition(Motion.pageTransition(forward: ui.navForward))
            case .settings:
                SettingsPage(store: store, ui: ui)
                    .background(PageHeightProbe(page: .settings, activePage: ui.page) { ui.reportHeight($0, for: .settings) })
                    .transition(Motion.pageTransition(forward: ui.navForward))
            case .about:
                AboutPage(store: store, ui: ui)
                    .background(PageHeightProbe(page: .about, activePage: ui.page) { ui.reportHeight($0, for: .about) })
                    .transition(Motion.pageTransition(forward: ui.navForward))
            }
        }
        .frame(width: Tok.panelWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct HomePage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    @State private var heroHover = false
    @State private var heroPressed = false
    @State private var showBusy = false
    @State private var busyWork: DispatchWorkItem?

    private var phase: DisplayPhase { store.state.displayPhase }
    private var visualPhase: DisplayPhase {
        if phase == .turningOn && !showBusy { return store.state.isPaused ? .paused : .off }
        if phase == .turningOff && !showBusy { return .on }
        return phase
    }
    private var backlightWarning: Bool { !store.backlight.available || store.state.dimFailures >= StayLidState.maxDimFailures }

    private var phaseTitle: String {
        switch visualPhase {
        case .on: return L("Active", "运行中")
        case .off: return L("Off", "已关闭")
        case .paused: return L("Paused", "已暂停")
        case .turningOn: return L("Turning On…", "正在开启…")
        case .turningOff: return L("Turning Off…", "正在关闭…")
        }
    }
    private var phaseTitleColor: Color {
        switch visualPhase { case .on, .turningOn: return Tok.awakeText; case .paused: return Tok.pausedText; default: return Tok.primary }
    }
    private var phaseSubtitle: String {
        let s = store.state
        switch visualPhase {
        case .on, .turningOff:
            if backlightWarning { return L("Stays awake with lid closed", "合盖保持运行") }
            if s.lidClosed == true {
                if !s.clamshellCausesSleep { return L("Lid closed · external display", "已合盖 · 使用外接显示器") }
                return s.backlightDimmed ? L("Lid closed · display off", "已合盖 · 屏幕已熄灭") : L("Lid closed", "已合盖")
            }
            return s.lidClosed == false ? L("Display turns off when lid closes", "合盖后自动熄屏") : L("Stays awake with lid closed", "合盖保持运行")
        case .paused: return L("Resumes on power or at ≥\(s.batteryResumePercent)%", "接通电源或电量 ≥\(s.batteryResumePercent)% 时恢复")
        case .off, .turningOn: return L("Normal macOS sleep behavior", "系统默认正常休眠")
        }
    }
    private var heroFill: Color {
        (visualPhase == .on || visualPhase == .turningOff) ? Tok.awakeTint : (visualPhase == .paused ? Tok.pausedTint : Tok.fillGroup)
    }
    private var heroStroke: Color {
        (visualPhase == .on || visualPhase == .turningOff) ? Tok.awakeStroke : (visualPhase == .paused ? Tok.pausedStroke : Tok.hairline)
    }
    private var circleFill: Color {
        switch visualPhase {
        case .on: return Tok.awakeFill
        case .turningOn: return Tok.awakeFill.opacity(0.65)
        case .turningOff: return Tok.fillControl.opacity(0.65)
        case .paused: return Tok.pausedFill
        case .off: return Tok.fillControl
        }
    }
    private var owlState: OwlIcon.State { (visualPhase == .on || visualPhase == .turningOn) ? .on : (visualPhase == .paused ? .paused : .off) }
    private var switchAnim: Animation? {
        Motion.reduce ? nil : (visualPhase == .on ? Motion.switchOn : Motion.switchOff)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Hero Card
            VStack(alignment: .leading, spacing: 8) {
                Button(action: { store.toggleFromUser() }) {
                    HStack(spacing: 12) {
                        ZStack(alignment: .center) {
                            TimerRing(clock: clock, state: store.state)
                            Circle().fill(circleFill)
                                .overlay(
                                    Circle().strokeBorder(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color.white.opacity(visualPhase == .on ? 0.26 : (visualPhase == .paused ? 0.22 : 0.0)),
                                                Color.clear
                                            ]),
                                            startPoint: .top, endPoint: .bottom
                                        ),
                                        lineWidth: 0.75
                                    )
                                )
                                .overlay(
                                    Circle().strokeBorder(Tok.hairline, lineWidth: visualPhase == .off ? 0.5 : 0)
                                )
                                .frame(width: 44, height: 44)
                                .shadow(color: visualPhase == .on ? Color.black.opacity(0.16) : .clear, radius: 3, y: 1.5)
                                .overlay(
                                    ZStack(alignment: .center) {
                                        owlGlyph(.on, active: owlState == .on, color: .white)
                                        owlGlyph(.off, active: owlState == .off, color: Tok.primary)
                                        owlGlyph(.paused, active: owlState == .paused, color: Tok.pausedGlyph)
                                    }
                                    .opacity(showBusy ? 0.35 : 1),
                                    alignment: .center
                                )
                                .brightness(heroHover && !heroPressed ? 0.025 : 0)
                                .scaleEffect(heroPressed && !Motion.reduce ? 0.91 : 1.0)
                                .animation(Motion.pressSpring, value: heroPressed)
                                .animation(Motion.reduce ? nil : .easeOut(duration: 0.14), value: heroHover)
                            DelayedSpinner(active: store.state.isBusy)
                        }
                        .frame(width: 50, height: 50)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(phaseTitle).font(.system(size: 15, weight: .semibold)).foregroundColor(phaseTitleColor)
                            Text(phaseSubtitle).font(.system(size: 12)).foregroundColor(Tok.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(heroHover ? 0.045 : 0)).padding(.horizontal, -6).padding(.vertical, -4))
                    .animation(Motion.reduce ? nil : .easeOut(duration: 0.14), value: heroHover)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HeroToggleButtonStyle(hovering: $heroHover, pressed: $heroPressed))
                .disabled(store.state.isBusy)
                .accessibility(label: Text(L("Keep awake with lid closed", "合盖保持运行")))
                .accessibility(value: Text("\(phaseTitle). \(phaseSubtitle)"))
                .accessibility(hint: Text(L("Turns StayLid on or off", "开启或关闭 StayLid")))
                .onAppear {
                    busyWork?.cancel(); busyWork = nil
                    showBusy = store.state.isBusy
                }
                .onChange(of: store.state.isBusy) { busy in
                    busyWork?.cancel(); busyWork = nil
                    if busy {
                        let work = DispatchWorkItem { if store.state.isBusy { showBusy = true } }
                        busyWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
                    } else {
                        showBusy = false
                    }
                }
                .onChange(of: phase) { newPhase in
                    guard store.panelVisible else { return }
                    if newPhase == .on { Motion.haptic(.alignment) }
                    else if newPhase == .off { Motion.haptic(.generic) }
                }

                // Telemetry Strip (lightweight, borderless)
                HStack(spacing: 10) {
                    if let b = store.state.battery {
                        let isLow = b.onBattery && store.state.batteryThreshold > 0 && b.percent <= store.state.batteryThreshold
                        let batColor = isLow ? Tok.pausedText : Tok.secondary
                        HStack(spacing: 4) {
                            BatteryGlyph(percent: b.percent, onBattery: b.onBattery, color: batColor)
                            Text("\(b.percent)%").font(.system(size: 11, weight: .regular).monospacedDigit()).foregroundColor(batColor)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibility(label: Text(b.onBattery ? L("Battery \(b.percent)%", "电量 \(b.percent)%") : L("Battery \(b.percent)%, on power adapter", "电量 \(b.percent)%，已接电源")))
                        Button(action: { ui.openSettings() }) {
                            let t = store.state.batteryThreshold
                            TelemetryItem(symbol: "shield.lefthalf.fill", text: t > 0 ? "≤\(t)%" : L("Off", "关"), color: Tok.secondary,
                                          a11y: t > 0 ? L("Low-battery protection: \(t)%", "低电量保护：\(t)%") : L("Low-battery protection: Off", "低电量保护：关闭"))
                                .padding(.horizontal, 5).frame(height: 22)
                        }.buttonStyle(PressStyle(kind: .text, radius: 5)).accessibility(hint: Text(L("Opens Settings", "打开设置")))
                    }
                    if let c = store.state.lidClosed {
                        TelemetryItem(symbol: "laptopcomputer", text: c ? L("Closed", "合盖") : L("Open", "开盖"), color: Tok.secondary,
                                      a11y: c ? L("Lid Closed", "已合盖") : L("Lid Open", "已开盖"))
                    }
                    Spacer(minLength: 0)
                    if store.state.isOn, let st = store.state.sessionStartedAt { ElapsedLabel(clock: clock, startedAt: st) }
                }.frame(height: 22)

                if store.state.isOn && backlightWarning {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundColor(Tok.pausedText)
                        Text(L("Cannot control display brightness; screen may stay on with lid closed", "无法控制屏幕亮度，合盖后屏幕可能不灭"))
                            .font(.system(size: 11)).foregroundColor(Tok.pausedText).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                }

                if store.state.isPaused {
                    HStack(spacing: 8) {
                        Button(action: { if store.state.isPaused { store.toggleFromUser() } }) {
                            Text(L("Resume Now", "立即恢复")).font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 28)
                        }.buttonStyle(PressStyle(kind: .primary))
                        Button(action: { if store.state.isPaused { store.dispatch(.cancelLowBatteryPause) } }) {
                            Text(L("Cancel Auto-Resume", "取消自动恢复")).font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).frame(height: 28)
                        }.buttonStyle(PressStyle(kind: .neutral))
                    }.padding(.top, 2)
                }
            }
            .padding(.top, 12).padding(.horizontal, 12).padding(.bottom, 10)
            .background(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).fill(heroFill))
            .overlay(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).strokeBorder(heroStroke, lineWidth: 1))
            .animation(switchAnim, value: visualPhase)
            .padding(.top, 12).padding(.horizontal, 12)

            // Fixed-height 50pt Timer Strip (zero height jump between idle & active)
            VStack(alignment: .leading, spacing: 6) {
                if let dl = store.state.deadline {
                    HStack {
                        Text(store.state.isPaused ? L("Still counting while paused", "暂停期间照常计时") : L("Auto-Off Timer", "定时关闭"))
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(Tok.secondary)
                        Spacer(minLength: 4)
                        UntilLabelText(clock: clock, deadline: dl)
                    }.frame(height: 16)
                    HStack(spacing: 5) {
                        CountdownText(clock: clock, deadline: dl, paused: store.state.isPaused)
                        Spacer(minLength: 4)
                        if store.state.isOn {
                            Button(action: { store.dispatch(.extendTimer(seconds: 900)) }) { Text("+15m").font(.system(size: 11.5, weight: .medium).monospacedDigit()).frame(width: 42, height: 28) }
                                .buttonStyle(PressStyle(kind: .neutral)).accessibility(label: Text(L("Add 15 minutes", "增加 15 分钟")))
                            Button(action: { store.dispatch(.extendTimer(seconds: 1800)) }) { Text("+30m").font(.system(size: 11.5, weight: .medium).monospacedDigit()).frame(width: 42, height: 28) }
                                .buttonStyle(PressStyle(kind: .neutral)).accessibility(label: Text(L("Add 30 minutes", "增加 30 分钟")))
                            Button(action: { store.dispatch(.cancelTimer) }) {
                                Text(L("Cancel", "取消定时")).font(.system(size: 11.5, weight: .medium)).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 9).frame(height: 28)
                            }.buttonStyle(PressStyle(kind: .neutral)).accessibility(label: Text(L("Cancel Timer", "取消定时")))
                        } else {
                            Button(action: { store.dispatch(.cancelTimer) }) {
                                Text(L("Cancel Timer", "取消定时")).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 10).frame(height: 28)
                            }.buttonStyle(PressStyle(kind: .neutral))
                        }
                    }.frame(height: 28)
                } else {
                    HStack {
                        Text(store.state.isOn || store.state.isPaused ? L("Auto-Off Timer", "定时关闭") : L("Keep Awake For", "开启时长"))
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(Tok.secondary)
                        Spacer()
                    }.frame(height: 16)
                    HStack(spacing: 6) {
                        ForEach([(30, "30m"), (60, "1h"), (120, "2h"), (240, "4h"), (480, "8h")], id: \.0) { mins, lbl in
                            Button(action: { store.startTimer(duration: TimeInterval(mins * 60)); ui.closeDrawer() }) {
                                Text(lbl).font(.system(size: 12, weight: .medium).monospacedDigit()).frame(maxWidth: .infinity).frame(height: 28)
                            }.buttonStyle(PressStyle(kind: .neutral)).disabled(store.state.isBusy)
                                .accessibility(label: Text(mins < 60 ? L("\(mins) minutes", "\(mins) 分钟") : (mins == 60 ? L("1 hour", "1 小时") : L("\(mins / 60) hours", "\(mins / 60) 小时"))))
                        }
                        Button(action: { ui.toggleDrawer() }) {
                            Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold)).frame(width: 32, height: 28)
                        }
                        .buttonStyle(PressStyle(kind: ui.drawerOpen ? .accentTint : .neutral))
                        .accessibility(label: Text(L("Custom timer", "自定义定时")))
                        .accessibility(value: Text(ui.drawerOpen ? L("Expanded", "已展开") : L("Collapsed", "已收起")))
                    }.frame(height: 28)
                }
            }
            .padding(.top, 12).padding(.horizontal, 12)

            // Inline Custom Timer Drawer
            if ui.drawerOpen && store.state.deadline == nil {
                VStack(spacing: 10) {
                    Segmented(items: [(0, L("Duration", "按时长")), (1, L("Until Time", "到指定时刻"))], selection: ui.customMode, height: 26) { m in
                        withAnimation(Motion.morphAnim) { ui.customMode = m }
                    }
                    if ui.customMode == 0 {
                        HStack {
                            Button(action: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: false, fine: NSEvent.modifierFlags.contains(.option)) }) {
                                Image(systemName: "minus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                            }.buttonStyle(PressStyle(kind: .circle)).disabled(ui.customMinutes <= 1)
                                .accessibility(label: Text(L("Shorter", "缩短"))).help(L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟"))
                            Spacer(minLength: 4)
                            durationReadout(ui.customMinutes)
                            Spacer(minLength: 4)
                            Button(action: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: true, fine: NSEvent.modifierFlags.contains(.option)) }) {
                                Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                            }.buttonStyle(PressStyle(kind: .circle)).disabled(ui.customMinutes >= 1440)
                                .accessibility(label: Text(L("Longer", "延长"))).help(L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟"))
                        }.frame(height: 36)
                    } else {
                        HStack {
                            Button(action: {
                                guard store.surface?.commitFieldEditing() != false else { return }
                                ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: false, fine: NSEvent.modifierFlags.contains(.option))
                            }) {
                                Image(systemName: "minus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                            }.buttonStyle(PressStyle(kind: .circle))
                                .accessibility(label: Text(L("Earlier", "提前"))).help(L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟"))
                            Spacer(minLength: 4)
                            UntilTimeField(minuteOfDay: $ui.untilMinuteOfDay).frame(width: 146, height: 34)
                            Spacer(minLength: 4)
                            Button(action: {
                                guard store.surface?.commitFieldEditing() != false else { return }
                                ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: true, fine: NSEvent.modifierFlags.contains(.option))
                            }) {
                                Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                            }.buttonStyle(PressStyle(kind: .circle))
                                .accessibility(label: Text(L("Later", "推后"))).help(L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟"))
                        }.frame(height: 36)
                    }
                    HStack {
                        DrawerSummary(clock: clock, customMode: ui.customMode, customMinutes: ui.customMinutes, untilMinuteOfDay: ui.untilMinuteOfDay)
                        Spacer(minLength: 6)
                        let startButton = Button(action: {
                            if ui.customMode == 0 {
                                store.startTimer(duration: StayLidCore.clampedCustomDuration(hours: 0, minutes: ui.customMinutes))
                            } else {
                                guard store.surface?.commitFieldEditing() != false else { return }
                                let end = StayLidCore.deadlineForClockTime(hour: ui.untilMinuteOfDay / 60, minute: ui.untilMinuteOfDay % 60, now: Date())
                                store.startTimer(duration: 0, deadline: end)
                            }
                            ui.closeDrawer()
                        }) {
                            Text(L("Start Timer", "开始定时")).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 28)
                        }.buttonStyle(PressStyle(kind: .primary)).disabled(store.state.isBusy)
                        if ui.customMode == 0 { startButton.keyboardShortcut(.defaultAction) } else { startButton }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).fill(Tok.fillGroup))
                .overlay(RoundedRectangle(cornerRadius: Tok.groupRadius, style: .continuous).strokeBorder(Tok.hairline, lineWidth: 1))
                .padding(.top, 10).padding(.horizontal, 12)
                .transition(.opacity)
            }

            // Footer
            Rectangle().fill(Tok.hairline).frame(height: 1).padding(.top, 10).padding(.horizontal, 12)
            HStack {
                Button(action: { ui.openSettings() }) {
                    HStack(spacing: 5) { Image(systemName: "gearshape").font(.system(size: 12)).accessibility(hidden: true); Text(L("Settings", "设置")).font(.system(size: 12, weight: .medium)) }
                        .foregroundColor(Tok.secondary).padding(.horizontal, 6).frame(height: 28)
                }.buttonStyle(PressStyle(kind: .text))
                Spacer()
                Button(action: { store.quitApp() }) {
                    HStack(spacing: 5) { Image(systemName: "power").font(.system(size: 12)).accessibility(hidden: true); Text(L("Quit", "退出")).font(.system(size: 12, weight: .medium)) }
                        .foregroundColor(Tok.secondary).padding(.horizontal, 6).frame(height: 28)
                }.buttonStyle(PressStyle(kind: .text))
            }
            .padding(.top, 4).padding(.horizontal, 8).padding(.bottom, 8)
        }
    }

    @ViewBuilder private func owlGlyph(_ st: OwlIcon.State, active: Bool, color: Color) -> some View {
        Image(nsImage: OwlIcon.glyph(st))
            .resizable().interpolation(.high).renderingMode(.template)
            .frame(width: 24, height: 24)
            .foregroundColor(color)
            .scaleEffect(active || Motion.reduce ? 1.0 : 0.88)
            .offset(y: active || Motion.reduce ? 0 : (st == .on ? 1.2 : -0.8))
            .opacity(active ? 1.0 : 0.0)
    }

    @ViewBuilder private func durationReadout(_ totalMinutes: Int) -> some View {
        let h = totalMinutes / 60, m = totalMinutes % 60
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            if h > 0 {
                Text("\(h)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Tok.primary)
                Text(L("h", "小时")).font(.system(size: 13, weight: .medium)).foregroundColor(Tok.secondary).padding(.trailing, m > 0 ? 4 : 0)
            }
            if m > 0 || h == 0 {
                Text("\(m)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Tok.primary)
                Text(L("m", "分")).font(.system(size: 13, weight: .medium)).foregroundColor(Tok.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(L("Duration", "时长")))
        .accessibility(value: Text(Tok.spokenDuration(TimeInterval(totalMinutes * 60))))
        .accessibilityAdjustableAction { d in ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: d == .increment) }
        .accessibilityAction(named: Text(L("Add 1 minute", "增加 1 分钟"))) { ui.customMinutes = min(1440, ui.customMinutes + 1) }
        .accessibilityAction(named: Text(L("Subtract 1 minute", "减少 1 分钟"))) { ui.customMinutes = max(1, ui.customMinutes - 1) }
    }
}

private struct HeroToggleButtonStyle: ButtonStyle {
    @Binding var hovering: Bool
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { pressed = $0 }
            .onHover { hovering = $0 }
    }
}

struct SettingsPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    var body: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Button(action: { ui.goBack() }) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }
                    .buttonStyle(PressStyle(kind: .text)).accessibility(label: Text(L("Back", "返回")))
                Spacer()
                Text(L("Settings", "设置")).font(.system(size: 13, weight: .semibold)).foregroundColor(Tok.primary)
                Spacer()
                Color.clear.frame(width: 28, height: 28).accessibility(hidden: true)
            }.frame(height: 28).padding(.top, 12).padding(.horizontal, 12)

            // Group 1: Low-Battery Protection
            Text(L("Low-Battery Protection", "低电量保护")).font(.system(size: 11, weight: .semibold)).foregroundColor(Tok.secondary)
                .padding(.top, 12).padding(.bottom, 6).padding(.horizontal, 16)
            SettingsGroup {
                SettingsRow {
                    Text(L("Pause at or below", "电量 ≤ 此值时暂停")).font(.system(size: 13)).foregroundColor(Tok.primary)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Button(action: { let t = store.state.batteryThreshold; if t > 0 { store.dispatch(.setBatteryThreshold(max(5, t - 5))) } }) {
                            Image(systemName: "minus").font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 22)
                        }.buttonStyle(PressStyle(kind: .neutral, radius: 6)).disabled(store.state.batteryThreshold <= 5)
                            .accessibility(label: Text(L("Decrease threshold", "降低阈值")))
                        Text(store.state.batteryThreshold > 0 ? "\(store.state.batteryThreshold)%" : L("Off", "关"))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(Tok.primary).frame(width: 44)
                        Button(action: { let t = store.state.batteryThreshold; store.dispatch(.setBatteryThreshold(min(80, t == 0 ? 5 : t + 5))) }) {
                            Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 22)
                        }.buttonStyle(PressStyle(kind: .neutral, radius: 6)).disabled(store.state.batteryThreshold >= 80)
                            .accessibility(label: Text(L("Increase threshold", "提高阈值")))
                    }
                }
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)
                let presets = [(0, L("Off", "关")), (10, "10%"), (20, "20%"), (30, "30%")]
                let sel: Int? = [0, 10, 20, 30].contains(store.state.batteryThreshold) ? store.state.batteryThreshold : nil
                Segmented(items: presets, selection: sel, height: 26) { pct in store.dispatch(.setBatteryThreshold(pct)) }
                    .padding(.horizontal, 10).padding(.vertical, 5)
            }.padding(.horizontal, 12)

            Text(store.state.batteryThreshold > 0
                 ? L("Auto-pauses at ≤\(store.state.batteryThreshold)% on battery; resumes on power or at ≥\(store.state.batteryResumePercent)%.", "使用电池且电量 ≤\(store.state.batteryThreshold)% 时自动暂停；接通电源或电量回升至 ≥\(store.state.batteryResumePercent)% 时自动恢复。")
                 : L("Low-battery pause is off.", "低电量暂停已关闭。"))
                .font(.system(size: 11)).foregroundColor(Tok.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5).padding(.horizontal, 16)

            // Group 2: General
            Text(L("General", "通用")).font(.system(size: 11, weight: .semibold)).foregroundColor(Tok.secondary)
                .padding(.top, 16).padding(.bottom, 6).padding(.horizontal, 16)
            SettingsGroup {
                SwitchRowButton(
                    action: { store.showBadgeInMenuBar.toggle() },
                    isOn: store.showBadgeInMenuBar,
                    label: L("Show Countdown in Menu Bar", "菜单栏显示倒计时"),
                    titleContent: AnyView(Text(L("Show Countdown in Menu Bar", "菜单栏显示倒计时")).font(.system(size: 13)).foregroundColor(Tok.primary))
                )
                    .accessibility(label: Text(L("Show Countdown in Menu Bar", "菜单栏显示倒计时"))).accessibility(value: Text(store.showBadgeInMenuBar ? L("On", "开") : L("Off", "关")))
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)

                SwitchRowButton(
                    action: { store.hotkeyEnabled.toggle() },
                    minHeight: (store.hotkeyEnabled && !store.hotkeyRegistered) ? 44 : 32,
                    isOn: store.hotkeyEnabled,
                    label: L("Global Shortcut (⌃⌥⌘L)", "全局快捷键（⌃⌥⌘L）"),
                    titleContent: AnyView(VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(L("Global Shortcut", "全局快捷键")).font(.system(size: 13)).foregroundColor(Tok.primary)
                            Text("⌃⌥⌘L").font(.system(size: 11, weight: .medium)).foregroundColor(Tok.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1.5).background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Tok.fillControl))
                        }
                        if store.hotkeyEnabled && !store.hotkeyRegistered {
                            Text(L("Shortcut unavailable", "快捷键不可用")).font(.system(size: 11)).foregroundColor(Tok.pausedText)
                        }
                    })
                )
                    .accessibility(label: Text(L("Global Shortcut (⌃⌥⌘L)", "全局快捷键（⌃⌥⌘L）")))
                    .accessibility(value: Text(store.hotkeyEnabled ? (store.hotkeyRegistered ? L("On", "开") : L("On, but unavailable", "开，但不可用")) : L("Off", "关")))
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)

                if #available(macOS 13.0, *) {
                    SwitchRowButton(
                        action: { store.toggleLoginItem() },
                        disabled: store.loginItemBusy,
                        isOn: store.loginItemStatus == 1,
                        busy: store.loginItemBusy,
                        label: L("Launch at Login", "开机自动启动"),
                        titleContent: AnyView(HStack(spacing: 6) {
                            Text(L("Launch at Login", "开机自动启动")).font(.system(size: 13)).foregroundColor(Tok.primary)
                            if store.loginItemStatus == 2 {
                                Text(L("Needs Approval", "待允许")).font(.system(size: 10, weight: .semibold)).foregroundColor(Tok.pausedText)
                                    .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Tok.pausedFill.opacity(0.18)))
                            }
                        })
                    )
                        .accessibility(label: Text(L("Launch at Login", "开机自动启动")))
                        .accessibility(value: Text(store.loginItemStatus == 2 ? L("Off, needs approval in System Settings", "关，需在系统设置中允许") : (store.loginItemStatus == 1 ? L("On", "开") : L("Off", "关"))))
                } else {
                    SettingsRow(minHeight: 40) {
                        Text(L("To launch at login, add StayLid under System Preferences → Users & Groups → Login Items.", "如需登录时自动启动，请在「系统偏好设置 → 用户与群组 → 登录项」中手动添加 StayLid。"))
                            .font(.system(size: 11)).foregroundColor(Tok.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                    }
                }
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)

                SettingsRow(minHeight: 36) {
                    Text(L("Language", "语言")).font(.system(size: 13)).foregroundColor(Tok.primary)
                    Spacer()
                    Segmented(items: [(AppLanguage.system, L("Auto", "自动")), (.en, "EN"), (.zh, "中文")], selection: store.language, height: 24) { store.setLanguage($0) }
                        .frame(width: 140)
                }
            }.padding(.horizontal, 12)

            // Group 3: About
            SettingsGroup {
                HoverRowButton(action: { ui.openAbout() }) {
                    SettingsRow {
                        Text(L("About StayLid", "关于 StayLid")).font(.system(size: 13)).foregroundColor(Tok.primary)
                        Spacer()
                        Text(ver).font(.system(size: 12).monospacedDigit()).foregroundColor(Tok.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Tok.secondary).accessibility(hidden: true)
                    }
                }
            }.padding(.top, 16).padding(.horizontal, 12)

            // Group 4: Isolated Destructive Uninstall
            SettingsGroup {
                HoverRowButton(action: { store.uninstallApp() }, disabled: store.loginItemBusy) {
                    SettingsRow {
                        Text(L("Uninstall StayLid…", "卸载 StayLid…")).font(.system(size: 13, weight: .medium)).foregroundColor(Tok.dangerText)
                        Spacer()
                    }
                }
            }.padding(.top, 16).padding(.horizontal, 12).padding(.bottom, 12)
        }
        .onAppear { store.refreshLoginStatusAsync() }
    }
}

struct AboutPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    var body: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"
        VStack(spacing: 12) {
            HStack {
                Button(action: { ui.goBack() }) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }
                    .buttonStyle(PressStyle(kind: .text)).accessibility(label: Text(L("Back", "返回")))
                Spacer()
                Text(L("About StayLid", "关于 StayLid")).font(.system(size: 13, weight: .semibold)).foregroundColor(Tok.primary)
                Spacer()
                Color.clear.frame(width: 28, height: 28).accessibility(hidden: true)
            }.frame(height: 28)

            Image(nsImage: Assets.appIcon).resizable().interpolation(.high).frame(width: 64, height: 64).shadow(color: Color.black.opacity(0.25), radius: 8, y: 4)

            VStack(spacing: 4) {
                Text("StayLid v\(ver)").font(.system(size: 17, weight: .bold, design: .rounded)).foregroundColor(Tok.primary)
                Text(L("Keep your MacBook awake with the lid closed,\nwhile turning off the built-in display.", "MacBook 合盖后保持运行，\n自动关闭内建屏幕省电。"))
                    .font(.system(size: 12)).foregroundColor(Tok.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }

            SettingsGroup {
                SettingsRow {
                    Text(L("Author: H4Ha · MIT License", "作者：H4Ha · MIT 开源协议")).font(.system(size: 13)).foregroundColor(Tok.primary)
                    Spacer()
                }
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)
                HoverRowButton(action: { store.surface?.dismiss(animated: false); if let u = URL(string: AppStore.releasesURL) { NSWorkspace.shared.open(u) } }) {
                    SettingsRow {
                        Text(L("Open Releases Page", "打开发布页面")).font(.system(size: 13)).foregroundColor(Tok.primary)
                        Spacer(); Image(systemName: "arrow.up.right.square").font(.system(size: 12)).foregroundColor(Tok.secondary).accessibility(hidden: true)
                    }
                }
                Rectangle().fill(Tok.hairline).frame(height: 1).padding(.leading, 12)
                HoverRowButton(action: { store.surface?.dismiss(animated: false); Log.flush(); NSWorkspace.shared.activateFileViewerSelecting([Log.url]) }) {
                    SettingsRow {
                        Text(L("View Log", "查看日志")).font(.system(size: 13)).foregroundColor(Tok.primary)
                        Spacer(); Image(systemName: "doc.text.magnifyingglass").font(.system(size: 12)).foregroundColor(Tok.secondary).accessibility(hidden: true)
                    }
                }
            }

            Text(L("Upstream credit: based on 1073020318-cell/nosleep-mac (MIT, © 2026 龙皇).", "致谢上游：基于 1073020318-cell/nosleep-mac（MIT，© 2026 龙皇）重构而来。"))
                .font(.system(size: 11)).foregroundColor(Tok.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .padding(.top, 12).padding(.horizontal, 12).padding(.bottom, 14)
    }
}

// MARK: - AppDelegate

@main
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static func main() { let app = NSApplication.shared; let d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.accessory); app.run() }
    var store: AppStore?; var panel: StatusPanelController?; private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.write("=== Launch StayLid v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") / macOS \(ProcessInfo.processInfo.operatingSystemVersionString) ===")
        guard checkLocation(), replaceOtherInstances() else { NSApp.terminate(nil); return }
        UNUserNotificationCenter.current().delegate = self; UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        let s = AppStore(); let p = StatusPanelController(store: s); s.surface = p
        store = s; panel = p
        Alerts.dismissSurface = { [weak p] in p?.dismiss(animated: false) }
        DispatchQueue.main.async { p.prewarm() }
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
