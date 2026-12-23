// StayLid v1.5.0 — Pure-Swift macOS Control-Center Menu Bar App
// Author: H4Ha (MIT License)

@_silgen_name("_NSGetEnviron")
private func _staylidGetEnviron() -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>

import Carbon.HIToolbox
import Cocoa
import CommonCrypto
import Darwin
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import MachO
import ServiceManagement
import SwiftUI
import UserNotifications

protocol StoredSetting: RawRepresentable where RawValue == String {
    static var key: String { get }
    static var defaultValue: Self { get }
}
extension StoredSetting {
    static var current: Self {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? defaultValue }
        set { if newValue == defaultValue { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) } }
    }
}
enum AppLanguage: String, CaseIterable, StoredSetting {
    case system, en, zh
    static let key = "appLanguage", defaultValue: AppLanguage = .system
    static var resolved: AppLanguage { current != .system ? current : ((Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true) ? .zh : .en) }
}
enum AppAppearance: String, CaseIterable, StoredSetting {
    case system, light, dark
    static let key = "appAppearance", defaultValue: AppAppearance = .system
    var nsAppearance: NSAppearance? {
        switch self { case .system: return nil; case .light: return NSAppearance(named: .aqua); case .dark: return NSAppearance(named: .darkAqua) }
    }
}
func L(_ en: String, _ zh: String) -> String { AppLanguage.resolved == .zh ? zh : en }

enum Alerts {
    static var dismissSurface: (() -> Void)?; private(set) static var modalDepth = 0
    static func withSurfaceDismissed<T>(_ body: () -> T) -> T { modalDepth += 1; defer { modalDepth -= 1 }; dismissSurface?(); return body() }
    @discardableResult
    static func ask(_ title: String, _ msg: String, buttons: [String] = [L("OK", "好的")], style: NSAlert.Style = .informational, checkbox: (String, Bool)? = nil) -> (NSApplication.ModalResponse, Bool) {
        let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.alertStyle = style; buttons.forEach { a.addButton(withTitle: $0) }
        if let (t, c) = checkbox { a.showsSuppressionButton = true; a.suppressionButton?.title = t; a.suppressionButton?.state = c ? .on : .off }
        return withSurfaceDismissed { NSApp.activate(ignoringOtherApps: true); return (a.runModal(), a.suppressionButton?.state == .on) }
    }
    private final class CopyablePromptBox: NSView {
        private let label: NSTextField
        init(text: String, width: CGFloat = 320) {
            label = NSTextField(wrappingLabelWithString: text)
            super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
            wantsLayer = true; layer?.cornerRadius = 8; layer?.borderWidth = 1; layer?.masksToBounds = true
            label.isEditable = false; label.isSelectable = true; label.drawsBackground = false; label.isBezeled = false
            label.font = .systemFont(ofSize: 11.5); label.textColor = .labelColor; label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = width - 20; label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            ])
            layoutSubtreeIfNeeded()
            frame = NSRect(x: 0, y: 0, width: width, height: max(56, ceil(fittingSize.height)))
            updateAppearanceColors()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearanceColors() }
        private func updateAppearanceColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                self.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
                self.layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
    }
    @discardableResult
    static func askWithCopyableText(_ title: String, _ msg: String, copyableText: String, buttons: [String], style: NSAlert.Style = .informational) -> NSApplication.ModalResponse {
        let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.alertStyle = style
        buttons.forEach { a.addButton(withTitle: $0) }
        a.accessoryView = CopyablePromptBox(text: copyableText)
        return withSurfaceDismissed { NSApp.activate(ignoringOtherApps: true); return a.runModal() }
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

@discardableResult func runWithReason(_ path: String, _ args: [String]) -> (status: Int32, reason: Process.TerminationReason, output: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, .exit, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, p.terminationReason, String(decoding: data, as: UTF8.self))
}

@discardableResult func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let r = runWithReason(path, args)
    return (r.status, r.output)
}

enum Power {
    static let rootDomain: io_service_t = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
    private static let kClamshell: CFString = "AppleClamshellState" as CFString
    private static let kClamshellCausesSleep: CFString = "AppleClamshellCausesSleep" as CFString
    private static let kSleepDisabled: CFString = "SleepDisabled" as CFString
    @inline(__always) private static func boolProp(_ key: CFString) -> Bool? {
        guard rootDomain != 0, let v = IORegistryEntryCreateCFProperty(rootDomain, key, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }
    static var lidClosed: Bool? { boolProp(kClamshell) }
    static func hasExternalOnlineDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        let cap = min(max(Int(count) + 4, 16), 64)
        var ids = [CGDirectDisplayID](repeating: 0, count: cap)
        var actual: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(cap), &ids, &actual) == .success else { return false }
        let limit = min(Int(actual), ids.count)
        for i in 0..<limit where CGDisplayIsBuiltin(ids[i]) == 0 { return true }
        return false
    }
    static func resolveClamshellCausesSleep(ioKitValue: Bool?, hasExternalDisplay: () -> Bool) -> Bool {
        guard ioKitValue == false else { return true }
        return !hasExternalDisplay()
    }
    static var clamshellCausesSleep: Bool {
        resolveClamshellCausesSleep(ioKitValue: boolProp(kClamshellCausesSleep), hasExternalDisplay: hasExternalOnlineDisplay)
    }
    static var sleepDisabledFast: Bool? { boolProp(kSleepDisabled) }
    static var sleepDisabledReading: Bool? {
        if let v = sleepDisabledFast { return v }
        for line in run("/usr/bin/pmset", ["-g"]).output.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }); if p.count >= 2, p[0] == "SleepDisabled" { return p[1] == "1" }
        }; return nil
    }
    static var sleepDisabled: Bool { sleepDisabledReading ?? false }
    static var sleepConfirmedEnabled: Bool { sleepDisabledReading == false }
    static func mapThermalState(_ state: ProcessInfo.ThermalState, unknownAsRestrictive: Bool = false) -> ThermalLevel {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        // Unknown future macOS ThermalState values map to .serious (allowed on battery only if the user selects Critical only; kept non-.critical so unrelated user sessions are not thermal-paused).
        @unknown default: return unknownAsRestrictive ? .serious : .nominal
        }
    }
    static var thermalLevel: ThermalLevel { mapThermalState(ProcessInfo.processInfo.thermalState, unknownAsRestrictive: false) }
    static var wakeThermalLevel: ThermalLevel { mapThermalState(ProcessInfo.processInfo.thermalState, unknownAsRestrictive: true) }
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
    static func isConfirmedACPowerSource(_ providing: String?) -> Bool {
        guard let providing = providing else { return false }
        return providing == (kIOPSACPowerValue as String)
    }
    static var providingPowerSource: String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
    }
    static var isConfirmedOnAC: Bool {
        isConfirmedACPowerSource(providingPowerSource)
    }
    static func powerSnapshot() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return (nil, false, nil)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let confirmedAC = isConfirmedACPowerSource(providing)
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, confirmedAC, providing)
        }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let maxV = d[kIOPSMaxCapacityKey] as? Int, maxV > 0 else { continue }
            let onBat = providing == kIOPSBatteryPowerValue, charging = (d[kIOPSIsChargingKey] as? Bool) == true
            let raw = onBat ? (d[kIOPSTimeToEmptyKey] as? Int) : (charging ? (d[kIOPSTimeToFullChargeKey] as? Int) : nil)
            let reading = BatteryReading(onBattery: onBat, percent: cur * 100 / maxV, isCharging: charging, minutesRemaining: raw.flatMap { $0 > 0 && $0 < 10_000 ? $0 : nil })
            return (reading, confirmedAC && !onBat, providing)
        }
        return (nil, confirmedAC, providing)
    }
    static func battery() -> BatteryReading? {
        powerSnapshot().battery
    }
}

enum Privileged {
    enum RuleState: Equatable {
        case absent
        case pmsetOnly
        case pmsetPlusWake(digest: String)
        case unrecognized
    }

    static let legacyPath = "/etc/sudoers.d/nosleep", legacyRule = "ALL ALL=NOPASSWD: /usr/bin/pmset"
    static var rulePath: String { "/etc/sudoers.d/staylid-\(getuid())" }
    private static var tempPath: String { "/etc/sudoers.d/.staylid-\(getuid()).tmp" }
    static func mode1Rule(uid: uid_t = getuid()) -> String {
        "#\(uid) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
    }
    static var expectedRule: String { mode1Rule() }

    static func isValidSHA256Hex(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        guard utf8.count == 64 else { return false }
        return utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// Exact Mode 2 sudoers rule (v1.5.0 security spec B7): binds exact helper path, SHA-256 digest, 10-digit epoch glob, and literal UID, with NOSETENV.
    /// Security note: macOS lacks fexecve(2), so sudo hashes by path then executes by path; this pin is sound only while
    /// /, /Library, and /Library/PrivilegedHelperTools remain root-owned and non-writable by group or other
    /// (asserted by root at install and by WakeHelperVerifier before every call).
    static func mode2Rule(uid: uid_t = getuid(), digest: String) -> String? {
        guard isValidSHA256Hex(digest),
              uid != 0, uid != WakeHelperShared.nobodyUID, uid != WakeHelperShared.maxUID else { return nil }
        return "#\(uid) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, NOSETENV: sha256:\(digest) \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) \(uid), sha256:\(digest) \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) \(uid)"
    }

    static func parseRuleState(_ content: String?, uid: uid_t = getuid()) -> RuleState {
        guard var line = content else { return .absent }
        while line.hasSuffix("\n") { line.removeLast() }
        if line == mode1Rule(uid: uid) { return .pmsetOnly }
        let prefix = "#\(uid) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, NOSETENV: sha256:"
        let middle = " \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) \(uid), sha256:"
        let suffix = " \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) \(uid)"
        guard line.hasPrefix(prefix), line.hasSuffix(suffix) else { return .unrecognized }
        let inner = line.utf8.dropFirst(prefix.utf8.count).dropLast(suffix.utf8.count)
        guard inner.count == 64 + middle.utf8.count + 64 else { return .unrecognized }
        let digest = String(decoding: inner.prefix(64), as: UTF8.self)
        guard isValidSHA256Hex(digest),
              inner.dropFirst(64).dropLast(64).elementsEqual(middle.utf8),
              inner.suffix(64).elementsEqual(digest.utf8) else { return .unrecognized }
        return .pmsetPlusWake(digest: digest)
    }

    static func shellSingleQuoteEscape(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else { return nil }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static var bundledHelperPath: String? {
        guard WakeHelperBuild.expectedSHA256 != nil else { return nil }
        let candidate = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/staylid-wake-helper").path
        var st = stat()
        guard Darwin.lstat(candidate, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return candidate
    }

    private static let lock = NSLock()
    private static var cachedInfo: (state: RuleState, legacy: Bool)?
    private static var watchers: [DispatchSourceFileSystemObject] = []

    static func readUncached(_ path: String) -> String? { guard var t = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }; while t.hasSuffix("\n") { t.removeLast() }; return t }
    static func invalidateRuleCache() { lock.lock(); defer { lock.unlock() }; cachedInfo = nil; stopRuleWatchers() }
    private static func stopRuleWatchers() { for w in watchers { w.cancel() }; watchers.removeAll() }
    private static func watchRulePath(_ path: String, allowMissing: Bool) -> Bool {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return allowMissing && errno == ENOENT }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .attrib, .link, .revoke], queue: .global(qos: .utility))
        s.setEventHandler { invalidateRuleCache() }; s.setCancelHandler { _ = close(fd) }; watchers.append(s); s.resume(); return true
    }
    private static func ruleInfo() -> (state: RuleState, legacy: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let f = cachedInfo { return f }
        let watched = watchRulePath("/etc/sudoers.d", allowMissing: false) && watchRulePath(rulePath, allowMissing: true) && watchRulePath(legacyPath, allowMissing: true)
        let f = (state: parseRuleState(readUncached(rulePath), uid: getuid()), legacy: readUncached(legacyPath) == legacyRule)
        if watched { cachedInfo = f } else { stopRuleWatchers() }
        return f
    }
    static var ruleState: RuleState { ruleInfo().state }
    static var passwordlessWakeDigest: String? {
        if case .pmsetPlusWake(let d) = ruleState { return d }
        return nil
    }
    static var legacyRulePresent: Bool { ruleInfo().legacy }
    static var anyRuleAvailable: Bool {
        let f = ruleInfo()
        switch f.state {
        case .pmsetOnly, .pmsetPlusWake: return true
        case .absent, .unrecognized: return f.legacy
        }
    }

    static func waitForSleepDisabled(_ expected: Bool, timeout: TimeInterval,
                                     reader: () -> Bool? = { Power.sleepDisabledFast ?? Power.sleepDisabledReading },
                                     nowNs: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
                                     sleepFn: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        let start = nowNs(), limit = UInt64(max(0, timeout) * 1_000_000_000)
        var step = 0.002
        while true {
            if let cur = reader(), cur == expected { return true }
            let elapsed = nowNs() &- start
            guard elapsed < limit else { return false }
            let rem = Double(limit - elapsed) / 1_000_000_000
            sleepFn(min(step, rem))
            step = min(0.04, step * 2)
        }
    }
    static func setSleepDisabledWithOutcome(_ on: Bool) -> (ok: Bool, sleepConfirmedEnabled: Bool) {
        let r = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
        guard r.status == 0 else {
            invalidateRuleCache()
            Log.write("pmset \(on ? 1 : 0) failed (\(r.status)): \(r.output)")
            return (false, Power.sleepConfirmedEnabled)
        }
        if waitForSleepDisabled(on, timeout: on ? 2.0 : 3.0) {
            return (true, !on)
        }
        Log.write("pmset \(on ? 1 : 0) exited 0 but SleepDisabled was not confirmed")
        if on {
            let rb = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"])
            let rbConfirmed = (rb.status == 0 && waitForSleepDisabled(false, timeout: 2.0)) || Power.sleepConfirmedEnabled
            Log.write("↩️ Rolled back unconfirmed enable (status \(rb.status), confirmed=\(rbConfirmed))")
            return (false, rbConfirmed)
        }
        return (false, Power.sleepConfirmedEnabled)
    }
    static func setSleepDisabled(_ on: Bool) -> Bool {
        setSleepDisabledWithOutcome(on).ok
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

    /// Literal root install/upgrade script (v1.5.0 security spec B6, §5.1).
    /// Supports helper+rule (Mode 1 or Mode 2) and rule-only (Mode 1 only) variants.
    static func buildInstallScript(
        restoreTimers: Bool,
        passwordlessWake: Bool,
        bundledHelperPath: String?,
        expectedDigest: String?,
        uid: uid_t = getuid()
    ) -> String? {
        let rPath = "/etc/sudoers.d/staylid-\(uid)"
        let tPath = "/etc/sudoers.d/.staylid-\(uid).tmp"
        if let helperSrc = bundledHelperPath, let digest = expectedDigest {
            guard isValidSHA256Hex(digest),
                  let escapedSrc = shellSingleQuoteEscape(helperSrc) else { return nil }
            let ruleLine: String
            if passwordlessWake {
                guard let m2 = mode2Rule(uid: uid, digest: digest) else { return nil }
                ruleLine = m2
            } else {
                ruleLine = mode1Rule(uid: uid)
            }
            var lines = [
                "set -e",
                "umask 077",
                "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                "export PATH",
                "D=/Library/PrivilegedHelperTools",
                "H=$D/io.github.h4ha.staylid.wake-helper",
                "HT=$D/.io.github.h4ha.staylid.wake-helper.tmp.$$",
                "T=\(tPath)",
                "R=\(rPath)",
                "SRC=\(escapedSrc)",
                "EXPECTED=\(digest)",
                "trap '/bin/rm -f \"$HT\" \"$T\"' EXIT",
                "okdir() { case \"$(/usr/bin/stat -f '%u %Sp' \"$1\" 2>/dev/null)\" in 0\\ d????-??-?) return 0;; esac; return 1; }",
                "okdir / || exit 1",
                "okdir /Library || exit 1",
                "if [ -e \"$D\" ] || [ -L \"$D\" ]; then okdir \"$D\" || exit 1; else /bin/mkdir \"$D\" || exit 1; /usr/sbin/chown root:wheel \"$D\" || exit 1; /bin/chmod 1755 \"$D\" || exit 1; okdir \"$D\" || exit 1; fi",
                "if [ -e \"$H\" ] || [ -L \"$H\" ]; then [ ! -L \"$H\" ] || exit 1; [ -f \"$H\" ] || exit 1; fi",
                "[ ! -L \"$SRC\" ] || exit 1",
                "[ -f \"$SRC\" ] || exit 1",
                "/bin/rm -f \"$HT\"",
                "/usr/bin/head -c 16777216 \"$SRC\" > \"$HT\"",
                "/usr/sbin/chown root:wheel \"$HT\"",
                "/bin/chmod 0555 \"$HT\"",
                "A=$(/usr/bin/env -i /usr/bin/shasum -a 256 \"$HT\") || exit 1",
                "[ \"${A%% *}\" = \"$EXPECTED\" ] || exit 1",
                "/bin/rm -f \"$T\"",
                "/usr/bin/printf '%s\\n' '\(ruleLine)' > \"$T\"",
                "/usr/sbin/chown root:wheel \"$T\"",
                "/bin/chmod 0444 \"$T\"",
                "/usr/sbin/visudo -cf \"$T\" >/dev/null 2>&1 || exit 1",
                "if [ -e \"$R\" ] || [ -L \"$R\" ]; then [ ! -L \"$R\" ] || exit 1; [ -f \"$R\" ] || exit 1; fi",
                "/bin/mv -f \"$HT\" \"$H\"",
                "/bin/mv -f \"$T\" \"$R\"",
                rmLegacy
            ]
            if restoreTimers { lines.append(defaultTimers) }
            return lines.joined(separator: "\n")
        } else {
            guard !passwordlessWake else { return nil }
            var lines = [
                "set -e",
                "umask 077",
                "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                "export PATH",
                "T=\(tPath)",
                "R=\(rPath)",
                "trap '/bin/rm -f \"$T\"' EXIT",
                "/bin/rm -f \"$T\"",
                "/usr/bin/printf '%s\\n' '\(mode1Rule(uid: uid))' > \"$T\"",
                "/usr/sbin/chown root:wheel \"$T\"",
                "/bin/chmod 0444 \"$T\"",
                "/usr/sbin/visudo -cf \"$T\" >/dev/null 2>&1 || exit 1",
                "if [ -e \"$R\" ] || [ -L \"$R\" ]; then [ ! -L \"$R\" ] || exit 1; [ -f \"$R\" ] || exit 1; fi",
                "/bin/mv -f \"$T\" \"$R\"",
                rmLegacy
            ]
            if restoreTimers { lines.append(defaultTimers) }
            return lines.joined(separator: "\n")
        }
    }

    static func installScript(restoreTimers: Bool) -> String {
        buildInstallScript(restoreTimers: restoreTimers, passwordlessWake: false, bundledHelperPath: nil, expectedDigest: nil, uid: getuid())!
    }

    /// Literal root uninstall script (v1.5.0 security spec §5.2): removes helper before lock only when no other staylid-* rule exists.
    static func uninstallScript(restoreTimers: Bool, uid: uid_t = getuid()) -> String {
        let rPath = "/etc/sudoers.d/staylid-\(uid)"
        let tPath = "/etc/sudoers.d/.staylid-\(uid).tmp"
        var lines = [
            "set -e",
            "umask 077",
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "export PATH",
            "/usr/bin/pmset -a disablesleep 0"
        ]
        if restoreTimers { lines.append(defaultTimers) }
        lines.append(contentsOf: [
            "/bin/rm -f \(rPath) \(tPath)",
            rmLegacy,
            "K=0",
            "for F in /etc/sudoers.d/staylid-*; do if [ -e \"$F\" ] || [ -L \"$F\" ]; then K=1; fi; done",
            "if [ \"$K\" = 0 ]; then /bin/rm -f /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper /Library/PrivilegedHelperTools/.io.github.h4ha.staylid.wake-helper.tmp.* || true; /bin/rm -f /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper.lock || true; fi"
        ])
        return lines.joined(separator: "\n")
    }

    static func install(restoreTimers: Bool, passwordlessWake: Bool? = nil, installHelper: Bool = true, prompt: String) -> String? {
        let uid = getuid()
        let preservedMode2: Bool = {
            if case .pmsetPlusWake = ruleState { return true }
            return false
        }()
        let digest = WakeHelperBuild.expectedSHA256
        let helperPath = installHelper ? bundledHelperPath : nil
        let includeHelper = (helperPath != nil && digest != nil)
        let effectiveMode2: Bool
        if let explicit = passwordlessWake {
            if explicit && !includeHelper {
                return L("Wake Helper is unavailable in this build.", "当前版本未包含唤醒 Helper。")
            }
            effectiveMode2 = explicit
        } else {
            effectiveMode2 = preservedMode2 && includeHelper
        }
        guard let script = buildInstallScript(
            restoreTimers: restoreTimers,
            passwordlessWake: effectiveMode2,
            bundledHelperPath: includeHelper ? helperPath : nil,
            expectedDigest: includeHelper ? digest : nil,
            uid: uid
        ) else {
            return L("Could not compose authorization script.", "无法生成授权脚本。")
        }
        guard let expectedLine = effectiveMode2 ? digest.flatMap({ mode2Rule(uid: uid, digest: $0) }) : mode1Rule(uid: uid) else {
            return L("Could not compose sudoers rule.", "无法生成免密规则。")
        }
        if let err = runAsAdmin(script, prompt: prompt) { return err }
        invalidateRuleCache()
        guard readUncached(rulePath) == expectedLine else {
            return L("Failed to write sudoers configuration file", "配置文件没有写入成功")
        }
        if includeHelper {
            guard case .verified(let installedDigest) = WakeHelperVerifier.verifyInstalled(), installedDigest == digest else {
                return L("Wake Helper verification failed after installation.", "安装后未能通过唤醒 Helper 完整性校验。")
            }
        }
        return nil
    }
}

enum CrashWatchdog {
    static let flag = "--watchdog"
    static let cleanByte: UInt8 = UInt8(ascii: "C")
    static let readyByte: UInt8 = UInt8(ascii: "R")
    enum Outcome: Equatable { case disarmed, recover, keepWaiting, error }
    static func classify(bytesRead: Int, byte: UInt8) -> Outcome { bytesRead > 0 ? (byte == cleanByte ? .disarmed : .keepWaiting) : (bytesRead == 0 ? .recover : .error) }
    static func isPipeFD(_ fd: Int32) -> Bool { var st = stat(); return fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO }
    @discardableResult
    static func runLoop(readFD: Int32, onRecover: () -> Void) -> Outcome {
        var b: UInt8 = 0
        while true {
            let n = Darwin.read(readFD, &b, 1)
            if n < 0 && errno == EINTR { continue }
            let outcome = classify(bytesRead: n, byte: b)
            switch outcome {
            case .keepWaiting: continue
            case .disarmed, .error: return outcome
            case .recover: onRecover(); return .recover
            }
        }
    }
    static func runChild() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard isPipeFD(STDIN_FILENO) else { _exit(0) }
        if isPipeFD(STDOUT_FILENO) {
            var r = readyByte
            while Darwin.write(STDOUT_FILENO, &r, 1) < 0 && errno == EINTR {}
        }
        runLoop(readFD: STDIN_FILENO) {
            if Power.sleepDisabledFast == false { Thread.sleep(forTimeInterval: 0.25) }
            if Power.sleepDisabledFast != false {
                var ok = Privileged.setSleepDisabled(false)
                if !ok && Power.sleepDisabledFast != false { Thread.sleep(forTimeInterval: 0.25); ok = Privileged.setSleepDisabled(false) }
                Log.write(ok ? "🛡️ Watchdog restored normal sleep after unexpected exit" : "⚠️ Watchdog could not restore normal sleep after unexpected exit"); Log.flush()
            }
            let bl = Backlight()
            if bl.isDimmed { _ = bl.restore(wakeDisplay: false) }
        }
        _exit(0)
    }
}

final class WatchdogController {
    static var enabled = false
    private let controlQueue = DispatchQueue(label: "staylid.watchdog.controller")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var proc: Process?, writeHandle: FileHandle?, lastFailure = Date.distantPast
    var onUnexpectedExit: (() -> Void)?

    init() {
        controlQueue.setSpecific(key: queueKey, value: 1)
    }

    private func onControlQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return body() }
        return controlQueue.sync(execute: body)
    }

    var isArmed: Bool { onControlQueue { proc?.isRunning == true && writeHandle != nil } }
    var hasWriter: Bool { onControlQueue { writeHandle != nil } }

    private static func waitForReadyByte(fd: Int32, timeout: TimeInterval) -> Bool {
        let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0.05, timeout) * 1_000_000_000)
        while true {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            guard nowNs < deadlineNs else { return false }
            let remMs = max(1, Int32(min(Int64(Int32.max), Int64((deadlineNs &- nowNs) / 1_000_000))))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, remMs)
            if pr < 0 && errno == EINTR { continue }
            guard pr > 0 else { return false }
            var b: UInt8 = 0
            let n = Darwin.read(fd, &b, 1)
            if n < 0 && errno == EINTR { continue }
            guard n == 1 else { return false }
            if b == CrashWatchdog.readyByte { return true }
        }
    }

    private static func writeCleanByte(to fd: Int32) {
        var b = CrashWatchdog.cleanByte
        while Darwin.write(fd, &b, 1) < 0 && errno == EINTR {}
    }

    @discardableResult
    func arm(executableURL: URL? = Bundle.main.executableURL, arguments: [String] = [CrashWatchdog.flag], requireReadiness: Bool? = nil, readinessTimeout: TimeInterval = 2.0) -> Bool {
        guard Self.enabled || executableURL != Bundle.main.executableURL else { return false }
        let needReady = requireReadiness ?? (arguments == [CrashWatchdog.flag])
        return onControlQueue {
            if let p = proc, p.isRunning, writeHandle != nil { return true }
            if writeHandle != nil { disarmLocked() }
            guard Date().timeIntervalSince(lastFailure) > 60, let url = executableURL else { return false }
            let pipe = Pipe(), p = Process(), readyPipe: Pipe? = needReady ? Pipe() : nil
            func failLaunch(_ msg: String? = nil) -> Bool {
                try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close()
                try? readyPipe?.fileHandleForReading.close(); try? readyPipe?.fileHandleForWriting.close()
                lastFailure = Date()
                if let msg = msg { Log.write(msg) }
                return false
            }
            let wfd = pipe.fileHandleForWriting.fileDescriptor
            guard CLIProtocol.setCloexec(wfd) else { return failLaunch() }
            _ = fcntl(wfd, F_SETNOSIGPIPE, 1)
            if let rp = readyPipe, !CLIProtocol.setCloexec(rp.fileHandleForReading.fileDescriptor) { return failLaunch() }
            p.executableURL = url; p.arguments = arguments
            p.standardInput = pipe.fileHandleForReading
            p.standardOutput = readyPipe?.fileHandleForWriting ?? FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [weak self] exited in
                guard let self = self else { return }
                let unexpected: Bool = self.onControlQueue {
                    guard self.proc === exited else { return false }
                    if let wh = self.writeHandle { try? wh.close() }
                    self.writeHandle = nil; self.proc = nil
                    return true
                }
                if unexpected {
                    Log.write("⚠️ Watchdog process exited unexpectedly (status \(exited.terminationStatus))")
                    DispatchQueue.main.async { [weak self] in self?.onUnexpectedExit?() }
                }
            }
            do {
                try p.run()
                try? pipe.fileHandleForReading.close()
                try? readyPipe?.fileHandleForWriting.close()
                if let rp = readyPipe {
                    let ready = Self.waitForReadyByte(fd: rp.fileHandleForReading.fileDescriptor, timeout: readinessTimeout)
                    try? rp.fileHandleForReading.close()
                    guard ready, p.isRunning else {
                        if p.isRunning { Self.writeCleanByte(to: wfd) }
                        return failLaunch("⚠️ Watchdog failed readiness handshake or exited prematurely")
                    }
                }
                guard p.isRunning else { return failLaunch() }
                if proc?.isRunning == true, writeHandle != nil {
                    Self.writeCleanByte(to: wfd); try? pipe.fileHandleForWriting.close(); return true
                }
                proc = p; writeHandle = pipe.fileHandleForWriting
                return true
            } catch {
                return failLaunch("⚠️ Watchdog launch failed: \(error.localizedDescription)")
            }
        }
    }

    private func disarmLocked() {
        let p = proc, wh = writeHandle; writeHandle = nil; proc = nil
        guard let wh = wh else { return }
        if p?.isRunning == true { Self.writeCleanByte(to: wh.fileDescriptor) }
        try? wh.close()
    }

    func disarm() {
        onControlQueue { disarmLocked() }
    }

    deinit {
        if let wh = writeHandle { try? wh.close() }
        writeHandle = nil; proc = nil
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
           let g = dlsym(h, "DisplayServicesGetBrightness"), let s = dlsym(h, "DisplayServicesSetBrightness") { getFn = unsafeBitCast(g, to: GetFn.self); setFn = unsafeBitCast(s, to: SetFn.self) }
        else { getFn = nil; setFn = nil; Log.write("⚠️ DisplayServices unavailable") }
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
        guard isDimmed else { return true }
        guard let setFn = setFn else { return false }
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

enum ScreenLocker {
    private typealias LockFn = @convention(c) () -> Void
    private static let lockFn: LockFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
              let sym = dlsym(h, "SACLockScreenImmediate") else {
            Log.write("⚠️ SACLockScreenImmediate unavailable"); return nil
        }
        return unsafeBitCast(sym, to: LockFn.self)
    }()
    static var available: Bool { lockFn != nil }
    static func lockNow() {
        guard let fn = lockFn else { return }
        Log.write("🔒 Locking screen on lid close")
        fn()
    }
}

final class ManualDimMonitor {
    private var timer: DispatchSourceTimer?

    private static func idleSeconds() -> TimeInterval {
        // kCGAnyInputEventType and kCGEventTapDisabledByUserInput share UINT32_MAX.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .tapDisabledByUserInput)
    }

    func start(onActivity: @escaping () -> Void) {
        guard timer == nil else { return }
        let armed = DispatchTime.now().uptimeNanoseconds
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(350), repeating: .milliseconds(120), leeway: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - armed) / 1e9
            let idle = Self.idleSeconds()
            if !idle.isFinite || idle < 0 || idle < elapsed {
                self.stop()
                onActivity()
            }
        }
        self.timer = timer
        timer.resume()
    }
    func stop() { timer?.cancel(); timer = nil }
    deinit { stop() }
}

/// Zero-ObjC-bridge UTF-8 byte-buffer JSON writer with RFC 8259 string escaping.
struct FastJSONWriter {
    private var buf: [UInt8] = []
    private var needsComma: [Bool] = []

    init(capacity: Int = 256) { buf.reserveCapacity(capacity); needsComma.reserveCapacity(8) }

    @inline(__always) private mutating func commaIfNeeded() {
        if let last = needsComma.last, last { buf.append(0x2C) }
        else if !needsComma.isEmpty { needsComma[needsComma.count - 1] = true }
    }
    @inline(__always) private mutating func writeASCII(_ s: StaticString) {
        s.withUTF8Buffer { buf.append(contentsOf: $0) }
    }
    @inline(__always) private mutating func writeEscapedString(_ s: String) {
        buf.append(0x22)
        let handled: Bool = s.utf8.withContiguousStorageIfAvailable { src in
            var runStart = 0
            let n = src.count
            for i in 0..<n {
                let b = src[i]
                if b >= 0x20 && b != 0x22 && b != 0x5C { continue }
                if i > runStart { buf.append(contentsOf: src[runStart..<i]) }
                appendEscapedByte(b)
                runStart = i &+ 1
            }
            if runStart < n { buf.append(contentsOf: src[runStart..<n]) }
            return true
        } ?? false
        if !handled {
            for b in s.utf8 {
                if b >= 0x20 && b != 0x22 && b != 0x5C { buf.append(b) }
                else { appendEscapedByte(b) }
            }
        }
        buf.append(0x22)
    }
    @inline(__always) private mutating func appendEscapedByte(_ b: UInt8) {
        switch b {
        case 0x22: buf.append(0x5C); buf.append(0x22)
        case 0x5C: buf.append(0x5C); buf.append(0x5C)
        case 0x08: buf.append(0x5C); buf.append(0x62)
        case 0x0C: buf.append(0x5C); buf.append(0x66)
        case 0x0A: buf.append(0x5C); buf.append(0x6E)
        case 0x0D: buf.append(0x5C); buf.append(0x72)
        case 0x09: buf.append(0x5C); buf.append(0x74)
        default:
            let hex: StaticString = "0123456789abcdef"
            writeASCII("\\u00")
            hex.withUTF8Buffer { hb in buf.append(hb[Int(b >> 4)]); buf.append(hb[Int(b & 0xF)]) }
        }
    }
    @inline(__always) mutating func rawQuotedASCIIBytes(_ bytes: UnsafeRawBufferPointer) {
        commaIfNeeded(); buf.append(0x22); buf.append(contentsOf: bytes); buf.append(0x22)
    }
    @inline(__always) private mutating func writeUInt64(_ v: UInt64) {
        var n = v
        var tmp: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        withUnsafeMutableBytes(of: &tmp) { p in
            var k = 0
            repeat { p[k] = 48 &+ UInt8(n % 10); n /= 10; k &+= 1 } while n > 0
            while k > 0 { k &-= 1; buf.append(p[k]) }
        }
    }
    @inline(__always) private mutating func writeInt64(_ v: Int64) {
        if v < 0 { buf.append(0x2D); writeUInt64(0 &- UInt64(bitPattern: v)) }
        else { writeUInt64(UInt64(bitPattern: v)) }
    }

    @inline(__always) mutating func beginObject() { commaIfNeeded(); buf.append(0x7B); needsComma.append(false) }
    @inline(__always) mutating func endObject() { buf.append(0x7D); _ = needsComma.popLast() }
    @inline(__always) mutating func beginArray() { commaIfNeeded(); buf.append(0x5B); needsComma.append(false) }
    @inline(__always) mutating func endArray() { buf.append(0x5D); _ = needsComma.popLast() }
    @inline(__always) mutating func key(_ k: StaticString) {
        commaIfNeeded(); buf.append(0x22); writeASCII(k); buf.append(0x22); buf.append(0x3A)
        if !needsComma.isEmpty { needsComma[needsComma.count - 1] = false }
    }
    @inline(__always) mutating func dynamicKey(_ k: String) {
        commaIfNeeded(); writeEscapedString(k); buf.append(0x3A)
        if !needsComma.isEmpty { needsComma[needsComma.count - 1] = false }
    }
    @inline(__always) mutating func string(_ s: String) { commaIfNeeded(); writeEscapedString(s) }
    @inline(__always) mutating func int(_ v: Int) { commaIfNeeded(); writeInt64(Int64(v)) }
    @inline(__always) mutating func int64(_ v: Int64) { commaIfNeeded(); writeInt64(v) }
    @inline(__always) mutating func uint64(_ v: UInt64) { commaIfNeeded(); writeUInt64(v) }
    @inline(__always) mutating func bool(_ v: Bool) { commaIfNeeded(); writeASCII(v ? "true" : "false") }
    @inline(__always) mutating func null() { commaIfNeeded(); writeASCII("null") }

    @inline(__always) mutating func field(_ k: StaticString, _ v: String) { key(k); string(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: String?) { key(k); if let v = v { string(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int) { key(k); int(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int?) { key(k); if let v = v { int(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int64) { key(k); int64(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int64?) { key(k); if let v = v { int64(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: UInt64) { key(k); uint64(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Bool) { key(k); bool(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Bool?) { key(k); if let v = v { bool(v) } else { null() } }

    mutating func writeSerializedJSON(_ data: Data) {
        commaIfNeeded()
        buf.append(contentsOf: data)
    }

    func finish() -> String { String(decoding: buf, as: UTF8.self) }

    static func object(capacity: Int = 256, _ build: (inout FastJSONWriter) -> Void) -> String {
        var w = FastJSONWriter(capacity: capacity)
        w.beginObject(); build(&w); w.endObject()
        return w.finish()
    }
    static func array(capacity: Int = 512, _ build: (inout FastJSONWriter) -> Void) -> String {
        var w = FastJSONWriter(capacity: capacity)
        w.beginArray(); build(&w); w.endArray()
        return w.finish()
    }
}

enum CLIProtocol {
    static let knownSubcommands: Set<String> = ["run", "watch", "lease", "wake", "on", "off", "toggle", "status", "dim", "help", "--help", "-h", "version", "--version", "-v"]
    static let maxLineBytes = 1024
    static let maxReplyBytes = 65_536
    static let unplugCategoryID = "STAYLID_UNPLUG"
    static let actionTurnOffID = "STAYLID_TURN_OFF"
    static let actionKeepAwakeID = "STAYLID_KEEP_AWAKE"

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/StayLid", isDirectory: true)
    }
    static var defaultSocketPath: String { supportDir.appendingPathComponent("cli.sock").path }

    @discardableResult
    static func setCloexec(_ fd: Int32) -> Bool {
        let fl = fcntl(fd, F_GETFD)
        return fl >= 0 && fcntl(fd, F_SETFD, fl | FD_CLOEXEC) == 0
    }

    @discardableResult
    static func setNonblock(_ fd: Int32) -> Bool {
        let fl = fcntl(fd, F_GETFL)
        return fl >= 0 && fcntl(fd, F_SETFL, fl | O_NONBLOCK) == 0
    }

    static func keventEINTR(_ kq: Int32, _ change: inout Darwin.kevent) -> Int32 {
        var zero = timespec(tv_sec: 0, tv_nsec: 0)
        var rc: Int32
        repeat { rc = kevent(kq, &change, 1, nil, 0, &zero) } while rc < 0 && errno == EINTR
        return rc
    }

    static func randomHex(byteCount: Int, prefix: String = "") -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        arc4random_buf(&bytes, byteCount)
        let hex: StaticString = "0123456789abcdef"
        var out = Array(prefix.utf8)
        out.reserveCapacity(out.count + byteCount * 2)
        hex.withUTF8Buffer { hb in
            for b in bytes { out.append(hb[Int(b >> 4)]); out.append(hb[Int(b & 0x0F)]) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Zero-copy UTF-8 slice parser for wire commands of the form `<k1>=<v1> <k2>=<v2> [-- <label>]`.
    static func parseWireKV(
        _ raw: Substring,
        allowLabel: Bool = false,
        rejectDuplicates: Bool = false,
        each: (Substring, Substring) -> String?
    ) -> (label: Substring, error: String?) {
        let u = raw.utf8
        var start = u.startIndex, end = u.endIndex
        while start < end && (u[start] == 0x20 || u[start] == 0x09) { start = u.index(after: start) }
        while end > start {
            let prev = u.index(before: end)
            if u[prev] == 0x20 || u[prev] == 0x09 { end = prev } else { break }
        }
        if start < end && (u[start] >= 0x80 || u[u.index(before: end)] >= 0x80) {
            let edgeTrimmed = raw[start..<end].trimmingCharacters(in: .whitespaces)
            if edgeTrimmed.utf8.count < u.distance(from: start, to: end) {
                return parseWireKV(edgeTrimmed[...], allowLabel: allowLabel, rejectDuplicates: rejectDuplicates, each: each)
            }
        }
        var metaEnd = end
        var labelStart = end
        if allowLabel {
            var idx = start
            while idx < end {
                if u[idx] == 0x20 {
                    let i1 = u.index(after: idx)
                    if i1 < end && u[i1] == 0x2D {
                        let i2 = u.index(after: i1)
                        if i2 < end && u[i2] == 0x2D {
                            let i3 = u.index(after: i2)
                            if i3 < end && u[i3] == 0x20 {
                                metaEnd = idx; labelStart = u.index(after: i3); break
                            }
                        }
                    }
                }
                idx = u.index(after: idx)
            }
        }
        let labelPart = raw[labelStart..<end]
        var seen: [Substring] = []
        if rejectDuplicates { seen.reserveCapacity(6) }
        var i = start
        while i < metaEnd {
            while i < metaEnd && u[i] == 0x20 { i = u.index(after: i) }
            guard i < metaEnd else { break }
            let tokStart = i
            var eqIdx: String.Index? = nil
            while i < metaEnd && u[i] != 0x20 {
                if u[i] == 0x3D && eqIdx == nil { eqIdx = i }
                i = u.index(after: i)
            }
            guard let eq = eqIdx, eq > tokStart else { return (labelPart, "ERR usage") }
            let vStart = u.index(after: eq)
            guard vStart < i else { return (labelPart, "ERR usage") }
            let k = raw[tokStart..<eq], v = raw[vStart..<i]
            if rejectDuplicates {
                if seen.contains(k) { return (labelPart, "ERR usage") }
                seen.append(k)
            }
            if let err = each(k, v) { return (labelPart, err) }
        }
        return (labelPart, nil)
    }

    static func shouldRunAsCLI(arguments: [String] = CommandLine.arguments) -> Bool {
        guard !arguments.isEmpty else { return false }
        let exeName = URL(fileURLWithPath: arguments[0]).lastPathComponent
        if arguments.count >= 2 && (arguments[1] == CrashWatchdog.flag || arguments[1] == CLIClient.execHelperFlag) { return false }
        if arguments.count >= 2 && arguments[1].hasPrefix("-psn_") { return false }
        if arguments.count >= 2 && arguments[1] == "--lease-parent" { return true }
        if exeName == "staylid" { return true }
        return arguments.count >= 2 && knownSubcommands.contains(arguments[1].lowercased())
    }

    static func configureSocket(_ fd: Int32) -> Bool {
        var noSigPipe: Int32 = 1
        return setCloexec(fd) && setNonblock(fd)
            && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func makeSockAddr(path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count + 1)
        return (addr, len)
    }

    static func readLine(fd: Int32, maxBytes: Int = maxLineBytes, timeoutMs: Int32 = 2000) -> String? {
        guard maxBytes > 0, timeoutMs > 0 else { return nil }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        var bytes: [UInt8] = []
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var usePeek = true
        var chunk = [UInt8](repeating: 0, count: 256)

        while bytes.count <= maxBytes {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            let remaining = Int32((deadline - now + 999_999) / 1_000_000)
            let ready = Darwin.poll(&pfd, 1, remaining)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }

            if usePeek {
                let room = maxBytes - bytes.count
                let want = min(chunk.count - 1, room) + 1
                let n = chunk.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress!, want, MSG_PEEK) }
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    if errno == ENOTSOCK { usePeek = false; continue }
                    return nil
                }
                guard n > 0 else { return nil }
                var nl = -1
                for i in 0..<n { if chunk[i] == 10 { nl = i; break } }
                let toConsume = nl >= 0 ? nl + 1 : n
                var consumed = 0
                while consumed < toConsume {
                    let r = chunk.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress!.advanced(by: consumed), toConsume - consumed, 0) }
                    if r < 0 && errno == EINTR {
                        guard DispatchTime.now().uptimeNanoseconds < deadline else { return nil }
                        continue
                    }
                    guard r > 0 else { return nil }
                    consumed += r
                }
                if nl < 0 && n > room { return nil }
                if nl >= 0 {
                    bytes.append(contentsOf: chunk[0..<nl])
                    if bytes.last == 13 { bytes.removeLast() }
                    guard !bytes.isEmpty, !bytes.contains(13) else { return nil }
                    return String(bytes: bytes, encoding: .utf8)
                }
                bytes.append(contentsOf: chunk[0..<n])
            } else {
                var byte: UInt8 = 0
                let count = Darwin.read(fd, &byte, 1)
                if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                guard count == 1 else { return nil }
                if byte == 10 {
                    if bytes.last == 13 { bytes.removeLast() }
                    guard !bytes.isEmpty, !bytes.contains(13) else { return nil }
                    return String(bytes: bytes, encoding: .utf8)
                }
                guard bytes.count < maxBytes else { return nil }
                bytes.append(byte)
            }
        }
        return nil
    }

    @discardableResult
    static func writeLine(fd: Int32, _ text: String, timeoutMs: Int32 = 1000) -> Bool {
        let data = Array((text + "\n").utf8)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, timeoutMs)) * 1_000_000
        var sent = 0
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while sent < data.count {
            let n = data.withUnsafeBytes { ptr in Darwin.write(fd, ptr.baseAddress!.advanced(by: sent), data.count - sent) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { return false }
                    let rem = Int32((deadline - now + 999_999) / 1_000_000)
                    let pr = Darwin.poll(&pfd, 1, rem)
                    if pr < 0 && errno == EINTR { continue }
                    guard pr > 0 else { return false }
                    continue
                }
                return false
            }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    static func peerUIDMatches(fd: Int32, expectedUID: uid_t = getuid()) -> Bool {
        var euid: uid_t = 0, egid: gid_t = 0
        return getpeereid(fd, &euid, &egid) == 0 && euid == expectedUID
    }

    static func peerMatchesCurrentUID(fd: Int32) -> Bool {
        peerUIDMatches(fd: fd, expectedUID: getuid())
    }
}

enum MonotonicClock {
    /// Nanoseconds since boot using CLOCK_MONOTONIC, which continues advancing across system sleep on macOS.
    static func continuousNowNs() -> UInt64 {
        var ts = timespec()
        if clock_gettime(CLOCK_MONOTONIC, &ts) == 0 {
            return UInt64(max(0, ts.tv_sec)) &* 1_000_000_000 &+ UInt64(max(0, ts.tv_nsec))
        }
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks = mach_continuous_time()
        let numer = UInt64(info.numer), denom = UInt64(max(1, info.denom))
        let (q, r) = ticks.quotientAndRemainder(dividingBy: denom)
        return q &* numer &+ (r &* numer) / denom
    }

    static func continuousNowSeconds() -> TimeInterval {
        Double(continuousNowNs()) / 1_000_000_000.0
    }
}

struct ProcessIdentity: Hashable {
    let uid: uid_t, pid: pid_t, birthSec: UInt64, birthUsec: UInt64

    static func live(_ pid: pid_t) -> ProcessIdentity? { ProcessBSDInfo.live(pid)?.identity }

    static func parseWireBirth(_ raw: String) -> (UInt64, UInt64)? {
        let parts = raw.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 2, let sec = UInt64(parts[0]), let usec = UInt64(parts[1]), usec < 1_000_000 else { return nil }
        return (sec, usec)
    }

    var wireBirth: String { "\(birthSec).\(birthUsec)" }
}

struct ProcessBSDInfo: Equatable {
    let identity: ProcessIdentity, ppid: pid_t, pgid: pid_t

    static func live(_ pid: pid_t) -> ProcessBSDInfo? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        let id = ProcessIdentity(uid: info.pbi_uid, pid: pid, birthSec: info.pbi_start_tvsec, birthUsec: info.pbi_start_tvusec)
        return ProcessBSDInfo(identity: id, ppid: Int32(clamping: info.pbi_ppid), pgid: Int32(clamping: info.pbi_pgid))
    }
}

/// Best-effort kqueue (`EVFILT_PROC` `NOTE_EXIT | NOTE_FORK`) + Darwin `libproc` watcher
/// supporting descendant tree continuity (`--tree <pid>`) and original process-group continuity (`--pgid <pgid>`).
final class ProcessScopeWatcher {
    enum Mode: Equatable { case tree(pid_t), pgid(pid_t) }
    enum WaitOutcome: Equatable { case completed, interrupted(Int32), error }
    enum ProcListResult { case pids([pid_t]), error(Int32) }

    struct Hooks {
        var probeProcess: (pid_t) -> ProcessBSDInfo?
        var listChildPIDs: (pid_t) -> ProcListResult
        var listPgrpPIDs: (pid_t) -> ProcListResult
        var selfUID: () -> uid_t
        var registerProcKnote: ((Int32, pid_t, UInt64) -> Int32)?
        var deleteProcKnote: ((Int32, pid_t) -> Int32)? = nil
        var waitEvents: ((Int32, inout [Darwin.kevent], timespec) -> (count: Int32, err: Int32))? = nil
        var onProcessAttached: ((pid_t) -> Void)? = nil

        static let live = Hooks(
            probeProcess: { ProcessBSDInfo.live($0) },
            listChildPIDs: { ProcessScopeWatcher.listPIDs(target: $0, using: proc_listchildpids) },
            listPgrpPIDs: { ProcessScopeWatcher.listPIDs(target: $0, using: proc_listpgrppids) },
            selfUID: { getuid() }, registerProcKnote: nil, deleteProcKnote: nil, waitEvents: nil, onProcessAttached: nil
        )
    }

    private struct TrackedProcess { let identity: ProcessIdentity; let regGen: UInt64 }

    static let defaultMaxTrackedPIDs = 256, defaultPollIntervalMs = 150
    let mode: Mode, maxTrackedPIDs: Int, pollIntervalMs: Int
    private let hooks: Hooks, interruptFD: Int32?
    private var kqFD: Int32 = -1, nextRegGen: UInt64 = 0, tracked: [pid_t: TrackedProcess] = [:]
    private var originalLeaderIdentity: ProcessIdentity? = nil
    private var originalLeaderAbsentAtAttach = false, groupContinuityLost = false
    private(set) var failed = false, coverageIncomplete = false, coverageIncompleteReason: String? = nil
    var onCoverageIncomplete: ((String) -> Void)?
    var trackedPIDs: Set<pid_t> { Set(tracked.keys) }
    var trackedCount: Int { tracked.count }
    var isOpen: Bool { kqFD >= 0 }

    /// Non-truncating wrapper around Darwin `proc_listchildpids` / `proc_listpgrppids` reusing a caller-owned scratch buffer.
    static func listPIDs(
        target: pid_t,
        scratch: inout [pid_t],
        initialCapacity: Int = 64,
        maxCapacity: Int = 16_384,
        using fn: (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32
    ) -> ProcListResult {
        guard target > 0, maxCapacity > 0, maxCapacity <= Int(Int32.max) / MemoryLayout<pid_t>.stride else { return .error(EINVAL) }
        var cap = max(1, min(initialCapacity, maxCapacity)), interruptions = 0
        while true {
            if scratch.count < cap { scratch = [pid_t](repeating: 0, count: cap) }
            let byteSize = Int32(cap * MemoryLayout<pid_t>.stride)
            let (count, callError) = scratch.withUnsafeMutableBytes { raw -> (Int32, Int32) in
                errno = 0
                let r = fn(target, raw.baseAddress, byteSize)
                return (r, r <= 0 ? errno : 0)
            }
            if callError == EINTR {
                interruptions += 1; if interruptions >= 8 { return .error(EINTR) }; continue
            }
            if callError != 0 && callError != ENOMEM { return .error(callError) }
            if callError == 0 {
                guard count >= 0 else { return .error(EIO) }
                if Int(count) < cap { return .pids(Array(scratch[0..<Int(count)])) }
            }
            guard cap < maxCapacity else { return .error(callError == ENOMEM ? ENOMEM : EOVERFLOW) }
            cap = min(maxCapacity, cap * 2)
        }
    }

    /// Non-truncating wrapper around Darwin `proc_listchildpids` / `proc_listpgrppids` (thread-safe shared scratch reuse).
    private static let scratchLock = NSLock()
    private static var sharedScratch = [pid_t](repeating: 0, count: 256)
    static func listPIDs(
        target: pid_t,
        initialCapacity: Int = 64,
        maxCapacity: Int = 16_384,
        using fn: (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32
    ) -> ProcListResult {
        scratchLock.lock(); defer { scratchLock.unlock() }
        return listPIDs(target: target, scratch: &sharedScratch, initialCapacity: initialCapacity, maxCapacity: maxCapacity, using: fn)
    }

    init?(
        mode: Mode,
        maxTrackedPIDs: Int = ProcessScopeWatcher.defaultMaxTrackedPIDs,
        pollIntervalMs: Int = ProcessScopeWatcher.defaultPollIntervalMs,
        interruptFD: Int32? = nil,
        hooks: Hooks = .live,
        onCoverageIncomplete: ((String) -> Void)? = nil
    ) {
        guard maxTrackedPIDs >= 1 else { return nil }
        self.mode = mode; self.maxTrackedPIDs = maxTrackedPIDs
        self.pollIntervalMs = max(10, min(1000, pollIntervalMs))
        self.interruptFD = interruptFD; self.hooks = hooks; self.onCoverageIncomplete = onCoverageIncomplete

        let fd = kqueue()
        guard fd >= 0, CLIProtocol.setCloexec(fd) else { if fd >= 0 { Darwin.close(fd) }; return nil }
        if let ifd = interruptFD, ifd >= 0 {
            var ev = kevent(ident: UInt(ifd), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
            guard CLIProtocol.keventEINTR(fd, &ev) == 0 else { Darwin.close(fd); return nil }
        }
        self.kqFD = fd

        switch mode {
        case .tree(let rootPID):
            guard attachCandidate(pid: rootPID, enforceCap: false, isExistingValid: { _ in false }, preCheck: { _ in true }, postCheck: { _ in true }) else {
                close(); return nil
            }
            scanTree(seeds: [rootPID])
            scanTree(seeds: Array(tracked.keys))
            guard !failed else { close(); return nil }
        case .pgid(let targetPGID):
            guard targetPGID > 1, scanPGID(targetPGID, isInitialAttach: true), !tracked.isEmpty else { close(); return nil }
            originalLeaderIdentity = tracked[targetPGID]?.identity
            originalLeaderAbsentAtAttach = (originalLeaderIdentity == nil)
            updatePGID(targetPGID)
            guard !failed, !tracked.isEmpty else { close(); return nil }
        }
    }

    private func nextGeneration() -> UInt64 {
        nextRegGen &+= 1; if nextRegGen == 0 { nextRegGen = 1 }; return nextRegGen
    }

    private func markCoverageIncomplete(_ reason: String) {
        guard !coverageIncomplete else { return }
        coverageIncomplete = true; coverageIncompleteReason = reason
        onCoverageIncomplete?(reason)
    }

    private func registerKnote(pid: pid_t, gen: UInt64) -> Int32 {
        guard !failed else { return EIO }
        guard kqFD >= 0 else { return EBADF }
        if let override = hooks.registerProcKnote { return override(kqFD, pid, gen) }
        var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_CLEAR),
                            fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_FORK), data: 0,
                            udata: UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: gen)))
        return CLIProtocol.keventEINTR(kqFD, &change) == 0 ? 0 : errno
    }

    private func deleteKnote(pid: pid_t) {
        guard kqFD >= 0 else { return }
        let err: Int32
        if let override = hooks.deleteProcKnote {
            err = override(kqFD, pid)
        } else {
            var del = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
            err = CLIProtocol.keventEINTR(kqFD, &del) < 0 ? errno : 0
        }
        if err != 0 && err != ENOENT {
            failed = true; markCoverageIncomplete("kqueue detach failed for pid \(pid) (errno=\(err))")
        }
    }

    @discardableResult
    private func attachCandidate(
        pid: pid_t,
        enforceCap: Bool = true,
        isExistingValid: (ProcessBSDInfo) -> Bool,
        preCheck: (ProcessBSDInfo) -> Bool,
        postCheck: (ProcessBSDInfo) -> Bool
    ) -> Bool {
        let selfUID = hooks.selfUID()
        guard pid > 1, pid != getpid() else { return false }
        if let existing = tracked[pid] {
            if let live = hooks.probeProcess(pid), live.identity == existing.identity, live.identity.uid == selfUID, isExistingValid(live) {
                return false
            }
            deleteKnote(pid: pid); tracked.removeValue(forKey: pid)
        }
        guard let before = hooks.probeProcess(pid), before.identity.uid == selfUID, preCheck(before) else { return false }
        if enforceCap && tracked.count >= maxTrackedPIDs {
            markCoverageIncomplete("tracked process limit (\(maxTrackedPIDs)) reached"); return false
        }
        let gen = nextGeneration()
        let regErr = registerKnote(pid: pid, gen: gen)
        if regErr != 0 {
            if regErr != ESRCH || hooks.probeProcess(pid)?.identity == before.identity {
                markCoverageIncomplete("kqueue attach failed for pid \(pid) (errno=\(regErr))")
            }
            return false
        }
        guard let after = hooks.probeProcess(pid), after.identity == before.identity, after.identity.uid == selfUID, postCheck(after) else {
            deleteKnote(pid: pid); return false
        }
        tracked[pid] = TrackedProcess(identity: after.identity, regGen: gen)
        hooks.onProcessAttached?(pid)
        return true
    }

    @discardableResult
    private func attachTreeCandidate(pid: pid_t, expectedParent: TrackedProcess) -> Bool {
        guard pid != expectedParent.identity.pid else { return false }
        let parentMatches: (ProcessBSDInfo) -> Bool = { info in
            info.ppid == expectedParent.identity.pid
                && self.hooks.probeProcess(expectedParent.identity.pid)?.identity == expectedParent.identity
        }
        return attachCandidate(pid: pid, isExistingValid: { _ in true }, preCheck: parentMatches, postCheck: parentMatches)
    }

    private func scanTree(seeds: [pid_t]) {
        let selfUID = hooks.selfUID()
        var queue = seeds, visited = Set<pid_t>(), head = 0
        while head < queue.count && !failed {
            let parentPID = queue[head]; head += 1
            guard visited.insert(parentPID).inserted, let parentEntry = tracked[parentPID] else { continue }
            guard let liveParent = hooks.probeProcess(parentPID),
                  liveParent.identity == parentEntry.identity, liveParent.identity.uid == selfUID else {
                deleteKnote(pid: parentPID); tracked.removeValue(forKey: parentPID); continue
            }
            switch hooks.listChildPIDs(parentPID) {
            case .error(let err):
                markCoverageIncomplete("proc_listchildpids failed (errno=\(err))")
            case .pids(let children):
                for childPID in children {
                    if failed { break }
                    if attachTreeCandidate(pid: childPID, expectedParent: parentEntry) || (tracked[childPID] != nil && !visited.contains(childPID)) {
                        queue.append(childPID)
                    }
                }
            }
        }
    }

    @discardableResult
    private func attachPGIDCandidate(pid: pid_t, targetPGID: pid_t, isInitialAttach: Bool) -> Bool {
        attachCandidate(
            pid: pid,
            isExistingValid: { $0.pgid == targetPGID },
            preCheck: { before in
                guard before.pgid == targetPGID else { return false }
                if !isInitialAttach && pid == targetPGID {
                    if originalLeaderAbsentAtAttach { return false }
                    if let orig = originalLeaderIdentity, before.identity != orig { return false }
                }
                return true
            },
            postCheck: { $0.pgid == targetPGID }
        )
    }

    private func isLiveGroupMember(_ entry: TrackedProcess, pgid: pid_t) -> Bool {
        guard let live = hooks.probeProcess(entry.identity.pid) else { return false }
        return live.identity == entry.identity && live.pgid == pgid
    }

    @discardableResult
    private func scanPGID(_ targetPGID: pid_t, isInitialAttach: Bool) -> Bool {
        guard !groupContinuityLost, !failed else { return false }
        let members: [pid_t]
        switch hooks.listPgrpPIDs(targetPGID) {
        case .error(let error):
            markCoverageIncomplete("proc_listpgrppids failed (errno=\(error))"); return false
        case .pids(let pids): members = pids
        }
        if isInitialAttach {
            let ordered = members.contains(targetPGID) ? [targetPGID] + members.filter { $0 != targetPGID } : members
            return ordered.contains { attachPGIDCandidate(pid: $0, targetPGID: targetPGID, isInitialAttach: true) }
        }
        let listed = Set(members)
        let anchors = tracked.values.filter { listed.contains($0.identity.pid) }
        for pid in members where tracked[pid] == nil {
            if failed { break }
            guard let anchor = anchors.first(where: { isLiveGroupMember($0, pgid: targetPGID) }) else { break }
            guard attachPGIDCandidate(pid: pid, targetPGID: targetPGID, isInitialAttach: false) else { continue }
            if !isLiveGroupMember(anchor, pgid: targetPGID) {
                deleteKnote(pid: pid); tracked.removeValue(forKey: pid)
                markCoverageIncomplete("process group membership changed during discovery")
            }
        }
        return true
    }

    private func reconcileTracked(requirePGID: pid_t? = nil) {
        let selfUID = hooks.selfUID()
        for (pid, entry) in Array(tracked) {
            guard let live = hooks.probeProcess(pid),
                  live.identity == entry.identity, live.identity.uid == selfUID,
                  requirePGID.map({ live.pgid == $0 }) ?? true else {
                deleteKnote(pid: pid); tracked.removeValue(forKey: pid)
                continue
            }
        }
    }

    private func updatePGID(_ targetPGID: pid_t) {
        guard !groupContinuityLost, !failed else { return }
        reconcileTracked(requirePGID: targetPGID)
        guard !tracked.isEmpty else { groupContinuityLost = true; return }
        _ = scanPGID(targetPGID, isInitialAttach: false)
        reconcileTracked(requirePGID: targetPGID)
        if tracked.isEmpty { groupContinuityLost = true }
    }

    func pollOnce() {
        switch mode {
        case .tree:
            reconcileTracked()
            if !tracked.isEmpty { scanTree(seeds: Array(tracked.keys)) }
        case .pgid(let targetPGID):
            updatePGID(targetPGID)
        }
    }

    func wait(while leaseIsLive: () -> Bool = { true }) -> WaitOutcome {
        guard kqFD >= 0, !failed, leaseIsLive() else { return .error }
        if tracked.isEmpty { return .completed }
        var events = [Darwin.kevent](repeating: Darwin.kevent(), count: 32)
        while !failed && !tracked.isEmpty && leaseIsLive() {
            var timeout = timespec(tv_sec: pollIntervalMs / 1000, tv_nsec: (pollIntervalMs % 1000) * 1_000_000)
            let (n, waitErr): (Int32, Int32)
            if let override = hooks.waitEvents {
                let res = override(kqFD, &events, timeout); n = res.count; waitErr = res.err
            } else {
                errno = 0; let rc = kevent(kqFD, nil, 0, &events, Int32(events.count), &timeout)
                n = rc; waitErr = rc < 0 ? errno : 0
            }
            if n < 0 {
                if waitErr == EINTR { continue }
                failed = true; markCoverageIncomplete("kqueue wait failed (errno=\(waitErr))"); return .error
            }
            if n > 0, let ifd = interruptFD, ifd >= 0 {
                for i in 0..<Int(n) where events[i].filter == Int16(EVFILT_READ) && events[i].ident == UInt(ifd) {
                    var sig: Int32 = 0
                    let r = withUnsafeMutableBytes(of: &sig) { Darwin.read(ifd, $0.baseAddress!, $0.count) }
                    return .interrupted(r == MemoryLayout<Int32>.size ? sig : 0)
                }
            }
            var forkedPIDs: [pid_t] = [], sawFork = false, sawExit = false
            for i in 0..<Int(max(0, n)) {
                let ev = events[i]
                guard ev.filter == Int16(EVFILT_PROC) else { continue }
                let pid = pid_t(ev.ident), evGen = UInt64(UInt(bitPattern: ev.udata))
                guard let entry = tracked[pid], entry.regGen == evGen else { continue }
                if ev.flags & UInt16(EV_ERROR) != 0 {
                    failed = true; markCoverageIncomplete("kqueue event failed for pid \(pid) (errno=\(ev.data))"); return .error
                }
                if ev.fflags & UInt32(NOTE_FORK) != 0 {
                    sawFork = true; if ev.fflags & UInt32(NOTE_EXIT) == 0 { forkedPIDs.append(pid) }
                }
                if ev.fflags & UInt32(NOTE_EXIT) != 0 { sawExit = true; tracked.removeValue(forKey: pid) }
            }
            switch mode {
            case .tree:
                if !forkedPIDs.isEmpty { scanTree(seeds: forkedPIDs) }
                if n == 0 || sawFork || sawExit {
                    reconcileTracked()
                    if !tracked.isEmpty { scanTree(seeds: Array(tracked.keys)) }
                }
            case .pgid(let targetPGID): updatePGID(targetPGID)
            }
        }
        return (failed || !leaseIsLive()) ? .error : .completed
    }

    func close() { guard kqFD >= 0 else { return }; Darwin.close(kqFD); kqFD = -1 }
    deinit { close() }
}

typealias ProcessTreeWatcher = ProcessScopeWatcher
typealias ProcessGroupWatcher = ProcessScopeWatcher

struct LeaseRef: Hashable { let key: String; let incarnation: String }

/// Shared single-kqueue PID watcher bound strictly to immutable ProcessIdentity + single active generation per (pid, EVFILT_PROC) slot.
/// Must only be called on the owning serial DispatchQueue.
final class SharedPIDWatcher {
    private struct WatchedSlot {
        let identity: ProcessIdentity; let regGen: UInt64; var leaseRefs: Set<LeaseRef>; var knoteInstalled: Bool
    }

    private let queue: DispatchQueue
    private var kqFD: Int32 = -1, kqSource: DispatchSourceRead?, nextRegGen: UInt64 = 0, slotsByPID: [pid_t: WatchedSlot] = [:]
    private(set) var evDeleteCount = 0
    var onProcessExited: ((ProcessIdentity, Set<LeaseRef>) -> Void)?
    var keventDeleteOverrideForTesting: ((Int32, pid_t) -> (Int32, Int32))? = nil
    var activeWatchedPIDCount: Int { slotsByPID.count }

    init(queue: DispatchQueue) { self.queue = queue }

    private func ensureKqueue() -> Bool {
        if kqFD >= 0 { return true }
        let fd = kqueue()
        guard fd >= 0, CLIProtocol.setCloexec(fd) else { if fd >= 0 { close(fd) }; return false }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.drainEvents() }
        src.setCancelHandler { close(fd) }
        kqFD = fd; kqSource = src; src.resume()
        return true
    }

    @discardableResult
    private func deleteKnote(pid: pid_t) -> Bool {
        guard kqFD >= 0 else { return false }
        let (result, err): (Int32, Int32)
        if let hook = keventDeleteOverrideForTesting {
            (result, err) = hook(kqFD, pid)
        } else {
            var del = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
            result = CLIProtocol.keventEINTR(kqFD, &del); err = errno
        }
        guard result == 0 || err == ENOENT else { return false }
        evDeleteCount += 1; return true
    }

    func attach(pid: pid_t, expectedBirth: (UInt64, UInt64)?, leaseRef: LeaseRef) -> (identity: ProcessIdentity, retiredStaleRefs: Set<LeaseRef>)? {
        guard ensureKqueue(), let before = ProcessIdentity.live(pid), before.uid == getuid() else { return nil }
        if let exp = expectedBirth, (before.birthSec != exp.0 || before.birthUsec != exp.1) { return nil }
        var retiredRefs: Set<LeaseRef> = []
        if var existing = slotsByPID[pid] {
            if existing.identity == before && existing.knoteInstalled && !existing.leaseRefs.isEmpty {
                guard ProcessIdentity.live(pid) == before else { return nil }
                existing.leaseRefs.insert(leaseRef); slotsByPID[pid] = existing
                return (before, [])
            }
            if existing.knoteInstalled && !deleteKnote(pid: pid) { return nil }
            retiredRefs = existing.leaseRefs; slotsByPID.removeValue(forKey: pid)
        }
        nextRegGen &+= 1; if nextRegGen == 0 { nextRegGen = 1 }
        let gen = nextRegGen
        var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                            fflags: UInt32(NOTE_EXIT), data: 0,
                            udata: UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: gen)))
        func notifyRetired() {
            if !retiredRefs.isEmpty { onProcessExited?(ProcessIdentity(uid: before.uid, pid: pid, birthSec: 0, birthUsec: 0), retiredRefs) }
        }
        guard CLIProtocol.keventEINTR(kqFD, &change) == 0 else { notifyRetired(); return nil }
        guard let after = ProcessIdentity.live(pid), after == before else {
            if !deleteKnote(pid: pid) { slotsByPID[pid] = WatchedSlot(identity: before, regGen: gen, leaseRefs: [], knoteInstalled: true) }
            notifyRetired(); return nil
        }
        slotsByPID[pid] = WatchedSlot(identity: before, regGen: gen, leaseRefs: [leaseRef], knoteInstalled: true)
        return (before, retiredRefs)
    }

    func detach(identity: ProcessIdentity, leaseRef: LeaseRef) {
        guard var slot = slotsByPID[identity.pid], slot.identity == identity else { return }
        slot.leaseRefs.remove(leaseRef)
        if slot.leaseRefs.isEmpty && (!slot.knoteInstalled || deleteKnote(pid: identity.pid)) {
            slotsByPID.removeValue(forKey: identity.pid)
        } else {
            slotsByPID[identity.pid] = slot
        }
    }

    func currentGeneration(for pid: pid_t) -> UInt64? { slotsByPID[pid]?.regGen }

    func handleExitEvent(pid: pid_t, regGen: UInt64) {
        guard let slot = slotsByPID[pid], slot.regGen == regGen else { return }
        slotsByPID.removeValue(forKey: pid)
        if !slot.leaseRefs.isEmpty { onProcessExited?(slot.identity, slot.leaseRefs) }
    }

    private func drainEvents() {
        guard kqFD >= 0 else { return }
        var events = Array(repeating: Darwin.kevent(), count: 16), zero = timespec(tv_sec: 0, tv_nsec: 0)
        while true {
            let n = kevent(kqFD, nil, 0, &events, Int32(events.count), &zero)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            for i in 0..<Int(n) {
                let ev = events[i]
                guard ev.filter == Int16(EVFILT_PROC), (ev.flags & UInt16(EV_ERROR)) == 0, (ev.fflags & UInt32(NOTE_EXIT)) != 0 else { continue }
                handleExitEvent(pid: pid_t(ev.ident), regGen: UInt64(UInt(bitPattern: ev.udata)))
            }
        }
    }

    func removeAll() {
        for (pid, var slot) in slotsByPID {
            if !slot.knoteInstalled || deleteKnote(pid: pid) { slotsByPID.removeValue(forKey: pid) }
            else { slot.leaseRefs.removeAll(); slotsByPID[pid] = slot }
        }
    }

    func closeAll() {
        for (pid, slot) in slotsByPID where slot.knoteInstalled { _ = deleteKnote(pid: pid) }
        slotsByPID.removeAll()
        let src = kqSource; kqSource = nil; kqFD = -1; src?.cancel()
    }
    deinit { closeAll() }
}

final class CLIServer {
    enum DisableCommitPhase: Equatable {
        case idle, idleOffReserved(gen: UInt64), disablingInFlight(gen: UInt64), sleepCommitted(gen: UInt64)
    }
    enum LeaseReleaseDisposition: Equatable { case none, explicitClean, legacyCompatEOF }
    enum AutoDisableCommitDecision: Equatable {
        case commit(generation: UInt64)
        case skipDueToAdmission(activeCount: Int, labels: [String], leaseGeneration: UInt64, ownershipGeneration: UInt64, acScopedCount: Int)
    }

    struct LeaseSnapshot: Equatable {
        let kind: String, key: String?, incarnation: String?, label: String, pid: pid_t?
        let slidingRemainingSec: Int?, hardRemainingSec: Int?, lingerSec: Int, acquiredAtWall: Int
        let coverageIncomplete: Bool, acScoped: Bool

        init(kind: String, key: String?, incarnation: String?, label: String, pid: pid_t?,
             slidingRemainingSec: Int?, hardRemainingSec: Int?, lingerSec: Int, acquiredAtWall: Int,
             coverageIncomplete: Bool = false, acScoped: Bool = false) {
            self.kind = kind; self.key = key; self.incarnation = incarnation; self.label = label; self.pid = pid
            self.slidingRemainingSec = slidingRemainingSec; self.hardRemainingSec = hardRemainingSec
            self.lingerSec = lingerSec; self.acquiredAtWall = acquiredAtWall
            self.coverageIncomplete = coverageIncomplete; self.acScoped = acScoped
        }

        func writeJSON(to w: inout FastJSONWriter) {
            // Sorted keys matching JSONSerialization(.sortedKeys)
            w.beginObject()
            if acScoped { w.field("ac_scoped", true) }
            w.field("acquired_at", acquiredAtWall)
            if coverageIncomplete { w.field("coverage_incomplete", true) }
            if let hd = hardRemainingSec { w.field("hard_remaining_sec", hd) }
            if let inc = incarnation { w.field("incarnation", inc) }
            if let k = key { w.field("key", k) }
            w.field("kind", kind)
            w.field("label", label)
            w.field("linger_sec", lingerSec)
            if let pid = pid { w.field("pid", Int(pid)) }
            if let sl = slidingRemainingSec { w.field("sliding_remaining_sec", sl) }
            w.endObject()
        }
    }

    private struct SocketLeaseRecord {
        let fd: Int32, label: String, isLegacyHold: Bool, requestedLingerSeconds: TimeInterval?, acquiredAtWall: TimeInterval
        var pendingReply: Bool, readBuf: [UInt8], handshakeTimer: DispatchWorkItem?, coverageIncomplete = false, acScoped = false
    }

    private struct KeyedLeaseRecord {
        let key: String, incarnation: String, label: String, slidingTTL: TimeInterval, hardTTL: TimeInterval
        var slidingExpiresAt: TimeInterval; let hardExpiresAt: TimeInterval, requestedLingerSeconds: TimeInterval?, acquiredAtWall: TimeInterval
        let processIdentity: ProcessIdentity?
        var pendingReplyFD: Int32?, pendingReplyJSON: Bool, handshakeTimer: DispatchWorkItem?, acScoped = false
    }

    static let minKeyedTTLSeconds: TimeInterval = 30, defaultKeyedTTLSeconds: TimeInterval = 600
    static let maxKeyedSlidingTTLSeconds: TimeInterval = 3600, maxKeyedHardTTLSeconds: TimeInterval = 14400
    static let handshakeTimeoutSeconds: TimeInterval = 8.0

    private let socketPath: String
    private let queue = DispatchQueue(label: "staylid.cli.server")
    private let readers = DispatchQueue(label: "staylid.cli.readers", attributes: .concurrent)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var listenFD: Int32 = -1, directoryFD: Int32 = -1, lockFD: Int32 = -1, boundSocket: stat?
    private var acceptSource: DispatchSourceRead?
    private var handshakes: [Int32: UUID] = [:], commands: [Int32: UUID] = [:]
    private var socketLeaseSources: [Int32: DispatchSourceRead] = [:], socketLeases: [Int32: SocketLeaseRecord] = [:], socketLeaseOrder: [Int32] = []
    private var keyedLeases: [String: KeyedLeaseRecord] = [:], keyedLeaseOrder: [String] = []
    private var expiryTimer: DispatchSourceTimer?
    private lazy var pidWatcher: SharedPIDWatcher = {
        let w = SharedPIDWatcher(queue: queue)
        w.onProcessExited = { [weak self] id, refs in self?.handleWatchedProcessExitedLocked(identity: id, refs: refs) }
        return w
    }()

    private var leaseGeneration: UInt64 = 0, ownershipGeneration: UInt64 = 0
    private var disableCommitPhase: DisableCommitPhase = .idle
    private var appHasNonCLIOwner = false, appHasNonWakeNonCLIOwner = false, appWakeHoldActive = false, appLingerAcScoped = false
    private var appIsExpiringUserTimerOnly = false, appIsLingering = false, appIsAwake = false, appIsPaused = false, appIsBusy = false
    private var cleanGraceUntil: TimeInterval = 0, pendingCleanLingerUntil: TimeInterval = 0, pendingCleanLingerAcScoped = false
    private var _defaultLingerSeconds: TimeInterval = StayLidState.defaultCliLingerSeconds

    var nowMonoSec: () -> TimeInterval, nowWallSec: () -> TimeInterval
    private let peerUIDChecker: (Int32) -> Bool
    private var socketName: String { (socketPath as NSString).lastPathComponent }
    var onCommand: ((String, @escaping (String) -> Void) -> Void)?
    var onLeasesChanged: (([String], UInt64, Int, LeaseReleaseDisposition, TimeInterval?) -> Void)?

    var defaultLingerSeconds: TimeInterval {
        get { onQueue { _defaultLingerSeconds } }
        set { onQueue { _defaultLingerSeconds = max(0, min(StayLidState.maxCliLingerSeconds, newValue)) } }
    }

    init(socketPath: String = CLIProtocol.defaultSocketPath,
         nowMonoSec: @escaping () -> TimeInterval = { MonotonicClock.continuousNowSeconds() },
         nowWallSec: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         peerUIDChecker: @escaping (Int32) -> Bool = { CLIProtocol.peerMatchesCurrentUID(fd: $0) }) {
        self.socketPath = socketPath; self.nowMonoSec = nowMonoSec; self.nowWallSec = nowWallSec; self.peerUIDChecker = peerUIDChecker
        queue.setSpecific(key: queueKey, value: 1)
    }

    private func onQueue<T>(_ work: () -> T) -> T {
        DispatchQueue.getSpecific(key: queueKey) != nil ? work() : queue.sync(execute: work)
    }

    private func replyAndClose(_ fd: Int32, _ msg: String) { _ = CLIProtocol.writeLine(fd: fd, msg); close(fd) }
    private func totalActiveLeaseCountLocked() -> Int { socketLeaseOrder.count + keyedLeaseOrder.count }
    private func acScopedLeaseCountLocked() -> Int {
        socketLeaseOrder.reduce(0) { $0 + (socketLeases[$1]?.acScoped == true ? 1 : 0) }
            + keyedLeaseOrder.reduce(0) { $0 + (keyedLeases[$1]?.acScoped == true ? 1 : 0) }
    }
    private func clearPendingLingerLocked() { pendingCleanLingerUntil = 0; pendingCleanLingerAcScoped = false }

    private func shouldInheritAcScopeLocked() -> Bool {
        guard !appHasNonWakeNonCLIOwner else { return false }
        let total = totalActiveLeaseCountLocked()
        if total > 0 { return acScopedLeaseCountLocked() == total }
        if appWakeHoldActive || (appIsLingering && appLingerAcScoped) { return true }
        return pendingCleanLingerUntil > nowMonoSec() && pendingCleanLingerAcScoped
    }

    func acScopedLeaseCount() -> Int { onQueue { acScopedLeaseCountLocked() } }

    private func activeLabelsLocked() -> [String] {
        var out: [String] = []
        out.reserveCapacity(totalActiveLeaseCountLocked())
        for fd in socketLeaseOrder { if let r = socketLeases[fd] { out.append(r.label) } }
        for k in keyedLeaseOrder { if let r = keyedLeases[k] { out.append(r.label) } }
        return out
    }

    private func effectiveLingerLocked(_ requested: TimeInterval?) -> TimeInterval {
        max(0, min(StayLidState.maxCliLingerSeconds, requested ?? _defaultLingerSeconds))
    }

    private func bumpGenerationsLocked(clearGraceIfEmpty: Bool = true, clearPendingIfEmpty: Bool = false) {
        leaseGeneration &+= 1; ownershipGeneration &+= 1
        if totalActiveLeaseCountLocked() == 0 {
            if clearGraceIfEmpty { cleanGraceUntil = 0 }
            if clearPendingIfEmpty { clearPendingLingerLocked() }
        }
    }

    private func applyReleaseLingerLocked(
        eligible: Bool, reqLinger: TimeInterval, wasAllAcScoped: Bool, isLegacy: Bool, now: TimeInterval
    ) {
        let remaining = totalActiveLeaseCountLocked()
        if isLegacy {
            guard remaining == 0 else { emitLeasesChangedLocked(releaseDisposition: .none); return }
            let compat = min(60.0, effectiveLingerLocked(nil))
            cleanGraceUntil = 0
            if compat > 0 { pendingCleanLingerUntil = now + compat; pendingCleanLingerAcScoped = wasAllAcScoped }
            else { clearPendingLingerLocked() }
            emitLeasesChangedLocked(releaseDisposition: compat > 0 ? .legacyCompatEOF : .none, lingerDeadlineMono: compat > 0 ? (now + compat) : nil)
            return
        }
        guard eligible else {
            if remaining == 0 { cleanGraceUntil = 0; clearPendingLingerLocked() }
            emitLeasesChangedLocked(releaseDisposition: .none)
            return
        }
        if reqLinger > 0 { cleanGraceUntil = max(cleanGraceUntil, now + reqLinger) }
        guard remaining == 0 else { emitLeasesChangedLocked(releaseDisposition: .none); return }
        let eff = min(StayLidState.maxCliLingerSeconds, max(reqLinger, max(0, cleanGraceUntil - now)))
        cleanGraceUntil = 0
        if eff > 0 { pendingCleanLingerUntil = now + eff; pendingCleanLingerAcScoped = wasAllAcScoped }
        else { clearPendingLingerLocked() }
        emitLeasesChangedLocked(releaseDisposition: eff > 0 ? .explicitClean : .none, lingerDeadlineMono: eff > 0 ? (now + eff) : nil)
    }

    func currentOwnershipGeneration() -> UInt64 { onQueue { ownershipGeneration } }
    func currentLeaseGeneration() -> UInt64 { onQueue { leaseGeneration } }
    func currentDisableCommitPhase() -> DisableCommitPhase { onQueue { disableCommitPhase } }
    func watchedPIDCountForTesting() -> Int { onQueue { pidWatcher.activeWatchedPIDCount } }
    func evDeleteCountForTesting() -> Int { onQueue { pidWatcher.evDeleteCount } }
    func currentPIDGenerationForTesting(_ pid: pid_t) -> UInt64? { onQueue { pidWatcher.currentGeneration(for: pid) } }
    func injectPIDExitForTesting(pid: pid_t, regGen: UInt64) { onQueue { pidWatcher.handleExitEvent(pid: pid, regGen: regGen) } }
    func setPIDDeleteOverrideForTesting(_ hook: ((Int32, pid_t) -> (Int32, Int32))?) { onQueue { pidWatcher.keventDeleteOverrideForTesting = hook } }

    @discardableResult
    func syncAppOwnership(
        isAwake: Bool, hasNonCLIOwner: Bool, isLingering: Bool, isPaused: Bool, isBusy: Bool,
        isExpiringUserTimerOnly: Bool = false, wakeHoldActive: Bool = false, hasNonWakeNonCLIOwner: Bool = false,
        lingerAcScoped: Bool = false, evictAcScopedLeases: Bool = false, evictionReason: String = "ERR ac_lost"
    ) -> (labels: [String], generation: UInt64, acScopedCount: Int, ownershipGeneration: UInt64) {
        onQueue {
            if evictAcScopedLeases { _ = dropAcScopedLeasesLocked(pendingReply: evictionReason, notifyCallback: false) }
            let gainedOwner = !appHasNonCLIOwner && hasNonCLIOwner
            appIsAwake = isAwake; appHasNonCLIOwner = hasNonCLIOwner; appWakeHoldActive = wakeHoldActive
            appHasNonWakeNonCLIOwner = hasNonWakeNonCLIOwner; appIsLingering = isLingering
            appLingerAcScoped = isLingering && lingerAcScoped; appIsPaused = isPaused
            appIsBusy = isBusy; appIsExpiringUserTimerOnly = isExpiringUserTimerOnly
            if gainedOwner { ownershipGeneration &+= 1 }
            if hasNonWakeNonCLIOwner || isLingering || evictAcScopedLeases || totalActiveLeaseCountLocked() > 0 || (!isAwake && !isBusy && !isLingering) {
                clearPendingLingerLocked()
            }
            if !isAwake && !isBusy && !isLingering { cleanGraceUntil = 0 }
            return (activeLabelsLocked(), leaseGeneration, acScopedLeaseCountLocked(), ownershipGeneration)
        }
    }

    func clearCleanGrace() { onQueue { cleanGraceUntil = 0; clearPendingLingerLocked() } }

    func reserveIdleOff(expectedGeneration: UInt64) -> Bool {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            guard disableCommitPhase == .idle, ownershipGeneration == expectedGeneration,
                  totalActiveLeaseCountLocked() == 0, !appHasNonCLIOwner else { return false }
            disableCommitPhase = .idleOffReserved(gen: expectedGeneration)
            cleanGraceUntil = 0; clearPendingLingerLocked()
            return true
        }
    }

    func leaseOwnershipSnapshot() -> (labels: [String], generation: UInt64, acScopedCount: Int) {
        onQueue { _ = expireDueKeyedLeasesLocked(emitIfChanged: true); return (activeLabelsLocked(), leaseGeneration, acScopedLeaseCountLocked()) }
    }

    func tryCommitAutomaticDisable(expectedGeneration: UInt64) -> AutoDisableCommitDecision {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            let active = totalActiveLeaseCountLocked()
            if active > 0 || (appHasNonCLIOwner && !appIsExpiringUserTimerOnly) || ownershipGeneration != expectedGeneration {
                if case .idleOffReserved = disableCommitPhase { disableCommitPhase = .idle }
                return .skipDueToAdmission(activeCount: active, labels: activeLabelsLocked(), leaseGeneration: leaseGeneration,
                                           ownershipGeneration: ownershipGeneration, acScopedCount: acScopedLeaseCountLocked())
            }
            disableCommitPhase = .disablingInFlight(gen: ownershipGeneration)
            return .commit(generation: ownershipGeneration)
        }
    }

    func completeAutomaticDisable() -> (activeCount: Int, labels: [String], leaseGeneration: UInt64, ownershipGeneration: UInt64, acScopedCount: Int) {
        onQueue {
            if case .disablingInFlight = disableCommitPhase { disableCommitPhase = .idle }
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            return (totalActiveLeaseCountLocked(), activeLabelsLocked(), leaseGeneration, ownershipGeneration, acScopedLeaseCountLocked())
        }
    }

    func tryCommitAutomaticSleep(expectedGeneration: UInt64, allowPausedOwners: Bool = false) -> Bool {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            guard ownershipGeneration == expectedGeneration else { return false }
            if allowPausedOwners { guard appIsPaused && !hasPendingAdmissionLocked() else { return false } }
            else if totalActiveLeaseCountLocked() > 0 || appHasNonCLIOwner { return false }
            disableCommitPhase = .sleepCommitted(gen: ownershipGeneration)
            return true
        }
    }

    func clearCommitPhase() { onQueue { disableCommitPhase = .idle } }

    func checkIdleBoundary() -> (idle: Bool, activeCount: Int, hasNonCLIOwner: Bool, generation: UInt64) {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            let count = totalActiveLeaseCountLocked()
            return (count == 0 && !appHasNonCLIOwner, count, appHasNonCLIOwner, ownershipGeneration)
        }
    }

    func isIdleAtGeneration(_ expectedGeneration: UInt64) -> Bool {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            return totalActiveLeaseCountLocked() == 0 && !appHasNonCLIOwner && ownershipGeneration == expectedGeneration
        }
    }

    func reapExpiredLeases() { onQueue { _ = expireDueKeyedLeasesLocked(emitIfChanged: true) } }
    private func hasPendingAdmissionLocked() -> Bool {
        socketLeases.values.contains(where: { $0.pendingReply }) || keyedLeases.values.contains(where: { $0.pendingReplyFD != nil })
    }
    func hasPendingAdmission() -> Bool { onQueue { hasPendingAdmissionLocked() } }
    func snapshotStatusLeases() -> (leases: [LeaseSnapshot], generation: UInt64) { onQueue { (snapshotLeases(), ownershipGeneration) } }

    func snapshotLeases() -> [LeaseSnapshot] {
        onQueue {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            let now = nowMonoSec()
            var out: [LeaseSnapshot] = []; out.reserveCapacity(totalActiveLeaseCountLocked())
            for fd in socketLeaseOrder {
                guard let r = socketLeases[fd] else { continue }
                let linger = r.isLegacyHold ? Int(min(60, effectiveLingerLocked(nil))) : Int(effectiveLingerLocked(r.requestedLingerSeconds))
                out.append(LeaseSnapshot(kind: "socket", key: nil, incarnation: nil, label: r.label, pid: nil,
                                         slidingRemainingSec: nil, hardRemainingSec: nil, lingerSec: linger,
                                         acquiredAtWall: Int(r.acquiredAtWall), coverageIncomplete: r.coverageIncomplete, acScoped: r.acScoped))
            }
            for k in keyedLeaseOrder {
                guard let r = keyedLeases[k] else { continue }
                let slRem = max(0, Int((min(r.slidingExpiresAt, r.hardExpiresAt) - now).rounded(.up)))
                let hdRem = max(0, Int((r.hardExpiresAt - now).rounded(.up)))
                out.append(LeaseSnapshot(kind: "keyed", key: r.key, incarnation: r.incarnation, label: r.label,
                                         pid: r.processIdentity?.pid, slidingRemainingSec: slRem, hardRemainingSec: hdRem,
                                         lingerSec: Int(effectiveLingerLocked(r.requestedLingerSeconds)),
                                         acquiredAtWall: Int(r.acquiredAtWall), acScoped: r.acScoped))
            }
            return out
        }
    }

    func leaseListJSON() -> String {
        let snaps = snapshotLeases()
        return FastJSONWriter.array(capacity: max(64, snaps.count * 160)) { w in
            for s in snaps { s.writeJSON(to: &w) }
        }
    }

    private func unlinkBoundSocket() {
        guard directoryFD >= 0, let bound = boundSocket else { return }
        var cur = stat()
        if fstatat(directoryFD, socketName, &cur, AT_SYMLINK_NOFOLLOW) == 0,
           cur.st_dev == bound.st_dev, cur.st_ino == bound.st_ino, cur.st_mode & S_IFMT == S_IFSOCK {
            unlinkat(directoryFD, socketName, 0)
        }
        boundSocket = nil
    }

    @discardableResult
    func start() -> Bool {
        onQueue {
            guard listenFD < 0 else { return true }
            let dir = (socketPath as NSString).deletingLastPathComponent
            if mkdir(dir, 0o700) != 0 && errno != EEXIST {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let directory = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { Log.write("⚠️ Refusing CLI socket dir: \(dir)"); return false }
            directoryFD = directory
            var started = false
            defer {
                if !started {
                    unlinkBoundSocket()
                    if lockFD >= 0 { close(lockFD); lockFD = -1 }
                    close(directory); directoryFD = -1
                }
            }
            var info = stat(), lockInfo = stat(), entry = stat(), namedDir = stat()
            guard fstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0, fchmod(directory, 0o700) == 0 else {
                Log.write("⚠️ Refusing CLI socket dir with unsafe ownership/permissions: \(dir)"); return false
            }
            lockFD = openat(directory, ".\(socketName).lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard lockFD >= 0, fstat(lockFD, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
                  lockInfo.st_uid == getuid(), lockInfo.st_nlink == 1, lockInfo.st_mode & 0o077 == 0,
                  flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { return false }
            if fstatat(directory, socketName, &entry, AT_SYMLINK_NOFOLLOW) == 0 {
                guard entry.st_mode & S_IFMT == S_IFSOCK, entry.st_uid == getuid(), unlinkat(directory, socketName, 0) == 0 else {
                    Log.write("⚠️ Refusing to unlink non-socket or foreign path: \(socketPath)"); return false
                }
            } else if errno != ENOENT { return false }
            guard let address = CLIProtocol.makeSockAddr(path: socketPath) else { return false }
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { Log.write("⚠️ CLI socket() failed: \(errno)"); return false }
            defer { if !started { close(fd) } }
            guard CLIProtocol.configureSocket(fd),
                  lstat(dir, &namedDir) == 0, namedDir.st_dev == info.st_dev, namedDir.st_ino == info.st_ino else { return false }
            var addr = address.0
            let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, address.1) } }
            guard bound == 0, fstatat(directory, socketName, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  entry.st_mode & S_IFMT == S_IFSOCK, entry.st_uid == getuid() else {
                Log.write("⚠️ CLI bind() failed: \(errno)"); return false
            }
            boundSocket = entry
            guard fchmodat(directory, socketName, 0o600, AT_SYMLINK_NOFOLLOW) == 0, Darwin.listen(fd, 16) == 0 else {
                Log.write("⚠️ CLI listen() failed: \(errno)"); return false
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in guard let self = self, self.listenFD == fd else { return }; self.acceptOne() }
            source.setCancelHandler { close(fd) }
            listenFD = fd; acceptSource = source; started = true; source.resume()
            return true
        }
    }

    func stop() { onQueue { stopLocked() } }

    private func stopLocked() {
        for fd in handshakes.keys { shutdown(fd, SHUT_RDWR) }
        handshakes.removeAll()
        for fd in commands.keys { close(fd) }
        commands.removeAll()
        dropAllLeasesLocked(notifyCallback: false)
        expiryTimer?.cancel(); expiryTimer = nil
        pidWatcher.closeAll()
        let source = acceptSource; acceptSource = nil; listenFD = -1; source?.cancel()
        unlinkBoundSocket()
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        if directoryFD >= 0 { close(directoryFD); directoryFD = -1 }
    }

    private func removeSocketLeaseLocked(_ fd: Int32) {
        socketLeases.removeValue(forKey: fd)?.handshakeTimer?.cancel()
        socketLeaseOrder.removeAll { $0 == fd }
        if let src = socketLeaseSources.removeValue(forKey: fd) { src.cancel() } else { close(fd) }
    }

    private func removeKeyedLeaseLocked(_ key: String, replyIfPending: String? = nil) {
        guard let rec = keyedLeases.removeValue(forKey: key) else { return }
        rec.handshakeTimer?.cancel()
        keyedLeaseOrder.removeAll { $0 == key }
        if let id = rec.processIdentity { pidWatcher.detach(identity: id, leaseRef: LeaseRef(key: rec.key, incarnation: rec.incarnation)) }
        if let fd = rec.pendingReplyFD {
            if let msg = replyIfPending { _ = CLIProtocol.writeLine(fd: fd, msg) }
            close(fd)
        }
        rescheduleExpiryTimerLocked()
    }

    private func rescheduleExpiryTimerLocked() {
        expiryTimer?.cancel(); expiryTimer = nil
        guard let earliest = keyedLeases.values.map({ min($0.slidingExpiresAt, $0.hardExpiresAt) }).min(), earliest.isFinite else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + max(0.05, earliest - nowMonoSec()), leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in _ = self?.expireDueKeyedLeasesLocked(emitIfChanged: true) }
        expiryTimer = t; t.resume()
    }

    @discardableResult
    private func expireDueKeyedLeasesLocked(emitIfChanged: Bool) -> Bool {
        let now = nowMonoSec()
        let expiredKeys = keyedLeaseOrder.filter { k in keyedLeases[k].map { now >= $0.slidingExpiresAt || now >= $0.hardExpiresAt } == true }
        guard !expiredKeys.isEmpty else { return false }
        for k in expiredKeys {
            let isHard = keyedLeases[k].map { now >= $0.hardExpiresAt } ?? false
            removeKeyedLeaseLocked(k, replyIfPending: isHard ? "ERR hard_expired" : "ERR expired")
        }
        bumpGenerationsLocked()
        if emitIfChanged { emitLeasesChangedLocked(releaseDisposition: .none) }
        return true
    }

    private func handleWatchedProcessExitedLocked(identity: ProcessIdentity, refs: Set<LeaseRef>) {
        var removed = false
        for ref in refs where keyedLeases[ref.key]?.incarnation == ref.incarnation {
            removeKeyedLeaseLocked(ref.key, replyIfPending: "ERR bad_pid"); removed = true
        }
        guard removed else { return }
        bumpGenerationsLocked(); emitLeasesChangedLocked(releaseDisposition: .none)
    }

    private func formatKeyedAcquireReply(_ rec: KeyedLeaseRecord, now: TimeInterval) -> String {
        let slRem = max(1, Int((min(rec.slidingExpiresAt, rec.hardExpiresAt) - now).rounded(.up)))
        let hdRem = max(1, Int((rec.hardExpiresAt - now).rounded(.up)))
        guard rec.pendingReplyJSON else {
            return "OK LEASE key=\(rec.key) incarnation=\(rec.incarnation) ttl=\(slRem) hard_ttl=\(hdRem)"
        }
        return FastJSONWriter.object { w in
            w.field("hard_ttl_sec", hdRem); w.field("id", rec.key); w.field("incarnation", rec.incarnation)
            w.field("key", rec.key); w.field("label", rec.label); w.field("linger_sec", Int(effectiveLingerLocked(rec.requestedLingerSeconds)))
            w.field("ok", true)
            if let pid = rec.processIdentity?.pid { w.field("pid", Int(pid)) }
            w.field("token", rec.incarnation); w.field("ttl_sec", slRem)
        }
    }

    func resolvePendingLeases(awake: Bool, generation: UInt64) {
        onQueue {
            guard disableCommitPhase == .idle else { return }
            let expiredAny = expireDueKeyedLeasesLocked(emitIfChanged: false)
            guard self.leaseGeneration == generation || expiredAny else { return }
            guard !expiredAny || self.leaseGeneration == generation + 1 else {
                if expiredAny { emitLeasesChangedLocked(releaseDisposition: .none) }; return
            }
            let now = nowMonoSec(); var removed = expiredAny
            for fd in Array(socketLeaseOrder) {
                guard var rec = socketLeases[fd], rec.pendingReply else { continue }
                rec.pendingReply = false; rec.handshakeTimer?.cancel(); rec.handshakeTimer = nil
                socketLeases[fd] = rec
                if awake && CLIProtocol.writeLine(fd: fd, "OK LEASE \(rec.label)") { continue }
                if !awake { _ = CLIProtocol.writeLine(fd: fd, "ERR safety_pause") }
                removeSocketLeaseLocked(fd); removed = true
            }
            for k in Array(keyedLeaseOrder) {
                guard var rec = keyedLeases[k], let fd = rec.pendingReplyFD else { continue }
                rec.pendingReplyFD = nil; rec.handshakeTimer?.cancel(); rec.handshakeTimer = nil
                let stillEligible = awake && now < rec.slidingExpiresAt && now < rec.hardExpiresAt
                    && (rec.processIdentity.map { ProcessIdentity.live($0.pid) == $0 } ?? true)
                keyedLeases[k] = rec
                if stillEligible {
                    let wrote = CLIProtocol.writeLine(fd: fd, formatKeyedAcquireReply(rec, now: now))
                    close(fd)
                    if wrote { continue }
                } else {
                    let errMsg = !awake ? "ERR safety_pause" : (now >= rec.hardExpiresAt ? "ERR hard_expired" : (now >= rec.slidingExpiresAt ? "ERR expired" : "ERR bad_pid"))
                    replyAndClose(fd, errMsg)
                }
                removeKeyedLeaseLocked(k, replyIfPending: nil); removed = true
            }
            if removed { bumpGenerationsLocked(); emitLeasesChangedLocked(releaseDisposition: .none) }
        }
    }

    func dropAllLeases() { onQueue { dropAllLeasesLocked(notifyCallback: true) } }

    @discardableResult
    private func dropAcScopedLeasesLocked(pendingReply: String = "ERR ac_lost", notifyCallback: Bool) -> Bool {
        var removed = false
        for fd in Array(socketLeaseOrder) where socketLeases[fd]?.acScoped == true {
            let pending = socketLeases[fd]?.pendingReply == true
            _ = CLIProtocol.writeLine(fd: fd, pending ? pendingReply : "CANCELLED")
            removeSocketLeaseLocked(fd); removed = true
        }
        for k in Array(keyedLeaseOrder) where keyedLeases[k]?.acScoped == true {
            removeKeyedLeaseLocked(k, replyIfPending: pendingReply); removed = true
        }
        if pendingCleanLingerAcScoped { clearPendingLingerLocked() }
        guard removed else { return false }
        bumpGenerationsLocked(clearPendingIfEmpty: true)
        if notifyCallback { emitLeasesChangedLocked(releaseDisposition: .none) }
        return true
    }

    func dropAcScopedLeases() { onQueue { _ = dropAcScopedLeasesLocked(notifyCallback: true) } }

    private func dropAllLeasesLocked(notifyCallback: Bool) {
        leaseGeneration &+= 1; ownershipGeneration &+= 1; cleanGraceUntil = 0; clearPendingLingerLocked()
        for fd in Array(socketLeaseOrder) {
            _ = CLIProtocol.writeLine(fd: fd, socketLeases[fd]?.pendingReply == true ? "ERR cancelled" : "CANCELLED")
            removeSocketLeaseLocked(fd)
        }
        for k in Array(keyedLeaseOrder) { removeKeyedLeaseLocked(k, replyIfPending: "ERR cancelled") }
        pidWatcher.removeAll(); expiryTimer?.cancel(); expiryTimer = nil
        if notifyCallback { emitLeasesChangedLocked(releaseDisposition: .none) }
    }

    private func emitLeasesChangedLocked(releaseDisposition: LeaseReleaseDisposition = .none, lingerDeadlineMono: TimeInterval? = nil) {
        let generation = leaseGeneration, labels = activeLabelsLocked(), acScopedCount = acScopedLeaseCountLocked(), callback = onLeasesChanged
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.onQueue({ self.leaseGeneration == generation }) else { return }
            let effDeadline: TimeInterval? = (releaseDisposition != .none) ? lingerDeadlineMono : nil
            callback?(labels, generation, acScopedCount, effDeadline != nil ? releaseDisposition : .none, effDeadline)
        }
    }

    private func acceptOne() {
        guard listenFD >= 0 else { return }
        let cfd = Darwin.accept(listenFD, nil, nil)
        guard cfd >= 0 else { return }
        guard CLIProtocol.configureSocket(cfd), peerUIDChecker(cfd), handshakes.count + commands.count < 16 else { close(cfd); return }
        let token = UUID(), q = queue; handshakes[cfd] = token
        readers.async { [weak self] in
            let line = CLIProtocol.readLine(fd: cfd, timeoutMs: 1500)
            q.async { [weak self] in
                guard let self = self, self.handshakes.removeValue(forKey: cfd) == token, let line = line else { close(cfd); return }
                self.handleLine(line, fd: cfd)
            }
        }
    }

    private func scheduleHandshakeTimeoutLocked(_ action: @escaping (CLIServer, String) -> Bool) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let msg = self.disableCommitPhase != .idle ? "ERR transition_retry" : "ERR timeout"
            guard action(self, msg) else { return }
            self.bumpGenerationsLocked(); self.emitLeasesChangedLocked(releaseDisposition: .none)
        }
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeoutSeconds, execute: item)
        return item
    }

    private func completeSocketReleaseLocked(fd cfd: Int32, explicitClean: Bool) {
        guard let rec = socketLeases[cfd] else { return }
        let wasPending = rec.pendingReply
        let wasAllAcScoped = !appHasNonWakeNonCLIOwner && totalActiveLeaseCountLocked() > 0 && acScopedLeaseCountLocked() == totalActiveLeaseCountLocked()
        removeSocketLeaseLocked(cfd)
        bumpGenerationsLocked(clearGraceIfEmpty: false)
        if wasPending {
            if totalActiveLeaseCountLocked() == 0 { cleanGraceUntil = 0; clearPendingLingerLocked() }
            emitLeasesChangedLocked(releaseDisposition: .none)
            return
        }
        applyReleaseLingerLocked(
            eligible: explicitClean, reqLinger: effectiveLingerLocked(rec.requestedLingerSeconds),
            wasAllAcScoped: wasAllAcScoped, isLegacy: rec.isLegacyHold, now: nowMonoSec()
        )
    }

    private func handleHoldLocked(fd cfd: Int32, label: String, isLegacy: Bool, requestedLinger: TimeInterval?, coverageIncomplete: Bool = false) {
        _ = expireDueKeyedLeasesLocked(emitIfChanged: false)
        guard totalActiveLeaseCountLocked() < StayLidState.maxCliLeases else { replyAndClose(cfd, "ERR max_leases"); return }
        let timer = scheduleHandshakeTimeoutLocked { s, msg in
            guard let rec = s.socketLeases[cfd], rec.pendingReply else { return false }
            _ = CLIProtocol.writeLine(fd: cfd, msg); s.removeSocketLeaseLocked(cfd); return true
        }
        let inheritAcScope = shouldInheritAcScopeLocked()
        clearPendingLingerLocked()
        socketLeaseOrder.append(cfd)
        socketLeases[cfd] = SocketLeaseRecord(fd: cfd, label: label, isLegacyHold: isLegacy,
                                              requestedLingerSeconds: requestedLinger, acquiredAtWall: nowWallSec(),
                                              pendingReply: true, readBuf: [], handshakeTimer: timer,
                                              coverageIncomplete: coverageIncomplete, acScoped: inheritAcScope)
        bumpGenerationsLocked(clearGraceIfEmpty: false)
        let rsrc = DispatchSource.makeReadSource(fileDescriptor: cfd, queue: queue)
        rsrc.setEventHandler { [weak self] in
            guard let self = self else { return }
            var buf = [UInt8](repeating: 0, count: 64)
            let n = Darwin.read(cfd, &buf, buf.count)
            if n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { return }
            if n > 0 {
                guard var cur = self.socketLeases[cfd], !cur.isLegacyHold, cur.readBuf.count < 256 else { return }
                cur.readBuf.append(contentsOf: buf[0..<min(Int(n), 256 - cur.readBuf.count)])
                while let nlIdx = cur.readBuf.firstIndex(of: 10) {
                    var lineBytes = Array(cur.readBuf[0..<nlIdx])
                    if lineBytes.last == 13 { lineBytes.removeLast() }
                    cur.readBuf.removeFirst(nlIdx + 1)
                    if let line = String(bytes: lineBytes, encoding: .utf8) {
                        if line == "RELEASE" {
                            self.socketLeases[cfd] = cur
                            _ = CLIProtocol.writeLine(fd: cfd, "OK RELEASED")
                            self.completeSocketReleaseLocked(fd: cfd, explicitClean: true); return
                        } else if line == "COVERAGE_INCOMPLETE" {
                            cur.coverageIncomplete = true; self.socketLeases[cfd] = cur
                            _ = CLIProtocol.writeLine(fd: cfd, "OK COVERAGE_INCOMPLETE")
                        }
                    }
                }
                self.socketLeases[cfd] = cur; return
            }
            let explicitClean = self.socketLeases[cfd].map { !$0.isLegacyHold && String(bytes: $0.readBuf, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "RELEASE" } ?? false
            self.completeSocketReleaseLocked(fd: cfd, explicitClean: explicitClean)
        }
        rsrc.setCancelHandler { close(cfd) }
        socketLeaseSources[cfd] = rsrc; rsrc.resume()
        emitLeasesChangedLocked(releaseDisposition: .none)
    }

    private func handleLeaseAcquireLocked(_ line: String, fd cfd: Int32) {
        _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
        var key: String?, ttlSec = Self.defaultKeyedTTLSeconds, maxTtlSec: TimeInterval?, lingerSec: TimeInterval?
        var pidVal: pid_t?, expectedBirth: (UInt64, UInt64)?, wantJSON = false
        let parsed = CLIProtocol.parseWireKV(line.dropFirst("LEASE_ACQUIRE".count), allowLabel: true) { k, v in
            switch k {
            case "key": key = String(v)
            case "ttl":
                guard let n = Int(v), Double(n) >= Self.minKeyedTTLSeconds, Double(n) <= Self.maxKeyedSlidingTTLSeconds else { return "ERR invalid_ttl" }
                ttlSec = TimeInterval(n)
            case "max_ttl":
                guard let n = Int(v), Double(n) >= Self.minKeyedTTLSeconds, Double(n) <= Self.maxKeyedHardTTLSeconds else { return "ERR invalid_max_ttl" }
                maxTtlSec = TimeInterval(n)
            case "linger":
                guard let n = Int(v), n >= -1, Double(n) <= StayLidState.maxCliLingerSeconds else { return "ERR invalid_linger" }
                lingerSec = n < 0 ? nil : TimeInterval(n)
            case "pid":
                guard let p = Int32(v), p > 1 else { return "ERR bad_pid" }; pidVal = p
            case "pbirth":
                guard let b = ProcessIdentity.parseWireBirth(String(v)) else { return "ERR bad_pid" }; expectedBirth = b
            case "json": wantJSON = (v == "1")
            default: return "ERR usage"
            }
            return nil
        }
        if let err = parsed.error { replyAndClose(cfd, err); return }
        guard let leaseKey = key, StayLidCore.isValidLeaseKey(leaseKey) else { replyAndClose(cfd, "ERR invalid_key"); return }
        let resolvedMaxTTL = maxTtlSec ?? Self.maxKeyedHardTTLSeconds
        guard resolvedMaxTTL >= ttlSec && resolvedMaxTTL <= Self.maxKeyedHardTTLSeconds else { replyAndClose(cfd, "ERR invalid_max_ttl"); return }
        if (pidVal == nil) != (expectedBirth == nil) { replyAndClose(cfd, "ERR bad_pid"); return }
        let existingRecord = keyedLeases[leaseKey]
        if existingRecord == nil && totalActiveLeaseCountLocked() >= StayLidState.maxCliLeases { replyAndClose(cfd, "ERR max_leases"); return }

        let newInc = CLIProtocol.randomHex(byteCount: 16), newRef = LeaseRef(key: leaseKey, incarnation: newInc)
        var attachedIdentity: ProcessIdentity? = nil, retiredRefs: Set<LeaseRef> = []
        if let pid = pidVal {
            guard let attached = pidWatcher.attach(pid: pid, expectedBirth: expectedBirth, leaseRef: newRef) else { replyAndClose(cfd, "ERR bad_pid"); return }
            attachedIdentity = attached.identity; retiredRefs = attached.retiredStaleRefs
        }
        for ref in retiredRefs where ref.key != leaseKey && keyedLeases[ref.key]?.incarnation == ref.incarnation {
            removeKeyedLeaseLocked(ref.key, replyIfPending: "ERR bad_pid")
        }
        let inheritAcScope = existingRecord?.acScoped ?? shouldInheritAcScopeLocked()
        clearPendingLingerLocked()
        if let old = existingRecord {
            old.handshakeTimer?.cancel()
            if let oldID = old.processIdentity { pidWatcher.detach(identity: oldID, leaseRef: LeaseRef(key: old.key, incarnation: old.incarnation)) }
            if let oldFD = old.pendingReplyFD { replyAndClose(oldFD, "ERR superseded") }
        } else {
            keyedLeaseOrder.append(leaseKey)
        }
        let now = nowMonoSec(), label = StayLidCore.sanitizeLeaseLabel(parsed.label.isEmpty ? leaseKey : String(parsed.label))
        let timer = scheduleHandshakeTimeoutLocked { s, msg in
            guard let rec = s.keyedLeases[leaseKey], rec.incarnation == newInc, rec.pendingReplyFD != nil else { return false }
            s.removeKeyedLeaseLocked(leaseKey, replyIfPending: msg); return true
        }
        keyedLeases[leaseKey] = KeyedLeaseRecord(
            key: leaseKey, incarnation: newInc, label: label, slidingTTL: ttlSec, hardTTL: resolvedMaxTTL,
            slidingExpiresAt: min(now + ttlSec, now + resolvedMaxTTL), hardExpiresAt: now + resolvedMaxTTL,
            requestedLingerSeconds: lingerSec, acquiredAtWall: nowWallSec(), processIdentity: attachedIdentity,
            pendingReplyFD: cfd, pendingReplyJSON: wantJSON, handshakeTimer: timer, acScoped: inheritAcScope
        )
        rescheduleExpiryTimerLocked(); bumpGenerationsLocked(clearGraceIfEmpty: false)
        emitLeasesChangedLocked(releaseDisposition: .none)
    }

    private func handleLeaseRenewLocked(_ line: String, fd cfd: Int32) {
        _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
        defer { close(cfd) }
        var key: String?, inc: String?, ttlOverride: TimeInterval?, wantJSON = false
        let parsed = CLIProtocol.parseWireKV(line.dropFirst("LEASE_RENEW".count)) { k, v in
            switch k {
            case "key": key = String(v)
            case "incarnation": inc = String(v)
            case "ttl":
                guard let n = Int(v), Double(n) >= Self.minKeyedTTLSeconds, Double(n) <= Self.maxKeyedSlidingTTLSeconds else { return "ERR invalid_ttl" }
                ttlOverride = TimeInterval(n)
            case "json": wantJSON = (v == "1")
            default: return "ERR usage"
            }
            return nil
        }
        if let err = parsed.error { _ = CLIProtocol.writeLine(fd: cfd, err); return }
        guard let leaseKey = key, StayLidCore.isValidLeaseKey(leaseKey), let token = inc, StayLidCore.isValidIncarnationToken(token) else {
            _ = CLIProtocol.writeLine(fd: cfd, "ERR usage"); return
        }
        guard var rec = keyedLeases[leaseKey] else { _ = CLIProtocol.writeLine(fd: cfd, "ERR not_found"); return }
        guard rec.incarnation == token else { _ = CLIProtocol.writeLine(fd: cfd, "ERR incarnation_mismatch"); return }
        let now = nowMonoSec()
        let failErr: String? = (now >= rec.hardExpiresAt ? "ERR hard_expired" : (now >= rec.slidingExpiresAt ? "ERR expired" : (rec.processIdentity.map { ProcessIdentity.live($0.pid) != $0 } == true ? "ERR bad_pid" : nil)))
        if let err = failErr {
            removeKeyedLeaseLocked(leaseKey, replyIfPending: err); bumpGenerationsLocked()
            emitLeasesChangedLocked(releaseDisposition: .none); _ = CLIProtocol.writeLine(fd: cfd, err); return
        }
        rec.slidingExpiresAt = min(now + (ttlOverride ?? rec.slidingTTL), rec.hardExpiresAt)
        keyedLeases[leaseKey] = rec; rescheduleExpiryTimerLocked()
        let slRem = max(0, Int((rec.slidingExpiresAt - now).rounded(.up))), hdRem = max(0, Int((rec.hardExpiresAt - now).rounded(.up)))
        let out = wantJSON
            ? FastJSONWriter.object { w in
                w.field("hard_remaining_sec", hdRem); w.field("id", rec.key); w.field("incarnation", rec.incarnation)
                w.field("key", rec.key); w.field("ok", true); w.field("sliding_remaining_sec", slRem); w.field("token", rec.incarnation)
            }
            : "OK RENEWED key=\(rec.key) incarnation=\(rec.incarnation) sliding_remaining=\(slRem) hard_remaining=\(hdRem)"
        _ = CLIProtocol.writeLine(fd: cfd, out)
    }

    private func handleLeaseReleaseLocked(_ line: String, fd cfd: Int32) {
        _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
        defer { close(cfd) }
        var key: String?, inc: String?, lingerOverride: TimeInterval?, wantJSON = false
        let parsed = CLIProtocol.parseWireKV(line.dropFirst("LEASE_RELEASE".count)) { k, v in
            switch k {
            case "key": key = String(v)
            case "incarnation": inc = String(v)
            case "linger":
                guard let n = Int(v), n >= -1, Double(n) <= StayLidState.maxCliLingerSeconds else { return "ERR invalid_linger" }
                lingerOverride = n < 0 ? nil : TimeInterval(n)
            case "json": wantJSON = (v == "1")
            default: return "ERR usage"
            }
            return nil
        }
        if let err = parsed.error { _ = CLIProtocol.writeLine(fd: cfd, err); return }
        guard let leaseKey = key, StayLidCore.isValidLeaseKey(leaseKey), let token = inc, StayLidCore.isValidIncarnationToken(token) else {
            _ = CLIProtocol.writeLine(fd: cfd, "ERR usage"); return
        }
        guard let rec = keyedLeases[leaseKey], rec.incarnation == token else {
            _ = CLIProtocol.writeLine(fd: cfd, wantJSON ? #"{"noop":true,"ok":true}"# : "OK RELEASED noop"); return
        }
        let wasAllAcScoped = !appHasNonWakeNonCLIOwner && totalActiveLeaseCountLocked() > 0 && acScopedLeaseCountLocked() == totalActiveLeaseCountLocked()
        let reqLinger = effectiveLingerLocked(lingerOverride ?? rec.requestedLingerSeconds), now = nowMonoSec()
        let eligible = rec.pendingReplyFD == nil && now < rec.slidingExpiresAt && now < rec.hardExpiresAt
            && (rec.processIdentity.map { ProcessIdentity.live($0.pid) == $0 } ?? true)
        removeKeyedLeaseLocked(leaseKey, replyIfPending: "ERR cancelled")
        bumpGenerationsLocked(clearGraceIfEmpty: false)
        applyReleaseLingerLocked(eligible: eligible, reqLinger: reqLinger, wasAllAcScoped: wasAllAcScoped, isLegacy: false, now: now)
        let out = wantJSON
            ? FastJSONWriter.object { w in
                w.field("id", leaseKey); w.field("incarnation", token); w.field("key", leaseKey)
                w.field("noop", false); w.field("ok", true); w.field("token", token)
            }
            : "OK RELEASED key=\(leaseKey) incarnation=\(token)"
        _ = CLIProtocol.writeLine(fd: cfd, out)
    }

    private func handleLine(_ line: String, fd cfd: Int32) {
        if case .idleOffReserved = disableCommitPhase,
           line == "HOLD" || line.hasPrefix("HOLD ") || line.hasPrefix("HOLD2 ") || line.hasPrefix("LEASE_ACQUIRE ") {
            replyAndClose(cfd, "ERR transition_retry"); return
        }
        if line == "HOLD" || line.hasPrefix("HOLD ") {
            handleHoldLocked(fd: cfd, label: StayLidCore.sanitizeLeaseLabel(line.count > 5 ? String(line.dropFirst(5)) : "task"), isLegacy: true, requestedLinger: nil); return
        }
        if line.hasPrefix("HOLD2 WATCH ") {
            let parts = line.dropFirst("HOLD2 WATCH ".count).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "0" || parts[0] == "1" else { replyAndClose(cfd, "ERR usage"); return }
            handleHoldLocked(fd: cfd, label: StayLidCore.sanitizeLeaseLabel(String(parts[1])), isLegacy: false, requestedLinger: 0, coverageIncomplete: parts[0] == "1"); return
        }
        if line.hasPrefix("HOLD2 ") {
            let parts = line.dropFirst(6).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard !parts.isEmpty, let rawLinger = Int(parts[0]), rawLinger >= -1, Double(rawLinger) <= StayLidState.maxCliLingerSeconds else { replyAndClose(cfd, "ERR usage"); return }
            handleHoldLocked(fd: cfd, label: StayLidCore.sanitizeLeaseLabel(parts.count > 1 ? String(parts[1]) : "task"), isLegacy: false, requestedLinger: rawLinger < 0 ? nil : TimeInterval(rawLinger)); return
        }
        if line.hasPrefix("LEASE_ACQUIRE ") { handleLeaseAcquireLocked(line, fd: cfd); return }
        if line.hasPrefix("LEASE_RENEW ") { handleLeaseRenewLocked(line, fd: cfd); return }
        if line.hasPrefix("LEASE_RELEASE ") { handleLeaseReleaseLocked(line, fd: cfd); return }
        if line == "LEASE_LIST" || line == "LEASE_LIST JSON" {
            let reply = line == "LEASE_LIST JSON" ? leaseListJSON() : {
                let snaps = snapshotLeases()
                if snaps.isEmpty { return "OK leases=0" }
                return "OK leases=\(snaps.count) " + snaps.map { s in
                    s.kind == "keyed"
                        ? "\(s.key ?? "?")(\(s.label),sl=\(s.slidingRemainingSec ?? 0)s,hd=\(s.hardRemainingSec ?? 0)s)"
                        : (s.coverageIncomplete ? "socket(\(s.label),coverage_incomplete=1)" : "socket(\(s.label))")
                }.joined(separator: ",")
            }()
            replyAndClose(cfd, reply); return
        }
        if line == "OFF IF_IDLE" {
            _ = expireDueKeyedLeasesLocked(emitIfChanged: true)
            let active = totalActiveLeaseCountLocked()
            if active > 0 || appHasNonCLIOwner {
                var owners: [String] = []
                if appHasNonCLIOwner { owners.append("owner") }
                if active > 0 { owners.append("cli(\(active))") }
                replyAndClose(cfd, "OK busy owners=\(owners.joined(separator: ","))"); return
            }
            dispatchToCommandHandlerLocked("OFF IF_IDLE \(ownershipGeneration)", fd: cfd); return
        }
        dispatchToCommandHandlerLocked(line, fd: cfd)
    }

    private func dispatchToCommandHandlerLocked(_ line: String, fd cfd: Int32) {
        guard let handler = onCommand else { replyAndClose(cfd, "ERR unavailable"); return }
        let token = UUID(), q = queue; commands[cfd] = token
        let cmdTimeout: TimeInterval = (line.hasPrefix("WAKE_ADD ") || line.hasPrefix("WAKE_CANCEL ")) ? 65 : 12
        q.asyncAfter(deadline: .now() + cmdTimeout) { [weak self] in
            guard let self = self, self.commands[cfd] == token else { return }
            self.commands.removeValue(forKey: cfd); close(cfd)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.onQueue({ self.commands[cfd] == token }) else { return }
            handler(line) { [weak self] reply in
                q.async { [weak self] in
                    guard let self = self, self.commands[cfd] == token else { return }
                    self.commands.removeValue(forKey: cfd); self.replyAndClose(cfd, reply)
                }
            }
        }
    }
    deinit { stopLocked() }
}

enum CLIInstallState: Equatable {
    case notInstalled, managed(path: String), external(path: String)
    var path: String? { switch self { case .notInstalled: return nil; case .managed(let p), .external(let p): return p } }
    var isInstalled: Bool { path != nil }
    var isManaged: Bool { if case .managed = self { return true }; return false }
    var isExternal: Bool { if case .external = self { return true }; return false }
}

enum CLIInstaller {
    static let bundleIdentifier = "io.github.h4ha.staylid"
    static let homebrewPath = "/opt/homebrew/bin/staylid", usrLocalPath = "/usr/local/bin/staylid"
    static var userLocalPath: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/staylid").path }
    static var managedCandidates: [String] { [usrLocalPath, userLocalPath] }
    private static let managedPathKey = "cliManagedPath", managedDestinationKey = "cliManagedDestination", managedIdentityKey = "cliManagedIdentity"
    private static let shellBlankSet = CharacterSet(charactersIn: " \t")

    static var agentPrompt: String {
        L(
            #"Before running long builds, tests, downloads, or training jobs on this Mac, read https://raw.githubusercontent.com/H4Ha/StayLid/main/docs/AGENTS.md (or local docs/AGENTS.md if available) and use StayLid's task-scoped CLI leases (staylid run --label "<task>" -- <cmd> or staylid watch <pid>) to keep the MacBook awake safely while respecting battery and thermal guards."#,
            #"在这台 Mac 上执行长时间构建、测试、下载或训练任务前，请先阅读 https://raw.githubusercontent.com/H4Ha/StayLid/main/docs/AGENTS.md（如果本地仓库有 docs/AGENTS.md 则直接读取），并使用 StayLid 的任务级命令行租约（staylid run --label "<任务名>" -- <命令> 或 staylid watch <pid>）在任务期间保持合盖不休眠，同时严格遵守电量与温控保护规则。"#
        )
    }

    static var externalSearchPaths: [String] {
        var out: [String] = [homebrewPath, usrLocalPath, userLocalPath]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for rawDir in pathEnv.split(separator: ":") where rawDir.hasPrefix("/") {
                let candidate = (String(rawDir) as NSString).appendingPathComponent("staylid")
                if !out.contains(candidate) { out.append(candidate) }
            }
        }
        return out
    }

    private static func formatSymlinkIdentity(link: stat, parent: stat) -> String {
        "\(link.st_dev):\(link.st_ino):\(link.st_birthtimespec.tv_sec):\(link.st_birthtimespec.tv_nsec):\(parent.st_dev):\(parent.st_ino)"
    }

    private static func fileIdentityString(symlinkAt path: String) -> String? {
        var linkStat = stat(), parentStat = stat()
        guard Darwin.lstat(path, &linkStat) == 0, (linkStat.st_mode & S_IFMT) == S_IFLNK,
              Darwin.fstatat(AT_FDCWD, (path as NSString).deletingLastPathComponent, &parentStat, 0) == 0,
              (parentStat.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return formatSymlinkIdentity(link: linkStat, parent: parentStat)
    }

    private static func isRegularExecutable(atResolvedPath path: String) -> Bool {
        var st = stat()
        return Darwin.fstatat(AT_FDCWD, path, &st, 0) == 0 && (st.st_mode & S_IFMT) == S_IFREG && Darwin.access(path, X_OK) == 0
    }

    private static func sameFileIdentity(_ a: String, _ b: String) -> Bool {
        var sa = stat(), sb = stat()
        return Darwin.fstatat(AT_FDCWD, a, &sa, 0) == 0 && Darwin.fstatat(AT_FDCWD, b, &sb, 0) == 0 && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    private static func isVerifiedStayLidExecutable(_ resolvedPath: String, currentExecutable: String?) -> Bool {
        guard isRegularExecutable(atResolvedPath: resolvedPath) else { return false }
        if let cur = currentExecutable, sameFileIdentity(resolvedPath, cur) { return true }
        let macOSDir = URL(fileURLWithPath: resolvedPath).deletingLastPathComponent()
        let contentsDir = macOSDir.deletingLastPathComponent(), appURL = contentsDir.deletingLastPathComponent()
        guard macOSDir.lastPathComponent == "MacOS", contentsDir.lastPathComponent == "Contents", appURL.pathExtension == "app",
              let bundle = Bundle(url: appURL), bundle.bundleIdentifier == bundleIdentifier,
              let bundleExe = bundle.executableURL?.resolvingSymlinksInPath().path else { return false }
        return sameFileIdentity(bundleExe, resolvedPath)
    }

    static func isValidShellShebang(_ firstLine: String) -> Bool {
        guard firstLine.hasPrefix("#!") else { return false }
        let parts = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        return [["/bin/sh"], ["/bin/bash"], ["/bin/zsh"], ["/usr/bin/env", "sh"], ["/usr/bin/env", "bash"], ["/usr/bin/env", "zsh"]].contains(parts)
    }

    static func parseWrapperTarget(_ script: String) -> String? {
        let lines = script.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map {
            let s = String($0); return s.hasSuffix("\r") ? String(s.dropLast()) : s
        }
        guard let first = lines.first, isValidShellShebang(first) else { return nil }
        let body = lines.dropFirst().map { $0.trimmingCharacters(in: shellBlankSet) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard body.count == 1, body[0].hasPrefix("exec ") else { return nil }
        let rest = body[0].dropFirst(5).trimmingCharacters(in: shellBlankSet)
        guard rest.hasSuffix(" \"$@\"") || rest.hasSuffix(" '$@'") || rest.hasSuffix(" $@") else { return nil }
        var target = String(rest.dropLast(rest.hasSuffix(" $@") ? 3 : 5)).trimmingCharacters(in: shellBlankSet)
        if (target.hasPrefix("\"") && target.hasSuffix("\"")) || (target.hasPrefix("'") && target.hasSuffix("'")) {
            guard target.count >= 2 else { return nil }
            target = String(target.dropFirst().dropLast())
        } else if target.contains(" ") || target.contains("\t") { return nil }
        return target.hasPrefix("/") ? target : nil
    }

    private static func isVerifiedStayLidWrapper(atResolvedPath resolvedPath: String, currentExecutable: String?) -> Bool {
        let fd = Darwin.open(resolvedPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 && st.st_size <= 4096 else { return false }
        var buf = [UInt8](repeating: 0, count: 4097), total = 0
        while total < buf.count {
            let n = buf.withUnsafeMutableBytes { raw -> Int in raw.baseAddress.map { Darwin.read(fd, $0.advanced(by: total), raw.count - total) } ?? -1 }
            if n < 0 { if errno == EINTR { continue }; return false }
            if n == 0 { break }
            total += n
        }
        guard total > 0 && total <= 4096, let text = String(bytes: buf[0..<total], encoding: .utf8),
              !text.utf8.contains(0x0D), let rawTarget = parseWrapperTarget(text) else { return false }
        return isVerifiedStayLidExecutable(URL(fileURLWithPath: rawTarget).resolvingSymlinksInPath().path, currentExecutable: currentExecutable)
    }

    static func matchesStayLidCLI(atPath path: String, currentExecutable: String? = Bundle.main.executableURL?.resolvingSymlinksInPath().path) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return isRegularExecutable(atResolvedPath: resolved)
            && (isVerifiedStayLidExecutable(resolved, currentExecutable: currentExecutable)
                || isVerifiedStayLidWrapper(atResolvedPath: resolved, currentExecutable: currentExecutable))
    }

    private static func verifiedManagedSymlinkPath(defaults: UserDefaults = UserDefaults.standard, managedCandidates: [String] = managedCandidates) -> String? {
        guard let path = defaults.string(forKey: managedPathKey), managedCandidates.contains(path),
              let dest = defaults.string(forKey: managedDestinationKey),
              let storedID = defaults.string(forKey: managedIdentityKey), !storedID.isEmpty,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == dest,
              fileIdentityString(symlinkAt: path) == storedID else { return nil }
        return path
    }

    static func detectState(
        defaults: UserDefaults = UserDefaults.standard, managedCandidates: [String] = managedCandidates,
        searchPaths: [String] = externalSearchPaths,
        currentExecutable: String? = Bundle.main.executableURL?.resolvingSymlinksInPath().path
    ) -> CLIInstallState {
        if let path = verifiedManagedSymlinkPath(defaults: defaults, managedCandidates: managedCandidates),
           isRegularExecutable(atResolvedPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path) {
            return .managed(path: path)
        }
        for candidate in searchPaths where matchesStayLidCLI(atPath: candidate, currentExecutable: currentExecutable) {
            return .external(path: candidate)
        }
        return .notInstalled
    }

    @discardableResult
    static func install(
        defaults: UserDefaults = UserDefaults.standard, preferredPath: String = usrLocalPath, fallbackPath: String = userLocalPath,
        searchPaths: [String] = externalSearchPaths,
        currentExecutable: String? = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? Bundle.main.executablePath
    ) -> (path: String?, error: String?) {
        let current = detectState(defaults: defaults, managedCandidates: [preferredPath, fallbackPath], searchPaths: searchPaths, currentExecutable: currentExecutable)
        if let existing = current.path { return (existing, nil) }
        guard let exe = currentExecutable else { return (nil, L("Could not locate StayLid executable.", "无法定位 StayLid 可执行文件。")) }
        let fm = FileManager.default, target: String
        if fm.isWritableFile(atPath: (preferredPath as NSString).deletingLastPathComponent) {
            target = preferredPath
        } else {
            do { try fm.createDirectory(atPath: (fallbackPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755]) }
            catch { return (nil, error.localizedDescription) }
            target = fallbackPath
        }
        do {
            try fm.createSymbolicLink(atPath: target, withDestinationPath: exe)
            guard let identity = fileIdentityString(symlinkAt: target) else { return (nil, L("Could not verify created CLI link.", "无法校验已创建的命令行链接。")) }
            defaults.set(target, forKey: managedPathKey); defaults.set(exe, forKey: managedDestinationKey); defaults.set(identity, forKey: managedIdentityKey)
            return (target, nil)
        } catch { return (nil, error.localizedDescription) }
    }

    static func uninstall(defaults: UserDefaults = UserDefaults.standard, managedCandidates: [String] = managedCandidates) {
        guard let path = defaults.string(forKey: managedPathKey), managedCandidates.contains(path),
              let dest = defaults.string(forKey: managedDestinationKey),
              let storedID = defaults.string(forKey: managedIdentityKey), !storedID.isEmpty else { return }
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return }
        let dirFD = Darwin.open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return }
        defer { Darwin.close(dirFD) }
        var parentStat = stat(), linkStat = stat(), linkBuf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = Darwin.readlinkat(dirFD, name, &linkBuf, Int(PATH_MAX))
        guard Darwin.fstat(dirFD, &parentStat) == 0, (parentStat.st_mode & S_IFMT) == S_IFDIR,
              Darwin.fstatat(dirFD, name, &linkStat, AT_SYMLINK_NOFOLLOW) == 0, (linkStat.st_mode & S_IFMT) == S_IFLNK,
              n > 0 && n <= Int(PATH_MAX) else { return }
        linkBuf[n] = 0
        guard String(cString: linkBuf) == dest,
              formatSymlinkIdentity(link: linkStat, parent: parentStat) == storedID,
              Darwin.unlinkat(dirFD, name, 0) == 0 else { return }
        defaults.removeObject(forKey: managedPathKey); defaults.removeObject(forKey: managedDestinationKey); defaults.removeObject(forKey: managedIdentityKey)
    }
}

enum CLIClient {
    final class PIDWatcher {
        private var queue: Int32; private let pid: pid_t, interruptFD: Int32?

        private static func identity(_ pid: pid_t) -> ProcessIdentity? {
            guard pid != getpid(), let id = ProcessIdentity.live(pid), id.uid == getuid() else { return nil }
            return id
        }

        init?(_ pid: pid_t, interruptFD: Int32? = nil) {
            guard pid > 1, let before = Self.identity(pid) else { return nil }
            let fd = kqueue()
            guard fd >= 0 else { return nil }
            var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
            guard CLIProtocol.setCloexec(fd), CLIProtocol.keventEINTR(fd, &change) == 0,
                  let after = Self.identity(pid), before == after else { Darwin.close(fd); return nil }
            if let ifd = interruptFD, ifd >= 0 {
                var sigEv = kevent(ident: UInt(ifd), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
                guard CLIProtocol.keventEINTR(fd, &sigEv) == 0 else { Darwin.close(fd); return nil }
            }
            self.queue = fd; self.pid = pid; self.interruptFD = interruptFD
        }

        func waitOutcome(timeoutSeconds: Int? = nil) -> ProcessScopeWatcher.WaitOutcome {
            guard queue >= 0 else { return .error }
            while true {
                var event = kevent(), timeout = timespec(tv_sec: timeoutSeconds ?? 0, tv_nsec: 0)
                let count = withUnsafePointer(to: &timeout) { kevent(queue, nil, 0, &event, 1, timeoutSeconds == nil ? nil : $0) }
                if count < 0 && errno == EINTR { continue }
                guard count == 1 else { return .error }
                if let ifd = interruptFD, ifd >= 0, event.filter == Int16(EVFILT_READ), event.ident == UInt(ifd) {
                    var sig: Int32 = 0
                    let n = withUnsafeMutableBytes(of: &sig) { Darwin.read(ifd, $0.baseAddress!, $0.count) }
                    return .interrupted(n == MemoryLayout<Int32>.size ? sig : 0)
                }
                let ok = event.ident == UInt(pid) && event.filter == Int16(EVFILT_PROC)
                    && (event.flags & UInt16(EV_ERROR)) == 0 && (event.fflags & UInt32(NOTE_EXIT)) != 0
                return ok ? .completed : .error
            }
        }

        func wait(timeoutSeconds: Int? = nil) -> Bool { waitOutcome(timeoutSeconds: timeoutSeconds) == .completed }
        func close() { guard queue >= 0 else { return }; Darwin.close(queue); queue = -1 }
        deinit { close() }
    }

    enum WatchScope: Equatable { case pid(pid_t), tree(pid_t), pgid(pid_t) }
    struct WatchConfig: Equatable { let scope: WatchScope; let label: String; let lingerRaw: String? }

    static let watchUsageLine = "Usage: staylid watch (<pid> [--tree] | --tree <pid> | --pgid <pgid>) [--label NAME] [--linger DUR|0]"

    static func parseWatchArgs(_ args: [String]) -> WatchConfig? {
        guard !args.isEmpty else { return nil }
        var wantTree = false, positionalPID: pid_t?, pgidVal: pid_t?, customLabel: String?, rawLinger: String?, idx = 0
        while idx < args.count {
            let a = args[idx]
            switch a {
            case "--tree":
                guard !wantTree, pgidVal == nil else { return nil }; wantTree = true; idx += 1
            case "--pgid":
                guard pgidVal == nil, !wantTree, positionalPID == nil, idx + 1 < args.count, let p = Int32(args[idx + 1]), p > 1 else { return nil }
                pgidVal = p; idx += 2
            case "--label":
                guard customLabel == nil, idx + 1 < args.count, !args[idx + 1].hasPrefix("--") else { return nil }
                customLabel = args[idx + 1]; idx += 2
            case "--linger":
                guard rawLinger == nil, idx + 1 < args.count else { return nil }
                rawLinger = args[idx + 1]; idx += 2
            default:
                if a.hasPrefix("-") { return nil }
                guard pgidVal == nil, positionalPID == nil, let p = Int32(a), p > 1 else { return nil }
                positionalPID = p; idx += 1
            }
        }
        if let pg = pgidVal {
            guard !wantTree, positionalPID == nil else { return nil }
            return WatchConfig(scope: .pgid(pg), label: customLabel ?? "pgid \(pg)", lingerRaw: rawLinger)
        }
        guard let pid = positionalPID else { return nil }
        return wantTree
            ? WatchConfig(scope: .tree(pid), label: customLabel ?? "tree \(pid)", lingerRaw: rawLinger)
            : WatchConfig(scope: .pid(pid), label: customLabel ?? "pid \(pid)", lingerRaw: rawLinger)
    }

    private static func exitCode(for outcome: ProcessScopeWatcher.WaitOutcome) -> Int32 {
        switch outcome {
        case .completed: return 0
        case .interrupted(let sig): return sig > 0 ? (128 + sig) : 1
        case .error: return 1
        }
    }

    static func runWatch(
        config: WatchConfig, socketPath: String = CLIProtocol.defaultSocketPath, launchIfNeeded: Bool = true,
        maxTrackedPIDs: Int = ProcessScopeWatcher.defaultMaxTrackedPIDs, pollIntervalMs: Int = ProcessScopeWatcher.defaultPollIntervalMs,
        interruptFD: Int32? = nil, hooks: ProcessScopeWatcher.Hooks = .live,
        onLeaseAcquired: (() -> Void)? = nil, onCoverageWarning: ((String) -> Void)? = nil
    ) -> Int32 {
        guard resolveLingerArg(config.lingerRaw) != nil else { fputs("Invalid --linger duration (allowed: 0..10m)\n", stderr); return 2 }
        var warningEmitted = false
        let emitWarning: (String) -> Void = { reason in
            guard !warningEmitted else { return }
            warningEmitted = true
            fputs("Warning: StayLid watch coverage is incomplete (\(reason)). For detached workers, use a cooperative 'staylid lease' or run a supervisor that waits for them.\n", stderr)
            onCoverageWarning?(reason)
        }
        if case .pid(let pid) = config.scope {
            guard let watcher = PIDWatcher(pid, interruptFD: interruptFD) else { fputs("Cannot watch the specified process.\n", stderr); return 1 }
            defer { watcher.close() }
            guard let fd = (launchIfNeeded ? connectOrLaunchApp(socketPath: socketPath) : connect(socketPath: socketPath)) else { fputs("Could not connect to StayLid.\n", stderr); return 1 }
            defer { Darwin.close(fd) }
            guard CLIProtocol.writeLine(fd: fd, "HOLD2 0 \(StayLidCore.sanitizeLeaseLabel(config.label))"),
                  let reply = CLIProtocol.readLine(fd: fd, timeoutMs: 8000), reply.hasPrefix("OK LEASE ") else {
                fputs("StayLid rejected lease.\n", stderr); return 1
            }
            onLeaseAcquired?()
            return exitCode(for: watcher.waitOutcome())
        }
        let (mode, errMsg): (ProcessScopeWatcher.Mode, String)
        switch config.scope {
        case .tree(let rootPID): (mode, errMsg) = (.tree(rootPID), "Cannot watch process tree for PID \(rootPID).\n")
        case .pgid(let targetPGID): (mode, errMsg) = (.pgid(targetPGID), "Cannot watch process group \(targetPGID) (no live same-user members found).\n")
        case .pid: return 1
        }
        guard let watcher = ProcessScopeWatcher(mode: mode, maxTrackedPIDs: maxTrackedPIDs, pollIntervalMs: pollIntervalMs,
                                                interruptFD: interruptFD, hooks: hooks, onCoverageIncomplete: emitWarning) else {
            fputs(errMsg, stderr); return 1
        }
        defer { watcher.close() }
        return runScopeWatchWithLease(watcher: watcher, label: config.label, socketPath: socketPath, launchIfNeeded: launchIfNeeded, onLeaseAcquired: onLeaseAcquired, emitWarning: emitWarning)
    }

    private static func runScopeWatchWithLease(
        watcher: ProcessScopeWatcher, label: String, socketPath: String, launchIfNeeded: Bool,
        onLeaseAcquired: (() -> Void)?, emitWarning: @escaping (String) -> Void
    ) -> Int32 {
        guard let fd = (launchIfNeeded ? connectOrLaunchApp(socketPath: socketPath) : connect(socketPath: socketPath)) else { fputs("Could not connect to StayLid.\n", stderr); return 1 }
        defer { Darwin.close(fd) }
        let initialIncomplete = watcher.coverageIncomplete
        guard CLIProtocol.writeLine(fd: fd, "HOLD2 WATCH \(initialIncomplete ? 1 : 0) \(StayLidCore.sanitizeLeaseLabel(label))"),
              let reply = CLIProtocol.readLine(fd: fd, timeoutMs: 8000), reply.hasPrefix("OK LEASE ") else {
            fputs("StayLid rejected lease.\n", stderr); return 1
        }
        var lateSent = initialIncomplete, coverageDeliveryFailed = false
        watcher.onCoverageIncomplete = { reason in
            emitWarning(reason)
            guard !lateSent else { return }
            lateSent = true
            if !(CLIProtocol.writeLine(fd: fd, "COVERAGE_INCOMPLETE", timeoutMs: 250) && CLIProtocol.readLine(fd: fd, timeoutMs: 1000) == "OK COVERAGE_INCOMPLETE") {
                coverageDeliveryFailed = true
            }
        }
        onLeaseAcquired?()
        let leaseIsLive = {
            guard !coverageDeliveryFailed else { return false }
            var byte: UInt8 = 0, result: Int
            repeat { result = Darwin.recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) } while result < 0 && errno == EINTR
            return result < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
        }
        return exitCode(for: watcher.wait(while: leaseIsLive))
    }

    static var appBundleURL: URL? {
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main.bundleURL }
        guard let resolved = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let candidate = resolved.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return candidate.pathExtension == "app" ? candidate : nil
    }

    static func connect(socketPath: String = CLIProtocol.defaultSocketPath) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard CLIProtocol.configureSocket(fd), let sa = CLIProtocol.makeSockAddr(path: socketPath) else { close(fd); return nil }
        var addr = sa.0
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, sa.1) } }
        if rc != 0 {
            guard errno == EINPROGRESS else { close(fd); return nil }
            var ev = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0), err: Int32 = 0, sz = socklen_t(MemoryLayout<Int32>.size)
            guard Darwin.poll(&ev, 1, 1000) == 1, getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &sz) == 0, err == 0 else { close(fd); return nil }
        }
        guard CLIProtocol.peerMatchesCurrentUID(fd: fd) else { close(fd); return nil }
        return fd
    }

    private static func connectOrLaunchApp(socketPath: String = CLIProtocol.defaultSocketPath) -> Int32? {
        if let fd = connect(socketPath: socketPath) { return fd }
        guard let bundlePath = appBundleURL?.path, run("/usr/bin/open", ["-g", "-a", bundlePath]).status == 0 else { return nil }
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            if let fd = connect(socketPath: socketPath) { return fd }
        }
        return nil
    }

    enum OneShotReply: Equatable { case reply(String), notRunning, protocolError }

    static func sendOneShotDetailed(_ command: String, socketPath: String = CLIProtocol.defaultSocketPath, launchIfNeeded: Bool = true, timeoutMs: Int32 = 3000) -> OneShotReply {
        guard let fd = (launchIfNeeded ? connectOrLaunchApp(socketPath: socketPath) : connect(socketPath: socketPath)) else { return .notRunning }
        defer { close(fd) }
        guard CLIProtocol.writeLine(fd: fd, command),
              let line = CLIProtocol.readLine(fd: fd, maxBytes: CLIProtocol.maxReplyBytes, timeoutMs: timeoutMs) else { return .protocolError }
        return .reply(line)
    }

    static func sendOneShot(_ command: String, socketPath: String = CLIProtocol.defaultSocketPath, launchIfNeeded: Bool = true, timeoutMs: Int32 = 3000) -> String? {
        if case .reply(let line) = sendOneShotDetailed(command, socketPath: socketPath, launchIfNeeded: launchIfNeeded, timeoutMs: timeoutMs) { return line }
        return nil
    }

    static func resolveLingerArg(_ raw: String?) -> Int? {
        let candidate = raw ?? ProcessInfo.processInfo.environment["STAYLID_LINGER"]
        guard let str = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else { return -1 }
        return StayLidCore.parseDurationSeconds(str, maxSeconds: Int(StayLidState.maxCliLingerSeconds))
    }

    static let execHelperFlag = "--staylid-exec-helper"
    private struct SupervisedSignalEvent { var sig: Int32; var senderPID: pid_t; var childInForegroundGroup: Int32 }
    private static var supervisedSignalWriteFD: sig_atomic_t = -1
    private static var supervisedChildInForegroundGroup: sig_atomic_t = 0
    private static let supervisedLock = NSLock()
    private static let supervisedSignalHandler: @convention(c) (Int32, UnsafeMutablePointer<__siginfo>?, UnsafeMutableRawPointer?) -> Void = { sig, info, _ in
        let wfd = CLIClient.supervisedSignalWriteFD
        guard wfd >= 0 else { return }
        var ev = SupervisedSignalEvent(sig: sig, senderPID: info?.pointee.si_pid ?? -1, childInForegroundGroup: CLIClient.supervisedChildInForegroundGroup)
        _ = withUnsafeBytes(of: &ev) { Darwin.write(wfd, $0.baseAddress, $0.count) }
    }

    static func injectSupervisedSignalForTesting(_ sig: Int32, senderPID: pid_t) {
        var info = __siginfo(); info.si_signo = sig; info.si_pid = senderPID
        supervisedSignalHandler(sig, &info, nil)
    }

    private static func currentExecutablePath() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buf = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buf, &size) == 0 {
                let raw = String(cString: buf)
                var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
                return realpath(raw, &resolved) != nil ? String(cString: resolved) : raw
            }
        }
        return Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? Bundle.main.executablePath
    }

    private static func writeExecError(_ errCode: Int32, to fd: Int32) {
        var err = errCode == 0 ? EACCES : errCode
        let total = MemoryLayout<Int32>.size
        withUnsafeBytes(of: &err) { raw in
            var written = 0
            while written < total {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: written), total - written)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                written += n
            }
        }
    }

    private static func moveFDAboveStdio(_ fd: inout Int32) {
        if fd < 3 {
            let moved = fcntl(fd, F_DUPFD_CLOEXEC, 3)
            if moved >= 0 { close(fd); fd = moved }
        } else {
            CLIProtocol.setCloexec(fd)
        }
    }

    static func runExecHelper() -> Never {
        let args = CommandLine.arguments
        guard args.count >= 4, let errFD = Int32(args[2]), errFD >= 0, let gateFD = Int32(args[3]), gateFD >= 0 else { _exit(126) }
        func failHelper(_ err: Int32, exitCode: Int32 = 126) -> Never {
            writeExecError(err, to: errFD); _ = close(gateFD); _ = close(errFD); _exit(exitCode)
        }
        guard args.count >= 6, args[1] == execHelperFlag, args[4] == "--" else { failHelper(EINVAL) }
        guard CLIProtocol.setCloexec(errFD), CLIProtocol.setCloexec(gateFD) else { failHelper(errno) }
        var ack: UInt8 = 0
        while true {
            let n = Darwin.read(gateFD, &ack, 1)
            if n == 1 { break }
            if n < 0 && errno == EINTR { continue }
            _ = close(gateFD); _ = close(errFD); _exit(0)
        }
        _ = close(gateFD)
        var cArgs: [UnsafeMutablePointer<CChar>?] = args[5...].map { strdup($0) }
        cArgs.append(nil)
        guard let file = cArgs[0] else { failHelper(ENOMEM) }
        _ = Darwin.execvp(file, &cArgs)
        let err = errno
        failHelper(err, exitCode: err == ENOENT ? 127 : 126)
    }

    static func runSupervisedCommand(
        cmdArgs: [String], label: String, lingerSec: Int,
        socketPath: String = CLIProtocol.defaultSocketPath, launchIfNeeded: Bool = true,
        onBeforeSpawn: (() -> Void)? = nil, onAfterSpawnBeforeAck: ((pid_t) -> Void)? = nil, onChildStarted: ((pid_t) -> Void)? = nil
    ) -> Int32 {
        guard let cmdName = cmdArgs.first else { return 2 }
        guard let fd = (launchIfNeeded ? connectOrLaunchApp(socketPath: socketPath) : connect(socketPath: socketPath)) else {
            fputs("Could not connect to StayLid.\n", stderr); return 1
        }
        guard CLIProtocol.writeLine(fd: fd, "HOLD2 \(lingerSec) \(StayLidCore.sanitizeLeaseLabel(label))"),
              CLIProtocol.readLine(fd: fd, timeoutMs: 8000)?.hasPrefix("OK LEASE ") == true else {
            close(fd); fputs("StayLid did not grant an awake lease.\n", stderr); return 1
        }
        guard let launcherPath = currentExecutablePath() else {
            fputs("Could not resolve StayLid launcher path.\n", stderr); close(fd); return 126
        }

        supervisedLock.lock(); defer { supervisedLock.unlock() }
        var sigPipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&sigPipe) == 0 else { fputs("Could not create signal pipe: \(String(cString: strerror(errno)))\n", stderr); close(fd); return 1 }
        for pfd in sigPipe { CLIProtocol.setCloexec(pfd); CLIProtocol.setNonblock(pfd) }

        let forwardedSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP, SIGQUIT]
        var savedActions: [(Int32, sigaction)] = [], savedChldAction: sigaction?
        do {
            var oldChld = sigaction(), dflChld = sigaction()
            dflChld.__sigaction_u.__sa_handler = SIG_DFL; sigemptyset(&dflChld.sa_mask); dflChld.sa_flags = 0
            if sigaction(SIGCHLD, &dflChld, &oldChld) == 0 { savedChldAction = oldChld }
        }
        supervisedChildInForegroundGroup = 0; supervisedSignalWriteFD = sigPipe[1]
        for sig in forwardedSignals {
            var oldAct = sigaction()
            guard sigaction(sig, nil, &oldAct) == 0 else { continue }
            if (oldAct.sa_flags & SA_SIGINFO) == 0 && unsafeBitCast(oldAct.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { continue }
            var newAct = sigaction()
            newAct.__sigaction_u.__sa_sigaction = supervisedSignalHandler; sigemptyset(&newAct.sa_mask); newAct.sa_flags = SA_SIGINFO
            if sigaction(sig, &newAct, &oldAct) == 0 { savedActions.append((sig, oldAct)) }
        }
        defer {
            for (sig, var oldAct) in savedActions { _ = sigaction(sig, &oldAct, nil) }
            if var oldChld = savedChldAction { _ = sigaction(SIGCHLD, &oldChld, nil) }
            supervisedChildInForegroundGroup = 0; supervisedSignalWriteFD = -1
            if sigPipe[1] >= 0 { close(sigPipe[1]) }; if sigPipe[0] >= 0 { close(sigPipe[0]) }
        }

        var sigBuf = [UInt8](), sigEventSize = MemoryLayout<SupervisedSignalEvent>.size
        func readPendingSignals() -> [SupervisedSignalEvent] {
            var chunk = [UInt8](repeating: 0, count: 64)
            while true {
                let n = Darwin.read(sigPipe[0], &chunk, chunk.count)
                if n > 0 { sigBuf.append(contentsOf: chunk[0..<n]) }
                else if n < 0 && errno == EINTR { continue }
                else { break }
            }
            var out: [SupervisedSignalEvent] = []
            while sigBuf.count >= sigEventSize {
                var ev = SupervisedSignalEvent(sig: 0, senderPID: 0, childInForegroundGroup: 0)
                withUnsafeMutableBytes(of: &ev) { dst in _ = sigBuf.withUnsafeBytes { memcpy(dst.baseAddress!, $0.baseAddress!, sigEventSize) } }
                sigBuf.removeFirst(sigEventSize); out.append(ev)
            }
            return out
        }

        onBeforeSpawn?()
        if let first = readPendingSignals().first { close(fd); return first.sig > 0 ? (128 + first.sig) : 1 }

        var errPipe: [Int32] = [-1, -1], gatePipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&errPipe) == 0 else { fputs("Could not create error pipe: \(String(cString: strerror(errno)))\n", stderr); close(fd); return 1 }
        guard Darwin.pipe(&gatePipe) == 0 else {
            fputs("Could not create launch gate pipe: \(String(cString: strerror(errno)))\n", stderr)
            close(errPipe[0]); close(errPipe[1]); close(fd); return 1
        }
        var errReadFD = errPipe[0], errWriteFD = errPipe[1], gateReadFD = gatePipe[0], gateWriteFD = gatePipe[1]
        defer {
            for pfd in [errReadFD, errWriteFD, gateReadFD, gateWriteFD] where pfd >= 0 { close(pfd) }
        }
        CLIProtocol.setCloexec(errReadFD); CLIProtocol.setNonblock(errReadFD)
        moveFDAboveStdio(&errWriteFD)
        CLIProtocol.setCloexec(gateWriteFD)
        guard fcntl(gateWriteFD, F_SETNOSIGPIPE, 1) == 0 else { close(fd); return 1 }
        moveFDAboveStdio(&gateReadFD)

        var fileActions: posix_spawn_file_actions_t? = nil, spawnAttr: posix_spawnattr_t? = nil
        guard posix_spawn_file_actions_init(&fileActions) == 0 else { fputs("Could not initialize spawn file actions.\n", stderr); close(fd); return 1 }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        guard posix_spawn_file_actions_addinherit_np(&fileActions, errWriteFD) == 0,
              posix_spawn_file_actions_addinherit_np(&fileActions, gateReadFD) == 0 else {
            fputs("Could not configure spawn pipe inheritance.\n", stderr); close(fd); return 1
        }
        guard posix_spawnattr_init(&spawnAttr) == 0 else { fputs("Could not initialize spawn attributes.\n", stderr); close(fd); return 1 }
        defer { posix_spawnattr_destroy(&spawnAttr) }
        var childSigMask = sigset_t()
        _ = pthread_sigmask(SIG_SETMASK, nil, &childSigMask)
        for sig in forwardedSignals { _ = sigdelset(&childSigMask, sig) }
        guard posix_spawnattr_setsigmask(&spawnAttr, &childSigMask) == 0,
              posix_spawnattr_setflags(&spawnAttr, Int16(POSIX_SPAWN_SETSIGMASK)) == 0 else {
            fputs("Could not configure spawn signal mask.\n", stderr); close(fd); return 1
        }

        let helperArgv = [launcherPath, execHelperFlag, String(errWriteFD), String(gateReadFD), "--"] + cmdArgs
        var cArgv: [UnsafeMutablePointer<CChar>?] = helperArgv.map { strdup($0) }; cArgv.append(nil)
        defer { for ptr in cArgv { if let p = ptr { free(p) } } }

        var childPID: pid_t = 0
        let spawnErr = posix_spawn(&childPID, launcherPath, &fileActions, &spawnAttr, &cArgv, _staylidGetEnviron().pointee)
        close(errWriteFD); errWriteFD = -1; close(gateReadFD); gateReadFD = -1
        if spawnErr != 0 || childPID <= 1 {
            let err = spawnErr != 0 ? spawnErr : EACCES
            fputs("Could not execute \(cmdName): \(String(cString: strerror(err)))\n", stderr); close(fd)
            return err == ENOENT ? 127 : 126
        }
        if Darwin.getpgid(childPID) == Darwin.getpgrp() { supervisedChildInForegroundGroup = 1 }
        onAfterSpawnBeforeAck?(childPID)

        if let first = readPendingSignals().first {
            close(gateWriteFD); gateWriteFD = -1
            var st: Int32 = 0
            while waitpid(childPID, &st, 0) < 0 && errno == EINTR {}
            supervisedChildInForegroundGroup = 0; close(fd)
            return first.sig > 0 ? (128 + first.sig) : 1
        }

        var ackByte: UInt8 = 1, gateAcknowledged = false
        while true {
            let wn = Darwin.write(gateWriteFD, &ackByte, 1)
            if wn < 0 && errno == EINTR { continue }
            gateAcknowledged = wn == 1; break
        }
        close(gateWriteFD); gateWriteFD = -1

        var kq = kqueue()
        defer { if kq >= 0 { close(kq) } }
        if kq >= 0 {
            CLIProtocol.setCloexec(kq)
            var changes = [
                Darwin.kevent(ident: UInt(sigPipe[0]), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil),
                Darwin.kevent(ident: UInt(errReadFD), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil),
                Darwin.kevent(ident: UInt(childPID), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
            ]
            var zero = timespec(tv_sec: 0, tv_nsec: 0)
            if kevent(kq, &changes, Int32(changes.count), nil, 0, &zero) != 0 { close(kq); kq = -1 }
        }

        var activeChildPID = childPID, execPipeOpen = true, execErrBuf = [UInt8](), execConfirmed = false
        var childReaped = false, waitFailed = false, childStatus: Int32 = 0, notifiedChildStarted = false

        func reapIfExited() {
            guard !childReaped, activeChildPID > 1 else { return }
            while true {
                var st: Int32 = 0
                let r = waitpid(activeChildPID, &st, WNOHANG)
                if r == 0 { return }
                if r < 0 && errno == EINTR { continue }
                if r == activeChildPID { childStatus = st } else { waitFailed = true }
                childReaped = true; supervisedChildInForegroundGroup = 0; activeChildPID = 0; return
            }
        }
        func drainErrPipe() {
            guard execPipeOpen, errReadFD >= 0 else { return }
            var chunk = [UInt8](repeating: 0, count: 16)
            while execPipeOpen {
                let n = Darwin.read(errReadFD, &chunk, chunk.count)
                if n > 0 { execErrBuf.append(contentsOf: chunk[0..<n]) }
                else if n == 0 { execPipeOpen = false; close(errReadFD); errReadFD = -1; if execErrBuf.isEmpty { execConfirmed = true } }
                else if errno == EINTR { continue }
                else if errno == EAGAIN || errno == EWOULDBLOCK { break }
                else { execPipeOpen = false; close(errReadFD); errReadFD = -1 }
            }
        }
        func forwardPendingSignals() {
            for ev in readPendingSignals() {
                reapIfExited(); guard !childReaped, activeChildPID > 1 else { break }
                let dedup = (ev.sig == SIGINT || ev.sig == SIGQUIT) && ev.senderPID == 0
                    && ev.childInForegroundGroup != 0 && Darwin.getpgid(activeChildPID) == Darwin.getpgrp()
                if !dedup { _ = Darwin.kill(activeChildPID, ev.sig) }
            }
        }

        var kqEvents = [Darwin.kevent](repeating: Darwin.kevent(), count: 4)
        while !(childReaped && !execPipeOpen) {
            drainErrPipe(); reapIfExited(); if waitFailed { break }
            if gateAcknowledged && execConfirmed && !notifiedChildStarted && !childReaped && activeChildPID > 1 {
                notifiedChildStarted = true; onChildStarted?(activeChildPID)
            }
            forwardPendingSignals(); reapIfExited()
            if waitFailed || (childReaped && !execPipeOpen) { break }
            if kq >= 0 {
                if kevent(kq, nil, 0, &kqEvents, Int32(kqEvents.count), nil) < 0 && errno != EINTR { close(kq); kq = -1 }
            } else {
                var pfds = [pollfd(fd: sigPipe[0], events: Int16(POLLIN), revents: 0)]
                if execPipeOpen && errReadFD >= 0 { pfds.append(pollfd(fd: errReadFD, events: Int16(POLLIN), revents: 0)) }
                _ = Darwin.poll(&pfds, nfds_t(pfds.count), 10)
            }
        }

        if waitFailed { close(fd); return 1 }
        if execErrBuf.count >= MemoryLayout<Int32>.size {
            var execErrno: Int32 = EACCES
            withUnsafeMutableBytes(of: &execErrno) { dst in _ = execErrBuf.withUnsafeBytes { memcpy(dst.baseAddress!, $0.baseAddress!, MemoryLayout<Int32>.size) } }
            fputs("Could not execute \(cmdName): \(String(cString: strerror(execErrno)))\n", stderr); close(fd)
            return execErrno == ENOENT ? 127 : 126
        }
        let wStatus = childStatus & 0x7f
        if gateAcknowledged && execConfirmed && wStatus == 0 {
            _ = CLIProtocol.writeLine(fd: fd, "RELEASE"); _ = CLIProtocol.readLine(fd: fd, timeoutMs: 1000); close(fd)
            return (childStatus >> 8) & 0xff
        }
        close(fd)
        return (wStatus != 0 && wStatus != 0x7f) ? (128 + wStatus) : 1
    }

    private static func usage() -> String {
        """
        StayLid CLI — Keep your MacBook running safely with the lid closed

        Usage:
          staylid status [--json]                                  Show current StayLid state
          staylid on [duration | --until-open]                     Turn on (e.g. 30m, 2h, 90, or --until-open)
          staylid off [--if-idle]                                  Turn off (or exit 3 with --if-idle if held)
          staylid toggle                                           Toggle StayLid on/off
          staylid dim                                              Dim built-in display now while staying awake
          staylid run [--label NAME] [--linger DUR|0] -- <cmd>     Hold awake while <cmd> runs, then release
          staylid watch <pid> [--label NAME] [--linger DUR|0]      Hold awake until <pid> exits (0s grace; unknown exit cause)
          staylid watch --tree <pid> [--label NAME] [--linger DUR|0]
                                                                   Best-effort descendant tree watch (same-UID, 256-PID cap, 0s grace)
          staylid watch --pgid <pgid> [--label NAME] [--linger DUR|0]
                                                                   Best-effort process-group watch (same-UID, 256-PID cap, 0s grace;
                                                                   processes calling setsid/setpgid leave group — use 'lease'/'run'
                                                                   for detached workers)
          staylid lease acquire [--key|--id ID] [--label NAME]     Acquire incarnation-scoped dual-expiry lease
                                [--ttl DUR] [--max-ttl DUR]
                                [--pid PID] [--linger DUR|0]
                                [--if-running] [--quiet] [--json]
          staylid lease renew   --key|--id ID --incarnation|--token TOK [--ttl DUR] [--if-running] [--quiet] [--json]
          staylid lease release --key|--id ID --incarnation|--token TOK [--linger DUR|0] [--quiet] [--json]
          staylid lease list    [--json]                           List active leases
          staylid wake --at <ISO8601> [--hold 5m] [--label NAME] [--json]
                                                                   Schedule RTC wake (plugged-in by default; admin prompt unless passwordless wake is on;
                                                                   explicit TZ required, horizon +2m..+30d, hold 1m..60m, max 8/UID)
          staylid wake --in <dur>     [--hold 5m] [--label NAME] [--json]
                                                                   Schedule RTC wake after <dur> (e.g. 4h30m, 2d; plugged-in by default)
          staylid wake list           [--json]                     List scheduled wakes (reconciled with OS events)
          staylid wake cancel <id | --all> [--json]                Cancel one or all scheduled wakes for this user
          staylid version                                          Print StayLid version

        Scheduled Wake Readiness Limits:
          - FileVault full shutdown (poweron): stops at pre-boot unlock; StayLid.app cannot run until unlock.
          - Logged-out session (LoginWindow): hardware wake occurs, but no user-session StayLid.app runs.
          - Locked logged-in session: user processes run, but Touch ID / unlocked-only Keychain & GUI prompts are
            unavailable; Wi-Fi/VPN reconnect typically adds 3-15s delay.
          - Plugged-in by default: declines on battery unless "Only while plugged in" is off in Settings (then: starts only at normal/fair heat and above your chosen battery floor [10/20/30/50%, or Low-Battery Pause if higher]; --hold is the handoff window — if no task takes over, the Mac sleeps when it ends; a task holding a StayLid lease runs until it finishes, its lease expires, or your battery/thermal stop condition is met). Always declines on unknown power.
        """
    }

    enum WakeCommand: Equatable {
        case schedule(targetEpochSec: Int64, holdSec: Int, label: String, json: Bool)
        case list(json: Bool)
        case cancel(id: String?, all: Bool, json: Bool)
    }

    static let wakeUsageLine = "Usage: staylid wake (--at <ISO8601> | --in <dur>) [--hold 5m] [--label NAME] [--json] | staylid wake list [--json] | staylid wake cancel (<id> | --all) [--json]"

    static func parseWakeArgs(_ args: [String], nowEpochSec: Int64 = Int64(Date().timeIntervalSince1970)) -> WakeCommand? {
        guard let first = args.first else { return nil }
        let lowerFirst = first.lowercased()
        if lowerFirst == "list" {
            var wantJSON = false
            for a in args.dropFirst() { if a == "--json" && !wantJSON { wantJSON = true } else { return nil } }
            return .list(json: wantJSON)
        }
        if lowerFirst == "cancel" {
            var id: String?, all = false, wantJSON = false
            for a in args.dropFirst() {
                if a == "--all" { guard !all && id == nil else { return nil }; all = true }
                else if a == "--json" { guard !wantJSON else { return nil }; wantJSON = true }
                else if a.hasPrefix("-") { return nil }
                else { guard !all && id == nil && ScheduledWakeStore.isValidWakeID(a) else { return nil }; id = a }
            }
            return (all || id != nil) ? .cancel(id: id, all: all, json: wantJSON) : nil
        }
        var atRaw: String?, inRaw: String?, holdRaw: String?, labelRaw: String?, wantJSON = false, i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--at": guard atRaw == nil, inRaw == nil, i + 1 < args.count else { return nil }; atRaw = args[i + 1]; i += 2
            case "--in": guard inRaw == nil, atRaw == nil, i + 1 < args.count else { return nil }; inRaw = args[i + 1]; i += 2
            case "--hold": guard holdRaw == nil, i + 1 < args.count else { return nil }; holdRaw = args[i + 1]; i += 2
            case "--label": guard labelRaw == nil, i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return nil }; labelRaw = args[i + 1]; i += 2
            case "--json": guard !wantJSON else { return nil }; wantJSON = true; i += 1
            default: return nil
            }
        }
        let targetEpoch: Int64
        if let atStr = atRaw {
            guard let parsed = ScheduledWakeStore.parseStrictISO8601(atStr) else { return nil }; targetEpoch = parsed
        } else if let inStr = inRaw {
            guard let dur = ScheduledWakeStore.parseWakeDurationSeconds(inStr, maxSeconds: ScheduledWakeStore.maxHorizonSec) else { return nil }
            let (sum, ov) = nowEpochSec.addingReportingOverflow(dur); guard !ov else { return nil }; targetEpoch = sum
        } else { return nil }
        let (delta, subOv) = targetEpoch.subtractingReportingOverflow(nowEpochSec)
        guard !subOv, delta >= ScheduledWakeStore.minHorizonSec && delta <= ScheduledWakeStore.maxHorizonSec else { return nil }
        let holdSec: Int
        if let hStr = holdRaw {
            guard let parsed = StayLidCore.parseDurationSeconds(hStr, maxSeconds: ScheduledWakeStore.maxHoldSec + 1),
                  (ScheduledWakeStore.minHoldSec...ScheduledWakeStore.maxHoldSec).contains(parsed) else { return nil }
            holdSec = parsed
        } else { holdSec = ScheduledWakeStore.defaultHoldSec }
        return .schedule(targetEpochSec: targetEpoch, holdSec: holdSec, label: StayLidCore.sanitizeLeaseLabel(labelRaw ?? "wake"), json: wantJSON)
    }

    static func classifyWakeListReply(_ reply: String, wantJSON: Bool) -> (ok: Bool, output: String) {
        guard wantJSON else { return (reply.hasPrefix("OK "), reply) }
        guard let data = reply.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [Any] else {
            return (false, #"{"error":"malformed_reply","ok":false}"#)
        }
        return (true, reply)
    }

    static func classifyWakeMutationReply(_ reply: String, wantJSON: Bool) -> (ok: Bool, output: String) {
        guard wantJSON else { return (reply.hasPrefix("OK "), reply) }
        guard let data = reply.data(using: .utf8), let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (false, #"{"error":"malformed_reply","ok":false}"#)
        }
        return (dict["ok"] as? Bool == true, reply)
    }

    private static func runWakeOneShot(wire: String, launchIfNeeded: Bool, timeoutMs: Int32, wantJSON: Bool, isList: Bool) -> Never {
        switch sendOneShotDetailed(wire, launchIfNeeded: launchIfNeeded, timeoutMs: timeoutMs) {
        case .notRunning:
            if wantJSON { print(isList ? #"{"error":"not_running","running":false}"# : #"{"error":"not_running","ok":false}"#) }
            else { fputs(launchIfNeeded ? "Could not connect to StayLid.\n" : "StayLid is not running.\n", stderr) }
            exit(1)
        case .protocolError:
            if wantJSON { print(#"{"error":"protocol_error","ok":false}"#) } else { fputs("Failed to read reply from StayLid.\n", stderr) }
            exit(1)
        case .reply(let reply):
            let res = isList ? classifyWakeListReply(reply, wantJSON: wantJSON) : classifyWakeMutationReply(reply, wantJSON: wantJSON)
            print(res.output); exit(res.ok ? 0 : 1)
        }
    }

    private static func runWakeSubcommand(_ args: [String]) -> Never {
        guard let cmd = parseWakeArgs(args) else {
            fputs("\(wakeUsageLine)\nConstraints: explicit ISO-8601 timezone required for --at; horizon +2m..+30d; --hold 1m..60m (default 5m).\n", stderr); exit(2)
        }
        switch cmd {
        case .list(let j): runWakeOneShot(wire: j ? "WAKE_LIST JSON" : "WAKE_LIST", launchIfNeeded: false, timeoutMs: 3000, wantJSON: j, isList: true)
        case .schedule(let ep, let hold, let lbl, let j): runWakeOneShot(wire: "WAKE_ADD epoch=\(ep) hold=\(hold)\(j ? " json=1" : "") -- \(lbl)", launchIfNeeded: true, timeoutMs: 65000, wantJSON: j, isList: false)
        case .cancel(let id, let all, let j): runWakeOneShot(wire: (all ? "WAKE_CANCEL all=1" : "WAKE_CANCEL id=\(id ?? "")") + (j ? " json=1" : ""), launchIfNeeded: false, timeoutMs: 65000, wantJSON: j, isList: false)
        }
    }

    private static func runOneShot(_ cmd: String, launchIfNeeded: Bool = true, requireOK: Bool = true, failMessage: String = "Could not connect to StayLid.", timeoutMs: Int32 = 3000) -> Never {
        guard let reply = sendOneShot(cmd, launchIfNeeded: launchIfNeeded, timeoutMs: timeoutMs) else { fputs("\(failMessage)\n", stderr); exit(1) }
        print(reply); exit(!requireOK || reply.hasPrefix("OK") ? 0 : 1)
    }

    private static func runLeaseMutation(_ wire: String, launchIfNeeded: Bool, timeoutMs: Int32 = 3000, quiet: Bool, wantJSON: Bool, failureMessage: String = "StayLid is not running.") -> Never {
        guard let reply = sendOneShot(wire, launchIfNeeded: launchIfNeeded, timeoutMs: timeoutMs) else {
            if !quiet {
                if wantJSON { print(#"{"error":"not_running","ok":false}"#) }
                else { fputs("\(failureMessage)\n", stderr) }
            }
            exit(1)
        }
        let ok = wantJSON ? reply.contains(#""ok":true"#) : reply.hasPrefix("OK ")
        if !quiet { print(reply) }
        exit(ok ? 0 : 1)
    }

    private static func runLeaseSubcommand(_ args: [String]) -> Never {
        guard let action = args.first?.lowercased() else {
            fputs("Usage: staylid lease <acquire|renew|release|list> [options]\n", stderr); exit(2)
        }
        let rest = Array(args.dropFirst())
        if action == "list" {
            var wantJSON = false
            for a in rest { if a == "--json" { wantJSON = true } else { fputs("Unknown option for lease list: \(a)\n", stderr); exit(2) } }
            guard let reply = sendOneShot(wantJSON ? "LEASE_LIST JSON" : "LEASE_LIST", launchIfNeeded: false) else {
                if wantJSON { print(#"{"error":"not_running","running":false}"#) } else { fputs("StayLid is not running.\n", stderr) }
                exit(1)
            }
            print(reply); exit(0)
        }
        guard ["acquire", "renew", "release"].contains(action) else {
            fputs("Unknown lease action: \(action) (expected: acquire, renew, release, list)\n", stderr); exit(2)
        }
        var key: String?, inc: String?, label: String?, rawTtl: String?, rawMaxTtl: String?, rawLinger: String?, pidVal: pid_t?
        var ifRunning = false, quiet = false, wantJSON = false, i = 0
        func nextVal(_ flag: String) -> String { guard i + 1 < rest.count else { fputs("Missing value for \(flag)\n", stderr); exit(2) }; i += 2; return rest[i - 1] }
        while i < rest.count {
            let a = rest[i]
            switch a {
            case "--key", "--id": key = nextVal(a)
            case "--incarnation" where action != "acquire", "--token" where action != "acquire": inc = nextVal(a)
            case "--label" where action == "acquire": label = nextVal(a)
            case "--ttl" where action != "release": rawTtl = nextVal(a)
            case "--max-ttl" where action == "acquire": rawMaxTtl = nextVal(a)
            case "--linger" where action != "renew": rawLinger = nextVal(a)
            case "--pid" where action == "acquire":
                guard i + 1 < rest.count, let p = Int32(rest[i + 1]), p > 1 else { fputs("Invalid --pid value\n", stderr); exit(2) }
                pidVal = p; i += 2
            case "--if-running" where action != "release": ifRunning = true; i += 1
            case "--quiet": quiet = true; i += 1
            case "--json": wantJSON = true; i += 1
            default: fputs("Unknown option for lease \(action): \(a)\n", stderr); exit(2)
            }
        }
        func parseTTL(_ r: String) -> Int {
            guard let p = StayLidCore.parseDurationSeconds(r, maxSeconds: Int(CLIServer.maxKeyedSlidingTTLSeconds)), Double(p) >= CLIServer.minKeyedTTLSeconds else {
                fputs("Invalid --ttl: \(r) (allowed: 30s..1h)\n", stderr); exit(2)
            }; return p
        }
        let jsonPart = wantJSON ? " json=1" : ""
        if action == "acquire" {
            let finalKey = key ?? CLIProtocol.randomHex(byteCount: 6, prefix: "lease-")
            guard StayLidCore.isValidLeaseKey(finalKey) else { fputs("Invalid lease key (allowed: 1-64 chars [A-Za-z0-9._:-])\n", stderr); exit(2) }
            let ttlSec = rawTtl.map(parseTTL) ?? Int(CLIServer.defaultKeyedTTLSeconds)
            let maxTtlSec: Int = rawMaxTtl.map { r in
                guard let p = StayLidCore.parseDurationSeconds(r, maxSeconds: Int(CLIServer.maxKeyedHardTTLSeconds)), p >= ttlSec else {
                    fputs("Invalid --max-ttl: \(r) (must be >= ttl and <= 4h)\n", stderr); exit(2)
                }; return p
            } ?? Int(CLIServer.maxKeyedHardTTLSeconds)
            guard let lingerSec = resolveLingerArg(rawLinger) else { fputs("Invalid --linger duration (allowed: 0..10m)\n", stderr); exit(2) }
            var pidPart = ""
            if let p = pidVal {
                guard let live = ProcessIdentity.live(p), live.uid == getuid() else { if !quiet { fputs("Cannot anchor lease to process \(p).\n", stderr) }; exit(1) }
                pidPart = " pid=\(p) pbirth=\(live.wireBirth)"
            }
            let wire = "LEASE_ACQUIRE key=\(finalKey) ttl=\(ttlSec) max_ttl=\(maxTtlSec) linger=\(lingerSec)\(pidPart)\(jsonPart) -- \(StayLidCore.sanitizeLeaseLabel(label ?? finalKey))"
            runLeaseMutation(wire, launchIfNeeded: !ifRunning, timeoutMs: 10000, quiet: quiet, wantJSON: wantJSON, failureMessage: "Could not connect to StayLid.")
        }
        guard let k = key, StayLidCore.isValidLeaseKey(k), let tok = inc, StayLidCore.isValidIncarnationToken(tok) else {
            let opt = action == "renew" ? "[--ttl <dur>]" : "[--linger <dur|0>]"
            fputs("Usage: staylid lease \(action) --key <id> --incarnation <tok> \(opt)\n", stderr); exit(2)
        }
        if action == "renew" {
            let ttlPart = rawTtl.map { " ttl=\(parseTTL($0))" } ?? ""
            runLeaseMutation("LEASE_RENEW key=\(k) incarnation=\(tok)\(ttlPart)\(jsonPart)", launchIfNeeded: false, quiet: quiet, wantJSON: wantJSON)
        }
        let lingerPart: String = rawLinger.map { r in
            guard let p = StayLidCore.parseDurationSeconds(r, maxSeconds: Int(StayLidState.maxCliLingerSeconds)) else {
                fputs("Invalid --linger: \(r) (allowed: 0..10m)\n", stderr); exit(2)
            }; return " linger=\(p)"
        } ?? ""
        runLeaseMutation("LEASE_RELEASE key=\(k) incarnation=\(tok)\(lingerPart)\(jsonPart)", launchIfNeeded: false, quiet: quiet, wantJSON: wantJSON)
    }

    static func main(arguments: [String] = CommandLine.arguments) -> Never {
        let args = Array(arguments.dropFirst())
        guard let sub = args.first?.lowercased() else { print(usage()); exit(0) }
        switch sub {
        case "help", "--help", "-h": print(usage()); exit(0)
        case "version", "--version", "-v":
            let v = (appBundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String })
                ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
            print("StayLid \(v)"); exit(0)
        case "status":
            let wantJSON = args.dropFirst().contains("--json")
            guard args.count <= 2 && (args.count < 2 || wantJSON) else { fputs("Usage: staylid status [--json]\n", stderr); exit(2) }
            if wantJSON {
                switch sendOneShotDetailed("STATUS JSON", launchIfNeeded: false) {
                case .notRunning: print(#"{"error":"not_running","running":false}"#); exit(1)
                case .protocolError: print(#"{"error":"protocol_error","running":true}"#); exit(1)
                case .reply(let reply):
                    guard let data = reply.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                        print(#"{"error":"malformed_reply","running":true}"#); exit(1)
                    }
                    print(reply); exit(0)
                }
            }
            runOneShot("STATUS", launchIfNeeded: false, requireOK: false, failMessage: "StayLid is not running.")
        case "on":
            var cmd = "ON"
            if args.count >= 2 {
                if args[1] == "--until-open" || args[1] == "--oneshot" { cmd = "ON UNTIL_OPEN" }
                else if let mins = StayLidCore.parseDurationMinutes(args[1]) { cmd = "ON \(mins)" }
                else { fputs("Invalid duration: \(args[1]) (examples: 30m, 2h, 90, --until-open)\n", stderr); exit(2) }
            }
            runOneShot(cmd)
        case "off":
            let ifIdle = args.dropFirst().contains("--if-idle")
            guard args.count <= 2 && (args.count < 2 || ifIdle) else { fputs("Usage: staylid off [--if-idle]\n", stderr); exit(2) }
            if ifIdle {
                guard let reply = sendOneShot("OFF IF_IDLE", launchIfNeeded: false) else { fputs("StayLid is not running.\n", stderr); exit(1) }
                print(reply); exit(reply.hasPrefix("OK busy") ? 3 : (reply.hasPrefix("OK") ? 0 : 1))
            }
            runOneShot("OFF", launchIfNeeded: false, failMessage: "StayLid is not running.")
        case "toggle": runOneShot("TOGGLE")
        case "dim": runOneShot("DIM")
        case "lease": runLeaseSubcommand(Array(args.dropFirst()))
        case "wake": runWakeSubcommand(Array(args.dropFirst()))
        case "--lease-parent":
            let parent = getppid()
            let (lingerArg, rawLabel): (Int, String)
            if args.count == 4, let l = Int(args[2]) { (lingerArg, rawLabel) = (l, args[3]) }
            else if args.count == 3 { (lingerArg, rawLabel) = (-1, args[2]) }
            else { exit(1) }
            guard pid_t(args[1]) == parent, let watcher = PIDWatcher(parent), getppid() == parent else { exit(1) }
            _ = setpgid(0, 0)
            guard let fd = connectOrLaunchApp() else { exit(1) }
            guard CLIProtocol.writeLine(fd: fd, "HOLD2 \(lingerArg) \(StayLidCore.sanitizeLeaseLabel(rawLabel))"),
                  CLIProtocol.readLine(fd: fd, timeoutMs: 8000)?.hasPrefix("OK LEASE ") == true,
                  CLIProtocol.writeLine(fd: STDOUT_FILENO, "OK") else { close(fd); exit(1) }
            close(STDOUT_FILENO)
            let ended = watcher.wait(); close(fd); exit(ended ? 0 : 1)
        case "watch":
            guard let config = parseWatchArgs(Array(args.dropFirst())) else { fputs("\(watchUsageLine)\n", stderr); exit(2) }
            exit(runWatch(config: config))
        case "run":
            var idx = 1, customLabel: String?, rawLinger: String?
            while idx < args.count {
                if args[idx] == "--" { idx += 1; break }
                if args[idx] == "--label", idx + 1 < args.count { customLabel = args[idx + 1]; idx += 2; continue }
                if args[idx] == "--linger", idx + 1 < args.count { rawLinger = args[idx + 1]; idx += 2; continue }
                break
            }
            guard idx < args.count else { fputs("Usage: staylid run [--label NAME] [--linger DUR|0] -- <command> [args...]\n", stderr); exit(2) }
            guard let lingerSec = resolveLingerArg(rawLinger) else { fputs("Invalid --linger duration (allowed: 0..10m)\n", stderr); exit(2) }
            let cmdArgs = Array(args[idx...])
            exit(runSupervisedCommand(cmdArgs: cmdArgs, label: customLabel ?? URL(fileURLWithPath: cmdArgs[0]).lastPathComponent, lingerSec: lingerSec))
        default: fputs("Unknown subcommand: \(sub)\n\n\(usage())\n", stderr); exit(2)
        }
    }
}

final class LidWatcher {
    var onChange: ((Bool, Bool) -> Void)?, onTick: (() -> Void)?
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
    func check() { guard timer != nil, let c = Power.lidClosed, c != lastClosed else { return }; let wasOpen = lastClosed == false; lastClosed = c; onChange?(c, wasOpen && c) }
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
    @discardableResult func register(_ spec: ShortcutSpec?) -> Bool {
        if let r = hotKeyRef { UnregisterEventHotKey(r) }; if let h = handlerRef { RemoveEventHandler(h) }; hotKeyRef = nil; handlerRef = nil
        guard let spec = spec, spec.isValid else { return false }
        var specEv = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)); let target = GetApplicationEventTarget()
        guard InstallEventHandler(target, { _, ev, ud in
            guard let ev = ev, let ud = ud else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID(signature: 0, id: 0)
            guard GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x534C_4944, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKey>.fromOpaque(ud).takeUnretainedValue().onTrigger?(); return noErr
        }, 1, &specEv, Unmanaged.passUnretained(self).toOpaque(), &handlerRef) == noErr else { return false }
        guard RegisterEventHotKey(spec.keyCode, spec.modifiers, EventHotKeyID(signature: 0x534C_4944, id: 1), target, 0, &hotKeyRef) == noErr, hotKeyRef != nil else { register(nil); return false }
        return true
    }
    deinit { register(nil) }
}

final class ManualEnableGate {
    private(set) var isOpen = false
    func run<Consent>(canEnable: () -> Bool, prepare: () -> Consent?, submit: (Consent) -> Void) {
        guard !isOpen, canEnable() else { return }; isOpen = true; defer { isOpen = false }
        guard let consent = prepare(), canEnable() else { return }; submit(consent)
    }
}

// MARK: - Experimental Scheduled Wake & DarkWake Bridge (v1.4.0)

/// Monitors IOPMrootDomain system power messages via IORegisterForSystemPower.
/// Serializes registration, delivery, and teardown on a single serial callbackQueue,
/// immediately acknowledges kIOMessageCanSystemSleep and kIOMessageSystemWillSleep
/// with IOAllowPowerChange on that queue, and checks owning generation before
/// delivering asynchronous wake callbacks.
final class SystemPowerWakeMonitor {
    static let msgCanSystemSleep: UInt32 = 0xE000_0270, msgSystemWillSleep: UInt32 = 0xE000_0280, msgSystemHasPoweredOn: UInt32 = 0xE000_0300

    private final class RegistrationContext {
        weak var monitor: SystemPowerWakeMonitor?; var rootPort: io_connect_t = 0; var detached = false
        init(monitor: SystemPowerWakeMonitor) { self.monitor = monitor }
    }

    typealias RegisterFn = (_ refcon: UnsafeMutableRawPointer, _ callback: IOServiceInterestCallback, _ queue: DispatchQueue) -> (rootPort: io_connect_t, notifyPort: IONotificationPortRef?, notifier: io_object_t)?
    typealias TeardownFn = (_ notifier: inout io_object_t, _ notifyPort: IONotificationPortRef?, _ rootPort: io_connect_t) -> Void

    static func defaultRegisterPower(refcon: UnsafeMutableRawPointer, callback: IOServiceInterestCallback, queue: DispatchQueue) -> (rootPort: io_connect_t, notifyPort: IONotificationPortRef?, notifier: io_object_t)? {
        var portRef: IONotificationPortRef?, notif: io_object_t = 0
        let conn = IORegisterForSystemPower(refcon, &portRef, callback, &notif)
        guard conn != 0, let portRef = portRef else { return nil }
        IONotificationPortSetDispatchQueue(portRef, queue)
        return (conn, portRef, notif)
    }

    static func defaultTeardownPower(notifier: inout io_object_t, notifyPort: IONotificationPortRef?, rootPort: io_connect_t) {
        if notifier != 0 { _ = IODeregisterForSystemPower(&notifier) }
        if let port = notifyPort { IONotificationPortSetDispatchQueue(port, nil); IONotificationPortDestroy(port) }
        _ = IOServiceClose(rootPort)
    }

    var onSystemHasPoweredOn: (() -> Void)?
    private let callbackQueue = DispatchQueue(label: "staylid.syspower.wake"), callbackQueueKey = DispatchSpecificKey<UInt8>()
    private let allowPowerChange: (io_connect_t, Int) -> Void, dispatchWake: (@escaping () -> Void) -> Void
    private let registerPower: RegisterFn, teardownPower: TeardownFn
    private var rootPort: io_connect_t = 0, notifyPort: IONotificationPortRef?, notifier: io_object_t = 0
    private var activeContext: RegistrationContext?, generation: UInt64 = 0

    init(
        allowPowerChange: @escaping (io_connect_t, Int) -> Void = { port, arg in _ = IOAllowPowerChange(port, arg) },
        dispatchWake: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        registerPower: @escaping RegisterFn = SystemPowerWakeMonitor.defaultRegisterPower,
        teardownPower: @escaping TeardownFn = SystemPowerWakeMonitor.defaultTeardownPower
    ) {
        self.allowPowerChange = allowPowerChange; self.dispatchWake = dispatchWake
        self.registerPower = registerPower; self.teardownPower = teardownPower
        callbackQueue.setSpecific(key: callbackQueueKey, value: 1)
    }

    private func onCallbackQueue<T>(_ body: () -> T) -> T {
        DispatchQueue.getSpecific(key: callbackQueueKey) != nil ? body() : callbackQueue.sync(execute: body)
    }

    var isRunning: Bool { onCallbackQueue { rootPort != 0 } }
    var currentGeneration: UInt64 { onCallbackQueue { generation } }
    func isCurrentGeneration(_ gen: UInt64) -> Bool { onCallbackQueue { generation == gen } }

    func handleMessage(rootPort port: io_connect_t, messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        switch messageType {
        case Self.msgCanSystemSleep, Self.msgSystemWillSleep:
            guard port != 0 else { return }
            allowPowerChange(port, Int(bitPattern: messageArgument))
        case Self.msgSystemHasPoweredOn:
            let gen = onCallbackQueue { generation }, handler = onSystemHasPoweredOn
            dispatchWake { [weak self] in guard let self = self, self.isCurrentGeneration(gen) else { return }; handler?() }
        default: break
        }
    }

    @discardableResult
    func start() -> Bool {
        onCallbackQueue {
            guard rootPort == 0 else { return true }
            let ctx = RegistrationContext(monitor: self), retainedPtr = Unmanaged.passRetained(ctx).toOpaque()
            let cb: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
                guard let refcon = refcon else { return }
                let ctx = Unmanaged<RegistrationContext>.fromOpaque(refcon).takeUnretainedValue()
                guard !ctx.detached, let monitor = ctx.monitor, monitor.rootPort != 0, monitor.rootPort == ctx.rootPort else { return }
                monitor.handleMessage(rootPort: monitor.rootPort, messageType: messageType, messageArgument: messageArgument)
            }
            guard let reg = registerPower(retainedPtr, cb, callbackQueue), reg.rootPort != 0 else {
                Unmanaged<RegistrationContext>.fromOpaque(retainedPtr).release(); return false
            }
            ctx.rootPort = reg.rootPort; rootPort = reg.rootPort; notifyPort = reg.notifyPort
            notifier = reg.notifier; activeContext = ctx; generation &+= 1
            return true
        }
    }

    func stop() {
        let detachedCtx: RegistrationContext? = onCallbackQueue {
            generation &+= 1
            guard rootPort != 0 else { return nil }
            activeContext?.detached = true
            teardownPower(&notifier, notifyPort, rootPort)
            rootPort = 0; notifyPort = nil; notifier = 0
            let prev = activeContext; activeContext = nil; return prev
        }
        if let ctx = detachedCtx { Unmanaged.passUnretained(ctx).release() }
    }
    deinit { stop() }
}

final class DarkWakeBridgeAssertion {
    static let defaultTimeoutSeconds = 10, maxTimeoutSeconds = 10
    typealias CreateFn = ([String: Any]) -> (IOReturn, IOPMAssertionID)
    typealias ReleaseFn = (IOPMAssertionID) -> IOReturn

    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0, ownerWakeID: String? = nil, _lastReleaseFailure: (code: IOReturn, wakeID: String?)? = nil
    var isConfirmedOnAC: () -> Bool
    private let createAssertion: CreateFn, releaseAssertion: ReleaseFn

    var isHeld: Bool { lock.lock(); defer { lock.unlock() }; return assertionID != 0 }
    var currentOwnerWakeID: String? { lock.lock(); defer { lock.unlock() }; return ownerWakeID }
    var lastReleaseFailure: (code: IOReturn, wakeID: String?)? { lock.lock(); defer { lock.unlock() }; return _lastReleaseFailure }

    init(
        isConfirmedOnAC: @escaping () -> Bool = { Power.isConfirmedOnAC },
        createAssertion: @escaping CreateFn = { props in var id: IOPMAssertionID = 0; return (IOPMAssertionCreateWithProperties(props as CFDictionary, &id), id) },
        releaseAssertion: @escaping ReleaseFn = { IOPMAssertionRelease($0) }
    ) {
        self.isConfirmedOnAC = isConfirmedOnAC; self.createAssertion = createAssertion; self.releaseAssertion = releaseAssertion
    }

    private func releaseRaw(_ id: IOPMAssertionID, wakeID: String?, detail: String) {
        let rc = releaseAssertion(id)
        if rc != kIOReturnSuccess {
            lock.lock(); _lastReleaseFailure = (rc, wakeID); lock.unlock()
            Log.write("⚠️ DarkWakeBridgeAssertion \(detail) (rc=\(rc)) for wake \(wakeID ?? "unknown")")
        }
    }

    @discardableResult
    func acquire(forWakeID wakeID: String = "_default", timeoutSeconds: Int = DarkWakeBridgeAssertion.defaultTimeoutSeconds) -> Bool {
        lock.lock()
        if assertionID != 0 && ownerWakeID != wakeID { lock.unlock(); return false }
        lock.unlock()
        guard isConfirmedOnAC() else { release(forWakeID: wakeID); return false }
        let clampedTimeout = max(1, min(Self.maxTimeoutSeconds, timeoutSeconds))
        release(forWakeID: wakeID)
        let props: [String: Any] = [
            kIOPMAssertionTypeKey as String: kIOPMAssertNetworkClientActive as String,
            kIOPMAssertionNameKey as String: "StayLid DarkWake Bridge",
            kIOPMAssertionLevelKey as String: kIOPMAssertionLevelOn,
            kIOPMAssertionTimeoutKey as String: clampedTimeout,
            kIOPMAssertionTimeoutActionKey as String: kIOPMAssertionTimeoutActionTurnOff as String
        ]
        let (rc, id) = createAssertion(props)
        guard rc == kIOReturnSuccess, id != 0 else { return false }
        guard isConfirmedOnAC() else {
            releaseRaw(id, wakeID: wakeID, detail: "release failed after AC drop"); return false
        }
        lock.lock()
        if assertionID != 0 && ownerWakeID != wakeID { lock.unlock(); _ = releaseAssertion(id); return false }
        let previous = assertionID; assertionID = id; ownerWakeID = wakeID
        lock.unlock()
        if previous != 0 { releaseRaw(previous, wakeID: wakeID, detail: "prior-id release failed") }
        return true
    }

    func release(forWakeID wakeID: String? = nil) {
        lock.lock()
        guard assertionID != 0, (wakeID == nil || ownerWakeID == wakeID) else { lock.unlock(); return }
        let id = assertionID, owner = ownerWakeID
        lock.unlock()
        releaseRaw(id, wakeID: owner, detail: "release failed; OS timeout remains final bound")
        lock.lock()
        if assertionID == id { assertionID = 0; ownerWakeID = nil }
        lock.unlock()
    }
    deinit { release() }
}

enum ScheduledWakeStatus: String, Codable, Equatable {
    case pendingAdd = "pending_add", scheduled, pendingCancel = "pending_cancel", reserved, fired, missed, declined, cancelled
}

struct ScheduledWakeRecord: Codable, Equatable {
    let id: String, targetEpochSec: Int64, holdSec: Int, label: String, owner: String
    var status: ScheduledWakeStatus, reason: String?
    let createdAt: Int64; var resolvedAt: Int64?

    func writeJSON(to w: inout FastJSONWriter, osPresent: Bool?) {
        w.beginObject()
        w.field("created_at", createdAt)
        w.field("hold_sec", holdSec)
        w.field("id", id)
        w.field("label", label)
        w.field("os_present", osPresent)
        w.field("owner", owner)
        w.field("reason", reason)
        w.field("resolved_at", resolvedAt)
        w.field("status", status.rawValue)
        w.field("target_epoch_sec", targetEpochSec)
        w.key("target_iso8601"); ScheduledWakeStore.withISO8601UTCBytes(targetEpochSec) { w.rawQuotedASCIIBytes($0) }
        w.endObject()
    }

    func toJSONObject(osPresent: Bool?) -> [String: Any] {
        [
            "id": id, "target_epoch_sec": targetEpochSec, "target_iso8601": ScheduledWakeStore.formatISO8601UTC(targetEpochSec),
            "hold_sec": holdSec, "label": label, "owner": owner, "status": status.rawValue, "created_at": createdAt,
            "reason": reason ?? NSNull(), "resolved_at": resolvedAt ?? NSNull(), "os_present": osPresent ?? NSNull()
        ]
    }
}

enum WakeScheduleError: Error, Equatable {
    case invalidTimestamp, horizonTooShort, horizonTooLong, invalidHoldDuration, duplicateTarget
    case quotaExceeded, osQuotaExceeded, osInventoryUnavailable, notFound, backendCancelled
    case backendFailed(String), partialCancelFailed(cancelledIDs: [String], failedIDs: [String], reason: String), persistenceFailed

    var wireCode: String {
        switch self {
        case .invalidTimestamp: return "ERR invalid_timestamp"
        case .horizonTooShort: return "ERR horizon_too_short"
        case .horizonTooLong: return "ERR horizon_too_long"
        case .invalidHoldDuration: return "ERR invalid_hold"
        case .duplicateTarget: return "ERR duplicate_target"
        case .quotaExceeded: return "ERR wake_quota_exceeded"
        case .osQuotaExceeded: return "ERR os_wake_quota"
        case .osInventoryUnavailable: return "ERR os_inventory_unavailable"
        case .notFound: return "ERR not_found"
        case .backendCancelled: return "ERR cancelled"
        case .backendFailed(let msg): return "ERR backend_failed \(msg)"
        case .partialCancelFailed(let c, let f, let r): return "ERR partial_cancel cancelled=\(c.joined(separator: ",")) failed=\(f.joined(separator: ",")) reason=\(r)"
        case .persistenceFailed: return "ERR persistence_failed"
        }
    }
}

protocol WakeSchedulerBackend {
    func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot?
    func copyScheduledPowerEvents() -> [OSScheduledPowerEvent]?
    func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError>
    func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError>
}
extension WakeSchedulerBackend {
    func copyScheduledPowerEvents() -> [OSScheduledPowerEvent]? { copyScheduledPowerEventsSnapshot()?.events }
}

enum WakeHelperVerifyResult: Equatable {
    case verified(digest: String)
    case missing
    case unsafePermissions
    case outdated
    case unavailableInBuild
}

/// Verifies the standalone root wake helper directory chain, file ownership/mode, and live SHA-256 digest (v1.5.0 spec B9, B12.4, D3).
/// Never caches the digest; hashes the open descriptor on every call (~114-220 KB).
enum WakeHelperVerifier {
    static func verifyInstalled() -> WakeHelperVerifyResult {
        verify(
            directoryChain: ["/", "/Library", WakeHelperShared.helperDirectoryPath],
            helperPath: WakeHelperShared.helperInstallPath,
            expectedSHA256: WakeHelperBuild.expectedSHA256,
            compatibleSHA256s: WakeHelperBuild.compatibleReleasedSHA256s,
            requiredDirUID: 0,
            requiredFileUID: 0,
            requiredFileGID: 0
        )
    }

    static func verify(
        directoryChain: [String],
        helperPath: String,
        expectedSHA256: String?,
        compatibleSHA256s: Set<String> = [],
        requiredDirUID: uid_t = 0,
        requiredFileUID: uid_t = 0,
        requiredFileGID: gid_t = 0
    ) -> WakeHelperVerifyResult {
        guard let expected = expectedSHA256, Privileged.isValidSHA256Hex(expected) else {
            return .unavailableInBuild
        }
        // Directory chain: real directory, owned by requiredDirUID, no group/other write bit (no gid check per Q1).
        for dir in directoryChain {
            var dst = stat()
            guard Darwin.lstat(dir, &dst) == 0 else {
                return errno == ENOENT ? .missing : .unsafePermissions
            }
            guard (dst.st_mode & S_IFMT) == S_IFDIR,
                  dst.st_uid == requiredDirUID,
                  (dst.st_mode & 0o0022) == 0 else {
                return .unsafePermissions
            }
        }
        // Open helper without following symlinks or blocking on a FIFO; fstat checks regular file, root:wheel, exact mode 0555.
        let fd = Darwin.open(helperPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            return errno == ENOENT ? .missing : .unsafePermissions
        }
        defer { _ = Darwin.close(fd) }
        var fst = stat()
        guard Darwin.fstat(fd, &fst) == 0,
              (fst.st_mode & S_IFMT) == S_IFREG,
              fst.st_uid == requiredFileUID,
              fst.st_gid == requiredFileGID,
              (fst.st_mode & 0o7777) == 0o0555,
              fst.st_size > 0,
              fst.st_size <= Int64(WakeHelperShared.maxHelperBytes) else {
            return .unsafePermissions
        }
        var ctx = CC_SHA256_CTX()
        CC_SHA256_Init(&ctx)
        var buf = [UInt8](repeating: 0, count: 16_384)
        var totalRead = 0
        while true {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, 16_384) }
            if n < 0 {
                if errno == EINTR { continue }
                return .unsafePermissions
            }
            if n == 0 { break }
            totalRead += n
            if totalRead > WakeHelperShared.maxHelperBytes { return .unsafePermissions }
            buf.withUnsafeBytes { _ = CC_SHA256_Update(&ctx, $0.baseAddress!, CC_LONG(n)) }
        }
        guard totalRead > 0 else { return .unsafePermissions }
        var digestBytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digestBytes, &ctx)
        let hex = digestBytes.map { String(format: "%02x", $0) }.joined()
        var allowed = compatibleSHA256s
        allowed.insert(expected)
        guard allowed.contains(hex) else { return .outdated }
        return .verified(digest: hex)
    }
}

enum WakeAdminHelper {
    // MARKED EDIT (2026-12-10, v1.5.0 security spec B3/B12.2): moved lock out of group-writable /private/var/run into root-only /Library/PrivilegedHelperTools.
    static let txLockPath = WakeHelperShared.helperLockPath

    /// Strict 4-argument helper CLI parser (v1.5.0 spec B8.4, B12.2) with schedule horizon check.
    static func parseArgs(_ args: [String], nowEpochSec: Int64 = Int64(Date().timeIntervalSince1970)) -> (op: String, epoch: Int64, uid: uid_t)? {
        guard let parsed = WakeHelperShared.parseHelperArgs(args) else { return nil }
        if parsed.op == .schedule {
            let (delta, overflow) = parsed.epoch.subtractingReportingOverflow(nowEpochSec)
            guard !overflow, (WakeHelperShared.minHorizonSec...WakeHelperShared.maxHorizonSec).contains(delta) else { return nil }
        }
        return (parsed.op.rawValue, parsed.epoch, parsed.uid)
    }

    static func admitScheduleTransaction(
        targetEpochSec: Int64, owner: String, nowEpochSec: Int64,
        readSnapshot: () -> OSScheduledPowerEventsSnapshot?, scheduleOS: (Int64, String) -> Bool
    ) -> Result<Void, WakeSchedulerBackendError> {
        WakeHelperShared.admitScheduleTransaction(
            targetEpochSec: targetEpochSec,
            owner: owner,
            nowEpochSec: nowEpochSec,
            readSnapshot: readSnapshot,
            scheduleOS: scheduleOS
        )
    }

    static func copyOSScheduledEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
        WakeHelperShared.copyOSScheduledEventsSnapshot()
    }
}

/// Dual-mode production wake scheduler backend (v1.5.0 security spec B4, B8, B9, B13).
/// Mode 1: interactive administrator prompt via osascript running constant-path `/usr/bin/env -i <helper> <op> <epoch> <uid>`.
/// Mode 2: passwordless `/usr/bin/sudo -n <helper> <op> <epoch> <uid>` only when root-owned sudoers pins the verified helper digest; never falls back to a modal prompt.
final class DualModeWakeSchedulerBackend: WakeSchedulerBackend {
    enum ExecutionMode: Equatable {
        case mode1Interactive
        case mode2Passwordless
    }

    typealias ProcessOutcome = (status: Int32, reason: Process.TerminationReason, output: String)

    private let verifyHelper: () -> WakeHelperVerifyResult
    private let ruleStateProvider: () -> Privileged.RuleState
    private let invalidateRuleCache: () -> Void
    private let mode1Runner: (String, String) -> ProcessOutcome
    private let mode2Runner: ([String]) -> ProcessOutcome
    private let uidProvider: () -> uid_t

    init(
        verifyHelper: @escaping () -> WakeHelperVerifyResult = { WakeHelperVerifier.verifyInstalled() },
        ruleStateProvider: @escaping () -> Privileged.RuleState = { Privileged.ruleState },
        invalidateRuleCache: @escaping () -> Void = { Privileged.invalidateRuleCache() },
        mode1Runner: @escaping (String, String) -> ProcessOutcome = { script, prompt in
            runWithReason("/usr/bin/osascript", ["-e", Privileged.appleScriptSource(script, prompt: prompt)])
        },
        mode2Runner: @escaping ([String]) -> ProcessOutcome = { args in
            runWithReason("/usr/bin/sudo", args)
        },
        uidProvider: @escaping () -> uid_t = { getuid() }
    ) {
        self.verifyHelper = verifyHelper
        self.ruleStateProvider = ruleStateProvider
        self.invalidateRuleCache = invalidateRuleCache
        self.mode1Runner = mode1Runner
        self.mode2Runner = mode2Runner
        self.uidProvider = uidProvider
    }

    /// Constant-path Mode 1 command with cleared environment and validated canonical integers (v1.5.0 spec B9, B13).
    static func mode1AdminScript(op: WakeHelperOp, targetEpochSec: Int64, uid: uid_t) -> String? {
        guard targetEpochSec >= 1_000_000_000,
              targetEpochSec <= WakeHelperShared.persistedEpochMax,
              uid != 0, uid != WakeHelperShared.nobodyUID, uid != WakeHelperShared.maxUID else { return nil }
        return "/usr/bin/env -i \(WakeHelperShared.helperInstallPath) \(op.rawValue) \(targetEpochSec) \(uid)"
    }

    /// Extracts the trailing parenthesized integer matching `\((-?[0-9]{1,6})\)\s*$` from localized osascript output.
    static func extractTrailingParensCode(_ output: String) -> Int? {
        let bytes = Array(output.utf8)
        var end = bytes.count
        while end > 0 && (bytes[end - 1] == 0x20 || bytes[end - 1] == 0x09 || bytes[end - 1] == 0x0A || bytes[end - 1] == 0x0D) {
            end -= 1
        }
        guard end >= 3, bytes[end - 1] == 0x29 else { return nil }
        var i = end - 2
        var digits = 0
        while i >= 0 && bytes[i] >= 0x30 && bytes[i] <= 0x39 {
            digits += 1
            if digits > 6 { return nil }
            i -= 1
        }
        guard digits >= 1 else { return nil }
        var sign = 1
        if i >= 0 && bytes[i] == 0x2D {
            sign = -1
            i -= 1
        }
        guard i >= 0 && bytes[i] == 0x28 else { return nil }
        let startDigits = (sign < 0) ? (i + 2) : (i + 1)
        var val = 0
        for j in startDigits..<(end - 1) {
            val = val * 10 + Int(bytes[j] - 0x30)
        }
        return sign * val
    }

    /// Pure exit-code/outcome mapper for both Mode 1 and Mode 2 (v1.5.0 spec B9).
    /// Returns `nil` on success, or a fixed token error (never leaking raw output onto the wire or records).
    static func mapWakeHelperOutcome(
        mode: ExecutionMode,
        exitStatus: Int32,
        terminationReason: Process.TerminationReason,
        output: String
    ) -> WakeSchedulerBackendError? {
        if terminationReason == .uncaughtSignal {
            return .failed("helper_terminated")
        }
        if exitStatus == 0 {
            return nil
        }
        switch mode {
        case .mode1Interactive:
            guard let code = extractTrailingParensCode(output) else {
                return .failed("helper_unknown_failure")
            }
            if code == -128 { return .cancelled }
            if let tableCode = Int32(exactly: code).flatMap(WakeHelperExitCode.init(rawValue:)) {
                return tableCode.clientError
            }
            if code == 126 || code == 127 {
                return .failed("privileged_helper_unavailable")
            }
            if code < 0 {
                return .failed("admin_auth_failed_\(-code)")
            }
            return .failed("helper_unknown_failure")
        case .mode2Passwordless:
            if exitStatus == 1 {
                return .failed("wake_auth_required")
            }
            if let tableCode = WakeHelperExitCode(rawValue: exitStatus) {
                return tableCode.clientError
            }
            return .failed("helper_exit_\(exitStatus)")
        }
    }

    func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
        WakeHelperShared.copyOSScheduledEventsSnapshot()
    }

    private func runOp(_ op: WakeHelperOp, targetEpochSec: Int64, owner: String, prompt: String) -> Result<Void, WakeSchedulerBackendError> {
        let uid = uidProvider()
        guard owner == WakeHelperShared.ownerForUID(uid),
              let script = Self.mode1AdminScript(op: op, targetEpochSec: targetEpochSec, uid: uid) else {
            return .failure(.failed("invalid_scheduler_args"))
        }
        let installedDigest: String
        switch verifyHelper() {
        case .verified(let d):
            installedDigest = d
        case .unavailableInBuild, .missing:
            return .failure(.failed("privileged_helper_unavailable"))
        case .unsafePermissions:
            return .failure(.failed("privileged_helper_untrusted"))
        case .outdated:
            return .failure(.failed("privileged_helper_outdated"))
        }

        switch ruleStateProvider() {
        case .pmsetPlusWake(let ruleDigest):
            guard ruleDigest == installedDigest else {
                return .failure(.failed("wake_rule_outdated"))
            }
            let outcome = mode2Runner(["-n", WakeHelperShared.helperInstallPath, op.rawValue, "\(targetEpochSec)", "\(uid)"])
            if let err = Self.mapWakeHelperOutcome(mode: .mode2Passwordless, exitStatus: outcome.status, terminationReason: outcome.reason, output: outcome.output) {
                if !outcome.output.isEmpty {
                    Log.write("wake helper mode2 \(op.rawValue) failed (\(outcome.status)): \(ScheduledWakeStore.sanitizeReason(outcome.output))")
                }
                if err == .failed("wake_auth_required") {
                    invalidateRuleCache()
                }
                return .failure(err)
            }
            return .success(())

        case .pmsetOnly, .absent, .unrecognized:
            let outcome = mode1Runner(script, prompt)
            if let err = Self.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: outcome.status, terminationReason: outcome.reason, output: outcome.output) {
                if !outcome.output.isEmpty {
                    Log.write("wake helper mode1 \(op.rawValue) failed (\(outcome.status)): \(ScheduledWakeStore.sanitizeReason(outcome.output))")
                }
                return .failure(err)
            }
            return .success(())
        }
    }

    func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
        let iso = ScheduledWakeStore.formatISO8601UTC(targetEpochSec)
        return runOp(.schedule, targetEpochSec: targetEpochSec, owner: owner, prompt: L(
            "StayLid needs administrator authorization to schedule a hardware wake-or-power-on event at \(iso).",
            "StayLid 需要管理员授权，以在 \(iso) 预约一次硬件唤醒或开机事件。"
        ))
    }

    func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
        let iso = ScheduledWakeStore.formatISO8601UTC(targetEpochSec)
        return runOp(.cancel, targetEpochSec: targetEpochSec, owner: owner, prompt: L(
            "StayLid needs administrator authorization to cancel the scheduled hardware wake-or-power-on event at \(iso).",
            "StayLid 需要管理员授权，以取消 \(iso) 的硬件唤醒或开机预约。"
        ))
    }
}

final class ScheduledWakeStore {
    static let minHorizonSec: Int64 = WakeHelperShared.minHorizonSec, maxHorizonSec: Int64 = WakeHelperShared.maxHorizonSec
    static let defaultHoldSec: Int = 300, minHoldSec: Int = 60, maxHoldSec: Int = 3600
    static let maxActivePerUID: Int = WakeHelperShared.maxActivePerUID, maxTotalOSEvents: Int = WakeHelperShared.maxTotalOSEvents, windowEarlySec: Int64 = 5, windowLateSec: Int64 = 90
    static let maxHistoryRecords: Int = 64, maxLoadedActiveRecords: Int = maxActivePerUID + 1
    static let maxReasonBytes: Int = 96, maxOwnerBytes: Int = 64
    static let persistedEpochRange: ClosedRange<Int64> = -86_400...WakeHelperShared.persistedEpochMax

    static var defaultStoreURL: URL { CLIProtocol.supportDir.appendingPathComponent("scheduled_wakes.json") }
    static func ownerForUID(_ uid: uid_t = getuid()) -> String { WakeHelperShared.ownerForUID(uid) }

    static func isValidWakeID(_ raw: String) -> Bool {
        let bytes = raw.utf8
        guard bytes.count >= 4 && bytes.count <= 48 else { return false }
        return bytes.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }

    @inline(__always)
    private static func parseStrictISO8601Bytes(_ buf: UnsafeBufferPointer<UInt8>) -> Int64? {
        var lo = 0, hi = buf.count
        while lo < hi && (buf[lo] == 0x20 || (buf[lo] >= 0x09 && buf[lo] <= 0x0D)) { lo &+= 1 }
        while hi > lo && (buf[hi &- 1] == 0x20 || (buf[hi &- 1] >= 0x09 && buf[hi &- 1] <= 0x0D)) { hi &-= 1 }
        let len = hi &- lo
        guard len >= 20 else { return nil }
        @inline(__always) func parse2(_ off: Int) -> Int? {
            let a = buf[lo &+ off], b = buf[lo &+ off &+ 1]
            guard a >= 48 && a <= 57 && b >= 48 && b <= 57 else { return nil }
            return Int(a &- 48) * 10 + Int(b &- 48)
        }
        guard buf[lo &+ 4] == 45, buf[lo &+ 7] == 45, (buf[lo &+ 10] == 84 || buf[lo &+ 10] == 116),
              buf[lo &+ 13] == 58, buf[lo &+ 16] == 58,
              let yHi = parse2(0), let yLo = parse2(2), let month = parse2(5), let day = parse2(8),
              let hour = parse2(11), let minute = parse2(14), let second = parse2(17) else { return nil }
        let year = yHi * 100 + yLo
        guard (1970...2100).contains(year), (1...12).contains(month),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        let maxDay: Int
        switch month {
        case 2: maxDay = ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: maxDay = 30
        default: maxDay = 31
        }
        guard day >= 1 && day <= maxDay else { return nil }
        var idx = 19
        if idx < len && buf[lo &+ idx] == 46 {
            idx &+= 1; var frac = 0
            while idx < len, buf[lo &+ idx] >= 48 && buf[lo &+ idx] <= 57 { frac &+= 1; idx &+= 1 }
            guard frac >= 1 && frac <= 9 else { return nil }
        }
        guard idx < len else { return nil }
        let tzOffsetSec: Int64
        let tzChar = buf[lo &+ idx]
        if tzChar == 90 || tzChar == 122 {
            guard idx &+ 1 == len else { return nil }
            tzOffsetSec = 0
        } else if tzChar == 43 || tzChar == 45 {
            let sign: Int64 = (tzChar == 43) ? 1 : -1, rem = len &- (idx &+ 1), tzH: Int, tzM: Int
            if rem == 5 && buf[lo &+ idx &+ 3] == 58 {
                guard let h = parse2(idx &+ 1), let m = parse2(idx &+ 4) else { return nil }; (tzH, tzM) = (h, m)
            } else if rem == 4 {
                guard let h = parse2(idx &+ 1), let m = parse2(idx &+ 3) else { return nil }; (tzH, tzM) = (h, m)
            } else { return nil }
            guard (0...23).contains(tzH), (0...59).contains(tzM) else { return nil }
            tzOffsetSec = sign * Int64(tzH * 3600 + tzM * 60)
        } else { return nil }
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        let mp = Int64(month) + (month > 2 ? -3 : 9)
        let doy = (153 * mp + 2) / 5 + Int64(day) - 1
        let days = era * 146_097 + (yoe * 365 + yoe / 4 - yoe / 100 + doy) - 719_468
        return days * 86_400 + Int64(hour * 3600 + minute * 60 + second) - tzOffsetSec
    }

    static func parseStrictISO8601(_ raw: String) -> Int64? {
        if let result = raw.utf8.withContiguousStorageIfAvailable({ parseStrictISO8601Bytes($0) }) {
            if let epoch = result { return epoch }
            guard raw.utf8.contains(where: { $0 >= 0x80 }) else { return nil }
        }
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        return bytes.withUnsafeBufferPointer { parseStrictISO8601Bytes($0) }
    }

    static func isValidOwner(_ raw: String) -> Bool {
        let prefix = WakeHelperShared.ownerPrefix
        guard raw.utf8.count <= maxOwnerBytes, raw.hasPrefix(prefix) else { return false }
        let suffix = raw.dropFirst(prefix.count)
        return !suffix.isEmpty && UInt32(suffix) != nil
    }

    static func sanitizeReason(_ raw: String) -> String {
        var bytes: [UInt8] = []; bytes.reserveCapacity(min(raw.utf8.count, maxReasonBytes))
        for b in raw.utf8 where b >= 0x20 && b <= 0x7E {
            if bytes.count >= maxReasonBytes { break }; bytes.append(b)
        }
        return bytes.isEmpty ? "error" : String(decoding: bytes, as: UTF8.self)
    }

    static func isValidReason(_ raw: String) -> Bool {
        !raw.utf8.isEmpty && raw.utf8.count <= maxReasonBytes && raw.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
    }

    static func validPersistedRecord(_ r: ScheduledWakeRecord) -> Bool {
        isValidWakeID(r.id) && persistedEpochRange.contains(r.targetEpochSec) && persistedEpochRange.contains(r.createdAt)
            && (r.resolvedAt.map { persistedEpochRange.contains($0) } ?? true) && (minHoldSec...maxHoldSec).contains(r.holdSec)
            && r.label == StayLidCore.sanitizeLeaseLabel(r.label) && isValidOwner(r.owner) && (r.reason.map(isValidReason) ?? true)
    }

    static func matchesOSIdentity(_ event: OSScheduledPowerEvent, epoch: Int64, owner: String) -> Bool {
        WakeHelperShared.matchesOSIdentity(event, epoch: epoch, owner: owner)
    }

    static func validateHorizon(targetEpochSec: Int64, nowEpochSec: Int64) -> WakeScheduleError? {
        guard persistedEpochRange.contains(targetEpochSec) else { return .invalidTimestamp }
        let (delta, overflow) = targetEpochSec.subtractingReportingOverflow(nowEpochSec)
        guard !overflow else { return .invalidTimestamp }
        if delta < minHorizonSec { return .horizonTooShort }
        if delta > maxHorizonSec { return .horizonTooLong }
        return nil
    }

    /// Zero-allocation stack-buffer RFC-3339 UTC formatter (`YYYY-MM-DDTHH:MM:SSZ`).
    @inline(__always)
    static func withISO8601UTCBytes<R>(_ epochSec: Int64, _ body: (UnsafeRawBufferPointer) -> R) -> R {
        let clamped = max(-62_135_596_800, min(253_402_300_799, epochSec))
        let days = clamped >= 0 ? (clamped / 86_400) : ((clamped - 86_399) / 86_400)
        let sod = Int(clamped - days * 86_400)
        let z = days + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365, y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let d = Int(doy - (153 * mp + 2) / 5 + 1), m = Int(mp + (mp < 10 ? 3 : -9)), year = Int(y + (m <= 2 ? 1 : 0))
        let hh = sod / 3600, mm = (sod % 3600) / 60, ss = sod % 60
        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            48 &+ UInt8((year / 1000) % 10), 48 &+ UInt8((year / 100) % 10), 48 &+ UInt8((year / 10) % 10), 48 &+ UInt8(year % 10), 45,
            48 &+ UInt8(m / 10), 48 &+ UInt8(m % 10), 45,
            48 &+ UInt8(d / 10), 48 &+ UInt8(d % 10), 84,
            48 &+ UInt8(hh / 10), 48 &+ UInt8(hh % 10), 58,
            48 &+ UInt8(mm / 10), 48 &+ UInt8(mm % 10), 58,
            48 &+ UInt8(ss / 10), 48 &+ UInt8(ss % 10), 90
        )
        return withUnsafeBytes(of: &buf, body)
    }

    @inline(__always)
    static func formatISO8601UTC(_ epochSec: Int64) -> String {
        withISO8601UTCBytes(epochSec) { String(decoding: $0, as: UTF8.self) }
    }

    static func parseWakeDurationSeconds(_ raw: String, maxSeconds: Int64 = ScheduledWakeStore.maxHorizonSec) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, maxSeconds >= 0 else { return nil }
        if let plain = Int64(s), plain > 0 { return plain <= maxSeconds ? plain : nil }
        var total: Int64 = 0, num: Int64 = 0, hasDigit = false, usedUnit = false
        for ch in s {
            if let d = ch.wholeNumberValue {
                let (m, ov1) = num.multipliedReportingOverflow(by: 10), (a, ov2) = m.addingReportingOverflow(Int64(d))
                guard !ov1 && !ov2 && a <= maxSeconds * 2 else { return nil }
                num = a; hasDigit = true
            } else if hasDigit {
                let mult: Int64
                switch ch { case "d": mult = 86_400; case "h": mult = 3_600; case "m": mult = 60; case "s": mult = 1; default: return nil }
                let (prod, ov1) = num.multipliedReportingOverflow(by: mult), (sum, ov2) = total.addingReportingOverflow(prod)
                guard !ov1 && !ov2 && sum <= maxSeconds else { return nil }
                total = sum; num = 0; hasDigit = false; usedUnit = true
            } else { return nil }
        }
        return (usedUnit && !hasDigit && total > 0 && total <= maxSeconds) ? total : nil
    }

    private let fileURL: URL, lock = NSLock()
    private var records: [ScheduledWakeRecord] = []
    var writeHookForTesting: ((Data) -> Bool)? = nil

    init(fileURL: URL = ScheduledWakeStore.defaultStoreURL) { self.fileURL = fileURL; load() }

    private static func isActiveLifecycleStatus(_ s: ScheduledWakeStatus) -> Bool {
        s == .pendingAdd || s == .scheduled || s == .pendingCancel || s == .reserved
    }
    private static func countsTowardQuota(_ s: ScheduledWakeStatus) -> Bool {
        s == .pendingAdd || s == .scheduled || s == .pendingCancel
    }

    func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ScheduledWakeRecord].self, from: data) else { return }
        let active = decoded.filter { Self.isActiveLifecycleStatus($0.status) }
        guard active.count <= Self.maxLoadedActiveRecords, (decoded.count - active.count) <= Self.maxHistoryRecords,
              decoded.allSatisfy(Self.validPersistedRecord), Set(decoded.map(\.id)).count == decoded.count else { return }
        var seenOS: Set<String> = []
        guard active.allSatisfy({ seenOS.insert("\($0.owner)#\($0.targetEpochSec)").inserted }) else { return }
        records = decoded
    }

    @discardableResult
    private func saveLocked() -> Bool {
        let active = records.filter { Self.isActiveLifecycleStatus($0.status) }
        var history = records.filter { !Self.isActiveLifecycleStatus($0.status) }
        if history.count > Self.maxHistoryRecords {
            history.sort { ($0.resolvedAt ?? $0.createdAt) < ($1.resolvedAt ?? $1.createdAt) }
            history.removeFirst(history.count - Self.maxHistoryRecords)
        }
        records = (active + history).sorted { $0.targetEpochSec < $1.targetEpochSec }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }
        if let hook = writeHookForTesting { return hook(data) }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmpURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(arc4random())")
        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var ok = false
        defer { if !ok { _ = Darwin.unlink(tmpURL.path) } }
        let wrote: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, base.advanced(by: off), raw.count - off)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }; off += n
            }
            return true
        }
        let synced = wrote && Darwin.fsync(fd) == 0
        let closed = Darwin.close(fd) == 0
        guard synced && closed else { return false }
        ok = (Darwin.rename(tmpURL.path, fileURL.path) == 0)
        return ok
    }

    private func transactLocked<T>(_ body: () -> Result<(value: T, mutated: Bool), WakeScheduleError>) -> Result<T, WakeScheduleError> {
        lock.lock(); defer { lock.unlock() }
        let previous = records
        switch body() {
        case .failure(let err):
            records = previous; return .failure(err)
        case .success(let res):
            if res.mutated && !saveLocked() { records = previous; return .failure(.persistenceFailed) }
            return .success(res.value)
        }
    }

    private func validateAddLocked(targetEpochSec: Int64, holdSec: Int, owner: String, nowEpochSec: Int64) -> WakeScheduleError? {
        if let err = Self.validateHorizon(targetEpochSec: targetEpochSec, nowEpochSec: nowEpochSec) { return err }
        guard (Self.minHoldSec...Self.maxHoldSec).contains(holdSec) else { return .invalidHoldDuration }
        var totalActive = 0, ownerQuota = 0
        for r in records where Self.isActiveLifecycleStatus(r.status) {
            totalActive += 1
            if r.owner == owner {
                if r.targetEpochSec == targetEpochSec { return .duplicateTarget }
                if Self.countsTowardQuota(r.status) { ownerQuota += 1 }
            }
        }
        if ownerQuota >= Self.maxActivePerUID || totalActive >= Self.maxLoadedActiveRecords { return .quotaExceeded }
        return nil
    }

    private func insertRecord(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, status: ScheduledWakeStatus, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        transactLocked {
            if let err = validateAddLocked(targetEpochSec: targetEpochSec, holdSec: holdSec, owner: owner, nowEpochSec: nowEpochSec) { return .failure(err) }
            let rec = ScheduledWakeRecord(
                id: CLIProtocol.randomHex(byteCount: 6, prefix: "wake-"), targetEpochSec: targetEpochSec, holdSec: holdSec,
                label: StayLidCore.sanitizeLeaseLabel(label.isEmpty ? "wake" : label), owner: owner,
                status: status, reason: nil, createdAt: nowEpochSec, resolvedAt: nil
            )
            records.append(rec)
            return .success((rec, true))
        }
    }

    func allRecords() -> [ScheduledWakeRecord] { lock.lock(); defer { lock.unlock() }; return records }
    func record(id: String, owner: String) -> ScheduledWakeRecord? { lock.lock(); defer { lock.unlock() }; return records.first { $0.id == id && $0.owner == owner } }
    func activeScheduledRecords(forOwner owner: String) -> [ScheduledWakeRecord] { lock.lock(); defer { lock.unlock() }; return records.filter { $0.status == .scheduled && $0.owner == owner } }
    func cancellableRecords(forOwner owner: String) -> [ScheduledWakeRecord] {
        lock.lock(); defer { lock.unlock() }
        return records.filter { $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel) }
    }
    func earliestScheduledTarget(forOwner owner: String) -> Int64? {
        lock.lock(); defer { lock.unlock() }; return records.filter { $0.status == .scheduled && $0.owner == owner }.map(\.targetEpochSec).min()
    }
    func validateAdd(targetEpochSec: Int64, holdSec: Int, owner: String, nowEpochSec: Int64) -> WakeScheduleError? {
        lock.lock(); defer { lock.unlock() }; return validateAddLocked(targetEpochSec: targetEpochSec, holdSec: holdSec, owner: owner, nowEpochSec: nowEpochSec)
    }
    func createPendingAdd(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        insertRecord(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, status: .pendingAdd, nowEpochSec: nowEpochSec)
    }
    func addValidatedRecord(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        insertRecord(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, status: .scheduled, nowEpochSec: nowEpochSec)
    }

    private func updateSingleRecord(where pred: (ScheduledWakeRecord) -> Bool, mutate: (inout ScheduledWakeRecord) -> Void) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        transactLocked {
            guard let idx = records.firstIndex(where: pred) else { return .failure(.notFound) }
            mutate(&records[idx])
            return .success((records[idx], true))
        }
    }

    func promotePendingAdd(id: String, owner: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }) { $0.status = .scheduled; $0.reason = nil }
    }

    @discardableResult
    func removePendingAdd(id: String, owner: String) -> Bool {
        let res: Result<Void, WakeScheduleError> = transactLocked {
            guard records.contains(where: { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }) else { return .failure(.notFound) }
            records.removeAll { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }
            return .success(((), true))
        }
        if case .success = res { return true }
        return false
    }

    @discardableResult
    func updatePendingReason(id: String, owner: String, reason: String) -> Bool {
        if case .success = updateSingleRecord(where: { $0.id == id && $0.owner == owner && ($0.status == .pendingAdd || $0.status == .pendingCancel) }, mutate: { $0.reason = Self.sanitizeReason(reason) }) { return true }
        return false
    }

    func markPendingCancel(id: String, owner: String, reason: String? = "cancelling") -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel) }) {
            $0.status = .pendingCancel; $0.reason = reason.map(Self.sanitizeReason)
        }
    }

    func markAllPendingCancel(owner: String) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        transactLocked {
            var marked: [ScheduledWakeRecord] = [], mutated = false
            for idx in records.indices where records[idx].owner == owner {
                if records[idx].status == .scheduled || records[idx].status == .pendingAdd {
                    records[idx].status = .pendingCancel; records[idx].reason = "cancelling"; mutated = true; marked.append(records[idx])
                } else if records[idx].status == .pendingCancel { marked.append(records[idx]) }
            }
            return .success((marked, mutated))
        }
    }

    func cancelReservedRecords(owner: String, id: String? = nil, reason: String = "user_cancelled", nowEpochSec: Int64) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        transactLocked {
            var cancelled: [ScheduledWakeRecord] = []; let sanitized = Self.sanitizeReason(reason)
            for idx in records.indices where records[idx].owner == owner && records[idx].status == .reserved && (id == nil || records[idx].id == id) {
                records[idx].status = .cancelled; records[idx].reason = sanitized; records[idx].resolvedAt = nowEpochSec
                cancelled.append(records[idx])
            }
            return .success((cancelled, !cancelled.isEmpty))
        }
    }

    func markCancelled(id: String, owner: String, reason: String = "user_cancelled", nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && Self.isActiveLifecycleStatus($0.status) }) {
            $0.status = .cancelled; $0.reason = Self.sanitizeReason(reason); $0.resolvedAt = nowEpochSec
        }
    }

    func reconcileWithOSInventory(owner: String, osEvents: [OSScheduledPowerEvent], inventoryComplete: Bool = true, nowEpochSec: Int64) -> (confirmedIDs: Set<String>, persisted: Bool) {
        lock.lock(); defer { lock.unlock() }
        let previous = records; var mutated = false; var confirmed: Set<String> = []
        for idx in records.indices where records[idx].owner == owner {
            let rec = records[idx]
            let present = osEvents.contains { Self.matchesOSIdentity($0, epoch: rec.targetEpochSec, owner: rec.owner) }
            switch rec.status {
            case .pendingAdd:
                if present { records[idx].status = .scheduled; records[idx].reason = nil; confirmed.insert(rec.id); mutated = true }
                else if inventoryComplete { records[idx].status = .cancelled; records[idx].reason = "interrupted_add"; records[idx].resolvedAt = nowEpochSec; mutated = true }
            case .pendingCancel:
                if !present && inventoryComplete { records[idx].status = .cancelled; records[idx].reason = "user_cancelled"; records[idx].resolvedAt = nowEpochSec; mutated = true }
            case .scheduled: if present { confirmed.insert(rec.id) }
            case .reserved, .fired, .missed, .declined, .cancelled: break
            }
        }
        if mutated && !saveLocked() {
            records = previous
            let fallback = Set(records.filter { r in r.owner == owner && r.status == .scheduled && osEvents.contains { Self.matchesOSIdentity($0, epoch: r.targetEpochSec, owner: r.owner) } }.map(\.id))
            return (fallback, false)
        }
        return (confirmed, true)
    }

    func partitionDueRecords(nowWallSec: TimeInterval, owner: String, excluding inFlight: Set<String>) -> Result<(missed: [ScheduledWakeRecord], eligible: [ScheduledWakeRecord]), WakeScheduleError> {
        transactLocked {
            let nowSec = Int64(floor(nowWallSec))
            var missed: [ScheduledWakeRecord] = [], eligible: [ScheduledWakeRecord] = [], mutated = false
            for idx in records.indices where records[idx].status == .scheduled && records[idx].owner == owner {
                let rec = records[idx]
                if inFlight.contains(rec.id) || !Self.persistedEpochRange.contains(rec.targetEpochSec) { continue }
                let earlyBound = Double(rec.targetEpochSec - Self.windowEarlySec), lateBound = Double(rec.targetEpochSec + Self.windowLateSec)
                if nowWallSec > lateBound {
                    records[idx].status = .missed; records[idx].reason = "missed_window"; records[idx].resolvedAt = nowSec
                    missed.append(records[idx]); mutated = true
                } else if nowWallSec >= earlyBound { eligible.append(rec) }
            }
            return .success(((missed, eligible), mutated))
        }
    }

    func reserveRecord(id: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && $0.status == .scheduled }) {
            $0.status = .reserved; $0.reason = nil; $0.resolvedAt = nowEpochSec
        }
    }

    func finalizeRecord(id: String, owner: String, fromReservedOnly: Bool = true, status: ScheduledWakeStatus, reason: String?, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        guard status == .fired || status == .declined || status == .missed else { return .failure(.notFound) }
        return updateSingleRecord(where: { $0.id == id && $0.owner == owner && (fromReservedOnly ? $0.status == .reserved : ($0.status == .reserved || $0.status == .scheduled)) }) {
            $0.status = status; $0.reason = reason.map(Self.sanitizeReason); $0.resolvedAt = nowEpochSec
        }
    }
}

final class ScheduledWakeCoordinator {
    enum WakeAdmissionResult: Equatable { case accepted, declined(String), missed(String) }
    enum EvaluationOutcome: Equatable {
        case reserved(ScheduledWakeRecord), fired(ScheduledWakeRecord), declined(ScheduledWakeRecord, reason: String)
        case missed(ScheduledWakeRecord), persistenceFailed(String)
    }

    static func declineToken(
        for verdict: StayLidState.WakePowerVerdict,
        providing: String?,
        battery: BatteryReading?,
        lostPhase: String? = nil
    ) -> String? {
        switch verdict {
        case .ac, .battery: return nil
        case .notAllowedOnBattery:
            if let lostPhase = lostPhase { return lostPhase }
            if providing == (kIOPSBatteryPowerValue as String) || battery?.onBattery == true { return "on_battery" }
            return "unknown_power_source"
        case .unknownPowerSource: return "unknown_power_source"
        case .batteryUnavailable: return "battery_unavailable"
        case .acOnlyLimit: return "on_battery_ac_only"
        case .lowBattery: return "low_battery"
        }
    }

    let store: ScheduledWakeStore, backend: WakeSchedulerBackend, bridge: DarkWakeBridgeAssertion, owner: String
    var nowWallSec: () -> TimeInterval
    var nowEpochSec: () -> Int64 { { Int64(floor(self.nowWallSec())) } }
    var isConfirmedOnAC: () -> Bool, providingPowerSource: () -> String?, batteryReading: () -> BatteryReading?
    var batteryThreshold: () -> Int, minWakeBattery: () -> Int, allowWakeOnBattery: () -> Bool, stopOnSeriousThermal: () -> Bool
    var powerSnapshotProvider: (() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?))?
    var thermalLevel: () -> ThermalLevel, ruleAvailable: () -> Bool
    var armWatchdog: () -> Bool, isAppBusyOrPaused: () -> Bool, dispatchMain: (@escaping () -> Void) -> Void
    var onWakeHoldAdmitted: ((ScheduledWakeRecord, @escaping (WakeAdmissionResult) -> Void) -> Void)?
    var onWakeHoldExpired: ((ScheduledWakeRecord) -> Void)?, onWakeHoldRevoked: ((String, String) -> Void)?

    private let lock = NSLock(), timerQueue = DispatchQueue(label: "staylid.wake.coordinator")
    private var inFlightIDs: Set<String> = [], trustedRecordIDs: Set<String> = []
    private var wakeWallTimer: DispatchSourceTimer?, holdTimer: DispatchSourceTimer?
    private var reservingRecordID: String?, activeHoldRecordID: String?, evaluationGeneration: UInt64 = 0
    private var _lastArmedHoldSeconds: Int?
    private var cancelAllInProgress = false, evaluationPermitted: Bool, isStopped = false

    init(
        store: ScheduledWakeStore = ScheduledWakeStore(),
        backend: WakeSchedulerBackend = DualModeWakeSchedulerBackend(),
        bridge: DarkWakeBridgeAssertion? = nil,
        owner: String = ScheduledWakeStore.ownerForUID(),
        evaluationPermitted: Bool = true,
        nowWallSec: (() -> TimeInterval)? = nil, nowEpochSec: (() -> Int64)? = nil,
        isConfirmedOnAC: @escaping () -> Bool = { Power.isConfirmedOnAC },
        providingPowerSource: @escaping () -> String? = { Power.providingPowerSource },
        batteryReading: @escaping () -> BatteryReading? = { Power.battery() },
        batteryThreshold: @escaping () -> Int = { 20 },
        minWakeBattery: @escaping () -> Int = { StayLidState.defaultScheduledWakeMinBattery },
        allowWakeOnBattery: @escaping () -> Bool = { false },
        stopOnSeriousThermal: @escaping () -> Bool = { true },
        powerSnapshotProvider: (() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?))? = nil,
        thermalLevel: @escaping () -> ThermalLevel = { Power.wakeThermalLevel },
        ruleAvailable: @escaping () -> Bool = { Privileged.anyRuleAvailable },
        armWatchdog: @escaping () -> Bool = { false },
        isAppBusyOrPaused: @escaping () -> Bool = { false },
        dispatchMain: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    ) {
        let resolvedBridge = bridge ?? DarkWakeBridgeAssertion()
        self.store = store; self.backend = backend; self.bridge = resolvedBridge; self.owner = owner; self.evaluationPermitted = evaluationPermitted
        self.nowWallSec = nowWallSec ?? (nowEpochSec.map { fn in { TimeInterval(fn()) } } ?? { Date().timeIntervalSince1970 })
        self.isConfirmedOnAC = isConfirmedOnAC; self.providingPowerSource = providingPowerSource
        self.batteryReading = batteryReading; self.batteryThreshold = batteryThreshold; self.minWakeBattery = minWakeBattery
        self.allowWakeOnBattery = allowWakeOnBattery; self.stopOnSeriousThermal = stopOnSeriousThermal; self.powerSnapshotProvider = powerSnapshotProvider
        self.thermalLevel = thermalLevel
        self.ruleAvailable = ruleAvailable; self.armWatchdog = armWatchdog; self.isAppBusyOrPaused = isAppBusyOrPaused; self.dispatchMain = dispatchMain
        if bridge == nil {
            resolvedBridge.isConfirmedOnAC = { [weak self] in self?.isPowerPermittedForWake() ?? false }
        }
    }

    var lastArmedHoldSeconds: Int? { lock.lock(); defer { lock.unlock() }; return _lastArmedHoldSeconds }

    private func takePowerSnapshot() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?) {
        if let provider = powerSnapshotProvider { return provider() }
        let ac = isConfirmedOnAC()
        let bat = batteryReading()
        let prov = providingPowerSource()
        return (bat, ac, prov)
    }

    func isPowerPermittedForWake() -> Bool {
        let snap = takePowerSnapshot()
        return StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: batteryThreshold(),
            minWakeBattery: minWakeBattery(),
            battery: snap.battery
        ).permitted
    }

    var currentActiveHoldRecordID: String? { lock.lock(); defer { lock.unlock() }; return activeHoldRecordID }
    var isEvaluationPermitted: Bool { lock.lock(); defer { lock.unlock() }; return evaluationPermitted && !isStopped }
    func isCurrentActiveWake(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return !isStopped && evaluationPermitted && activeHoldRecordID == id }

    func setSingleInstanceLockAcquired(_ acquired: Bool) {
        lock.lock(); evaluationPermitted = acquired
        if !acquired { evaluationGeneration &+= 1; wakeWallTimer?.cancel(); wakeWallTimer = nil }
        lock.unlock()
    }

    private static func osPresence(in snap: OSScheduledPowerEventsSnapshot?, epoch: Int64, owner: String) -> Bool? {
        guard let s = snap else { return nil }
        if s.events.contains(where: { ScheduledWakeStore.matchesOSIdentity($0, epoch: epoch, owner: owner) }) { return true }
        return s.decodeFailureCount == 0 ? false : nil
    }

    private static func mapBackendError(_ err: WakeSchedulerBackendError) -> WakeScheduleError {
        switch err {
        case .cancelled: return .backendCancelled; case .quotaExceeded: return .quotaExceeded
        case .osQuotaExceeded: return .osQuotaExceeded; case .duplicateTarget: return .duplicateTarget
        case .invalidHorizon: return .invalidTimestamp; case .failed(let msg): return .backendFailed(msg)
        }
    }

    private static func partialOrDirectError(cancelled: [ScheduledWakeRecord], failedIDs: [String], error: WakeScheduleError) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        cancelled.isEmpty ? .failure(error) : .failure(.partialCancelFailed(cancelledIDs: cancelled.map(\.id), failedIDs: failedIDs, reason: error.wireCode))
    }

    @discardableResult
    func reconcileWithOSInventory() -> Bool {
        guard let snap = backend.copyScheduledPowerEventsSnapshot(), snap.decodeFailureCount == 0 else { return false }
        let res = store.reconcileWithOSInventory(owner: owner, osEvents: snap.events, inventoryComplete: true, nowEpochSec: nowEpochSec())
        lock.lock()
        trustedRecordIDs.formUnion(res.confirmedIDs)
        trustedRecordIDs.formIntersection(Set(store.activeScheduledRecords(forOwner: owner).map(\.id)))
        lock.unlock()
        return res.persisted
    }

    func scheduleWake(targetEpochSec: Int64, holdSec: Int, label: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        let now = nowEpochSec()
        guard let preSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        if preSnap.rawCount + 1 >= ScheduledWakeStore.maxTotalOSEvents { return .failure(.osQuotaExceeded) }
        if preSnap.decodeFailureCount > 0 { return .failure(.backendFailed("os_inventory_incomplete")) }
        if Self.osPresence(in: preSnap, epoch: targetEpochSec, owner: owner) == true { return .failure(.duplicateTarget) }
        let pendingRec: ScheduledWakeRecord
        switch store.createPendingAdd(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, nowEpochSec: now) {
        case .failure(let err): return .failure(err)
        case .success(let rec): pendingRec = rec
        }
        if case .failure(let bErr) = backend.scheduleWake(targetEpochSec: targetEpochSec, owner: owner) {
            let mapped = Self.mapBackendError(bErr)
            if Self.osPresence(in: backend.copyScheduledPowerEventsSnapshot(), epoch: targetEpochSec, owner: owner) == false {
                _ = store.removePendingAdd(id: pendingRec.id, owner: owner)
            } else {
                _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: mapped.wireCode)
            }
            return .failure(mapped)
        }
        guard let confirmSnap = backend.copyScheduledPowerEventsSnapshot() else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_inventory_unavailable"); return .failure(.osInventoryUnavailable)
        }
        guard confirmSnap.decodeFailureCount == 0 else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_inventory_incomplete"); return .failure(.backendFailed("os_inventory_incomplete"))
        }
        guard Self.osPresence(in: confirmSnap, epoch: targetEpochSec, owner: owner) == true else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_confirmation_missing"); return .failure(.backendFailed("os_confirmation_missing"))
        }
        switch store.promotePendingAdd(id: pendingRec.id, owner: owner) {
        case .failure(let err): return .failure(err)
        case .success(let scheduled):
            lock.lock(); trustedRecordIDs.insert(scheduled.id); lock.unlock()
            rearmWallTimer(); return .success(scheduled)
        }
    }

    func cancelWake(id: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        lock.lock()
        let isActiveHold = (activeHoldRecordID == id), isReserving = (reservingRecordID == id)
        if isActiveHold {
            holdTimer?.cancel()
            holdTimer = nil
            activeHoldRecordID = nil
        }
        if isReserving { reservingRecordID = nil }
        lock.unlock()
        if isActiveHold {
            bridge.release(forWakeID: id)
            if store.record(id: id, owner: owner)?.status == .reserved,
               case .failure(let err) = store.cancelReservedRecords(owner: owner, id: id, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
                dispatchMain { [weak self] in self?.onWakeHoldRevoked?(id, "user_cancelled") }; return .failure(err)
            }
            dispatchMain { [weak self] in self?.onWakeHoldRevoked?(id, "user_cancelled") }
            return store.record(id: id, owner: owner).map(Result.success) ?? .failure(.notFound)
        }
        if isReserving || store.record(id: id, owner: owner)?.status == .reserved {
            bridge.release(forWakeID: id)
            switch store.cancelReservedRecords(owner: owner, id: id, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
            case .failure(let err): return .failure(err)
            case .success(let list): return (list.first ?? store.record(id: id, owner: owner)).map(Result.success) ?? .failure(.notFound)
            }
        }
        let pendingTarget: ScheduledWakeRecord
        switch store.markPendingCancel(id: id, owner: owner, reason: "cancelling") {
        case .failure(let err): return .failure(err)
        case .success(let rec): pendingTarget = rec
        }
        lock.lock(); trustedRecordIDs.remove(id); lock.unlock()
        if Self.osPresence(in: backend.copyScheduledPowerEventsSnapshot(), epoch: pendingTarget.targetEpochSec, owner: owner) != false,
           case .failure(let bErr) = backend.cancelWake(targetEpochSec: pendingTarget.targetEpochSec, owner: owner) {
            let mapped = Self.mapBackendError(bErr)
            _ = store.updatePendingReason(id: id, owner: owner, reason: mapped.wireCode); return .failure(mapped)
        }
        switch store.markCancelled(id: id, owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
        case .failure(let err): return .failure(err)
        case .success(let updated): rearmWallTimer(); return .success(updated)
        }
    }

    func hasOwnedWakesToCancel() -> Bool {
        let hasLocal = store.allRecords().contains {
            $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel || $0.status == .reserved)
        }
        if hasLocal { return true }
        if let snap = backend.copyScheduledPowerEventsSnapshot() {
            if snap.events.contains(where: { $0.owner == owner && $0.type == WakeHelperShared.wakeEventType }) {
                return true
            }
        }
        return false
    }

    func cancelAllWakes() -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        lock.lock()
        guard !cancelAllInProgress else { lock.unlock(); return .failure(.backendFailed("cancel_all_in_progress")) }
        cancelAllInProgress = true
        defer { lock.lock(); cancelAllInProgress = false; lock.unlock(); rearmWallTimer() }
        let activeID = activeHoldRecordID, reservingID = reservingRecordID
        if activeID != nil { holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil }
        reservingRecordID = nil
        lock.unlock()
        if let aid = activeID { bridge.release(forWakeID: aid); dispatchMain { [weak self] in self?.onWakeHoldRevoked?(aid, "user_cancelled") } }
        if let rid = reservingID { bridge.release(forWakeID: rid) }

        var cancelledRecords: [ScheduledWakeRecord] = []
        switch store.cancelReservedRecords(owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
        case .failure(let err): return .failure(err)
        case .success(let list): cancelledRecords.append(contentsOf: list)
        }
        guard let initialSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        let localPending: [ScheduledWakeRecord]
        switch store.markAllPendingCancel(owner: owner) {
        case .failure(let err): return .failure(err)
        case .success(let list): localPending = list
        }
        lock.lock(); for r in localPending { trustedRecordIDs.remove(r.id) }; lock.unlock()

        var processedEpochs: Set<Int64> = []; let ownedType = WakeHelperShared.wakeEventType
        for (idx, rec) in localPending.enumerated() {
            if Self.osPresence(in: initialSnap, epoch: rec.targetEpochSec, owner: owner) != false && !processedEpochs.contains(rec.targetEpochSec) {
                if case .failure(let bErr) = backend.cancelWake(targetEpochSec: rec.targetEpochSec, owner: owner) {
                    let mapped = Self.mapBackendError(bErr)
                    _ = store.updatePendingReason(id: rec.id, owner: owner, reason: mapped.wireCode)
                    return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: localPending[idx...].map(\.id), error: mapped)
                }
                processedEpochs.insert(rec.targetEpochSec)
            }
            switch store.markCancelled(id: rec.id, owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
            case .failure(let err): return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: localPending[idx...].map(\.id), error: err)
            case .success(let updated): cancelledRecords.append(updated)
            }
        }
        for epoch in Set(initialSnap.events.filter { $0.owner == owner && $0.type == ownedType }.map(\.timeEpochSec)).subtracting(processedEpochs).sorted() {
            if case .failure(let bErr) = backend.cancelWake(targetEpochSec: epoch, owner: owner) {
                return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: ["os-\(epoch)"], error: Self.mapBackendError(bErr))
            }
            processedEpochs.insert(epoch)
        }
        guard let postSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        if postSnap.decodeFailureCount > 0 { return .failure(.backendFailed("os_inventory_incomplete")) }
        if postSnap.events.contains(where: { $0.owner == owner && $0.type == ownedType }) { return .failure(.backendFailed("os_absence_unconfirmed")) }
        return .success(cancelledRecords)
    }

    func reconciledRecords() -> [(record: ScheduledWakeRecord, osPresent: Bool?)] {
        let snap = backend.copyScheduledPowerEventsSnapshot()
        return store.allRecords().filter { $0.owner == owner }.map { ($0, Self.osPresence(in: snap, epoch: $0.targetEpochSec, owner: $0.owner)) }
    }

    func reconciledJSONObjects() -> [[String: Any]] {
        reconciledRecords().map { $0.record.toJSONObject(osPresent: $0.osPresent) }
    }

    func listJSON() -> String {
        let items = reconciledRecords()
        return FastJSONWriter.array(capacity: max(64, items.count * 220)) { w in
            for item in items { item.record.writeJSON(to: &w, osPresent: item.osPresent) }
        }
    }

    func listPlainText() -> String {
        let items = reconciledRecords()
        if items.isEmpty { return "OK wakes=0" }
        let body = items.map { item -> String in
            let r = item.record, iso = ScheduledWakeStore.formatISO8601UTC(r.targetEpochSec)
            let osTag = item.osPresent.map { $0 ? ",os=1" : ",os=0" } ?? ""
            let reasonTag = r.reason.map { ",reason=\($0)" } ?? ""
            return "\(r.id)(\(r.label),at=\(iso),hold=\(r.holdSec)s,status=\(r.status.rawValue)\(reasonTag)\(osTag))"
        }.joined(separator: ",")
        return "OK wakes=\(items.count) \(body)"
    }

    @discardableResult
    func evaluateDueWakes() -> [EvaluationOutcome] {
        lock.lock()
        guard !isStopped, evaluationPermitted else { lock.unlock(); return [] }
        let currentInFlight = inFlightIDs
        lock.unlock()
        guard case .success(let partitioned) = store.partitionDueRecords(nowWallSec: nowWallSec(), owner: owner, excluding: currentInFlight) else {
            Log.write("⚠️ Scheduled wake evaluation skipped: journal persistence failure"); return []
        }
        var claimed: [ScheduledWakeRecord] = []
        lock.lock()
        guard !isStopped, evaluationPermitted else { lock.unlock(); return [] }
        for r in partitioned.eligible where inFlightIDs.insert(r.id).inserted { claimed.append(r) }
        lock.unlock()
        var outcomes: [EvaluationOutcome] = partitioned.missed.map { Log.write("⏰ Scheduled wake \($0.id) (\($0.label)) missed evaluation window"); return .missed($0) }
        for rec in claimed {
            let outcome = processClaimedWake(rec)
            lock.lock(); inFlightIDs.remove(rec.id); lock.unlock()
            if let outcome = outcome { outcomes.append(outcome) }
        }
        rearmWallTimer()
        return outcomes
    }

    private func isRecordTrusted(_ rec: ScheduledWakeRecord) -> Bool {
        lock.lock(); let known = trustedRecordIDs.contains(rec.id); lock.unlock()
        if known { return true }
        guard let snap = backend.copyScheduledPowerEventsSnapshot(), snap.decodeFailureCount == 0,
              Self.osPresence(in: snap, epoch: rec.targetEpochSec, owner: rec.owner) == true else { return false }
        lock.lock(); trustedRecordIDs.insert(rec.id); lock.unlock()
        return true
    }

    private func checkPreEnableGates(_ rec: ScheduledWakeRecord) -> String? {
        let snap = takePowerSnapshot()
        let threshold = batteryThreshold()
        let minBat = minWakeBattery()
        let stopSerious = stopOnSeriousThermal()
        let verdict = StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: threshold,
            minWakeBattery: minBat,
            battery: snap.battery
        )
        if let token = Self.declineToken(for: verdict, providing: snap.providing, battery: snap.battery) { return token }
        if threshold > 0 && snap.battery == nil { return "battery_unavailable" }
        let therm = thermalLevel()
        if StayLidState.wakeThermalBlocks(therm, onBatteryPower: verdict == .battery, holding: false, stopOnSerious: stopSerious) { return "thermal_\(therm)" }
        guard ruleAvailable() else { return "missing_rule" }
        guard !isAppBusyOrPaused() else { return "app_busy_or_paused" }
        guard armWatchdog() else { return "watchdog_unavailable" }
        guard bridge.acquire(forWakeID: rec.id, timeoutSeconds: DarkWakeBridgeAssertion.defaultTimeoutSeconds) else {
            let postSnap = takePowerSnapshot()
            let postVerdict = StayLidState.wakePowerVerdict(
                confirmedAC: postSnap.confirmedAC,
                allowOnBattery: allowWakeOnBattery(),
                batteryThreshold: batteryThreshold(),
                minWakeBattery: minWakeBattery(),
                battery: postSnap.battery
            )
            return Self.declineToken(for: postVerdict, providing: postSnap.providing, battery: postSnap.battery) ?? "bridge_assertion_failed"
        }
        return nil
    }

    private func processClaimedWake(_ rec: ScheduledWakeRecord) -> EvaluationOutcome? {
        lock.lock(); let stoppedOrLocked = isStopped || !evaluationPermitted; lock.unlock()
        guard !stoppedOrLocked else { return nil }
        let claimWall = nowWallSec(), claimNow = Int64(floor(claimWall))
        let earlyBound = Double(rec.targetEpochSec - ScheduledWakeStore.windowEarlySec), lateBound = Double(rec.targetEpochSec + ScheduledWakeStore.windowLateSec)
        guard claimWall >= earlyBound, claimWall <= lateBound else {
            guard claimWall > lateBound,
                  case .success(let missed) = store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: false, status: .missed, reason: "missed_window", nowEpochSec: claimNow) else { return nil }
            return .missed(missed)
        }
        guard isRecordTrusted(rec) else {
            if case .success(let declined) = store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: false, status: .declined, reason: "unverified_record", nowEpochSec: claimNow) {
                Log.write("🛡️ Declined unverified scheduled wake \(rec.id) (\(rec.label))"); return .declined(declined, reason: "unverified_record")
            }
            return nil
        }
        lock.lock()
        guard !isStopped, evaluationPermitted, !cancelAllInProgress,
              case .success(let reserved) = store.reserveRecord(id: rec.id, owner: owner, nowEpochSec: claimNow) else { lock.unlock(); return nil }
        trustedRecordIDs.remove(rec.id)
        let stillActiveForReserve = reservingRecordID == nil && activeHoldRecordID == nil
        if stillActiveForReserve { reservingRecordID = rec.id }
        lock.unlock()
        defer { lock.lock(); if reservingRecordID == rec.id { reservingRecordID = nil }; lock.unlock() }

        func resolutionEpoch(_ wallSec: TimeInterval) -> Int64 {
            Int64(exactly: floor(wallSec)).flatMap {
                ScheduledWakeStore.persistedEpochRange.contains($0) ? $0 : nil
            } ?? claimNow
        }
        func finalizeOutcome(status: ScheduledWakeStatus, reason: String?) -> EvaluationOutcome {
            switch store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: true, status: status, reason: reason, nowEpochSec: resolutionEpoch(nowWallSec())) {
            case .success(let u):
                return status == .fired ? .fired(u) : (status == .missed ? .missed(u) : .declined(u, reason: reason ?? "declined"))
            case .failure:
                if let cur = store.record(id: rec.id, owner: owner), cur.status == .cancelled { return .declined(cur, reason: cur.reason ?? "user_cancelled") }
                Log.write("⚠️ Failed to persist terminal wake status \(status.rawValue) for \(rec.id); durable .reserved claim retained")
                return .persistenceFailed(rec.id)
            }
        }
        if !stillActiveForReserve || (bridge.isHeld && bridge.currentOwnerWakeID != rec.id) { return finalizeOutcome(status: .declined, reason: "app_busy_or_paused") }
        if let reason = checkPreEnableGates(rec) {
            if reason != "app_busy_or_paused" { Log.write("🛡️ Declined scheduled wake \(rec.id) (\(rec.label)): \(reason)") }
            return finalizeOutcome(status: .declined, reason: reason)
        }
        let preAdmitWall = nowWallSec()
        guard preAdmitWall <= lateBound else {
            bridge.release(forWakeID: rec.id)
            return finalizeOutcome(status: .missed, reason: "missed_window")
        }
        guard preAdmitWall >= earlyBound else {
            bridge.release(forWakeID: rec.id)
            return finalizeOutcome(status: .declined, reason: "before_window")
        }
        let preSnap = takePowerSnapshot()
        let preVerdict = StayLidState.wakePowerVerdict(
            confirmedAC: preSnap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: batteryThreshold(),
            minWakeBattery: minWakeBattery(),
            battery: preSnap.battery
        )
        if let r = Self.declineToken(for: preVerdict, providing: preSnap.providing, battery: preSnap.battery) {
            bridge.release(forWakeID: rec.id)
            Log.write("🔌 Declined scheduled wake \(rec.id) (\(rec.label)) before enable: \(r)"); return finalizeOutcome(status: .declined, reason: r)
        }
        guard let admit = onWakeHoldAdmitted else { bridge.release(forWakeID: rec.id); return finalizeOutcome(status: .declined, reason: "no_admission_handler") }

        lock.lock()
        let stillReservedOnDisk = !isStopped && evaluationPermitted && reservingRecordID == rec.id && activeHoldRecordID == nil
            && (store.record(id: rec.id, owner: owner)?.status == .reserved)
        if stillReservedOnDisk { reservingRecordID = nil; activeHoldRecordID = rec.id }
        else if reservingRecordID == rec.id { reservingRecordID = nil }
        lock.unlock()
        guard stillReservedOnDisk else {
            bridge.release(forWakeID: rec.id)
            if let cur = store.record(id: rec.id, owner: owner), cur.status == .cancelled { return .declined(cur, reason: cur.reason ?? "user_cancelled") }
            return finalizeOutcome(status: .declined, reason: "cancelled_before_admission")
        }

        var syncOutcome: EvaluationOutcome = .reserved(reserved)
        admit(reserved) { [weak self] result in
            guard let self = self else { return }
            self.bridge.release(forWakeID: rec.id)
            switch result {
            case .accepted:
                self.lock.lock(); let stillCurrent = !self.isStopped && self.evaluationPermitted && self.activeHoldRecordID == rec.id; self.lock.unlock()
                guard stillCurrent else {
                    _ = self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: "cancelled_during_enable", nowEpochSec: resolutionEpoch(self.nowWallSec()))
                    syncOutcome = .declined(reserved, reason: "cancelled_during_enable"); return
                }
                let postSnap = self.takePowerSnapshot()
                let postThreshold = self.batteryThreshold()
                let postMinBat = self.minWakeBattery()
                let postStopSerious = self.stopOnSeriousThermal()
                let postVerdict = StayLidState.wakePowerVerdict(
                    confirmedAC: postSnap.confirmedAC,
                    allowOnBattery: self.allowWakeOnBattery(),
                    batteryThreshold: postThreshold,
                    minWakeBattery: postMinBat,
                    battery: postSnap.battery
                )
                let postDecline: String? = {
                    if let token = Self.declineToken(for: postVerdict, providing: postSnap.providing, battery: postSnap.battery, lostPhase: "ac_lost_during_enable") { return token }
                    if postThreshold > 0 && postSnap.battery == nil { return "battery_unavailable" }
                    let therm = self.thermalLevel()
                    if StayLidState.wakeThermalBlocks(therm, onBatteryPower: postVerdict == .battery, holding: true, stopOnSerious: postStopSerious) { return "thermal_\(therm)" }
                    return nil
                }()
                if let declineReason = postDecline {
                    self.invalidateActiveHold(forID: rec.id)
                    if case .success(let d) = self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: declineReason, nowEpochSec: resolutionEpoch(self.nowWallSec())) {
                        syncOutcome = .declined(d, reason: declineReason)
                    }
                    self.dispatchMain { [weak self] in self?.onWakeHoldRevoked?(rec.id, declineReason) }; return
                }
                switch self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .fired, reason: nil, nowEpochSec: resolutionEpoch(self.nowWallSec())) {
                case .success(let fired):
                    let onBattery = (postVerdict == .battery)
                    Log.write("⏰ Fired scheduled wake \(fired.id) (\(fired.label), hold=\(fired.holdSec)s\(onBattery ? " [battery]" : ""))")
                    self.armHoldTimer(for: fired); syncOutcome = .fired(fired)
                case .failure:
                    Log.write("⚠️ Failed to persist .fired outcome for \(rec.id); retaining durable .reserved claim and revoking hold")
                    self.invalidateActiveHold(forID: rec.id)
                    self.dispatchMain { [weak self] in self?.onWakeHoldRevoked?(rec.id, "persistence_failed") }
                    syncOutcome = .persistenceFailed(rec.id)
                }
            case .missed(let reason):
                self.invalidateActiveHold(forID: rec.id)
                syncOutcome = (try? self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .missed, reason: reason, nowEpochSec: resolutionEpoch(self.nowWallSec())).get()).map(EvaluationOutcome.missed) ?? .persistenceFailed(rec.id)
            case .declined(let reason):
                self.invalidateActiveHold(forID: rec.id)
                syncOutcome = (try? self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: reason, nowEpochSec: resolutionEpoch(self.nowWallSec())).get()).map { .declined($0, reason: reason) } ?? .persistenceFailed(rec.id)
            }
        }
        return syncOutcome
    }

    private func armHoldTimer(for record: ScheduledWakeRecord) {
        lock.lock()
        guard !isStopped, activeHoldRecordID == record.id else { lock.unlock(); return }
        holdTimer?.cancel(); holdTimer = nil
        _lastArmedHoldSeconds = record.holdSec
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + .seconds(record.holdSec), leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.dispatchMain { [weak self] in self?.handleHoldTimerExpiredOnMain(record: record) } }
        holdTimer = t; lock.unlock(); t.resume()
    }

    func handleHoldTimerExpiredOnMain(record: ScheduledWakeRecord) {
        lock.lock()
        guard !isStopped, activeHoldRecordID == record.id else { lock.unlock(); return }
        holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil
        lock.unlock()
        onWakeHoldExpired?(record)
    }

    func invalidateActiveHold(forID id: String? = nil) {
        lock.lock()
        if let id = id, activeHoldRecordID != id { lock.unlock(); return }
        let prev = activeHoldRecordID; holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil
        lock.unlock()
        if let prev = prev { bridge.release(forWakeID: prev) }
    }

    func cancelActiveHoldTimer() { invalidateActiveHold(forID: nil) }

    func rearmWallTimer() {
        lock.lock()
        wakeWallTimer?.cancel(); wakeWallTimer = nil
        guard !isStopped, evaluationPermitted, !cancelAllInProgress, let earliest = store.earliestScheduledTarget(forOwner: owner) else { lock.unlock(); return }
        let gen = evaluationGeneration
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(wallDeadline: .now() + max(0.05, Double(earliest) - nowWallSec()), leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in
            self?.dispatchMain { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let valid = !self.isStopped && self.evaluationPermitted && !self.cancelAllInProgress && self.evaluationGeneration == gen
                self.lock.unlock()
                if valid { _ = self.evaluateDueWakes() }
            }
        }
        wakeWallTimer = t; lock.unlock(); t.resume()
    }

    func stop() {
        lock.lock()
        isStopped = true; evaluationPermitted = false; evaluationGeneration &+= 1
        wakeWallTimer?.cancel(); wakeWallTimer = nil
        holdTimer?.cancel(); holdTimer = nil
        reservingRecordID = nil; activeHoldRecordID = nil
        lock.unlock()
        bridge.release()
    }
    deinit { stop() }
}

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

