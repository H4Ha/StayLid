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

// MARK: - Design System

struct Tone { let fill, ink, onFill, glow: Color; let glowR, glowY: CGFloat; let lightDiscRim: Bool }

enum Pal {
    static let panelWidth: CGFloat = 336, windowRadius: CGFloat = 14, tileRadius: CGFloat = 12, ctrlRadius: CGFloat = 8, menuGap: CGFloat = 6, edgeMargin: CGFloat = 8
    static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static func dynNS(_ l: NSColor, _ d: NSColor) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l } }
    static func dyn(_ l: NSColor, _ d: NSColor) -> Color { Color(dynNS(l, d)) }
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a) }
    static let tile = dyn(NSColor.white.withAlphaComponent(0.55), NSColor.white.withAlphaComponent(0.07))
    static var tileRim: Color { dyn(NSColor.black.withAlphaComponent(highContrast ? 0.25 : 0.065), NSColor.white.withAlphaComponent(highContrast ? 0.25 : 0.07)) }
    static let tileLift = dyn(NSColor.black.withAlphaComponent(0.04), .clear), tileSheenTop = dyn(.clear, NSColor.white.withAlphaComponent(0.06))
    static let chip = dyn(NSColor.white.withAlphaComponent(0.60), NSColor.white.withAlphaComponent(0.09)), chipHover = dyn(NSColor.white.withAlphaComponent(0.85), NSColor.white.withAlphaComponent(0.13)), chipRim = dyn(NSColor.black.withAlphaComponent(0.06), .clear)
    static let control = dyn(NSColor.black.withAlphaComponent(0.055), NSColor.white.withAlphaComponent(0.09)), controlHover = dyn(NSColor.black.withAlphaComponent(0.085), NSColor.white.withAlphaComponent(0.13))
    static let knob = dyn(.white, NSColor.white.withAlphaComponent(0.22)), knobShadow = dyn(NSColor.black.withAlphaComponent(0.12), .clear)
    static let hairline = dyn(NSColor.black.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0.08)), windowStrokeNS = dynNS(NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.14)), keycapFill = dyn(.white, hex(0x48484A))
    static let primary = Color(NSColor.labelColor), secondary = dyn(NSColor.black.withAlphaComponent(0.60), NSColor.white.withAlphaComponent(0.60))
    static var tertiary: Color { highContrast ? secondary : dyn(NSColor.black.withAlphaComponent(0.42), NSColor.white.withAlphaComponent(0.40)) }
    static let accent = Color(NSColor.controlAccentColor), danger = dyn(hex(0xB42318), hex(0xFF8074)), cta = Color(hex(0x0B7F52)), ctaHover = Color(hex(0x096D46)), ctaPress = Color(hex(0x075C3B))
    private static func tone(_ fl: UInt32, _ fd: UInt32, _ iL: UInt32, _ iD: UInt32, _ onF: UInt32, _ gL: CGFloat, _ gD: CGFloat, _ gR: CGFloat, _ gY: CGFloat, lightRim: Bool = false) -> Tone {
        Tone(fill: dyn(hex(fl), hex(fd)), ink: dyn(hex(iL), hex(iD)), onFill: Color(hex(onF)), glow: dyn(hex(fl, gL), hex(fd, gD)), glowR: gR, glowY: gY, lightDiscRim: lightRim)
    }
    static let neutral = Tone(fill: dyn(NSColor.black.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0.14)), ink: primary, onFill: primary.opacity(0.85), glow: dyn(NSColor.black.withAlphaComponent(0.06), .clear), glowR: 1, glowY: 0.5, lightDiscRim: false)
    static let awake = tone(0x0E9A63, 0x12A068, 0x066B43, 0x45D79C, 0xFFFFFF, 0.35, 0.50, 7, 1)
    static let battery = tone(0xF2A93B, 0xF2A93B, 0x8A5000, 0xFFC060, 0x1D1D1F, 0.25, 0.35, 4.5, 0, lightRim: true)
    static let thermal = tone(0xE5532D, 0xEA5A32, 0xB5391A, 0xFF9D7E, 0xFFFFFF, 0.25, 0.40, 5, 0)
    static let dangerTone = Tone(fill: dyn(hex(0xB42318, 0.10), hex(0xFF8074, 0.16)), ink: danger, onFill: danger, glow: .clear, glowR: 0, glowY: 0, lightDiscRim: false)
    static let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    static func spokenDuration(_ s: TimeInterval) -> String { let m = max(1, Int((max(0, s) / 60).rounded())), h = m / 60, r = m % 60; let hs = L("\(h) \(h == 1 ? "hour" : "hours")", "\(h) 小时"), rs = L("\(r) \(r == 1 ? "minute" : "minutes")", "\(r) 分钟"); return h == 0 ? rs : (r == 0 ? hs : "\(hs) \(rs)") }
    static func compactMinutes(_ m: Int) -> String { m >= 60 ? (m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h\(m % 60)m") : "\(m)m" }
}

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let layoutDur: Double = 0.22
    static let layoutCurve = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    static let openCurve = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
    static let closeCurve = CAMediaTimingFunction(controlPoints: 0.36, 0.0, 0.66, 1.0)
    static let hintFade: Animation = .easeOut(duration: 0.12)
    static var layoutAnim: Animation { reduce ? .easeInOut(duration: 0.12) : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: layoutDur) }
    static var morphAnim: Animation { layoutAnim }
    static var toneCross: Animation { reduce ? .easeInOut(duration: 0.14) : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: layoutDur) }
    static var pressSpring: Animation { reduce ? .easeOut(duration: 0.08) : .spring(response: 0.20, dampingFraction: 0.74) }
    static var knobSpring: Animation { reduce ? .easeInOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86) }
    static var badgeIn: Animation { reduce ? .easeInOut(duration: 0.12) : .easeOut(duration: 0.18) }
    static var drawerSlide: AnyTransition { .opacity }
    static func pageTransition(forward: Bool) -> AnyTransition { reduce ? .opacity : .asymmetric(insertion: AnyTransition.offset(x: forward ? 10 : -10).combined(with: .opacity), removal: AnyTransition.offset(x: forward ? -10 : 10).combined(with: .opacity)) }
}

// MARK: - Panel (AppKit)

enum PanelPage: Equatable { case home, settings, about }
enum SettingsTab: Int, Hashable, CaseIterable { case power, automation, general }

final class PanelUI: ObservableObject {
    @Published var page: PanelPage = .home; @Published var settingsTab: SettingsTab = .power; @Published var navForward = true; @Published var drawerOpen = false; @Published var customMode = 0
    @Published var customMinutes: Int { didSet { UserDefaults.standard.set(customMinutes, forKey: "customDurationMinutes") } }
    @Published var untilMinuteOfDay: Int { didSet { UserDefaults.standard.set(untilMinuteOfDay, forKey: "customUntilMinuteOfDay") } }
    @Published var showKeyHints = false; @Published var recorderArmed = false; @Published var a11yEpoch = 0
    var onHeight: ((CGFloat) -> Void)?
    init() {
        let d = UserDefaults.standard; customMinutes = max(1, min(1440, d.object(forKey: "customDurationMinutes") as? Int ?? 90))
        untilMinuteOfDay = (d.object(forKey: "customUntilMinuteOfDay") as? Int).map { (($0 % 1440) + 1440) % 1440 } ?? ((Calendar.current.component(.hour, from: Calendar.current.date(byAdding: .hour, value: 2, to: Date()) ?? Date()) * 60) % 1440)
    }
    func reportHeight(_ h: CGFloat, for src: PanelPage) { if src == page && h > 10 { onHeight?(h) } }
    func nav(_ to: PanelPage, forward: Bool) {
        navForward = forward; showKeyHints = false; recorderArmed = false
        withAnimation(Motion.morphAnim) {
            drawerOpen = false
            if to == .home { settingsTab = .power }
            page = to
        }
    }
    func selectSettingsTab(_ tab: SettingsTab) {
        guard settingsTab != tab else { return }
        recorderArmed = false
        withAnimation(Motion.layoutAnim) { settingsTab = tab }
    }
    func toggleDrawer() { drawerOpen.toggle() }
    func closeDrawer() { if drawerOpen { drawerOpen = false } }
    func resetForNextOpen() { drawerOpen = false; page = .home; settingsTab = .power; navForward = true; showKeyHints = false; recorderArmed = false }
}

final class StatusPanel: NSPanel {
    var onEscape: (() -> Void)?, onCommandKey: ((String) -> Bool)?, onBareKey: ((String) -> Bool)?
    init(width: CGFloat) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 228), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; level = .statusBar; hidesOnDeactivate = false; becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = true; isMovable = false; isReleasedWhenClosed = false; animationBehavior = .none; setAccessibilityLabel("StayLid")
    }
    override var canBecomeKey: Bool { true }; override var canBecomeMain: Bool { false }; override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, let c = e.charactersIgnoringModifiers?.lowercased(), onCommandKey?(c) == true { return true }
        if mods.isEmpty, !(firstResponder is NSTextView || firstResponder is NSDatePicker), let c = e.charactersIgnoringModifiers?.lowercased(), onBareKey?(c) == true { return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class FirstMouseHostingView<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }
final class WindowBorderView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; needsDisplay = true }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func updateLayer() {
        layer?.cornerRadius = Pal.windowRadius; layer?.borderWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance { self.layer?.borderColor = Pal.windowStrokeNS.cgColor }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class StatusPanelController {
    private let panel: StatusPanel, hosting: FirstMouseHostingView<PanelRoot>, statusItem: NSStatusItem
    private weak var store: AppStore?; let ui = PanelUI()
    private var globalMon: Any?, localMon: Any?, flagsMon: Any?, cmdHoldWork: DispatchWorkItem?, observers: [NSObjectProtocol] = []
    private var generation = 0, closing = false, contentHeight: CGFloat = 228, panelMaxHeight: CGFloat = 720, shownTop: CGFloat?, shownX: CGFloat?, requestedFrame: NSRect?, pendingResizeHeight: CGFloat?, suppressedEventNum: Int?, suppressedAt: CFTimeInterval = 0
    private weak var shownScreen: NSScreen?
    var isShown: Bool { panel.isVisible && !closing }

    init(store: AppStore) {
        self.store = store; self.statusItem = store.statusItem; panel = StatusPanel(width: Pal.panelWidth)
        panel.appearance = store.appearance.nsAppearance
        let vev = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: Pal.panelWidth, height: 228))
        vev.material = .popover; vev.blendingMode = .behindWindow; vev.state = .active; vev.maskImage = Self.roundedMask(Pal.windowRadius)
        hosting = FirstMouseHostingView(rootView: PanelRoot(store: store, ui: ui, clock: store.clock)); hosting.wantsLayer = true; hosting.frame = vev.bounds; hosting.autoresizingMask = [.width, .height]
        let border = WindowBorderView(frame: vev.bounds); border.autoresizingMask = [.width, .height]; vev.addSubview(hosting); vev.addSubview(border); panel.contentView = vev
        ui.onHeight = { [weak self] in self?.contentHeightDidChange($0) }
        panel.onEscape = { [weak self] in guard let s = self, s.isShown, !s.ui.recorderArmed else { return }; if s.ui.drawerOpen { s.ui.closeDrawer() } else if s.ui.page != .home { s.ui.nav(s.ui.page == .about ? .settings : .home, forward: false) } else { s.dismiss(animated: true) } }
        panel.onCommandKey = { [weak self] k in guard let s = self, s.isShown, !s.ui.recorderArmed else { return false }; switch k { case "w": s.dismiss(animated: true); return true; case "q": s.store?.quitApp(); return true; case ",": if s.ui.page != .settings { s.ui.nav(.settings, forward: true) }; return true; default: return false } }
        panel.onBareKey = { [weak self] k in
            guard let s = self, s.isShown, !s.ui.recorderArmed, s.ui.page == .home, let st = s.store, !st.state.isBusy else { return false }
            if k == " " { st.toggleFromUser(); return true }
            if k == "d", st.state.isOn, st.state.lidClosed != true, st.backlight.available { st.dimScreenNow(); return true }
            if k == "o", st.state.deadline == nil { if st.state.autoOffOnLidOpen { st.dispatch(.setAutoOffOnLidOpen(false)) } else { st.enableUntilLidOpens() }; return true }
            guard st.state.deadline == nil else { return false }
            if let m = ["1": 30, "2": 60, "3": 120, "4": 240, "5": 480][k] { st.startTimer(duration: TimeInterval(m * 60)); s.ui.closeDrawer(); return true }
            if k == "t" { s.ui.toggleDrawer(); return true }; return false
        }
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers = [
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in guard let s = self, s.isShown else { return }; s.noteStatusHit(NSApp.currentEvent?.eventNumber); s.dismiss(animated: true) },
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
            ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.ui.a11yEpoch &+= 1 },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
        ]
    }
    deinit { removeMonitors(); observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    func prewarm() {
        guard generation == 0, !panel.isVisible else { return }
        hosting.layoutSubtreeIfNeeded(); panel.alphaValue = 0; panel.setFrame(NSRect(x: -10000, y: -10000, width: Pal.panelWidth, height: contentHeight), display: false)
        panel.orderFrontRegardless(); panel.displayIfNeeded(); panel.orderOut(nil); panel.alphaValue = 1
    }
    func applyAppearance(_ mode: AppAppearance) {
        panel.appearance = mode.nsAppearance
        panel.contentView?.needsDisplay = true
        panel.contentView?.subviews.forEach { $0.needsDisplay = true }
        panel.invalidateShadow()
    }
    func commitFieldEditing() -> Bool { panel.makeFirstResponder(nil) }
    func acceptsShortcutRecordingEvent(_ e: NSEvent) -> Bool { isShown && ui.recorderArmed && (e.window === panel || (e.type == .flagsChanged && e.window == nil && panel.isKeyWindow)) }
    func clearSuppressedToggle() { suppressedEventNum = nil; suppressedAt = 0 }
    func toggle() { if isShown { dismiss(animated: true) } else if !shouldSuppressReopen() { show() } }
    private func noteStatusHit(_ eventNum: Int?) {
        guard let btn = statusItem.button, let win = btn.window, win.convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { return }
        suppressedEventNum = eventNum; suppressedAt = CACurrentMediaTime()
    }
    private func shouldSuppressReopen() -> Bool {
        guard suppressedAt > 0 else { return false }; let cur = NSApp.currentEvent?.eventNumber, saved = suppressedEventNum, age = CACurrentMediaTime() - suppressedAt; clearSuppressedToggle()
        return (saved != nil && saved != 0 && cur != nil && cur != 0) ? (saved == cur) : (age < 0.25)
    }
    private func setInstant(_ body: () -> Void) {
        NSAnimationContext.runAnimationGroup { c in c.duration = 0; body() }
    }
    func show() {
        guard !isShown, Alerts.modalDepth == 0 else { return }
        clearSuppressedToggle(); generation &+= 1; let gen = generation; closing = false; shownTop = nil; shownX = nil; shownScreen = nil; requestedFrame = nil; pendingResizeHeight = nil; panel.ignoresMouseEvents = false
        let (f, scr) = resolvePanelFrame(height: contentHeight)
        shownTop = f.maxY; shownX = f.minX; shownScreen = scr; requestedFrame = f
        let anim = !Motion.reduce
        setInstant { panel.animator().alphaValue = anim ? 0 : 1; panel.animator().setFrame(f, display: false) }
        panel.makeKeyAndOrderFront(nil); guard generation == gen, isShown else { return }
        if anim {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.14
                c.timingFunction = Motion.openCurve
                c.allowsImplicitAnimation = true
                panel.animator().alphaValue = 1
            }
        }
        installMonitors(); store?.panelVisibilityChanged(true)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in guard let s = self, s.generation == gen, s.isShown else { return }; s.statusItem.button?.highlight(true) }
    }
    func dismiss(animated: Bool = true) {
        guard (panel.isVisible || closing), (!closing || !animated) else { return }
        generation &+= 1; let gen = generation; closing = true; shownTop = nil; shownX = nil; shownScreen = nil; requestedFrame = nil; pendingResizeHeight = nil; panel.ignoresMouseEvents = true
        removeMonitors(); statusItem.button?.highlight(false); store?.panelVisibilityChanged(false)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in if let s = self, !s.isShown { s.statusItem.button?.highlight(false) } }
        let finish = { [weak self] in
            guard let s = self, s.generation == gen else { return }
            s.panel.orderOut(nil)
            s.setInstant { s.panel.animator().alphaValue = 1 }
            s.ui.resetForNextOpen(); s.closing = false
        }
        let closingFrame = panel.frame
        setInstant { panel.animator().setFrame(closingFrame, display: false) }
        if animated && !Motion.reduce {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.10
                c.timingFunction = Motion.closeCurve
                c.allowsImplicitAnimation = true
                panel.animator().alphaValue = 0
            }, completionHandler: finish)
        } else { finish() }
    }
    private func contentHeightDidChange(_ raw: CGFloat) {
        let target = max(180, ceil(raw))
        contentHeight = target
        guard isShown else { return }
        let shouldSchedule = pendingResizeHeight == nil
        pendingResizeHeight = target
        guard shouldSchedule else { return }
        let gen = generation
        DispatchQueue.main.async { [weak self] in
            guard let s = self, s.generation == gen, s.isShown, let h = s.pendingResizeHeight else { return }
            s.pendingResizeHeight = nil
            let (f, _) = s.resolvePanelFrame(height: h)
            guard s.requestedFrame != f else { return }
            s.requestedFrame = f
            if !Motion.reduce {
                NSAnimationContext.runAnimationGroup({ c in
                    c.duration = Motion.layoutDur
                    c.timingFunction = Motion.layoutCurve
                    c.allowsImplicitAnimation = true
                    s.panel.animator().setFrame(f, display: true)
                }, completionHandler: { [weak self] in
                    guard let s = self, s.generation == gen, s.isShown else { return }
                    s.panel.invalidateShadow()
                })
            } else {
                s.setInstant { s.panel.animator().setFrame(f, display: true) }
                s.panel.invalidateShadow()
            }
        }
    }
    private func resolvePanelFrame(height pref: CGFloat) -> (NSRect, NSScreen?) {
        let btn = statusItem.button, rawAnchor = btn.flatMap { v in v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) } }
        let anchorScr = rawAnchor.flatMap { r in r.width > 0 && r.height > 0 ? NSScreen.screens.first { $0.frame.intersects(r) } : nil }
        guard let scr = shownScreen ?? anchorScr ?? btn?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return (panel.frame, nil) }
        let vf = scr.visibleFrame, w = min(Pal.panelWidth, max(1, vf.width - 2 * Pal.edgeMargin)), bot = vf.minY + Pal.edgeMargin
        let anchor = rawAnchor.flatMap { $0.height > 0 && $0.minY > vf.minY + 180 ? $0 : nil }, rawTop = max(bot + 1, min(vf.maxY, (anchor?.minY ?? vf.maxY) - Pal.menuGap))
        let top = shownTop.map { max(bot + 1, min(vf.maxY, $0)) } ?? rawTop
        panelMaxHeight = max(180, top - bot); let h = min(pref, panelMaxHeight), cx = anchor?.midX ?? vf.maxX - Pal.edgeMargin - w / 2
        let rawX = min(max((cx - w / 2).rounded(), vf.minX + Pal.edgeMargin), vf.maxX - w - Pal.edgeMargin)
        let x = shownX.map { min(max($0, vf.minX + Pal.edgeMargin), vf.maxX - w - Pal.edgeMargin) } ?? rawX
        return (NSRect(x: x, y: top - h, width: w, height: h), scr)
    }
    private func installMonitors() {
        removeMonitors(); let gen = generation, clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMon = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] e in guard let s = self, s.generation == gen, s.isShown else { return }; s.noteStatusHit(e.eventNumber); s.dismiss(animated: true) }
        localMon = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] e in if let s = self, s.generation == gen, s.isShown, e.window !== s.panel, e.window !== s.statusItem.button?.window { s.dismiss(animated: true) }; return e }
        flagsMon = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            guard let s = self, s.isShown, !s.ui.recorderArmed else { return e }; s.cmdHoldWork?.cancel(); s.cmdHoldWork = nil
            if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
                let w = DispatchWorkItem { [weak self] in if let s = self, s.isShown { withAnimation(Motion.hintFade) { s.ui.showKeyHints = true } } }
                s.cmdHoldWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
            } else if s.ui.showKeyHints { withAnimation(Motion.hintFade) { s.ui.showKeyHints = false } }; return e
        }
    }
    private func removeMonitors() {
        cmdHoldWork?.cancel(); cmdHoldWork = nil
        if let g = globalMon { NSEvent.removeMonitor(g); globalMon = nil }; if let l = localMon { NSEvent.removeMonitor(l); localMon = nil }; if let f = flagsMon { NSEvent.removeMonitor(f); flagsMon = nil }
    }
    static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1; let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { NSColor.black.setFill(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); img.resizingMode = .stretch; return img
    }
}

// MARK: - Reusable Primitives

private enum PageHeightSource: Hashable {
    case home
    case settings(SettingsTab)
    case about
}

private struct PageHeightKey: PreferenceKey {
    static var defaultValue: [PageHeightSource: CGFloat] = [:]
    static func reduce(value: inout [PageHeightSource: CGFloat], nextValue: () -> [PageHeightSource: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

private extension View {
    func measurePageHeight(_ source: PageHeightSource) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: PageHeightKey.self, value: g.size.height >= 180 ? [source: g.size.height] : [:])
        })
    }
    func measureSettingsTabHeight(_ tab: SettingsTab) -> some View {
        background(GeometryReader { g in
            let h = g.frame(in: .named("settingsPage")).maxY
            Color.clear.preference(key: PageHeightKey.self, value: h >= 180 ? [.settings(tab): h] : [:])
        })
    }
}

struct Ticking<C: View>: View { @ObservedObject var clock: TickClock; @ViewBuilder let content: (Date) -> C; var body: some View { content(clock.now) } }

struct Card<C: View>: View {
    var title: String? = nil, pad: CGFloat = 0; @ViewBuilder var content: () -> C
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pal.tileRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if let t = title { Text(t).font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.secondary).padding(.horizontal, 4).accessibility(addTraits: .isHeader) }
            VStack(spacing: 0) { content() }.padding(pad)
                .background(shape.fill(Pal.tile))
                .overlay(ZStack { shape.strokeBorder(LinearGradient(gradient: Gradient(stops: [.init(color: Pal.tileSheenTop, location: 0), .init(color: .clear, location: 0.4)]), startPoint: .top, endPoint: .bottom), lineWidth: 1); shape.strokeBorder(Pal.tileRim, lineWidth: 1) })
                .clipShape(shape).shadow(color: Pal.tileLift, radius: 0.5, y: 0.5)
        }
    }
}

struct CopyPill: View {
    let display: String, payload: String, copyHelp: String, a11y: String
    var monospaced: Bool = true
    @State private var copied = false
    var body: some View {
        HStack(spacing: 6) {
            Text(display).font(monospaced ? .system(size: 10.5, design: .monospaced) : .system(size: 10.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 20).background(Capsule().fill(Pal.control))
            Button(action: {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(payload, forType: .string)
                withAnimation(Motion.hintFade) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation(Motion.hintFade) { copied = false } }
            }) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5, weight: .medium)).foregroundColor(copied ? Pal.awake.ink : Pal.secondary).frame(width: 20, height: 20)
            }.buttonStyle(Press(kind: .plain, radius: 5)).help(copied ? L("Copied", "已复制") : copyHelp).accessibility(label: Text(a11y))
            Spacer()
        }
    }
}

struct Press: ButtonStyle {
    enum Kind { case chip, control, knob, primary, plain, bare, circle, danger }
    var kind: Kind = .control, radius: CGFloat = Pal.ctrlRadius, dimsWhenDisabled = true, hoverBind: Binding<Bool>? = nil, pressBind: Binding<Bool>? = nil
    func makeBody(configuration: Configuration) -> some View { Inner(cfg: configuration, kind: kind, radius: radius, dimsWhenDisabled: dimsWhenDisabled, hoverBind: hoverBind, pressBind: pressBind) }
    private struct Inner: View {
        let cfg: Configuration; let kind: Kind; let radius: CGFloat; let dimsWhenDisabled: Bool; let hoverBind: Binding<Bool>?; let pressBind: Binding<Bool>?
        @State private var hover = false; @Environment(\.isEnabled) private var enabled
        private var bg: Color { switch kind { case .chip: return hover ? Pal.chipHover : Pal.chip; case .control, .circle: return hover ? Pal.controlHover : Pal.control; case .knob: return Pal.knob; case .primary: return cfg.isPressed ? Pal.ctaPress : (hover ? Pal.ctaHover : Pal.cta); case .plain: return hover ? Pal.controlHover : .clear; case .bare: return .clear; case .danger: return hover ? Pal.danger.opacity(0.08) : .clear } }
        var body: some View {
            cfg.label.contentShape(Rectangle()).foregroundColor(kind == .primary ? .white : (kind == .danger ? Pal.danger : Pal.primary))
                .background(Group {
                    if kind == .circle { Circle().fill(bg) }
                    else if kind != .bare && radius >= 10 { let s = Capsule(style: .circular); s.fill(bg).overlay(s.strokeBorder(kind == .chip ? Pal.chipRim : .clear, lineWidth: 1)).shadow(color: kind == .knob ? Pal.knobShadow : .clear, radius: 1, y: 0.5) }
                    else if kind != .bare { let s = RoundedRectangle(cornerRadius: radius, style: .continuous); s.fill(bg).overlay(s.strokeBorder(kind == .chip ? Pal.chipRim : .clear, lineWidth: 1)).shadow(color: kind == .knob ? Pal.knobShadow : .clear, radius: 1, y: 0.5) }
                })
                .scaleEffect(cfg.isPressed && !Motion.reduce && kind != .plain && kind != .bare && kind != .danger ? 0.97 : 1).opacity(enabled || kind == .bare || !dimsWhenDisabled ? 1 : 0.42)
                .animation(Motion.pressSpring, value: cfg.isPressed).animation(Motion.reduce ? nil : .easeOut(duration: hover ? 0.09 : 0.14), value: hover)
                .onHover { hover = $0; hoverBind?.wrappedValue = $0 }.onChange(of: cfg.isPressed) { pressBind?.wrappedValue = $0 }
        }
    }
}

struct Row<T: View>: View {
    var symbol: String? = nil, tone: Tone? = nil, on = false, title: String, subtitle: String? = nil, badge: String? = nil, titleColor: Color = Pal.primary, subtitleColor: Color = Pal.secondary, subtitleLineLimit: Int? = 2, divider = true
    @ViewBuilder var trailing: () -> T
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Group {
                    if let sym = symbol {
                        ZStack { Circle().fill(on ? (tone?.fill ?? Pal.control) : Pal.control); Image(systemName: sym).font(.system(size: 11, weight: .medium)).foregroundColor(on ? (tone?.onFill ?? Pal.primary.opacity(0.75)) : Pal.primary.opacity(0.75)) }
                    } else { Color.clear }
                }.frame(width: 24, height: 24).accessibility(hidden: true).padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: titleColor == Pal.danger ? .medium : .regular)).foregroundColor(titleColor).lineLimit(1)
                    if let sub = subtitle { Text(sub).font(.system(size: 11).monospacedDigit()).foregroundColor(subtitleColor).lineLimit(subtitleLineLimit).fixedSize(horizontal: false, vertical: true) }
                    if let b = badge {
                        Text(b).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(Pal.battery.ink).lineLimit(1)
                            .padding(.horizontal, 6).frame(height: 16).background(Capsule().fill(Pal.battery.fill.opacity(0.18)))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) { trailing() }.padding(.leading, 10)
            }.padding(.leading, 10).padding(.trailing, 12).padding(.vertical, (subtitle == nil && badge == nil) ? 6 : 8).frame(minHeight: (subtitle == nil && badge == nil) ? 38 : 48).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            if divider { Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44) }
        }
    }
}

struct SwitchPill: View {
    let isOn: Bool, pressed: Bool, activeColor: Color, trackW: CGFloat, trackH: CGFloat, knobW: CGFloat, knobPressedW: CGFloat, busy: Bool
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? activeColor : Color.primary.opacity(0.18))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(isOn ? 0 : (Pal.highContrast ? 0.45 : 0.08)), lineWidth: Pal.highContrast ? 1 : 0.5))
                .frame(width: trackW, height: trackH)
            Capsule().fill(Color.white).shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.8)
                .frame(width: (pressed && !busy && !Motion.reduce) ? knobPressedW : knobW, height: knobW).padding(2)
        }.opacity(busy ? 0.45 : 1)
            .animation(Motion.reduce ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isOn)
            .animation(Motion.pressSpring, value: pressed)
    }
}

struct RowSwitch: ToggleStyle {
    let symbol: String, title: String; var tone: Tone? = nil, subtitle: String? = nil, badge: String? = nil, subtitleLineLimit: Int? = 2, busy = false, divider = true
    func makeBody(configuration: Configuration) -> some View { Inner(cfg: configuration, symbol: symbol, title: title, tone: tone, subtitle: subtitle, badge: badge, subtitleLineLimit: subtitleLineLimit, busy: busy, divider: divider) }
    private struct Inner: View {
        let cfg: Configuration; let symbol, title: String; let tone: Tone?; let subtitle, badge: String?; let subtitleLineLimit: Int?; let busy, divider: Bool
        @State private var hover = false; @State private var pressed = false; @Environment(\.isEnabled) private var enabled
        var body: some View {
            Button(action: { cfg.isOn.toggle() }) {
                Row(symbol: symbol, tone: tone, on: cfg.isOn, title: title, subtitle: subtitle, badge: badge, subtitleLineLimit: subtitleLineLimit, divider: divider) {
                    SwitchPill(isOn: cfg.isOn, pressed: pressed, activeColor: Pal.accent, trackW: 34, trackH: 20, knobW: 16, knobPressedW: 19, busy: busy)
                }
            }.buttonStyle(Press(kind: .plain, radius: 0, hoverBind: $hover, pressBind: $pressed)).accessibility(value: Text(cfg.isOn ? L("On", "开") : L("Off", "关")))
        }
    }
}

struct Segmented<T: Hashable>: View {
    let items: [(T, String)]; let selection: T?; let height: CGFloat; let onSelect: (T) -> Void; @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { val, lbl in
                let sel = selection == val
                Button(action: { onSelect(val) }) {
                    Text(lbl).font(.system(size: 11.5, weight: sel ? .semibold : .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundColor(sel ? Pal.primary : Pal.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ZStack { if sel { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Pal.knob).shadow(color: Pal.knobShadow, radius: 1, y: 0.5).matchedGeometryEffect(id: "k", in: ns) } })
                        .contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle()).accessibility(addTraits: sel ? .isSelected : [])
            }
        }.padding(2).frame(height: height).background(RoundedRectangle(cornerRadius: Pal.ctrlRadius, style: .continuous).fill(Pal.control)).animation(Motion.knobSpring, value: selection)
    }
}

struct Stepper3<V: View>: View {
    let dec, inc: () -> Void; let canDec, canInc, big: Bool; let decA11y, incA11y, help: String; @ViewBuilder var value: () -> V
    var body: some View {
        let s: CGFloat = big ? 28 : 20, sz: CGFloat = big ? 12 : 9.5
        HStack(spacing: 4) {
            Button(action: dec) { Image(systemName: "minus").font(.system(size: sz, weight: .semibold)).frame(width: s, height: s) }.buttonStyle(Press(kind: big ? .circle : .control, radius: 5)).disabled(!canDec).accessibility(label: Text(decA11y)).help(help)
            if big { Spacer(minLength: 4) }; value(); if big { Spacer(minLength: 4) }
            Button(action: inc) { Image(systemName: "plus").font(.system(size: sz, weight: .semibold)).frame(width: s, height: s) }.buttonStyle(Press(kind: big ? .circle : .control, radius: 5)).disabled(!canInc).accessibility(label: Text(incA11y)).help(help)
        }
    }
}

struct BatteryGlyph: View {
    let percent: Int, onBattery: Bool, isCharging: Bool, color: Color
    var body: some View {
        let pct = max(0, min(100, percent)), fillW: CGFloat = pct == 0 ? 0 : max(1.5, 11.4 * CGFloat(pct) / 100.0)
        ZStack {
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2.2, style: .continuous).strokeBorder(color.opacity(0.82), lineWidth: 1).frame(width: 15, height: 8.4)
                    if fillW > 0 { RoundedRectangle(cornerRadius: 1, style: .continuous).fill(color).frame(width: fillW, height: 4.8).padding(.leading, 1.8) }
                }
                RoundedRectangle(cornerRadius: 0.7, style: .continuous).fill(color.opacity(0.68)).frame(width: 1.3, height: 3.2)
            }
            if !onBattery || isCharging {
                Image(systemName: "bolt.fill").font(.system(size: 7.5, weight: .black)).offset(x: -1).foregroundColor(.black).blendMode(.destinationOut)
                Image(systemName: "bolt.fill").font(.system(size: 6.5, weight: .bold)).offset(x: -1).foregroundColor(color)
            }
        }.compositingGroup().frame(width: 17.5, height: 10).accessibility(hidden: true)
    }
}

struct Meter: View {
    let symbol: String?, text: String, tint: Color, weight: Font.Weight, a11y: String
    init(symbol: String? = nil, text: String, tint: Color = Pal.secondary, weight: Font.Weight = .regular, a11y: String) { self.symbol = symbol; self.text = text; self.tint = tint; self.weight = weight; self.a11y = a11y }
    var body: some View {
        HStack(spacing: 3.5) {
            if let s = symbol { Image(systemName: s).font(.system(size: 10.5, weight: .medium)) }
            if !text.isEmpty { Text(text).font(.system(size: 11, weight: weight).monospacedDigit()).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
        }.foregroundColor(tint).accessibilityElement(children: .combine).accessibility(label: Text(a11y))
    }
}

struct PageHeader: View {
    let title: String; let showHints: Bool; let back: () -> Void
    var body: some View {
        HStack {
            Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }.buttonStyle(Press(kind: .plain)).accessibility(label: Text(L("Back", "返回"))).keyHint("esc", showHints)
            Spacer(); Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).accessibility(addTraits: .isHeader); Spacer(); Color.clear.frame(width: 28, height: 28).accessibility(hidden: true)
        }.frame(height: 32).padding(.top, 8).padding(.horizontal, 12)
    }
}

private extension View {
    @ViewBuilder func atomicMotion() -> some View {
        if #available(macOS 14.0, *) { self.geometryGroup().compositingGroup() }
        else { self.compositingGroup() }
    }
    func keyHint(_ label: String, _ visible: Bool) -> some View {
        overlay(Group { if visible { Text(label).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(Pal.secondary).padding(.horizontal, 3.5).frame(minWidth: 14, minHeight: 14).background(Capsule().fill(Pal.keycapFill).overlay(Capsule().strokeBorder(Pal.hairline, lineWidth: 0.75))).shadow(color: Color.black.opacity(0.15), radius: 1, y: 0.5).offset(x: 4, y: -5).transition(.opacity).allowsHitTesting(false).accessibility(hidden: true) } }, alignment: .topTrailing)
    }
}

struct UntilTimeField: NSViewRepresentable {
    @Binding var minuteOfDay: Int
    func makeCoordinator() -> Coord { Coord(self) }
    func makeNSView(context: Context) -> NSDatePicker {
        let p = NSDatePicker(); p.datePickerStyle = .textField; p.datePickerElements = .hourMinute; p.calendar = Self.cal; p.timeZone = Self.cal.timeZone; p.locale = .autoupdatingCurrent; p.isContinuous = true
        p.isBezeled = false; p.isBordered = false; p.drawsBackground = false; p.focusRingType = .none; p.textColor = .labelColor; p.alignment = .center
        p.font = NSFont.systemFont(ofSize: 26, weight: .semibold).fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 26) } ?? NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        p.target = context.coordinator; p.action = #selector(Coord.changed(_:)); p.setAccessibilityLabel(L("Stop awake mode at", "定时关闭时刻")); p.dateValue = dateFor(minuteOfDay); return p
    }
    func updateNSView(_ p: NSDatePicker, context: Context) { let c = context.coordinator; c.parent = self; guard c.last != minuteOfDay else { return }; c.last = minuteOfDay; if Self.minute(for: p.dateValue) != minuteOfDay { p.dateValue = dateFor(minuteOfDay) } }
    private static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private func dateFor(_ m: Int) -> Date { Date(timeIntervalSince1970: TimeInterval((((m % 1440) + 1440) % 1440) * 60)) }
    private static func minute(for d: Date) -> Int { let p = cal.dateComponents([.hour, .minute], from: d); return (p.hour ?? 0) * 60 + (p.minute ?? 0) }
    final class Coord: NSObject { var parent: UntilTimeField; var last: Int; init(_ p: UntilTimeField) { parent = p; last = p.minuteOfDay }; @objc func changed(_ s: NSDatePicker) { let m = UntilTimeField.minute(for: s.dateValue); last = m; if parent.minuteOfDay != m { parent.minuteOfDay = m } } }
}

struct ShortcutRecorder: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; @Binding var errorText: String?
    @State private var armed = false; @State private var liveMods = ""; @State private var flash = false; @State private var keyMon: Any?
    private static let reserved: Set<ShortcutSpec> = [12, 13, 43, 4, 49].reduce(into: [ShortcutSpec(keyCode: 49, modifiers: ShortcutSpec.controlBit)]) { $0.insert(ShortcutSpec(keyCode: $1, modifiers: ShortcutSpec.cmdBit)) }

    var body: some View {
        HStack(spacing: 4) {
            if store.shortcut != .defaultShortcut && !armed {
                Button(action: { errorText = nil; if !store.updateShortcut(.defaultShortcut) { errorText = L("Unavailable — try another", "快捷键不可用，请换一个"); NSSound.beep() } }) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold)).foregroundColor(Pal.secondary).frame(width: 20, height: 20)
                }.buttonStyle(Press(kind: .plain, radius: 10)).help(L("Reset to ⌃⌥⌘L", "恢复为 ⌃⌥⌘L")).accessibility(label: Text(L("Reset shortcut to default", "恢复默认快捷键")))
            }
            HStack(spacing: 4) {
                Button(action: { armed ? disarm() : arm() }) {
                    Text(armed ? (liveMods.isEmpty ? L("Press keys…", "请按快捷键…") : liveMods + "…") : (store.shortcut?.displayString ?? L("Click to Record", "点按录制")))
                        .font(.system(size: 12, weight: .medium)).foregroundColor(armed ? Pal.accent : (store.shortcut != nil ? Pal.primary : Pal.secondary))
                        .padding(.leading, 8).padding(.trailing, (!armed && store.shortcut != nil) ? 2 : 8).frame(height: 24).contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle())
                    .accessibility(label: Text(L("Record shortcut", "录制快捷键")))
                    .accessibility(value: Text(armed ? L("Recording", "正在录制") : (store.shortcut?.displayString ?? L("None", "无"))))
                    .accessibility(hint: Text(armed ? L("Press Escape to cancel, Delete to clear", "按 Esc 取消，按 Delete 清除") : L("Press to record a new shortcut", "按下以录制新的快捷键")))
                if !armed, store.shortcut != nil {
                    Button(action: { errorText = nil; _ = store.updateShortcut(nil) }) { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundColor(Pal.tertiary).frame(width: 18, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(PlainButtonStyle()).padding(.trailing, 4).help(L("Clear Shortcut", "清除快捷键")).accessibility(label: Text(L("Clear Shortcut", "清除快捷键")))
                }
            }.background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(armed ? Pal.accent.opacity(0.12) : Pal.control))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(armed || flash ? Pal.accent : .clear, lineWidth: 1.5)).animation(Motion.reduce ? nil : .easeOut(duration: 0.2), value: flash)
        }.onDisappear { disarm() }.onChange(of: ui.recorderArmed) { if !$0 && armed { disarm() } }
    }
    private func arm() {
        disarm(); armed = true; ui.recorderArmed = true; errorText = nil; liveMods = ""
        keyMon = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseUp]) { e in
            if e.type == .leftMouseUp { DispatchQueue.main.async { disarm() }; return e }
            guard store.surface?.acceptsShortcutRecordingEvent(e) == true else { return e }
            var m: UInt32 = 0
            if e.modifierFlags.contains(.command) { m |= ShortcutSpec.cmdBit }; if e.modifierFlags.contains(.shift) { m |= ShortcutSpec.shiftBit }
            if e.modifierFlags.contains(.option) { m |= ShortcutSpec.optionBit }; if e.modifierFlags.contains(.control) { m |= ShortcutSpec.controlBit }
            if e.type == .flagsChanged { liveMods = ((m & ShortcutSpec.controlBit) != 0 ? "⌃" : "") + ((m & ShortcutSpec.optionBit) != 0 ? "⌥" : "") + ((m & ShortcutSpec.shiftBit) != 0 ? "⇧" : "") + ((m & ShortcutSpec.cmdBit) != 0 ? "⌘" : ""); return e }
            if e.keyCode == 53 { disarm(); return nil }
            if (e.keyCode == 51 || e.keyCode == 117) && m == 0 { errorText = nil; _ = store.updateShortcut(nil); disarm(); return nil }
            let spec = ShortcutSpec(keyCode: UInt32(e.keyCode), modifiers: m)
            guard (m & (ShortcutSpec.cmdBit | ShortcutSpec.controlBit | ShortcutSpec.optionBit)) != 0 else { errorText = L("Include ⌘, ⌥ or ⌃", "需包含 ⌘、⌥ 或 ⌃"); NSSound.beep(); return nil }
            guard spec.isValid, !Self.reserved.contains(spec) else { errorText = L("Reserved by macOS", "已被系统占用"); NSSound.beep(); return nil }
            if store.updateShortcut(spec) { errorText = nil; disarm(); flash = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { flash = false } }
            else { errorText = L("Unavailable — try another", "快捷键不可用，请换一个"); NSSound.beep() }; return nil
        }
    }
    private func disarm() { armed = false; ui.recorderArmed = false; liveMods = ""; if let m = keyMon { NSEvent.removeMonitor(m); keyMon = nil } }
}

// MARK: - Hero Model, State Disc & Pages

struct HeroModel {
    let tone: Tone, owl: OwlIcon.State, symbol: String?, title, subtitle: String, resumeLabel: String?, resumePrimary: Bool
    init(state s: StayLidState, visual: DisplayPhase, backlightWarning: Bool) {
        switch visual {
        case .on, .turningOff:
            let hasOtherOwner = s.cliLeaseCount > 0 || s.scheduleHeldWindowID != nil
            let oneShotSub: String? = s.autoOffOnLidOpen ? (
                hasOtherOwner
                    ? (s.lidClosedSeenWhileArmed ? L("Closed, one-shot ends on reopen", "已合盖，再开盖后取消单次") : L("One-shot ends on reopen", "合盖后保持，再开盖取消单次"))
                    : (s.lidClosedSeenWhileArmed ? L("Lid closed, off on reopen", "已合盖，再开盖后关闭") : L("Turns off on lid reopen", "合盖后保持，再开盖关闭"))
            ) : nil
            let sub = oneShotSub ?? (backlightWarning ? L("Stays awake with lid closed", "合盖保持运行") : (s.lidClosed == true ? (!s.clamshellCausesSleep ? L("Lid closed (external display)", "已合盖（外接显示器）") : (s.backlightDimmed ? L("Lid closed, display off", "已合盖，屏幕已熄灭") : L("Lid closed", "已合盖"))) : (s.lidClosed == false ? (s.displayAssertionHeld ? L("Display idle sleep prevented", "已阻止屏幕闲置息屏") : L("Screen off when lid closes", "合盖后自动熄屏")) : L("Stays awake with lid closed", "合盖保持运行"))))
            self.init(tone: Pal.awake, owl: visual == .on ? .on : .off, symbol: nil, title: visual == .on ? L("Active", "运行中") : L("Turning Off…", "正在关闭…"), subtitle: sub, resumeLabel: nil, resumePrimary: false)
        case .turningOn: self.init(tone: Pal.awake, owl: .on, symbol: nil, title: L("Turning On…", "正在开启…"), subtitle: L("Applying…", "正在应用…"), resumeLabel: nil, resumePrimary: false)
        case .pausedThermal: self.init(tone: Pal.thermal, owl: .paused, symbol: "thermometer", title: L("Paused: Overheating", "过热已暂停"), subtitle: L("Resumes at Fair or lower", "降到「偏热」或更低后自动恢复"), resumeLabel: L("Resume Anyway", "仍然恢复"), resumePrimary: false)
        case .pausedBattery:
            if s.isAcOnly { self.init(tone: Pal.battery, owl: .paused, symbol: "bolt.slash.fill", title: L("Paused: Unplugged", "未接电源已暂停"), subtitle: L("Resumes when plugged in", "接通电源后自动恢复"), resumeLabel: L("Resume Anyway", "仍然恢复"), resumePrimary: false) }
            else { self.init(tone: Pal.battery, owl: .paused, symbol: "battery.25", title: L("Paused: Low Battery", "低电量已暂停"), subtitle: L("Resumes on power or at ≥\(s.batteryResumePercent)%", "接通电源或电量 ≥\(s.batteryResumePercent)% 时恢复"), resumeLabel: L("Resume Now", "立即恢复"), resumePrimary: true) }
        case .off: self.init(tone: Pal.neutral, owl: .off, symbol: nil, title: L("Off", "已关闭"), subtitle: L("Normal macOS sleep", "合盖正常休眠"), resumeLabel: nil, resumePrimary: false)
        }
    }
    private init(tone: Tone, owl: OwlIcon.State, symbol: String?, title: String, subtitle: String, resumeLabel: String?, resumePrimary: Bool) { self.tone = tone; self.owl = owl; self.symbol = symbol; self.title = title; self.subtitle = subtitle; self.resumeLabel = resumeLabel; self.resumePrimary = resumePrimary }
}

/// The owl on a tone-filled disc with an optional circular timer progress ring.
struct StateDisc: View {
    let model: HeroModel, clock: TickClock, state: StayLidState, showBusy: Bool
    var body: some View {
        ZStack {
            if state.deadline != nil {
                Ticking(clock: clock) { now in
                    let frac = state.timerFractionRemaining(now: now.timeIntervalSince1970) ?? 0
                    let ringFill = state.isPaused ? model.tone.fill : Pal.awake.fill
                    let ang = Angle.degrees(max(0, min(1, frac)) * 360 - 90)
                    ZStack {
                        Circle().stroke(ringFill.opacity(0.18), lineWidth: 2.5)
                        Circle().trim(from: 0, to: CGFloat(frac))
                            .stroke(AngularGradient(gradient: Gradient(colors: [ringFill.opacity(0.65), ringFill]), center: .center, startAngle: .degrees(0), endAngle: .degrees(max(1, frac * 360))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if state.isOn && frac > 0.02 {
                            Circle().fill(Color.white.opacity(0.95)).frame(width: 1.8, height: 1.8)
                                .offset(x: cos(CGFloat(ang.radians)) * 24, y: sin(CGFloat(ang.radians)) * 24)
                        }
                    }.frame(width: 48, height: 48).accessibility(label: Text(L("Timer progress", "定时进度"))).accessibility(value: Text("\(Int(frac * 100))%"))
                }.transition(Motion.reduce ? .opacity : AnyTransition.scale(scale: 0.88).combined(with: .opacity))
            }
            ZStack {
                Circle().fill(showBusy ? model.tone.fill.opacity(0.65) : model.tone.fill)
                    .overlay(Circle().fill(LinearGradient(gradient: Gradient(colors: [Color.white.opacity(model.owl == .off ? 0 : 0.18), .clear]), startPoint: .top, endPoint: .center)))
                    .overlay(Circle().strokeBorder(model.tone.lightDiscRim ? Color.black.opacity(0.10) : (model.owl == .off ? Pal.hairline : .clear), lineWidth: 0.5))
                    .frame(width: 40, height: 40).shadow(color: model.tone.glow, radius: model.tone.glowR * 0.5, y: model.tone.glowY * 0.6)
                ZStack {
                    ForEach(OwlIcon.State.allCases, id: \.self) { st in
                        let active = model.owl == st
                        Image(nsImage: OwlIcon.glyph(st)).resizable().interpolation(.high).renderingMode(.template).frame(width: 22, height: 22).foregroundColor(model.tone.onFill)
                            .scaleEffect(active || Motion.reduce ? 1 : 0.88).offset(y: active || Motion.reduce ? 0 : (st == .on ? 1.1 : -0.7)).opacity(active ? 1 : 0)
                    }
                }.opacity(showBusy ? 0.35 : 1)
                if let sym = model.symbol, !showBusy {
                    ZStack { Circle().fill(Color.black).frame(width: 19, height: 19).blendMode(.destinationOut); Circle().fill(model.tone.fill).frame(width: 15.5, height: 15.5); Image(systemName: sym).font(.system(size: 8, weight: .bold)).foregroundColor(model.tone.onFill) }
                        .offset(x: 14.5, y: 14.5).transition(Motion.reduce ? .opacity : AnyTransition.scale(scale: 0.6).combined(with: .opacity))
                }
            }.compositingGroup().animation(Motion.badgeIn, value: model.symbol)
            if showBusy { ProgressView().scaleEffect(0.5).frame(width: 16, height: 16) }
        }.frame(width: 50, height: 50).accessibility(hidden: true)
    }
}

/// The one on/off affordance on Home. Brand green (not the system accent) because it mirrors the owl disc's state colour.
struct HeroSwitch: View {
    let isOn: Bool, pressed: Bool
    var body: some View {
        SwitchPill(isOn: isOn, pressed: pressed, activeColor: Pal.awake.fill, trackW: 38, trackH: 22, knobW: 18, knobPressedW: 21, busy: false)
            .accessibility(hidden: true)
    }
}

struct PanelRoot: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    private var activeHeightSource: PageHeightSource {
        switch ui.page {
        case .home: return .home
        case .settings: return .settings(ui.settingsTab)
        case .about: return .about
        }
    }
    var body: some View {
        let _ = store.language; let _ = store.appearance
        let source = activeHeightSource
        let stack = ZStack(alignment: .top) {
            switch ui.page {
            case .home: HomePage(store: store, ui: ui, clock: clock).measurePageHeight(.home).transition(Motion.pageTransition(forward: ui.navForward))
            case .settings: SettingsPage(store: store, ui: ui).transition(Motion.pageTransition(forward: ui.navForward))
            case .about: AboutPage(store: store, ui: ui).measurePageHeight(.about).transition(Motion.pageTransition(forward: ui.navForward))
            }
        }.frame(width: Pal.panelWidth, alignment: .top).fixedSize(horizontal: false, vertical: true)
            .transformPreference(PageHeightKey.self) { values in
                values = values[source].map { [source: $0] } ?? [:]
            }
            .onPreferenceChange(PageHeightKey.self) { values in
                if let h = values[activeHeightSource], h >= 180 { ui.reportHeight(h, for: ui.page) }
            }
            .id(ui.a11yEpoch)
        ScrollView(.vertical, showsIndicators: false) { stack }
            .frame(width: Pal.panelWidth, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Home follows the same grammar as Settings: section header (x = 16) above an inset-grouped tile (content x = 24),
/// one control per job, and colour used only where it carries state (owl disc, switch, timer progress).
struct HomePage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    @State private var heroHover = false; @State private var heroPressed = false; @State private var showBusy = false; @State private var busyWork: DispatchWorkItem?
    private var phase: DisplayPhase { store.state.displayPhase }
    private var visual: DisplayPhase { phase == .turningOn && !showBusy ? (store.state.pausedForThermal ? .pausedThermal : (store.state.pausedForLowBattery ? .pausedBattery : .off)) : (phase == .turningOff && !showBusy ? .on : phase) }
    private var backlightWarning: Bool { !store.backlight.available || store.state.dimFailures >= StayLidState.maxDimFailures }

    var body: some View {
        let s = store.state, model = HeroModel(state: s, visual: visual, backlightWarning: backlightWarning)
        let canDim = s.isOn && s.lidClosed != true && store.backlight.available
        let showLast = !s.isOn && !s.isPaused && !ui.drawerOpen && s.lastSession != nil
        let showUpgrade = store.shouldShowHelperUpgradeCard
        let layoutKey = "\(visual)-\(canDim)-\(s.deadline != nil)-\(s.autoOffOnLidOpen)-\(s.lidClosedSeenWhileArmed)-\(ui.drawerOpen)-\(!store.cliLeaseLabels.isEmpty)-\(s.isCliLingering)-\(s.isRecoveringOwnerlessDisable)-\(showLast)-\(s.isOn && backlightWarning)-\(showUpgrade)"
        VStack(alignment: .leading, spacing: 0) {
            statusTile(s, model).padding(.top, 12).padding(.horizontal, 12)
            powerLine(s)
            if showUpgrade {
                HelperUpgradeCard(store: store)
                    .padding(.top, 10).padding(.horizontal, 12)
                    .transition(Motion.drawerSlide)
            }
            timerSection(s, model).padding(.top, 14).padding(.horizontal, 12)
            if showLast, let last = s.lastSession {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 10, weight: .medium)).accessibility(hidden: true)
                    Text(lastSessionLine(last)).font(.system(size: 10.5).monospacedDigit()).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }.foregroundColor(Pal.tertiary).padding(.top, 8).padding(.horizontal, 16).atomicMotion().accessibilityElement(children: .combine).transition(.opacity)
            }
            Rectangle().fill(Pal.hairline).frame(height: 1).padding(.top, 14).padding(.horizontal, 12)
            HStack {
                Button(action: { ui.nav(.settings, forward: true) }) { HStack(spacing: 5) { Image(systemName: "gearshape").font(.system(size: 12)).accessibility(hidden: true); Text(L("Settings", "设置")).font(.system(size: 12, weight: .medium)) }.foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 28) }.buttonStyle(Press(kind: .plain)).keyHint("⌘,", ui.showKeyHints)
                Spacer()
                Button(action: { store.quitApp() }) { HStack(spacing: 5) { Image(systemName: "power").font(.system(size: 12)).accessibility(hidden: true); Text(L("Quit", "退出")).font(.system(size: 12, weight: .medium)) }.foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 28) }.buttonStyle(Press(kind: .plain)).keyHint("⌘Q", ui.showKeyHints)
            }.frame(height: 36).padding(.horizontal, 10).padding(.vertical, 2).atomicMotion()
        }.animation(Motion.layoutAnim, value: layoutKey)
    }

    // MARK: Status tile — state, the single switch, and actions that only exist while on

    @ViewBuilder private func statusTile(_ s: StayLidState, _ model: HeroModel) -> some View {
        let switchShown = model.resumeLabel == nil, switchOn = phase == .on || phase == .turningOn
        let canDim = s.isOn && s.lidClosed != true && store.backlight.available
        Card(pad: 0) {
            Button(action: { if !store.state.isBusy { store.toggleFromUser() } }) {
                HStack(spacing: 10) {
                    StateDisc(model: model, clock: clock, state: s, showBusy: showBusy)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title).id(model.title).font(.system(size: 14, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1).transition(.opacity).keyHint(L("Space", "空格"), ui.showKeyHints && switchShown)
                        Text(model.subtitle).id(model.subtitle).font(.system(size: 12)).foregroundColor(Pal.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true).transition(.opacity)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if switchShown { HeroSwitch(isOn: switchOn, pressed: heroPressed && !s.isBusy).opacity(showBusy ? 0.5 : 1) }
                }.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 66).contentShape(Rectangle())
                    .background(Pal.controlHover.opacity(heroHover && !s.isBusy ? 0.5 : 0))
            }.buttonStyle(Press(kind: .bare, hoverBind: $heroHover, pressBind: $heroPressed)).disabled(s.isBusy)
                .help(s.isOn ? (s.displayAssertionHeld ? L("Click or press Space to turn off. Display idle sleep is prevented while open and resumes when closed.", "点击或按空格关闭。当前已阻止开盖时屏幕闲置息屏，合盖后仍会自动熄屏。") : L("Click or press Space to turn off.", "点击或按空格关闭。")) : L("Turn on or off (Space)", "开启或关闭（空格）")).accessibility(label: Text(L("Keep awake with lid closed", "合盖保持运行"))).accessibility(value: Text("\(model.title). \(model.subtitle)")).accessibility(hint: Text(L("Turns StayLid on or off", "开启或关闭 StayLid")))
                .onAppear { busyWork?.cancel(); busyWork = nil; showBusy = s.isBusy }.onDisappear { busyWork?.cancel(); busyWork = nil }
                .onChange(of: s.isBusy) { b in busyWork?.cancel(); busyWork = nil; if b { let w = DispatchWorkItem { if store.state.isBusy { showBusy = true } }; busyWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w) } else { showBusy = false } }
                .zIndex(1)

            if let resume = model.resumeLabel {
                HStack(spacing: 8) {
                    Button(action: { if s.isPaused { store.toggleFromUser() } }) { Text(resume).font(.system(size: 12, weight: model.resumePrimary ? .semibold : .medium)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(Press(kind: model.resumePrimary ? .primary : .control)).keyHint(L("Space", "空格"), ui.showKeyHints)
                    Button(action: { if s.isPaused { store.dispatch(.cancelSafetyPause) } }) { Text(L("Stay Off", "保持关闭")).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(Press(kind: .control)).help(L("Cancels auto-resume and keeps StayLid off", "取消自动恢复，保持关闭"))
                }.padding(.horizontal, 14).padding(.bottom, 14)
            }
            if !store.cliLeaseLabels.isEmpty {
                let leaseText = store.cliLeaseLabels.count == 1
                    ? L("CLI holding for \(store.cliLeaseLabels[0])", "命令行保持运行：\(store.cliLeaseLabels[0])")
                    : L("CLI holding for \(store.cliLeaseLabels.count) tasks", "命令行保持运行：\(store.cliLeaseLabels.count) 个任务")
                tileDivider
                HStack(spacing: 10) {
                    rowGlyph("terminal", fill: Pal.awake.fill.opacity(0.14), ink: Pal.awake.ink)
                    Text(leaseText).font(.system(size: 12.5)).foregroundColor(Pal.primary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).frame(height: 44).accessibilityElement(children: .combine)
            } else if s.isOn, let lingerDl = s.cliLingerDeadline {
                tileDivider
                Ticking(clock: clock) { _ in
                    let rem = max(0, Int((lingerDl - MonotonicClock.continuousNowSeconds()).rounded(.up)))
                    HStack(spacing: 10) {
                        rowGlyph("timer", fill: Pal.awake.fill.opacity(0.14), ink: Pal.awake.ink)
                        Text(L("CLI cooldown: finishing in \(rem)s…", "命令行缓冲中：\(rem) 秒后关闭…"))
                            .font(.system(size: 12).monospacedDigit()).foregroundColor(Pal.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Button(action: { store.dispatch(.cancelCliLinger) }) {
                            Text(L("Finish Now", "立即结束")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 9).frame(height: 24)
                        }.buttonStyle(Press(kind: .chip, radius: 12)).disabled(s.isBusy)
                            .help(L("End CLI cooldown immediately and restore normal sleep", "立即结束命令行缓冲并恢复正常休眠"))
                    }.padding(.horizontal, 12).frame(height: 44)
                }
            }
            if s.isOn && s.isRecoveringOwnerlessDisable {
                warningBanner(
                    s.disableRetryAt != nil
                        ? L("Could not restore normal sleep — retrying…", "无法恢复正常休眠，正在重试…")
                        : L("Could not restore normal sleep — turn off or run sudo pmset -a disablesleep 0", "无法恢复正常休眠，请手动关闭或运行 sudo pmset -a disablesleep 0"),
                    color: Pal.danger, lines: 3
                )
            }
            if s.isOn && backlightWarning {
                warningBanner(L("Cannot control display brightness; screen may stay on with lid closed", "无法控制屏幕亮度，合盖后屏幕可能不灭"), color: Pal.battery.ink, lines: 2)
            }
            if canDim {
                VStack(spacing: 0) {
                    tileDivider
                    Button(action: { if !store.state.isBusy { store.dimScreenNow() } }) {
                        HStack(spacing: 10) {
                            rowGlyph("display", fill: Pal.control, ink: Pal.primary.opacity(0.75))
                            Text(L("Turn Off Screen Now", "立即熄灭屏幕")).font(.system(size: 13)).foregroundColor(Pal.primary).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true).keyHint("D", ui.showKeyHints)
                        }.padding(.horizontal, 12).frame(height: 46).contentShape(Rectangle())
                    }.buttonStyle(Press(kind: .plain, radius: 0, dimsWhenDisabled: false)).disabled(s.isBusy)
                        .help(L("Black out the built-in display while keeping your Mac awake (D). Move trackpad or press any key to wake.", "保持 Mac 运行并立即熄灭内建屏幕（D）。移动触控板或按任意键即刻亮屏。"))
                        .accessibility(hint: Text(L("Your Mac keeps running. Move the trackpad or press any key to wake the screen.", "电脑继续运行；移动触控板或按任意键即可亮屏。")))
                }.transition(Motion.drawerSlide)
            }
        }
    }

    private var tileDivider: some View { Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 72) }
    private func rowGlyph(_ symbol: String, fill: Color, ink: Color) -> some View {
        ZStack { Circle().fill(fill); Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundColor(ink) }.frame(width: 28, height: 28).frame(width: 50).accessibility(hidden: true)
    }
    @ViewBuilder private func warningBanner(_ text: String, color: Color, lines: Int) -> some View {
        tileDivider
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundColor(color).frame(width: 50, height: 15)
            Text(text).font(.system(size: 11.5)).foregroundColor(color).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, 12).accessibilityElement(children: .combine)
    }

    // MARK: Power line — passive battery / guard / thermal context, one quiet caption under the status tile

    @ViewBuilder private func powerLine(_ s: StayLidState) -> some View {
        let hot = s.thermal.rawValue >= ThermalLevel.fair.rawValue
        if s.battery != nil || hot {
            HStack(spacing: 6) {
                if let b = s.battery {
                    let low = b.onBattery && s.batteryThreshold > 0 && (s.isAcOnly || b.percent <= s.batteryThreshold)
                    let glyphCol = (!b.onBattery && b.isCharging) ? Pal.awake.fill : (low ? Pal.battery.ink : Pal.secondary)
                    HStack(spacing: 4) {
                        BatteryGlyph(percent: b.percent, onBattery: b.onBattery, isCharging: b.isCharging, color: glyphCol)
                        let pctText = Text("\(b.percent)%").foregroundColor(low ? Pal.battery.ink : Pal.secondary)
                        let batLabel = (b.onBattery ? b.minutesRemaining.map { pctText + Text(" \(Pal.compactMinutes($0))").foregroundColor(Pal.tertiary) } : nil) ?? pctText
                        batLabel.font(.system(size: 11).monospacedDigit()).lineLimit(1).fixedSize()
                    }.accessibilityElement(children: .combine).accessibility(label: Text(b.onBattery ? L("Battery \(b.percent)%", "电量 \(b.percent)%") : L("Battery \(b.percent)%, on power adapter", "电量 \(b.percent)%，已接电源"))).help(batteryTooltip(b))
                    Rectangle().fill(Pal.hairline).frame(width: 1, height: 9).padding(.horizontal, 1).accessibility(hidden: true)
                    Button(action: { ui.nav(.settings, forward: true) }) {
                        let t = s.batteryThreshold, txt = t == 0 ? L("No Guard", "不限电量") : (s.isAcOnly ? L("AC Only", "仅插电") : L("Pause ≤\(t)%", "≤\(t)% 暂停")), near = b.onBattery && t > 0 && (s.isAcOnly || b.percent <= t + 5)
                        HStack(spacing: 3) {
                            Text(txt).font(.system(size: 11).monospacedDigit()).foregroundColor(near ? Pal.battery.ink : Pal.secondary).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundColor(Pal.tertiary)
                        }.padding(.horizontal, 5).frame(height: 20).accessibilityElement(children: .ignore).accessibility(label: Text(L("Low-battery pause: \(txt)", "低电量暂停：\(txt)")))
                    }.buttonStyle(Press(kind: .plain, radius: 10)).padding(.leading, -5).help(L("Low-battery pause — change in Settings", "低电量暂停 — 在设置中调整")).accessibility(hint: Text(L("Opens Settings", "打开设置")))
                }
                Spacer(minLength: 0)
                ZStack {
                    if hot {
                        Meter(symbol: "thermometer", text: s.thermal == .critical ? L("Too Hot", "过热") : (s.thermal == .serious ? L("Hot", "较热") : ""), tint: s.thermal == .fair ? Pal.secondary : Pal.thermal.ink, weight: s.thermal == .critical ? .semibold : .regular, a11y: thermalTooltip(s)).help(thermalTooltip(s)).transition(.opacity)
                    }
                }.animation(Motion.reduce ? nil : .easeInOut(duration: 0.2), value: s.thermal)
            }.frame(height: 20).padding(.top, 8).padding(.horizontal, 16).atomicMotion()
        }
    }

    // MARK: Timer section — header + one tile holding presets, the custom drawer, or the live countdown

    @ViewBuilder private func timerSection(_ s: StayLidState, _ model: HeroModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(s.deadline != nil ? (s.isPaused ? L("Counting while paused", "暂停期间照常计时") : L("Auto-Off Timer", "定时关闭")) : (s.isOn || s.isPaused ? L("Auto-Off Timer", "定时关闭") : L("Start with Timer", "定时开启")))
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.secondary).accessibility(addTraits: .isHeader)
                Spacer(minLength: 4)
                if let dl = s.deadline {
                    Ticking(clock: clock) { Text(untilText(dl, now: $0)).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary) }
                } else if s.isOn, let st = s.sessionStartedAt {
                    Ticking(clock: clock) { let sec = max(0, $0.timeIntervalSince1970 - st); Text(L("On for \(StayLidCore.formatCompactBadge(sec))", "已运行 \(StayLidCore.formatCompactBadge(sec))")).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary) }
                }
            }.frame(height: 16).padding(.horizontal, 4).atomicMotion()
            Card(pad: 0) {
                if let dl = s.deadline { countdown(dl, s, model).transition(.opacity) }
                else {
                    presets(s).zIndex(1).transition(.opacity)
                    if ui.drawerOpen {
                        VStack(spacing: 0) {
                            Rectangle().fill(Pal.hairline).frame(height: 1)
                            drawer(s)
                        }.transition(Motion.drawerSlide)
                    }
                }
            }
        }.onChange(of: s.deadline != nil) { if $0 { ui.closeDrawer() } }
    }

    @ViewBuilder private func countdown(_ dl: TimeInterval, _ s: StayLidState, _ model: HeroModel) -> some View {
        HStack(spacing: 6) {
            Ticking(clock: clock) { now in
                let rem = max(0, dl - now.timeIntervalSince1970)
                Text(StayLidCore.formatRemaining(rem)).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(s.isPaused ? model.tone.ink : Pal.primary).fixedSize(horizontal: true, vertical: false).accessibility(label: Text(L("Time remaining", "剩余时间"))).accessibility(value: Text(Pal.spokenDuration(rem)))
            }
            Spacer(minLength: 4)
            if s.isOn {
                ForEach([(900.0, "+15m", L("Add 15 minutes", "增加 15 分钟")), (1800.0, "+30m", L("Add 30 minutes", "增加 30 分钟"))], id: \.0) { sec, lbl, a11y in
                    Button(action: { store.dispatch(.extendTimer(seconds: sec)) }) { Text(lbl).font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit()).frame(width: 48, height: 28) }.buttonStyle(Press(kind: .control, radius: 7)).accessibility(label: Text(a11y))
                }
            }
            Button(action: { store.dispatch(.cancelTimer) }) { Text(s.isOn ? L("Clear", "取消") : L("Cancel Timer", "取消定时")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false).foregroundColor(Pal.secondary).padding(.horizontal, 7).frame(height: 28) }.buttonStyle(Press(kind: .plain, radius: 7)).padding(.trailing, -4).help(s.isOn ? L("Cancel timer and keep StayLid on", "仅取消定时，StayLid 继续保持运行") : L("Cancel the timer", "取消定时")).accessibility(label: Text(L("Cancel Timer", "取消定时")))
        }.padding(.horizontal, 14).padding(.vertical, 12)
    }

    @ViewBuilder private func presets(_ s: StayLidState) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array([(30, "30m"), (60, "1h"), (120, "2h"), (240, "4h"), (480, "8h")].enumerated()), id: \.offset) { idx, item in
                    let (mins, lbl) = item, key = "\(idx + 1)", spoken = mins < 60 ? L("\(mins) minutes", "\(mins) 分钟") : (mins == 60 ? L("1 hour", "1 小时") : L("\(mins / 60) hours", "\(mins / 60) 小时"))
                    Button(action: { if !store.state.isBusy { store.startTimer(duration: TimeInterval(mins * 60)); ui.closeDrawer() } }) { Text(lbl).font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }
                        .buttonStyle(Press(kind: .control, radius: 7, dimsWhenDisabled: false)).disabled(s.isBusy).keyHint(key, ui.showKeyHints).help(L("Keep awake for \(spoken) (\(key))", "保持运行 \(spoken)（\(key)）")).accessibility(label: Text(spoken))
                }
            }
            HStack(spacing: 0) {
                if s.isOn && s.autoOffOnLidOpen {
                    Button(action: { store.dispatch(.setAutoOffOnLidOpen(false)) }) {
                        HStack(spacing: 5) {
                            Image(systemName: "laptopcomputer").font(.system(size: 10.5, weight: .medium))
                            Text(L("Until Lid Reopens", "单次合盖")).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).opacity(0.8)
                        }.foregroundColor(Pal.awake.ink).padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(Pal.awake.fill.opacity(0.14)))
                    }.buttonStyle(PlainButtonStyle()).keyHint("O", ui.showKeyHints).help(L("One-shot active: stays awake while closed, then turns off when you reopen the lid (an active schedule or CLI task can keep StayLid on). Click to cancel (O).", "已开启单次合盖：合盖期间保持运行，再开盖时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）。点击取消（O）。")).accessibility(label: Text(L("Cancel Until Lid Reopens", "取消单次合盖")))
                } else if !s.isPaused {
                    Button(action: { if !store.state.isBusy { store.enableUntilLidOpens(); ui.closeDrawer() } }) {
                        HStack(spacing: 5) {
                            Image(systemName: "laptopcomputer").font(.system(size: 10.5, weight: .medium))
                            Text(L("Until Lid Reopens", "单次合盖")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        }.foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 24)
                    }.buttonStyle(Press(kind: .plain, radius: 12, dimsWhenDisabled: false)).padding(.leading, -8).disabled(s.isBusy).keyHint("O", ui.showKeyHints)
                        .help(s.isOn ? L("Stays awake the next time you close the lid, then turns off automatically when you reopen it (an active schedule or CLI task can keep StayLid on) (O).", "本次合盖期间保持运行，等你下次再打开盖子时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）（O）。") : L("Turns StayLid on for your next lid close, then turns off automatically when you reopen it (an active schedule or CLI task can keep StayLid on) (O).", "开启并在下次合盖期间保持运行，再打开盖子时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）（O）。"))
                }
                Spacer(minLength: 6)
                Button(action: { ui.toggleDrawer() }) {
                    HStack(spacing: 4) {
                        Text(L("Custom", "自定义")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).rotationEffect(.degrees(ui.drawerOpen ? 180 : 0)).animation(Motion.layoutAnim, value: ui.drawerOpen).accessibility(hidden: true)
                    }.foregroundColor(ui.drawerOpen ? Pal.primary : Pal.secondary).padding(.horizontal, 8).frame(height: 24)
                }.buttonStyle(Press(kind: .plain, radius: 12)).padding(.trailing, -8).keyHint("T", ui.showKeyHints).help(L("Custom timer (T)", "自定义定时（T）")).accessibility(label: Text(L("Custom timer", "自定义定时"))).accessibility(value: Text(ui.drawerOpen ? L("Expanded", "已展开") : L("Collapsed", "已收起")))
            }.frame(height: 24)
        }.padding(12)
    }

    @ViewBuilder private func drawer(_ s: StayLidState) -> some View {
        VStack(spacing: 14) {
            Segmented(items: [(0, L("Duration", "按时长")), (1, L("Until Time", "到指定时刻"))], selection: ui.customMode, height: 26) { m in withAnimation(Motion.morphAnim) { ui.customMode = m } }
            if ui.customMode == 0 {
                Stepper3(dec: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: false, fine: NSEvent.modifierFlags.contains(.option)) }, inc: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: true, fine: NSEvent.modifierFlags.contains(.option)) }, canDec: ui.customMinutes > 1, canInc: ui.customMinutes < 1440, big: true, decA11y: L("Shorter", "缩短"), incA11y: L("Longer", "延长"), help: L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟")) { durationReadout(ui.customMinutes) }.frame(height: 38)
            } else {
                Stepper3(dec: { guard store.surface?.commitFieldEditing() != false else { return }; ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: false, fine: NSEvent.modifierFlags.contains(.option)) }, inc: { guard store.surface?.commitFieldEditing() != false else { return }; ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: true, fine: NSEvent.modifierFlags.contains(.option)) }, canDec: true, canInc: true, big: true, decA11y: L("Earlier", "提前"), incA11y: L("Later", "推后"), help: L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟")) { UntilTimeField(minuteOfDay: $ui.untilMinuteOfDay).frame(width: 146, height: 34) }.frame(height: 38)
            }
            HStack {
                Ticking(clock: clock) { Text(drawerSummary($0)).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 6)
                let btn = Button(action: {
                    if ui.customMode == 0 { store.startTimer(duration: StayLidCore.clampedCustomDuration(hours: 0, minutes: ui.customMinutes)) }
                    else { guard store.surface?.commitFieldEditing() != false else { return }; store.startTimer(duration: 0, deadline: StayLidCore.deadlineForClockTime(hour: ui.untilMinuteOfDay / 60, minute: ui.untilMinuteOfDay % 60, now: Date())) }
                    ui.closeDrawer()
                }) { Text(s.isOn || s.isPaused ? L("Set Timer", "设定定时") : L("Start Timer", "定时开启")).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 14).frame(height: 28) }.buttonStyle(Press(kind: .primary)).disabled(s.isBusy).keyHint("↩", ui.showKeyHints && ui.customMode == 0)
                if ui.customMode == 0 { btn.keyboardShortcut(.defaultAction) } else { btn }
            }
        }.padding(.horizontal, 12).padding(.vertical, 14)
    }

    @ViewBuilder private func durationReadout(_ total: Int) -> some View {
        let h = total / 60, m = total % 60
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            if h > 0 { Text("\(h)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Pal.primary); Text(L("h", "小时")).font(.system(size: 13, weight: .medium)).foregroundColor(Pal.secondary).padding(.trailing, m > 0 ? 4 : 0) }
            if m > 0 || h == 0 { Text("\(m)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Pal.primary); Text(L("m", "分钟")).font(.system(size: 13, weight: .medium)).foregroundColor(Pal.secondary) }
        }.accessibilityElement(children: .ignore).accessibility(label: Text(L("Duration", "时长"))).accessibility(value: Text(Pal.spokenDuration(TimeInterval(total * 60)))).accessibilityAdjustableAction { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: $0 == .increment) }
    }
    private func untilText(_ dl: TimeInterval, now: Date) -> String {
        let d = Date(timeIntervalSince1970: dl), cal = Calendar.current, days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0, t = Pal.clockFmt.string(from: d)
        return days <= 0 ? L("Until \(t)", "至 \(t)") : (days == 1 ? L("Until tomorrow \(t)", "至 明天 \(t)") : L("Until \(t) in \(days) days", "至 \(days) 天后 \(t)"))
    }
    private func drawerSummary(_ now: Date) -> String {
        if ui.customMode == 0 { let end = now.addingTimeInterval(TimeInterval(max(1, min(1440, ui.customMinutes)) * 60)), t = Pal.clockFmt.string(from: end); return Calendar.current.isDate(end, inSameDayAs: now) ? L("Ends at \(t)", "将于 \(t) 关闭") : L("Ends tomorrow at \(t)", "将于明天 \(t) 关闭") }
        let end = StayLidCore.deadlineForClockTime(hour: ui.untilMinuteOfDay / 60, minute: ui.untilMinuteOfDay % 60, now: now), t = Pal.clockFmt.string(from: end)
        return L("\(Calendar.current.isDate(end, inSameDayAs: now) ? "Today" : "Tomorrow") \(t) (\(StayLidCore.formatCompactBadge(max(1, end.timeIntervalSince(now)))))", "\(Calendar.current.isDate(end, inSameDayAs: now) ? "今天" : "明天") \(t)（\(StayLidCore.formatCompactBadge(max(1, end.timeIntervalSince(now))))）")
    }
    private func batteryTooltip(_ b: BatteryReading) -> String {
        if b.onBattery { return b.minutesRemaining.map { L("\(Pal.spokenDuration(TimeInterval($0 * 60))) remaining", "剩余约 \(Pal.spokenDuration(TimeInterval($0 * 60)))") } ?? L("Estimating…", "正在估算…") }
        if b.isCharging { return b.minutesRemaining.map { L("Charging — full in \(Pal.spokenDuration(TimeInterval($0 * 60)))", "正在充电 — 约 \(Pal.spokenDuration(TimeInterval($0 * 60)))充满") } ?? L("Charging", "正在充电") }
        return L("On power adapter", "已接电源")
    }
    private func thermalTooltip(_ s: StayLidState) -> String {
        let name = s.thermal == .critical ? L("Critical", "过热") : (s.thermal == .serious ? L("Serious", "较热") : L("Fair", "偏热"))
        return s.thermalGuardEnabled ? L("Thermal pressure: \(name). StayLid pauses at Critical.", "系统温度：\(name)。达到「过热」时 StayLid 会暂停。") : L("Thermal pressure: \(name). Overheat Pause is off.", "系统温度：\(name)。过热暂停已关闭。")
    }
    private func lastSessionLine(_ ls: LastSessionSummary) -> String {
        let dur = StayLidCore.formatCompactBadge(ls.durationSeconds)
        let at = Pal.clockFmt.string(from: Date(timeIntervalSince1970: ls.endedAt))
        let why: String = { switch ls.reason {
        case .user: return L("turned off", "手动关闭")
        case .timer: return L("timer ended", "定时结束")
        case .lidOpened: return L("lid opened", "开盖关闭")
        case .batteryPaused: return L("low-battery pause", "低电量暂停")
        case .batteryOff: return L("low-battery off", "低电量关闭")
        case .thermalPaused: return L("overheat pause", "过热暂停")
        case .thermalOff: return L("overheat off", "过热关闭")
        case .scheduleEnded: return L("schedule ended", "日程结束")
        case .cliFinished: return L("CLI task finished", "命令行任务结束")
        case .wakeHoldEnded: return L("scheduled wake ended", "定时唤醒结束")
        case .external: return L("changed externally", "外部恢复休眠")
        } }()
        return L("Last \(dur), \(why) at \(at)", "上次 \(dur)，\(at) \(why)")
    }
}

private struct SettingsCalloutLink: View {
    let icon: String?, text: String, actionLabel: String, tint: Color, fill: Color, hoverFill: Color, border: Color?, hoverBorder: Color?, height: CGFloat, radius: CGFloat, helpText: String, a11yLabel: String, action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: icon == nil ? 5 : 6) {
                if let icon = icon {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundColor(tint)
                }
                Text(text).font(.system(size: 11, weight: icon == nil ? .regular : .medium)).foregroundColor(tint).lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Text(actionLabel).font(.system(size: 11, weight: icon == nil ? .medium : .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: icon == nil ? 8.5 : 9, weight: icon == nil ? .semibold : .bold))
                }.foregroundColor(tint)
            }
            .padding(.horizontal, 9).frame(height: height)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hovered ? hoverFill : fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder((hovered ? hoverBorder : border) ?? .clear, lineWidth: (border == nil && hoverBorder == nil) ? 0 : 0.75))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Motion.reduce ? nil : .easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(Press(kind: .bare, hoverBind: $hovered))
        .help(helpText)
        .accessibility(label: Text(a11yLabel))
    }
}

struct SettingsPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    @State private var shortcutError: String? = nil
    private func fmtMinute(_ m: Int) -> String { let v = ((m % 1440) + 1440) % 1440; return String(format: "%02d:%02d", v / 60, v % 60) }
    private func scheduleStepper(_ label: String, minute: Int, decA11y: String, incA11y: String, setMinute: @escaping (inout DailySchedule, Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11.5)).foregroundColor(Pal.secondary)
            Stepper3(
                dec: { var n = store.state.schedule; setMinute(&n, StayLidCore.stepClockMinute(minute, up: false, fine: NSEvent.modifierFlags.contains(.option))); store.updateSchedule(n) },
                inc: { var n = store.state.schedule; setMinute(&n, StayLidCore.stepClockMinute(minute, up: true, fine: NSEvent.modifierFlags.contains(.option))); store.updateSchedule(n) },
                canDec: true, canInc: true, big: false, decA11y: decA11y, incA11y: incA11y, help: L("⌥-click: 1 min", "按住 ⌥ 点按：1 分钟")
            ) {
                Text(fmtMinute(minute)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Pal.primary).frame(width: 40)
            }
        }
    }
    var body: some View {
        let s = store.state, ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0", th = s.batteryThreshold
        let batSub = th == 0 ? L("Never pauses for battery", "不会因电量暂停") : (s.isAcOnly ? L("Pauses when unplugged", "拔掉电源即暂停") : L("Resumes at \(s.batteryResumePercent)% or on AC", "≥\(s.batteryResumePercent)% 或接电后恢复"))
        let presets = [(0, L("Off", "关")), (10, "10%"), (20, "20%"), (30, "30%"), (StayLidState.acOnlyThreshold, L("AC Only", "仅插电"))]
        let dayPresets = [(DailySchedule.maskEveryDay, L("Daily", "每天")), (DailySchedule.maskWeekdays, L("Weekdays", "工作日")), (DailySchedule.maskWeekends, L("Weekends", "周末"))]
        let dayButtons: [(Int, String, String)] = [
            (1, L("Mo", "一"), L("Monday", "星期一")), (2, L("Tu", "二"), L("Tuesday", "星期二")),
            (3, L("We", "三"), L("Wednesday", "星期三")), (4, L("Th", "四"), L("Thursday", "星期四")),
            (5, L("Fr", "五"), L("Friday", "星期五")), (6, L("Sa", "六"), L("Saturday", "星期六")),
            (0, L("Su", "日"), L("Sunday", "星期日"))
        ]
        let tabs: [(SettingsTab, String)] = [
            (.power, L("Power", "电源与屏幕")),
            (.automation, L("Automation", "自动化")),
            (.general, L("General", "通用"))
        ]
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: L("Settings", "设置"), showHints: ui.showKeyHints) { ui.nav(.home, forward: false) }
            Segmented(items: tabs, selection: ui.settingsTab, height: 26) { ui.selectSettingsTab($0) }
                .padding(.horizontal, 12)
            ZStack(alignment: .top) {
                switch ui.settingsTab {
                case .power:
                Card {
                    Row(symbol: s.isAcOnly ? "bolt.fill" : "battery.25", tone: Pal.battery, on: th > 0, title: L("Low-Battery Pause", "低电量暂停"), subtitle: batSub, divider: false) {
                        Stepper3(dec: { let d = NSEvent.modifierFlags.contains(.option) ? 1 : 5; store.dispatch(.setBatteryThreshold(th == StayLidState.acOnlyThreshold ? 80 : (th <= d ? 0 : th - d))) },
                                 inc: { let d = NSEvent.modifierFlags.contains(.option) ? 1 : 5; store.dispatch(.setBatteryThreshold(th >= 80 ? StayLidState.acOnlyThreshold : min(80, th == 0 ? d : th + d))) },
                                 canDec: th > 0, canInc: th < StayLidState.acOnlyThreshold, big: false, decA11y: L("Decrease threshold", "降低阈值"), incA11y: L("Increase threshold", "提高阈值"), help: L("⌥-click: 1%", "按住 ⌥ 点按：1%")) {
                            Text(th == 0 ? L("Off", "关") : (s.isAcOnly ? L("AC", "插电") : "\(th)%")).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(Pal.primary).frame(width: 36)
                        }
                    }
                    Segmented(items: presets, selection: presets.contains(where: { $0.0 == th }) ? th : nil, height: 24) { store.dispatch(.setBatteryThreshold($0)) }.padding(.leading, 10).padding(.trailing, 12).padding(.bottom, 8)
                    Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44)
                    Toggle(L("Overheat Pause", "过热暂停"), isOn: Binding(get: { s.thermalGuardEnabled }, set: { store.dispatch(.setThermalGuard($0)) }))
                        .toggleStyle(RowSwitch(symbol: "thermometer", title: L("Overheat Pause", "过热暂停"), tone: Pal.thermal))
                        .help(L("Pauses StayLid at Critical thermal pressure and resumes automatically once it drops to Fair or lower.", "系统温度达到「过热」时暂停 StayLid，降到「偏热」或更低后自动恢复。"))
                    VStack(spacing: 0) {
                        let notifDenied = store.notificationAuthState == .denied && s.unplugReminderEnabled
                        Toggle(L("Unplug Reminder", "拔电防忘提醒"), isOn: Binding(get: { s.unplugReminderEnabled }, set: { on in
                            withAnimation(Motion.layoutAnim) { store.dispatch(.setUnplugReminder(on)) }
                            if on { store.requestNotificationAuthIfNeeded() }
                        }))
                            .toggleStyle(RowSwitch(symbol: "bell.badge", title: L("Unplug Reminder", "拔电防忘提醒"), tone: Pal.battery, divider: !notifDenied))
                            .zIndex(1)
                            .help(L("Sends a notification with a one-click Turn Off action if you unplug power while StayLid is active (not needed in AC Only mode).", "StayLid 运行期间拔掉电源线时，发送带「关闭 StayLid」快捷按钮的通知，避免装包忘关。"))
                        if notifDenied {
                            VStack(spacing: 0) {
                                SettingsCalloutLink(
                                    icon: "exclamationmark.triangle.fill", text: L("Notifications off", "系统通知已关闭"), actionLabel: L("Enable", "前往开启"),
                                    tint: Pal.battery.ink, fill: Pal.battery.fill.opacity(0.13), hoverFill: Pal.battery.fill.opacity(0.21), border: Pal.battery.fill.opacity(0.22), hoverBorder: Pal.battery.fill.opacity(0.34),
                                    height: 28, radius: 7,
                                    helpText: L("Open macOS Notification Settings to allow StayLid alerts.", "打开 macOS「系统设置 → 通知」以允许 StayLid 发送提醒。"),
                                    a11yLabel: L("Notifications off. Open macOS Notification Settings", "系统通知已关闭，点击打开 macOS 通知设置"),
                                    action: { store.openNotificationSettings() }
                                )
                                .padding(.leading, 44).padding(.trailing, 12).padding(.top, -1).padding(.bottom, 8)
                                Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44)
                            }.transition(Motion.drawerSlide)
                        }
                    }
                    if ScreenLocker.available {
                        Toggle(L("Lock on Lid Close", "合盖立即锁屏"), isOn: Binding(get: { s.lockOnLidClose }, set: { store.dispatch(.setLockOnLidClose($0)) }))
                            .toggleStyle(RowSwitch(symbol: "lock.fill", title: L("Lock on Lid Close", "合盖立即锁屏"), tone: Pal.awake, subtitle: s.lockOnLidClose ? L("Locks immediately when lid closes", "合盖瞬间立刻锁屏") : L("Follows macOS Lock Screen timer", "按系统设置自动锁屏"), divider: true))
                            .help(L("Immediately locks your Mac when you close the lid while StayLid is active. Background tasks keep running.", "开启 StayLid 期间合上盖子立刻锁屏，后台任务不受影响。"))
                    }
                    VStack(spacing: 0) {
                        Toggle(L("Keep Display Awake", "开盖时保持屏幕常亮"), isOn: Binding(get: { s.keepDisplayAwakeWhileOpen }, set: { on in
                            withAnimation(Motion.layoutAnim) { store.dispatch(.setKeepDisplayAwakeWhileOpen(on)) }
                        }))
                            .toggleStyle(RowSwitch(
                                symbol: "sun.max.fill",
                                title: L("Keep Display Awake", "开盖时保持屏幕常亮"),
                                tone: Pal.awake,
                                subtitle: s.keepDisplayAwakeWhileOpen
                                    ? L("Stays on while open; off on lid close", "开盖不自动熄屏，合盖后正常熄屏")
                                    : L("Idle display follows macOS; tasks stay on", "闲置按系统息屏，后台任务不中断"),
                                divider: false
                            ))
                            .zIndex(1)
                            .help(L("By default, StayLid prevents system sleep while letting macOS turn off the display after idle. Turn this on to keep the display awake while the lid is open (paused when closed or using Turn Off Screen Now).", "默认情况下 StayLid 仅阻止整机休眠，闲置后屏幕仍按 macOS 设置自动熄灭且后台任务继续运行。开启后，开盖期间屏幕也不会自动熄灭（合盖或主动熄屏时自动暂停）。"))
                        if !s.keepDisplayAwakeWhileOpen {
                            SettingsCalloutLink(
                                icon: nil, text: L("Adjust idle display timer", "调整系统闲置息屏时间"), actionLabel: L("Lock Screen", "锁定屏幕"),
                                tint: Pal.secondary, fill: Pal.control.opacity(0.65), hoverFill: Pal.control, border: nil, hoverBorder: nil,
                                height: 24, radius: 6,
                                helpText: L("Open macOS Lock Screen settings to change when the display turns off while idle.", "打开 macOS「系统设置 → 锁定屏幕」以调整闲置关闭显示器的等待时间。"),
                                a11yLabel: L("Adjust idle display timer in macOS Lock Screen settings", "打开 macOS 锁定屏幕设置以调整闲置息屏时间"),
                                action: { store.openLockScreenSettings() }
                            )
                            .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2).padding(.bottom, 8)
                            .transition(Motion.drawerSlide)
                        }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 10)
                    .measureSettingsTabHeight(.power)
                    .transition(.opacity)
                case .automation:
                VStack(spacing: 10) {
                    Card(title: L("Daily Schedule", "每日定时日程")) {
                        VStack(spacing: 0) {
                            Toggle(L("Daily Schedule", "每日定时日程"), isOn: Binding(get: { s.schedule.enabled }, set: { var next = s.schedule; next.enabled = $0; withAnimation(Motion.layoutAnim) { store.updateSchedule(next) } }))
                                .toggleStyle(RowSwitch(symbol: "calendar.badge.clock", title: L("Daily Schedule", "每日定时日程"), tone: Pal.awake, subtitle: s.schedule.enabled ? "\(fmtMinute(s.schedule.startMinute)) – \(fmtMinute(s.schedule.endMinute))" : L("Auto on/off on a daily window", "按固定时间段自动开启与关闭"), divider: false))
                                .zIndex(1)
                                .help(L("Automatically turn StayLid on and off on a daily, weekday, weekend, or custom weekly schedule.", "按每天、工作日、周末或自定义星期几的固定时间段自动开启与关闭 StayLid。"))
                            if s.schedule.enabled {
                                VStack(spacing: 8) {
                                    Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                                    HStack(spacing: 8) {
                                        scheduleStepper(L("Start", "开始"), minute: s.schedule.startMinute, decA11y: L("Earlier start", "提前开始"), incA11y: L("Later start", "推后开始")) { $0.startMinute = $1 }
                                        Spacer(minLength: 4)
                                        scheduleStepper(L("End", "结束"), minute: s.schedule.endMinute, decA11y: L("Earlier end", "提前结束"), incA11y: L("Later end", "推后结束")) { $0.endMinute = $1 }
                                    }.padding(.top, 2).padding(.horizontal, 12)
                                    Segmented(items: dayPresets, selection: dayPresets.contains(where: { $0.0 == s.schedule.clampedMask }) ? s.schedule.clampedMask : nil, height: 24) { mask in
                                        var n = s.schedule; n.weekdayMask = mask; store.updateSchedule(n)
                                    }.padding(.horizontal, 12)
                                    HStack(spacing: 4) {
                                        ForEach(dayButtons, id: \.0) { bit, lbl, a11y in
                                            let on = (s.schedule.clampedMask & (1 << bit)) != 0
                                            Button(action: {
                                                let toggled = s.schedule.clampedMask ^ (1 << bit)
                                                guard toggled != 0 else { return }
                                                var n = s.schedule; n.weekdayMask = toggled; store.updateSchedule(n)
                                            }) {
                                                Text(lbl).font(.system(size: 11, weight: on ? .semibold : .medium))
                                                    .foregroundColor(on ? .white : Pal.secondary)
                                                    .frame(maxWidth: .infinity).frame(height: 24)
                                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Pal.cta : Pal.control))
                                                    .contentShape(Rectangle())
                                            }.buttonStyle(PlainButtonStyle()).animation(Motion.knobSpring, value: on)
                                                .disabled(s.schedule.clampedMask == (1 << bit))
                                                .accessibility(label: Text(a11y)).accessibility(addTraits: on ? .isSelected : [])
                                        }
                                    }.padding(.horizontal, 12)
                                    Toggle(L("Only While Plugged In", "仅插电时生效"), isOn: Binding(get: { s.schedule.acOnly }, set: { var n = s.schedule; n.acOnly = $0; store.updateSchedule(n) }))
                                        .toggleStyle(RowSwitch(symbol: "bolt.fill", title: L("Only While Plugged In", "仅插电时生效"), divider: false))
                                }.transition(Motion.drawerSlide)
                            }
                        }
                    }.padding(.horizontal, 12).atomicMotion()

                    Card(title: L("Scheduled Wake", "定时唤醒")) {
                        VStack(spacing: 0) {
                            let helperStatus = store.wakeHelperStatus
                            let helperVerified: Bool = { if case .verified = helperStatus { return true }; return false }()
                            let helperInstalledDigest: String? = { if case .verified(let d) = helperStatus { return d }; return nil }()
                            let ruleMode2Digest: String? = { if case .pmsetPlusWake(let d) = store.ruleState { return d }; return nil }()
                            let ruleMode2On = ruleMode2Digest != nil
                            let ruleDigestOutdated = ruleMode2Digest != nil && helperInstalledDigest != nil && ruleMode2Digest != helperInstalledDigest
                            let helperSub: String = {
                                switch helperStatus {
                                case .verified:
                                    if ruleDigestOutdated {
                                        return L("Needs a quick update for this version", "需要更新以匹配当前版本")
                                    }
                                    if s.allowScheduledWakeOnBattery && !s.isAcOnly {
                                        let floor = max(s.batteryThreshold, s.scheduledWakeMinBattery)
                                        return L("Ready (AC, or battery above \(floor)%)", "已就绪（插电或电量高于 \(floor)% 时保活）")
                                    }
                                    return L("Ready (keeps awake on AC by default)", "已就绪（默认仅在插电时唤醒后保活）")
                                case .missing: return L("Not installed yet — needed for scheduled wakes", "尚未安装（定时唤醒需要）")
                                case .outdated: return L("Update available for this version", "有适用于当前版本的更新")
                                case .unsafePermissions: return L("Needs reinstall to restore permissions", "权限异常，需要重新安装")
                                case .unavailableInBuild: return L("Not included in this dev build", "开发构建未内置此组件")
                                }
                            }()
                            let showMode2Row = helperStatus != .unavailableInBuild || ruleMode2On
                            let showBatteryLimits = s.allowScheduledWakeOnBattery && !s.isAcOnly
                            Row(symbol: "alarm", tone: Pal.awake, on: helperVerified, title: L("Wake Component", "定时唤醒组件"), subtitle: helperSub, divider: true) {
                                if helperVerified && !ruleDigestOutdated {
                                    Text(L("Ready", "已就绪"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(Pal.awake.ink)
                                        .padding(.horizontal, 9).frame(height: 22)
                                        .background(Capsule().fill(Pal.awake.ink.opacity(0.14)))
                                } else if helperStatus != .unavailableInBuild {
                                    let btnLabel: String = {
                                        switch helperStatus {
                                        case .missing: return L("Install", "安装")
                                        case .outdated, .verified: return L("Update", "更新")
                                        case .unsafePermissions: return L("Reinstall", "重装")
                                        case .unavailableInBuild: return L("Install", "安装")
                                        }
                                    }()
                                    Button(action: { _ = store.installOrUpdateWakeHelper(passwordlessWake: nil) }) {
                                        Text(btnLabel).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                    }.buttonStyle(Press(kind: .chip, radius: 11)).disabled(!store.canRunPrivilegedOp)
                                }
                            }.zIndex(1).help(L("Root-owned helper at \(WakeHelperShared.helperInstallPath) for hardware wake-or-power-on events (+2m to +30d, up to 8 active per account).", "位于 \(WakeHelperShared.helperInstallPath) 的归 root 所有的助手，用于定时唤醒或开机事件（提前 2 分钟至 30 天，单账户最多 8 条活跃预约）。"))
                            if showMode2Row {
                                Toggle(L("Skip Password for Wakes", "预约定时唤醒免输密码"), isOn: Binding(
                                    get: { ruleMode2On },
                                    set: { nextVal in store.setPasswordlessWake(nextVal) }
                                ))
                                    .toggleStyle(RowSwitch(
                                        symbol: "cpu",
                                        title: L("Skip Password for Wakes", "预约定时唤醒免输密码"),
                                        tone: Pal.awake,
                                        subtitle: ruleMode2On
                                            ? L("Any app under this account can schedule or cancel wake or power-on (2m–30d, up to 8)", "当前账户下任何程序均可免密预约或取消唤醒或开机（2 分钟至 30 天，最多 8 条）")
                                            : L("Off: asks for your admin password each time a wake is scheduled", "关闭时：每次预约定时唤醒都会请你输入密码确认"),
                                        subtitleLineLimit: nil,
                                        busy: store.privilegedOpInProgress,
                                        divider: true
                                    ))
                                    .disabled(!store.canRunPrivilegedOp || helperStatus == .unavailableInBuild)
                                    .help(L("When enabled, your sudoers file pins the Wake Helper by SHA-256 so any program running under this account can schedule and cancel StayLid wake-or-power-on events (+2m to +30d, max 8 active) without a password prompt. Off keeps your sudoers rule limited to pmset disablesleep 0/1.", "开启后，免密规则按 SHA-256 绑定唤醒 Helper，当前账户下运行的任何程序（不仅限 StayLid）均可免密预约或取消 StayLid 唤醒或开机事件（+2 分钟至 30 天，最多 8 条）。关闭则保持免密规则仅限 pmset disablesleep 0/1。"))
                            }
                            Toggle(L("Only While Plugged In", "仅插电时生效"), isOn: Binding(
                                get: { !s.allowScheduledWakeOnBattery || s.isAcOnly },
                                set: { store.setScheduledWakeOnlyWhilePluggedIn($0) }
                            ))
                                .toggleStyle(RowSwitch(
                                    symbol: "bolt.fill",
                                    title: L("Only While Plugged In", "仅插电时生效"),
                                    tone: Pal.awake,
                                    subtitle: WakePowerCopy.subtitle(for: s),
                                    subtitleLineLimit: nil,
                                    divider: false
                                ))
                                .disabled(s.isAcOnly)
                                .help(WakePowerCopy.helpText(for: s, passwordlessWakeOn: ruleMode2On))
                            if showBatteryLimits {
                                WakeBatteryLimitsWell(
                                    state: s,
                                    onSelectBattery: { store.setScheduledWakeMinBattery($0) },
                                    onSelectThermal: { store.setScheduledWakeStopOnSeriousThermal($0) }
                                )
                                .transition(Motion.drawerSlide)
                            }
                        }
                        .animation(Motion.layoutAnim, value: s.allowScheduledWakeOnBattery && !s.isAcOnly)
                    }.padding(.horizontal, 12).atomicMotion()

                    Card(title: L("CLI & URL Automation", "命令行与 URL 自动化")) {
                        VStack(spacing: 0) {
                            let cliState = store.cliInstallState
                            let isInstalledCLI = cliState.isInstalled
                            let isManagedCLI = cliState.isManaged
                            let isUserLocalCLI = cliState.path == CLIInstaller.userLocalPath
                            let cliDisplayPath = cliState.path.map { $0.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }
                            Row(symbol: "terminal", tone: Pal.awake, on: isInstalledCLI, title: L("staylid CLI", "staylid 命令行"), subtitle: cliDisplayPath ?? L("Terminal: staylid run -- <cmd>", "终端运行 staylid run -- <命令>"), divider: !isInstalledCLI) {
                                if cliState.isExternal {
                                    Text(L("Installed", "已安装"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(Pal.awake.ink)
                                        .padding(.horizontal, 9).frame(height: 22)
                                        .background(Capsule().fill(Pal.awake.ink.opacity(0.14)))
                                        .help(L("Detected an existing staylid CLI at \(cliDisplayPath ?? ""). Manage it where it was installed (for example, Homebrew).", "检测到已安装的 staylid 命令行（\(cliDisplayPath ?? "")），请通过原安装方式（如 Homebrew 或手动路径）管理。"))
                                } else {
                                    Button(action: { if isManagedCLI { withAnimation(Motion.layoutAnim) { store.uninstallCLI() } } else { store.installCLI() } }) {
                                        Text(isManagedCLI ? L("Remove", "移除") : L("Install", "安装")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                    }.buttonStyle(Press(kind: .chip, radius: 11)).disabled(!store.cliStateLoaded || store.cliBusy)
                                }
                            }.zIndex(1).help(L("Install the staylid CLI to run 'staylid run -- <cmd>', 'staylid watch <pid>', or 'staylid on/off/dim' from Terminal.", "安装 staylid 命令行后，可在终端运行 staylid run -- <命令>、watch 或 on/off/dim。"))
                            if isInstalledCLI {
                                let lingerPresets = [(0, L("Off", "关")), (30, "30s"), (60, "60s"), (120, "2m")]
                                VStack(alignment: .leading, spacing: 5) {
                                    CopyPill(display: "staylid run -- <cmd>", payload: "staylid run -- ", copyHelp: L("Copy 'staylid run -- '", "复制命令前缀"), a11y: L("Copy CLI command prefix", "复制命令行前缀"))
                                        .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2)
                                    CopyPill(display: L("AI Agent Prompt", "AI Agent 提示词"), payload: CLIInstaller.agentPrompt, copyHelp: L("Copy AI Agent prompt", "复制 AI Agent 提示词"), a11y: L("Copy AI Agent prompt", "复制 AI Agent 提示词"), monospaced: false)
                                        .padding(.leading, 44).padding(.trailing, 12)
                                    HStack(spacing: 8) {
                                        Text(L("CLI Cooldown", "命令行缓冲")).font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                                        Spacer(minLength: 4)
                                        Segmented(items: lingerPresets, selection: lingerPresets.contains(where: { $0.0 == store.cliDefaultLingerSeconds }) ? store.cliDefaultLingerSeconds : nil, height: 22) {
                                            store.cliDefaultLingerSeconds = $0
                                        }.frame(width: 164)
                                    }.padding(.leading, 44).padding(.trailing, 12).padding(.top, 2)
                                        .help(L("Brief grace period after a clean CLI lease exits so back-to-back commands stay awake without toggling sleep.", "命令行租约正常结束后短暂保持唤醒，避免连续命令间隙意外休眠。"))
                                    if isUserLocalCLI {
                                        Text(#"export PATH="$HOME/.local/bin:$PATH""#)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(Pal.secondary)
                                            .padding(.leading, 44).padding(.trailing, 12)
                                    }
                                    Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44).padding(.top, 3)
                                }.transition(Motion.drawerSlide)
                            }
                        }
                        VStack(spacing: 0) {
                            Toggle(L("URL Automation", "URL 自动化"), isOn: Binding(get: { store.urlAutomationEnabled }, set: { v in withAnimation(Motion.layoutAnim) { store.urlAutomationEnabled = v } }))
                                .toggleStyle(RowSwitch(symbol: "link", title: L("URL Automation", "URL 自动化"), tone: Pal.awake, divider: false))
                                .zIndex(1)
                                .help(L("Lets Shortcuts, scripts, other apps and web links control StayLid with staylid:// links (on, off, toggle, timer, dim, until-open). Safety prompts still appear. Off by default.", "允许快捷指令、脚本、其他应用和网页链接通过 staylid:// 链接（on、off、toggle、timer、dim、until-open）控制 StayLid；安全提示仍会出现。默认关闭。"))
                            if store.urlAutomationEnabled {
                                CopyPill(display: "staylid://on?minutes=60", payload: "staylid://on?minutes=60", copyHelp: L("Copy Example URL", "复制示例链接"), a11y: L("Copy example URL", "复制示例链接"))
                                    .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2).padding(.bottom, 8).transition(Motion.drawerSlide)
                            }
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 10).atomicMotion()
                }
                .measureSettingsTabHeight(.automation)
                .transition(.opacity)
                case .general:
                VStack(spacing: 10) {
                    Card {
                        Row(symbol: "command", title: L("Global Shortcut", "全局快捷键"), subtitle: shortcutError, subtitleColor: Pal.danger) { ShortcutRecorder(store: store, ui: ui, errorText: $shortcutError) }
                        Toggle(L("Countdown in Menu Bar", "菜单栏显示倒计时"), isOn: $store.showBadgeInMenuBar).toggleStyle(RowSwitch(symbol: "menubar.rectangle", title: L("Countdown in Menu Bar", "菜单栏显示倒计时")))
                        if #available(macOS 13.0, *) {
                            Toggle(L("Launch at Login", "开机自动启动"), isOn: Binding(get: { store.loginItemStatus == 1 }, set: { _ in store.toggleLoginItem() }))
                                .toggleStyle(RowSwitch(symbol: "person.crop.circle", title: L("Launch at Login", "开机自动启动"), badge: store.loginItemStatus == 2 ? L("Needs Approval", "待允许") : nil, busy: store.loginItemBusy)).disabled(store.loginItemBusy)
                                .animation(Motion.hintFade, value: store.loginItemStatus)
                                .help(store.loginItemStatus == 2 ? L("Click to allow StayLid in System Settings → General → Login Items.", "点按后在「系统设置 → 通用 → 登录项」中允许 StayLid。") : "")
                        } else {
                            Row(symbol: "person.crop.circle", title: L("Launch at Login", "开机自动启动"), subtitle: L("Add StayLid in Users & Groups → Login Items", "请在「用户与群组 → 登录项」中添加 StayLid")) {
                                Button(action: { store.surface?.dismiss(animated: false); NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/Accounts.prefPane")) }) {
                                    Text(L("Open", "打开")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                }.buttonStyle(Press(kind: .chip, radius: 11)).help(L("Open Users & Groups in System Preferences", "打开系统偏好设置中的「用户与群组」"))
                            }
                        }
                        Row(symbol: "circle.lefthalf.fill", title: L("Appearance", "外观")) { Segmented(items: [(AppAppearance.system, L("Auto", "自动")), (.light, L("Light", "浅色")), (.dark, L("Dark", "深色"))], selection: store.appearance, height: 24) { v in withAnimation(Motion.toneCross) { store.setAppearance(v) } }.frame(width: 152) }
                        Row(symbol: "globe", title: L("Language", "语言"), divider: false) { Segmented(items: [(AppLanguage.system, L("Auto", "自动")), (.en, "EN"), (.zh, "中文")], selection: store.language, height: 24) { store.setLanguage($0) }.frame(width: 152) }
                    }.padding(.horizontal, 12).atomicMotion()

                    Card {
                        Button(action: { store.openOnboarding() }) { Row(symbol: "book", title: L("Setup Guide", "使用向导")) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                        Button(action: { ui.nav(.about, forward: true) }) { Row(symbol: "info", title: L("About StayLid", "关于 StayLid")) { Text(ver).font(.system(size: 12).monospacedDigit()).foregroundColor(Pal.secondary); Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                        Button(action: { store.uninstallApp() }) { Row(symbol: "trash", tone: Pal.dangerTone, on: true, title: L("Uninstall StayLid…", "卸载 StayLid…"), titleColor: Pal.danger, divider: false) { EmptyView() } }.buttonStyle(Press(kind: .danger, radius: 0)).disabled(store.loginItemBusy || store.privilegedOpInProgress)
                    }.padding(.horizontal, 12).padding(.bottom, 10).atomicMotion()
                }
                .measureSettingsTabHeight(.general)
                .transition(.opacity)
                }
            }
        }
        .coordinateSpace(name: "settingsPage")
        .onAppear { store.refreshLoginStatusAsync(); store.refreshCLIInstallState(); store.refreshNotificationAuthStatus(); store.refreshWakeHelperAndRuleStatus() }
        .onChange(of: ui.settingsTab) { _ in shortcutError = nil }
        .onChange(of: shortcutError) { if let t = $0 { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: t]) } }
    }
}

struct AboutPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    private func link(_ symbol: String, tone: Tone? = nil, _ title: String, divider: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: { store.surface?.dismiss(animated: false); action() }) {
            Row(symbol: symbol, tone: tone, on: tone != nil, title: title, divider: divider) {
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true)
            }
        }.buttonStyle(Press(kind: .plain, radius: 0))
    }
    var body: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        VStack(spacing: 0) {
            PageHeader(title: L("About", "关于"), showHints: ui.showKeyHints) { ui.nav(.settings, forward: false) }.padding(.horizontal, -12)
            Image(nsImage: Assets.appIcon).resizable().interpolation(.high).frame(width: 76, height: 76)
                .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2).padding(.top, 6).accessibility(hidden: true)
            Text("StayLid").font(.system(size: 20, weight: .semibold)).foregroundColor(Pal.primary).padding(.top, 8)
            Text(L("Version \(ver)", "版本 \(ver)")).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary).padding(.top, 2)
            Text(L("Keeps your MacBook awake with the lid closed,\nand the built-in display off.", "MacBook 合盖后保持运行，\n同时关闭内建屏幕。"))
                .font(.system(size: 12)).foregroundColor(Pal.secondary).multilineTextAlignment(.center).lineSpacing(2)
                .frame(maxWidth: 300).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            Card {
                Button(action: { store.openOnboarding() }) { Row(symbol: "book", title: L("Setup Guide", "使用向导")) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                link("arrow.down.circle", L("Releases & Updates", "版本与更新")) { if let u = URL(string: AppStore.releasesURL) { NSWorkspace.shared.open(u) } }
                link("checkmark.seal.fill", tone: Pal.awake, L("Model-Checked Core", "核心逻辑已模型检验")) { if let u = URL(string: AppStore.verificationURL) { NSWorkspace.shared.open(u) } }
                    .help(L("Automated tests and a state-space search of the decision core. Strong evidence, not a mathematical proof.", "核心决策逻辑经过自动化测试和状态空间搜索；是有力证据，不是数学证明。"))
                link("doc.text.magnifyingglass", L("Show Log in Finder", "在访达中显示日志"), divider: false) { Log.flush(); NSWorkspace.shared.activateFileViewerSelecting([Log.url]) }
            }.padding(.top, 16)
            Text("MIT License  © 2026 H4Ha").font(.system(size: 11)).foregroundColor(Pal.tertiary).padding(.top, 12)
        }.padding(.horizontal, 12).padding(.bottom, 14)
    }
}

// MARK: - Scheduled Wake Power Copy, Minimalist Upgrade Card & Wide Split Onboarding Wizard (v1.5.0)

private enum WakePowerCopy {
    static func effectiveFloor(for state: StayLidState) -> Int {
        max(state.batteryThreshold, state.scheduledWakeMinBattery)
    }

    static func subtitle(for state: StayLidState) -> String {
        if state.isAcOnly {
            return L("Your battery limit is AC Only, so wake holds stay plugged-in only", "电量保护已设为「仅插电」，唤醒后仍仅在插电时保活")
        }
        if !state.allowScheduledWakeOnBattery {
            return L("On: keeps the Mac awake after a scheduled wake only while plugged in", "开启时：定时唤醒后仅在插电时保活")
        }
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "系统报告高温" : "系统报告严重过热"
        return L(
            "Off: also keeps the Mac awake on battery above \(floor)%. No fixed time limit; stops at \(floor)%, on \(heatEN), or when the task ends",
            "关闭时：电量高于 \(floor)% 时也可在电池供电下保活。不设固定时长；电量降到 \(floor)%、\(heatZH)或任务结束时停止"
        )
    }

    static func batteryCutoffSubtitle(for state: StayLidState) -> String {
        let floor = effectiveFloor(for: state)
        if state.batteryThreshold > state.scheduledWakeMinBattery {
            let t = state.batteryThreshold
            return L("Your Low-Battery Pause limit (\(t)%) is higher, so \(t)% applies", "你的低电量保护阈值（\(t)%）更高，以 \(t)% 为准")
        }
        return L("After a scheduled wake on battery, StayLid stops keeping the Mac awake when the charge drops to \(floor)%", "定时唤醒后使用电池供电时，电量降到 \(floor)% 即停止保活")
    }

    static func thermalCutoffSubtitle(for state: StayLidState) -> String {
        if state.scheduledWakeStopOnSeriousThermal {
            return L("Stops keeping the Mac awake on battery when macOS reports high or critical heat. Scheduled wakes always start only at normal or fair heat.", "电池供电时系统报告高温或严重过热即停止保活。无论哪种设置，定时唤醒启动时均要求系统处于正常或偏热状态。")
        }
        return L("Keeps running on battery while macOS reports high heat, and stops only at critical heat. Not recommended with the lid closed in a bag.", "电池供电时系统报告高温仍继续运行，仅在报告严重过热时停止。合盖放在包里时不建议使用。")
    }

    static func helpText(for state: StayLidState, passwordlessWakeOn: Bool) -> String {
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high or critical heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "高温或严重过热" : "严重过热"
        let base = L(
            "On by default, so a scheduled wake does not keep your Mac awake on battery, for example closed in a bag. --hold sets how long StayLid waits for a task to take over; if none does, the Mac goes back to sleep when it ends. A task that took over runs until it finishes, its lease expires, or a stop condition is met. When off, a scheduled wake starts on battery only at normal or fair heat above \(floor)%, and stops within about 20 seconds when charge drops to \(floor)% or macOS reports \(heatEN) (on AC power, only critical heat stops it). StayLid cannot tell whether your Mac is in a bag, and macOS reports heat late: a Mac in a closed bag can get hot before this stops it.",
            "默认开启，定时唤醒不会在电池供电时让 Mac 保持运行（例如合盖放在包里时）。--hold 用于设置唤醒后等待任务接管的时长；若无任务接管，到期即恢复休眠；已接管的任务会一直运行到任务结束、租约到期或触发停止条件为止。关闭后，电池供电下仅在电量高于 \(floor)% 且系统报告正常或偏热时才启动保活，电量降到 \(floor)% 或系统报告\(heatZH)后约 20 秒内停止（插电时仅严重过热会停止）。StayLid 无法判断 Mac 是否在包里，且系统对温度的报告有滞后：合盖放在包里的 Mac 可能在停止前就已经变热。"
        )
        guard passwordlessWakeOn else { return base }
        return base + " " + L(
            "If you also turn off Only While Plugged In, any program under this account can schedule wakes that may keep the Mac awake on battery within these limits.",
            "如果同时关闭「仅插电时生效」，当前账户下任何程序预约的唤醒都可能在上述条件满足时让 Mac 在电池供电下保持运行。"
        )
    }
}

/// Visually indented child container nested directly under Scheduled Wake's "Only While Plugged In" toggle.
/// Keeps the custom battery and thermal fallback controls unmistakably attached to their parent switch.
private struct WakeBatteryLimitsWell: View {
    let state: StayLidState
    let onSelectBattery: (Int) -> Void
    let onSelectThermal: (Bool) -> Void

    var body: some View {
        let floor = WakePowerCopy.effectiveFloor(for: state)
        let stopOnHot = state.scheduledWakeStopOnSeriousThermal
        VStack(alignment: .leading, spacing: 9) {
            Text(L("BATTERY STOP LIMITS", "电池供电停止条件"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Pal.tertiary)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "battery.25")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery At", "电量停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(floor)%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Pal.battery.fill.opacity(0.15)))
                }
                Segmented(
                    items: StayLidState.scheduledWakeMinBatteryChoices.map { ($0, "\($0)%") },
                    selection: state.scheduledWakeMinBattery,
                    height: 23,
                    onSelect: onSelectBattery
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery At", "电量停止阈值")))
                Text(WakePowerCopy.batteryCutoffSubtitle(for: state))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Pal.hairline).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "thermometer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery When", "温度停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(stopOnHot ? L("Hot", "高温即停") : L("Critical", "严重过热"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill((stopOnHot ? Pal.awake.fill : Pal.battery.fill).opacity(0.15)))
                }
                Segmented(
                    items: [
                        (true, L("Hot (recommended)", "高温即停（推荐）")),
                        (false, L("Critical only", "严重过热才停"))
                    ],
                    selection: stopOnHot,
                    height: 23,
                    onSelect: onSelectThermal
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery When", "温度停止阈值")))
                Text(WakePowerCopy.thermalCutoffSubtitle(for: state))
                    .font(.system(size: 10.5))
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Pal.control.opacity(0.50)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Pal.hairline, lineWidth: 0.75))
        .padding(.leading, 33)
        .padding(.trailing, 10)
        .overlay(
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Pal.battery.fill.opacity(0.55))
                .frame(width: 2)
                .padding(.vertical, 3)
                .padding(.leading, 21),
            alignment: .leading
        )
        .padding(.top, 2)
        .padding(.bottom, 10)
    }
}

/// Minimalist, dismissible 1-step Wake Helper upgrade card shown in the 336pt menu bar panel for existing users
/// whose sleep rule is already installed but whose Wake Helper is missing or outdated. Never auto-prompts.
struct HelperUpgradeCard: View {
    @ObservedObject var store: AppStore
    @State private var passwordlessOverride: Bool?
    @State private var installedNow = false

    init(store: AppStore) {
        self.store = store
    }

    private var passwordlessWake: Bool {
        if let override = passwordlessOverride { return override }
        if case .pmsetPlusWake = store.ruleState { return true }
        return false
    }

    var body: some View {
        Card {
            if installedNow {
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        Circle().fill(Pal.awake.fill).frame(width: 20, height: 20)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                    }.accessibility(hidden: true)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("Scheduled wake is on", "到点叫醒已开启"))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                        Text(L("Keeps awake on AC by default · Change in Settings › Automation", "默认仅插电时唤醒后保活 · 在「设置 › 自动化」可改"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button(action: { store.dismissHelperUpgradeCard() }) {
                        Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                            .frame(width: 20, height: 20)
                    }.buttonStyle(Press(kind: .plain, radius: 10))
                        .help(L("Close", "关闭")).accessibility(label: Text(L("Close", "关闭")))
                }.padding(.horizontal, 12).padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.awake.fill.opacity(0.14))
                            Image(systemName: "alarm").font(.system(size: 13, weight: .medium)).foregroundColor(Pal.awake.ink)
                        }.frame(width: 28, height: 28).accessibility(hidden: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("New: wake your Mac on schedule", "新：到点叫醒 Mac"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                            Text(L("Schedule wake or power-on. StayLid keeps your Mac awake afterward only while plugged in by default. Turning it on takes one authorization.", "可预约定时唤醒或开机；默认仅在插电时于唤醒后保持运行。开启时需授权一次。"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: { store.dismissHelperUpgradeCard() }) {
                            Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                                .frame(width: 20, height: 20)
                        }.buttonStyle(Press(kind: .plain, radius: 10)).disabled(store.privilegedOpInProgress)
                            .help(L("Not now", "以后再说")).accessibility(label: Text(L("Not now", "以后再说")))
                    }

                    Button(action: { passwordlessOverride = !passwordlessWake }) {
                        HStack(alignment: .top, spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(passwordlessWake ? Pal.awake.fill : Color.clear)
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(passwordlessWake ? Color.clear : Pal.tertiary, lineWidth: 1))
                                    .frame(width: 14, height: 14)
                                if passwordlessWake {
                                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white)
                                }
                            }.padding(.top, 1.5)
                            Text(L("Skip the password when booking wakes", "预约唤醒时免输密码"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(store.privilegedOpInProgress)
                    .padding(.leading, 38).padding(.top, 9)
                    .accessibility(label: Text(L("Skip the password when booking wakes", "预约唤醒时免输密码")))
                    .accessibility(value: Text(passwordlessWake ? L("On", "开") : L("Off", "关")))

                    if passwordlessWake {
                        Text(L("Any app under this account can schedule or cancel wake or power-on without a password (2m–30d, up to 8).", "当前账户下任何程序都能免密预约或取消唤醒、开机（2 分钟至 30 天，最多 8 条）。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.control))
                            .padding(.leading, 38).padding(.top, 6)
                    } else {
                        Text(L("Off: each scheduled wake asks for your admin password.", "未勾选：每次预约唤醒都要输入管理员密码。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 38).padding(.top, 4)
                    }

                    HStack(spacing: 8) {
                        Text(L("Change anytime in Settings", "随时可在设置里调整"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                        Spacer(minLength: 4)
                        Button(action: {
                            if store.installOrUpdateWakeHelper(passwordlessWake: passwordlessOverride) {
                                withAnimation(Motion.layoutAnim) { installedNow = true }
                            }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.shield").font(.system(size: 11, weight: .medium))
                                Text(L("Turn On", "开启")).font(.system(size: 12.5, weight: .semibold))
                            }.padding(.horizontal, 13).frame(height: 26)
                        }.buttonStyle(Press(kind: .primary, radius: 7)).disabled(!store.canRunPrivilegedOp)
                    }.padding(.leading, 38).padding(.top, 10)
                }.padding(12)
            }
        }
    }
}

/// 100% lazy native macOS 11+ window controller for the 720x524 wide-split onboarding wizard.
/// Never allocated unless explicitly opened; deallocated immediately on close (zero idle RAM/timers).
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private weak var store: AppStore?
    private let window: NSWindow
    private let onClose: () -> Void
    private var didNotifyClose = false
    var checklistCompletion: ((Bool) -> Void)?

    init(store: AppStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        let rect = NSRect(x: 0, y: 0, width: 720, height: 524)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "StayLid"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.appearance = store.appearance.nsAppearance
        window.delegate = self

        let hosting = FirstMouseHostingView(rootView: OnboardingView(store: store, onComplete: { [weak self] openPanel in
            store.completeOnboarding(openPanel: openPanel)
            self?.finishClose()
        }))
        if #available(macOS 13.3, *) {
            hosting.safeAreaRegions = []
        }
        hosting.wantsLayer = true
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
    }

    func applyAppearance(_ mode: AppAppearance) {
        window.appearance = mode.nsAppearance
        window.contentView?.needsDisplay = true
        window.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
        finishClose()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        store?.privilegedOpInProgress != true
    }

    func finishChecklist(_ succeeded: Bool) {
        let completion = checklistCompletion
        checklistCompletion = nil
        completion?(succeeded)
    }

    func windowWillClose(_ notification: Notification) {
        finishClose()
    }

    private func finishClose() {
        guard !didNotifyClose else { return }
        didNotifyClose = true
        checklistCompletion = nil
        window.contentView = nil
        onClose()
    }
}

private enum OnboardingStagePal {
    static let rightBg = Pal.dyn(.white, Pal.hex(0x1C1D1F))
    static let bgTop = Pal.dyn(Pal.hex(0xF4F7F5), Pal.hex(0x151918))
    static let bgMid = Pal.dyn(Pal.hex(0xEEF3F0), Pal.hex(0x121614))
    static let bgBot = Pal.dyn(Pal.hex(0xE8EFEA), Pal.hex(0x0F1311))
    static let glow = Pal.dyn(Pal.hex(0x10A365, 0.15), Pal.hex(0x14B86A, 0.22))
    static let ink = Pal.dyn(Pal.hex(0x142A21), Pal.hex(0xEFF5F2))
    static let mute = Pal.dyn(Pal.hex(0x142A21, 0.56), Pal.hex(0xEFF5F2, 0.52))
    static let line = Pal.dyn(Pal.hex(0x142A21, 0.10), Pal.hex(0xFFFFFF, 0.08))
    static let obj = Pal.dyn(.white, Pal.hex(0x212624))
    static let objRim = Pal.dyn(Pal.hex(0x142A21, 0.10), Pal.hex(0xFFFFFF, 0.10))
}

/// Wide-split 3-step first-run onboarding wizard (720x524pt, Light/Dark adaptive, Reduce Motion respectful, live bilingual EN/ZH).
/// Zero resident timers, zero .blur, zero stacked NSVisualEffectView; unified native surface + static LinearGradient/RadialGradient brand stage.
struct OnboardingView: View {
    @ObservedObject var store: AppStore
    let onComplete: (_ openPanel: Bool) -> Void

    @State private var step = 0
    @State private var maxStep = 0
    @State private var pickHelper = true
    @State private var pickNotif = true
    @State private var pickLogin = true
    @State private var pickCLI = true
    // Security spec B11.1–B11.3: a NEW passwordless grant is never pre-selected and never persisted to UserDefaults.
    // nil = the switch has not been operated in this presentation; the display and the install then follow the root-owned RuleState.
    @State private var passwordlessWakeChoice: Bool? = nil
    @State private var authWorking = false
    @State private var authDone = false
    @State private var copiedPrompt = false
    @State private var selectedMode = 0
    @State private var previewPresetIdx = 1 // 1h default

    private var helperAvailableInBuild: Bool {
        store.wakeUIHasBundledHelper
    }

    private var ruleReady: Bool {
        store.wakeUIHasRule
    }

    private var helperReady: Bool {
        if case .verified = store.wakeHelperStatus { return true }
        return false
    }

    private var cliAlreadyInstalled: Bool {
        store.cliInstallState.isInstalled
    }

    private var ruleMode2On: Bool {
        if case .pmsetPlusWake = store.ruleState { return true }
        return false
    }

    private var supportsLoginRegistration: Bool {
        if #available(macOS 13.0, *) { return true }
        return false
    }

    private var shouldRegisterLogin: Bool {
        supportsLoginRegistration && pickLogin && store.loginItemStatus == 0
    }

    private var shouldRequestNotifications: Bool {
        Notifications.available && pickNotif
            && (store.notificationAuthState == .unknown || store.notificationAuthState == .notDetermined)
    }

    private var pendingPasswordlessWake: Bool {
        // B11.2: with the Wake Helper row unchecked no Mode 2 change is applied, so show the root-owned RuleState.
        guard helperAvailableInBuild && pickHelper else { return ruleMode2On }
        return passwordlessWakeChoice ?? ruleMode2On
    }

    private var needsAdmin: Bool {
        !ruleReady
            || (helperAvailableInBuild && pickHelper && !helperReady)
            || (helperAvailableInBuild && pickHelper && pendingPasswordlessWake != ruleMode2On)
    }

    private var selectedActionCount: Int {
        var count = ruleReady ? 0 : 1
        if helperAvailableInBuild && pickHelper && !helperReady { count += 1 }
        else if helperAvailableInBuild && pickHelper && ruleReady && helperReady && pendingPasswordlessWake != ruleMode2On { count += 1 }
        if shouldRequestNotifications { count += 1 }
        if shouldRegisterLogin { count += 1 }
        if pickCLI && !cliAlreadyInstalled { count += 1 }
        return count
    }

    private var step1Settled: Bool {
        authDone || selectedActionCount == 0
    }

    private var passwordlessWake: Bool {
        step1Settled ? ruleMode2On : pendingPasswordlessWake
    }

    private var owlAwakeInStage: Bool {
        authDone || (ruleReady && (!helperAvailableInBuild || helperReady))
    }

    var body: some View {
        let _ = store.language
        let _ = store.appearance
        HStack(spacing: 0) {
            leftBrandStage
                .frame(width: 248)
                .frame(maxHeight: .infinity)
            rightContentPane
                .frame(width: 472)
                .frame(maxHeight: .infinity)
                .background(OnboardingStagePal.rightBg)
        }
        .frame(width: 720, height: 524)
        .edgesIgnoringSafeArea(.all)
        .disabled(authWorking)
        .onAppear {
            passwordlessWakeChoice = nil // B11.3: no carried-over choice; the display follows RuleState
            if step1Settled {
                maxStep = max(maxStep, 1)
            }
        }
    }

    // MARK: Left 256pt Brand Stage (1 static LinearGradient + 1 RadialGradient; zero .blur, zero timers)

    private var leftBrandStage: some View {
        let glowOpacity: Double = step == 0 ? (owlAwakeInStage ? 1.0 : 0.45) : 0.75
        let cap = stageCaption
        return ZStack(alignment: .bottomLeading) {
            LinearGradient(
                gradient: Gradient(stops: [
                    .init(color: OnboardingStagePal.bgTop, location: 0.0),
                    .init(color: OnboardingStagePal.bgMid, location: 0.58),
                    .init(color: OnboardingStagePal.bgBot, location: 1.0)
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                gradient: Gradient(colors: [OnboardingStagePal.glow, Color.clear]),
                center: UnitPoint(x: 0.5, y: 0.44),
                startRadius: 0,
                endRadius: 150
            )
            .opacity(glowOpacity)
            .animation(Motion.layoutAnim, value: glowOpacity)

            VStack {
                Spacer(minLength: 42)
                stageIllustration
                    .frame(width: 214, height: 210)
                    .animation(Motion.layoutAnim, value: step)
                    .animation(Motion.layoutAnim, value: selectedMode)
                    .animation(Motion.layoutAnim, value: previewPresetIdx)
                    .animation(Motion.layoutAnim, value: owlAwakeInStage)
                Spacer(minLength: 74)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 2) {
                Text(cap.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(OnboardingStagePal.ink)
                    .lineLimit(1)
                Text(cap.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(OnboardingStagePal.mute)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)

            HStack {
                Spacer()
                Rectangle().fill(OnboardingStagePal.line).frame(width: 0.5)
            }
        }
        .clipped()
    }

    private var stageCaption: (title: String, subtitle: String) {
        if step == 0 {
            return owlAwakeInStage
                ? (L("Wide awake", "醒着呢"), L("Working with the lid closed", "合上盖子也照样工作"))
                : ("StayLid 1.5", L("The owl in your menu bar", "菜单栏里的那只猫头鹰"))
        }
        if step == 1 {
            switch selectedMode {
            case 0: return (L("Keep on, or set a timer", "一直开着或定时"), L("One click to start, 30 min to 8 h", "点一下开始，可定 30 分钟到 8 小时"))
            case 1: return (L("Just this lid close", "只管这一次合盖"), L("Stays awake this time, turns off on reopen", "这次合盖保持清醒，再打开就自动关"))
            case 2: return (L("Daily schedule", "每天按时间表"), L("Weekdays 9:00–18:00 by default, while plugged in", "默认工作日 9:00–18:00 自动开关，插电时运行"))
            default: return (L("For scripts and AI agents", "交给脚本和 AI 助手"), L("Awake while a job runs; can also book wakes", "任务跑着不休眠，跑完自动松开；还能预约叫醒"))
            }
        }
        let s = store.state
        let sub = s.isAcOnly
            ? L("Pauses when unplugged", "拔掉电源就暂停")
            : (s.batteryThreshold == 0
                ? L("No battery pause", "不按电量暂停")
                : L("Pause below \(s.batteryThreshold)%, resume at \(s.batteryResumePercent)%", "低于 \(s.batteryThreshold)% 暂停，\(s.batteryResumePercent)% 恢复"))
        return (L("Battery and display", "电量与屏幕"), sub)
    }

    @ViewBuilder private var stageIllustration: some View {
        if step == 0 {
            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(owlAwakeInStage ? Pal.awake.fill : OnboardingStagePal.obj)
                        .overlay(Circle().strokeBorder(owlAwakeInStage ? Color.clear : OnboardingStagePal.objRim, lineWidth: 1))
                        .frame(width: 92, height: 92)
                    Image(nsImage: OwlIcon.glyph(owlAwakeInStage ? .on : .off))
                        .resizable()
                        .renderingMode(.template)
                        .frame(width: 54, height: 54)
                        .foregroundColor(owlAwakeInStage ? .white : OnboardingStagePal.ink)
                }
                VStack(spacing: 0) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(OnboardingStagePal.obj)
                            .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                            .frame(width: 128, height: 9)
                        Circle()
                            .fill(owlAwakeInStage ? Pal.awake.fill : OnboardingStagePal.mute)
                            .frame(width: 3.5, height: 3.5)
                    }
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(OnboardingStagePal.obj)
                        .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                        .frame(width: 152, height: 5)
                }
            }
        } else if step == 1 {
            if selectedMode == 0 {
                let fracs: [CGFloat] = [0.12, 0.25, 0.42, 0.66, 0.92]
                let labels = [L("30 min", "30 分钟"), L("1 hr", "1 小时"), L("2 hr", "2 小时"), L("4 hr", "4 小时"), L("8 hr", "8 小时")]
                let idx = max(0, min(fracs.count - 1, previewPresetIdx))
                VStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(OnboardingStagePal.line, lineWidth: 6).frame(width: 116, height: 116)
                        Circle()
                            .trim(from: 0, to: fracs[idx])
                            .stroke(Pal.awake.fill, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 116, height: 116)
                        Circle().fill(Pal.awake.fill).frame(width: 80, height: 80)
                        Image(nsImage: OwlIcon.glyph(.on))
                            .resizable().renderingMode(.template)
                            .frame(width: 42, height: 42).foregroundColor(.white)
                    }
                    Text(labels[idx])
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(OnboardingStagePal.ink)
                }
            } else if selectedMode == 1 {
                VStack(spacing: 14) {
                    ZStack {
                        Circle().fill(Pal.awake.fill).frame(width: 56, height: 56)
                        Image(nsImage: OwlIcon.glyph(.on))
                            .resizable().renderingMode(.template)
                            .frame(width: 30, height: 30).foregroundColor(.white)
                    }
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 56, weight: .ultraLight))
                        .foregroundColor(OnboardingStagePal.ink)
                    Text(L("Close → stay on  ·  Open → off", "合盖保持  ·  开盖自动关"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(OnboardingStagePal.mute)
                }
            } else if selectedMode == 2 {
                let days = L("M,T,W,T,F,S,S", "一,二,三,四,五,六,日").split(separator: ",").map(String.init)
                HStack(spacing: 8) {
                    ForEach(0..<days.count, id: \.self) { i in
                        VStack(spacing: 8) {
                            ZStack(alignment: .top) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(OnboardingStagePal.obj)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                                    .frame(width: 18, height: 108)
                                if i < 5 {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Pal.awake.fill)
                                        .frame(width: 18, height: 42)
                                        .padding(.top, 38)
                                }
                            }
                            Text(days[i])
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(OnboardingStagePal.mute)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("$").foregroundColor(OnboardingStagePal.mute)
                        Text("staylid run -- npm test").foregroundColor(OnboardingStagePal.ink)
                    }
                    HStack(spacing: 4) {
                        Text("●").foregroundColor(Pal.awake.ink)
                        Text(L("awake · npm test", "保持清醒中 · npm test")).foregroundColor(OnboardingStagePal.ink)
                    }
                    Spacer().frame(height: 2)
                    HStack(spacing: 4) {
                        Text("$").foregroundColor(OnboardingStagePal.mute)
                        Text("staylid wake --in 4h30m").foregroundColor(OnboardingStagePal.ink)
                    }
                    HStack(spacing: 4) {
                        Text("✓").foregroundColor(Pal.awake.ink)
                        Text(L("scheduled · 04:30", "已预约 · 04:30")).foregroundColor(OnboardingStagePal.ink)
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .padding(.horizontal, 12).padding(.vertical, 11)
                .frame(width: 210, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(OnboardingStagePal.obj)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                )
            }
        } else {
            let s = store.state
            let fillFrac: CGFloat = s.isAcOnly ? 0 : (s.batteryThreshold == 0 ? 0.90 : max(0.18, CGFloat(s.batteryThreshold) / 100.0))
            VStack(spacing: 18) {
                HStack(spacing: 4) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OnboardingStagePal.obj)
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(OnboardingStagePal.ink, lineWidth: 2))
                            .frame(width: 118, height: 60)
                        if !s.isAcOnly {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(s.batteryThreshold == 0 ? OnboardingStagePal.mute.opacity(0.45) : Pal.battery.fill)
                                .frame(width: max(12, 102 * fillFrac), height: 44)
                                .padding(.leading, 8)
                        }
                        HStack {
                            Spacer()
                            if s.isAcOnly {
                                Image(systemName: "bolt.fill").font(.system(size: 24, weight: .semibold)).foregroundColor(Pal.awake.fill)
                            } else {
                                Text(s.batteryThreshold == 0 ? L("Off", "关") : "\(s.batteryThreshold)%")
                                    .font(.system(size: 16, weight: .bold)).foregroundColor(OnboardingStagePal.ink)
                            }
                            Spacer()
                        }
                    }.frame(width: 118, height: 60)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(OnboardingStagePal.ink)
                        .frame(width: 6, height: 22)
                }
                HStack(spacing: 26) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(s.keepDisplayAwakeWhileOpen ? Pal.awake.fill : OnboardingStagePal.mute)
                    Image(systemName: "lock")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(s.lockOnLidClose ? Pal.awake.fill : OnboardingStagePal.mute)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor((!s.allowScheduledWakeOnBattery || s.isAcOnly) ? Pal.awake.fill : Pal.battery.fill)
                }
            }
        }
    }

    // MARK: Right 472pt Content & Action Column

    private var rightContentPane: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Pal.tertiary)
                        .accessibility(hidden: true)
                    Segmented(
                        items: [(AppLanguage.en, "EN"), (AppLanguage.zh, "中文")],
                        selection: AppLanguage.resolved,
                        height: 22
                    ) { store.setLanguage($0) }
                    .frame(width: 84)
                    .accessibilityElement(children: .contain)
                    .accessibility(label: Text(L("Language", "语言")))
                }
            }
            .padding(.top, 14)
            .padding(.trailing, 18)

            VStack(alignment: .leading, spacing: 0) {
                if step == 0 { step1Permissions }
                else if step == 1 { step2Modes }
                else { step3Preferences }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .padding(.horizontal, 28)

            Rectangle().fill(Pal.hairline).frame(height: 0.5)
            footerBar
                .frame(height: 58)
                .padding(.horizontal, 24)
        }
    }

    private func coreGlyph(_ symbol: String, accent: Bool = true) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(accent ? Pal.awake.fill.opacity(0.14) : Color.clear)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(accent ? Pal.awake.ink : Pal.secondary)
        }
        .frame(width: 28, height: 28)
        .accessibility(hidden: true)
    }

    private func infoTipIcon(_ help: String) -> some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundColor(Pal.tertiary)
            .help(help)
    }

    private var step1Permissions: some View {
        let cliDisplay = store.cliInstallState.path.map { $0.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }
        let loginNeedsApproval = store.loginItemStatus == 2
        let notifDenied = store.notificationAuthState == .denied
        let step1Ready = step1Settled
        let mode2Disabled = !helperAvailableInBuild || !pickHelper || authWorking || step1Ready

        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Close the lid. Keep working.", "合上盖子，Mac 照样干活"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Pal.primary)
            Text(L("Authorize once. No more password prompts when toggling StayLid.", "只需授权一次。之后开关 StayLid，再也不用输密码。"))
                .font(.system(size: 12.5))
                .foregroundColor(Pal.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            Card(pad: 0) {
                // Core Row 1: Sleep-toggle rule
                HStack(spacing: 11) {
                    coreGlyph("laptopcomputer")
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(L("Stay awake with the lid closed", "合盖不休眠"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1)
                            infoTipIcon(L("Details: writes a system rule for your account that allows switching pmset disablesleep 0/1 without a password. If you turn on passwordless wake booking below, the same rule also allows the wake helper.", "技术细节：为当前账户写入一条系统规则，允许免密切换 pmset disablesleep 0/1。如果打开下方的免密预约唤醒，这条规则还会允许运行唤醒组件。"))
                        }
                        Text(L("Toggle StayLid without password prompts", "开关 StayLid 时不再反复要密码"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if ruleReady {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundColor(Pal.awake.fill)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 9)

                Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 52)

                // Core Row 2: Wake Helper
                HStack(spacing: 11) {
                    coreGlyph("alarm")
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(L("Wake your Mac on schedule", "到点叫醒 Mac"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1)
                            infoTipIcon(L("Details: installs a root-owned wake helper at \(WakeHelperShared.helperInstallPath). It only books wake-or-power-on events 2 minutes to 30 days ahead, up to 8 active per account. By default, StayLid keeps the Mac awake after a wake only while plugged in; you can allow battery holds in Preferences. With FileVault on, a power-on from full shutdown stops at the unlock screen.", "技术细节：在 \(WakeHelperShared.helperInstallPath) 安装归 root 所有的唤醒组件。它只接受 2 分钟到 30 天内的唤醒或开机预约，每个账户最多 8 条活跃预约。默认情况下，StayLid 仅在插电时于唤醒后保持运行；你可在偏好中允许电池供电时保活。开启文件保险箱时，完全关机后的自动开机会停在登录解锁界面。"))
                        }
                        Text(helperAvailableInBuild
                             ? L("Schedules wake or power-on. Keeps awake on AC by default.", "可预约唤醒或开机；默认仅在插电时于唤醒后保持运行")
                             : L("Not included in this dev build", "开发构建未内置此组件"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if helperReady {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundColor(Pal.awake.fill)
                    } else if helperAvailableInBuild && !authWorking && !authDone {
                        Button(action: {
                            pickHelper.toggle()
                            if !pickHelper { passwordlessWakeChoice = nil }
                        }) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(pickHelper ? Pal.cta : Pal.controlHover)
                                    .frame(width: 16, height: 16)
                                if pickHelper {
                                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundColor(.white)
                                }
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibility(label: Text(L("Wake your Mac on schedule", "到点叫醒 Mac")))
                        .accessibility(value: Text(pickHelper ? L("Selected", "已勾选") : L("Unselected", "未勾选")))
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 9)

                // Core Row 3: Passwordless wake switch nested under Wake Helper (B11.1–B11.3: follows RuleState until operated, default OFF on fresh install)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "key")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(pickHelper ? Pal.secondary : Pal.tertiary)
                            .frame(width: 16, height: 16)
                            .accessibility(hidden: true)
                        Text(L("Skip the password when booking wakes", "预约唤醒时免输密码"))
                            .font(.system(size: 12, weight: .medium)).foregroundColor(Pal.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: { passwordlessWakeChoice = !passwordlessWake }) {
                            SwitchPill(isOn: passwordlessWake, pressed: false, activeColor: Pal.awake.fill, trackW: 32, trackH: 18, knobW: 14, knobPressedW: 16, busy: mode2Disabled)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .disabled(mode2Disabled)
                        .accessibility(label: Text(L("Skip the password when booking wakes", "预约唤醒时免输密码")))
                        .accessibility(value: Text(passwordlessWake ? L("On", "开") : L("Off", "关")))
                    }
                    Text(passwordlessWake
                         ? L("On: any app under this account can schedule or cancel wake or power-on without a password (2m–30d, up to 8).", "开启后：当前账户下任何程序都能不输密码预约或取消唤醒、开机（2 分钟至 30 天，最多 8 条）。")
                         : L("Off: asks for your admin password each time a wake is scheduled.", "关闭时：每次预约唤醒都要你输入密码确认。"))
                        .font(.system(size: 10.5)).foregroundColor(Pal.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 24)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.control.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Pal.hairline, lineWidth: 0.75))
                .opacity(pickHelper ? 1 : 0.55)
                .padding(.leading, 40).padding(.trailing, 13)
                .overlay(
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Pal.awake.fill.opacity(pickHelper ? 0.45 : 0.16))
                        .frame(width: 2)
                        .padding(.vertical, 3)
                        .padding(.leading, 26),
                    alignment: .leading
                )
                .padding(.top, 1).padding(.bottom, 10)
            }
            .padding(.top, 14)

            // "Also set up" optional capsules
            Text(L("ALSO SET UP", "顺便打开"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Pal.tertiary)
                .padding(.top, 14)
                .padding(.bottom, 7)

            HStack(spacing: 7) {
                extraCapsule(
                    title: L("Alerts", "通知提醒"),
                    selected: pickNotif && !notifDenied,
                    done: store.notificationAuthState == .authorized,
                    locked: authWorking || authDone || store.notificationAuthState == .authorized || notifDenied,
                    help: L("Alerts you on unplug, low battery, overheating & timer end", "拔掉电源、电量低、过热或定时结束时提醒你")
                ) { pickNotif.toggle() }

                extraCapsule(
                    title: L("Open at login", "开机自动打开"),
                    selected: supportsLoginRegistration && pickLogin && !loginNeedsApproval,
                    done: store.loginItemStatus == 1,
                    locked: authWorking || authDone || !supportsLoginRegistration || store.loginItemStatus == 1 || loginNeedsApproval,
                    help: L("Back in the menu bar after every restart", "重启后自动回到菜单栏待命")
                ) { pickLogin.toggle() }

                extraCapsule(
                    title: L("Command line", "命令行工具"),
                    selected: cliAlreadyInstalled || pickCLI,
                    done: cliAlreadyInstalled,
                    locked: authWorking || authDone || cliAlreadyInstalled,
                    help: cliAlreadyInstalled
                        ? L("Detected at \(cliDisplay ?? "/opt/homebrew/bin/staylid")", "已检测到安装：\(cliDisplay ?? "/opt/homebrew/bin/staylid")")
                        : L("Installs staylid for scripts and AI agents", "安装 staylid 命令，让脚本和 AI 助手也能用")
                ) { pickCLI.toggle() }
            }

            if notifDenied || loginNeedsApproval || !supportsLoginRegistration || cliAlreadyInstalled {
                HStack(spacing: 8) {
                    if notifDenied {
                        Button(action: { store.openNotificationSettings() }) {
                            Text(L("Open Notification Settings", "打开通知设置"))
                                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    if loginNeedsApproval || !supportsLoginRegistration {
                        Button(action: { store.openLoginItemsSettings() }) {
                            Text(L("Open Login Items", "打开登录项"))
                                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    if cliAlreadyInstalled {
                        Button(action: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CLIInstaller.agentPrompt, forType: .string)
                            withAnimation(Motion.hintFade) { copiedPrompt = true }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .medium))
                                Text(copiedPrompt ? L("Copied", "已复制") : L("Copy AI Prompt", "复制 AI 提示词"))
                                    .font(.system(size: 11, weight: .medium))
                            }.padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
            }

            Spacer(minLength: 8)

            // Quiet single-line status / privacy bar
            if step1Ready {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12.5, weight: .semibold)).foregroundColor(Pal.awake.ink)
                    Text(store.loginItemStatus == 2 ? L("All set · Approve Login Items once in System Settings", "全部就绪 · 还差登录项批准一步") : L("All set", "全部就绪"))
                        .font(.system(size: 12, weight: .medium)).foregroundColor(Pal.awake.ink).lineLimit(1)
                }.padding(.bottom, 12)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "shield").font(.system(size: 11.5, weight: .medium)).foregroundColor(Pal.awake.ink)
                    Text(L("Never reads keystrokes. No Accessibility or Screen Recording. Never goes online.", "不读取键盘输入，不需要辅助功能或录屏权限，完全不联网。"))
                        .font(.system(size: 11)).foregroundColor(Pal.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 12)
            }
        }
    }

    private func extraCapsule(title: String, selected: Bool, done: Bool, locked: Bool, help: String, action: @escaping () -> Void) -> some View {
        let active = selected || done
        return Button(action: { if !locked { action() } }) {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(active ? Pal.awake.fill : Color.clear)
                        .overlay(Circle().strokeBorder(active ? Color.clear : Pal.tertiary, lineWidth: 1.1))
                        .frame(width: 14, height: 14)
                    if active {
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(active ? Pal.awake.ink : Pal.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 8).padding(.trailing, 11)
            .frame(height: 28)
            .background(Capsule().fill(active ? Pal.awake.fill.opacity(0.13) : Pal.control))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(locked)
        .help(help)
        .accessibility(label: Text(title))
        .accessibility(value: Text(active ? L("Selected", "已勾选") : L("Unselected", "未勾选")))
    }

    private func runChecklistAuthorize() {
        guard !authWorking, store.canRunPrivilegedOp else { return }
        authWorking = true

        let includeHelper = pickHelper && helperAvailableInBuild && Privileged.bundledHelperPath != nil
        let liveRuleExists = Privileged.anyRuleAvailable
        let liveMode2 = Privileged.passwordlessWakeDigest != nil
        let choice: Bool? = includeHelper ? passwordlessWakeChoice : nil
        let effectiveMode2 = includeHelper && (choice ?? liveMode2)
        let prompt: String = {
            if includeHelper {
                if effectiveMode2 { return AppStore.helperInstallAdminPrompt(passwordlessWake: true) }
                if liveRuleExists { return AppStore.helperInstallAdminPrompt(passwordlessWake: false) }
                return AppStore.firstEnableAdminPrompt(includesHelper: true)
            }
            return AppStore.firstEnableAdminPrompt(includesHelper: false)
        }()

        if !liveRuleExists || (includeHelper && (!helperReady || effectiveMode2 != liveMode2)) {
            if let err = store.runPrivilegedInstall(
                restoreTimers: false,
                passwordlessWake: choice,
                installHelper: includeHelper,
                prompt: prompt
            ) {
                authWorking = false
                if err != "cancel" { Alerts.ask(L("Authorization Failed", "授权失败"), err) }
                return
            }
        }
        passwordlessWakeChoice = nil

        store.runOnboardingPreferences(
            requestNotifications: shouldRequestNotifications,
            registerLogin: shouldRegisterLogin,
            installCLI: pickCLI && !cliAlreadyInstalled
        ) { succeeded in
            withAnimation(Motion.layoutAnim) {
                self.authWorking = false
                self.authDone = succeeded
                if succeeded { self.maxStep = max(self.maxStep, 1) }
            }
            if !succeeded {
                Alerts.ask(
                    L("Setup Incomplete", "设置未完成"),
                    L("Launch at Login or the CLI could not be set up. Retry the remaining selections or choose Not now.",
                      "开机自动启动或命令行工具未能完成设置。请重试剩余选项或选择稍后。")
                )
            }
        }
    }

    private var step2Modes: some View {
        let items: [(symbol: String, key: String, title: String, desc: String)] = [
            ("timer", "1–5", L("Keep on, or set a timer", "一直开着或定时"), L("One click to start, 30 min to 8 h", "点一下开始，可定 30 分钟到 8 小时")),
            ("laptopcomputer", "O", L("Just this lid close", "只管这一次合盖"), L("Stays awake this time, turns off when you open it", "这次合盖保持清醒，再打开就自动关")),
            ("calendar", "", L("Daily schedule", "每天按时间表"), L("Weekdays 9:00–18:00 by default, while plugged in", "默认工作日 9:00–18:00 自动开关，插电时运行")),
            ("terminal", "", L("For scripts and AI agents", "交给脚本和 AI 助手"), L("Awake while a job runs; can also book wakes", "任务跑着不休眠，跑完自动松开；还能预约叫醒"))
        ]
        let presetLabels = [L("30 min", "30 分钟"), L("1 hr", "1 小时"), L("2 hr", "2 小时"), L("4 hr", "4 小时"), L("8 hr", "8 小时")]
        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Use it your way", "按你的方式用"))
                .font(.system(size: 22, weight: .bold)).foregroundColor(Pal.primary)
            Text(L("Pick your usual. Switch any time from the menu bar.", "先选一种最常用的，菜单栏里随时能换。"))
                .font(.system(size: 12.5)).foregroundColor(Pal.secondary).padding(.top, 5)

            Card(pad: 0) {
                ForEach(0..<items.count, id: \.self) { idx in
                    let item = items[idx]
                    let isSel = selectedMode == idx
                    Button(action: {
                        withAnimation(Motion.layoutAnim) { selectedMode = idx; copiedPrompt = false }
                    }) {
                        HStack(spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSel ? Pal.awake.fill : Pal.control)
                                Image(systemName: item.symbol)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(isSel ? .white : Pal.secondary)
                            }.frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(item.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(isSel ? Pal.awake.ink : Pal.primary)
                                if isSel {
                                    Text(item.desc)
                                        .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if !item.key.isEmpty {
                                Text(item.key)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundColor(Pal.secondary)
                                    .padding(.horizontal, 6).frame(height: 20)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Pal.keycapFill)
                                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Pal.tileRim, lineWidth: 0.5))
                                    )
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(minHeight: 46)
                        .background(isSel ? Pal.awake.fill.opacity(0.11) : Color.clear)
                        .contentShape(Rectangle())
                    }.buttonStyle(PlainButtonStyle())
                    if idx < items.count - 1 {
                        Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 51)
                    }
                }
            }
            .padding(.top, 14)

            Group {
                if selectedMode == 0 {
                    HStack(spacing: 6) {
                        ForEach(0..<presetLabels.count, id: \.self) { i in
                            let on = previewPresetIdx == i
                            Button(action: { withAnimation(Motion.layoutAnim) { previewPresetIdx = i } }) {
                                Text(presetLabels[i])
                                    .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                                    .foregroundColor(on ? .white : Pal.primary)
                                    .padding(.horizontal, 10).frame(height: 25)
                                    .background(Capsule().fill(on ? Pal.awake.fill : Pal.control))
                            }.buttonStyle(PlainButtonStyle())
                        }
                    }
                } else if selectedMode == 1 {
                    Text(L("Press O, or pick “Until Lid Reopens” in the panel.", "按 O 或在面板里点「单次合盖」。"))
                        .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                } else if selectedMode == 2 {
                    Text(L("Change days and hours in Settings › Automation.", "时段和星期都能在「设置 › 自动化」里改。"))
                        .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                } else {
                    HStack(spacing: 8) {
                        Button(action: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CLIInstaller.agentPrompt, forType: .string)
                            withAnimation(Motion.hintFade) { copiedPrompt = true }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .medium))
                                Text(copiedPrompt ? L("Copied", "已复制") : L("Copy prompt for your AI agent", "复制给 AI 助手的一段话"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }.padding(.horizontal, 10).frame(height: 26)
                        }.buttonStyle(Press(kind: .control, radius: 7))
                        Text(store.cliInstallState.isExternal ? L("via Homebrew", "Homebrew 已装好") : L("staylid CLI", "staylid 命令行"))
                            .font(.system(size: 11)).foregroundColor(Pal.tertiary)
                    }
                }
            }
            .frame(minHeight: 28, alignment: .leading)
            .padding(.top, 12)

            Spacer(minLength: 8)

            Text(L("By default only system sleep is blocked: macOS still sleeps the display on schedule. Press D to turn it off now, ⌃⌥⌘L to toggle.", "默认只阻止整机休眠，屏幕仍按 macOS 设置熄灭，后台任务照跑。按 D 立即熄屏，任意位置按 ⌃⌥⌘L 一键开关。"))
                .font(.system(size: 11))
                .foregroundColor(Pal.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
        }
    }

    private var step3Preferences: some View {
        let s = store.state
        let th = s.batteryThreshold
        let battSelection: Int? = (th == 0 || th == 20 || th == StayLidState.acOnlyThreshold) ? th : nil
        let battSub: String = th == 0
            ? L("No battery pause", "不按电量暂停")
            : (s.isAcOnly
                ? L("Pauses when unplugged", "拔电就暂停，插上恢复")
                : L("Pauses below \(th)%, resumes at \(s.batteryResumePercent)%", "低于 \(th)% 暂停，回到 \(s.batteryResumePercent)% 恢复"))
        let ruleMode2OnNow: Bool = { if case .pmsetPlusWake = store.ruleState { return true }; return false }()

        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Protect battery & privacy", "保护好电量与隐私"))
                .font(.system(size: 22, weight: .bold)).foregroundColor(Pal.primary)
            Text(L("Safe defaults are already set. Adjust anything you like.", "都已设成稳妥的默认值，看一眼就好。"))
                .font(.system(size: 12.5)).foregroundColor(Pal.secondary).padding(.top, 5)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        Card(title: L("General Protection", "日常电量与隐私"), pad: 0) {
                            VStack(spacing: 0) {
                                Row(symbol: s.isAcOnly ? "bolt.fill" : "battery.25", tone: Pal.battery, on: th > 0, title: L("Pause on low battery", "电量低时暂停"), subtitle: battSub, divider: false) {
                                    Segmented(
                                        items: [(0, L("Off", "关")), (20, "20%"), (StayLidState.acOnlyThreshold, L("AC Only", "仅插电"))],
                                        selection: battSelection,
                                        height: 24
                                    ) { store.dispatch(.setBatteryThreshold($0)) }
                                    .frame(width: 158)
                                }
                                Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                            }

                            VStack(spacing: 0) {
                                Toggle(L("Keep display on while open", "开盖时屏幕常亮"), isOn: Binding(get: { s.keepDisplayAwakeWhileOpen }, set: { store.dispatch(.setKeepDisplayAwakeWhileOpen($0)) }))
                                    .toggleStyle(RowSwitch(
                                        symbol: "sun.max",
                                        title: L("Keep display on while open", "开盖时屏幕常亮"),
                                        tone: Pal.awake,
                                        subtitle: s.keepDisplayAwakeWhileOpen
                                            ? L("Display stays on while open; dims when closed", "开盖不自动熄屏，合盖后正常熄屏")
                                            : L("Off: display sleeps as usual while work keeps running", "关闭：屏幕照常熄灭，后台照跑"),
                                        divider: false
                                    ))
                                if !s.keepDisplayAwakeWhileOpen {
                                    SettingsCalloutLink(
                                        icon: nil, text: L("Adjust idle display timer", "调整系统闲置息屏时间"), actionLabel: L("Lock Screen", "锁定屏幕"),
                                        tint: Pal.secondary, fill: Pal.control.opacity(0.65), hoverFill: Pal.control, border: nil, hoverBorder: nil,
                                        height: 22, radius: 6,
                                        helpText: L("Open macOS Lock Screen settings.", "打开 macOS「系统设置 → 锁定屏幕」。"),
                                        a11yLabel: L("Open Lock Screen settings", "打开锁定屏幕设置"),
                                        action: { store.openLockScreenSettings() }
                                    )
                                    .padding(.leading, 44).padding(.trailing, 12).padding(.top, -3).padding(.bottom, 6)
                                }
                                if ScreenLocker.available {
                                    Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                                }
                            }

                            if ScreenLocker.available {
                                Toggle(L("Lock when the lid closes", "合盖立即锁屏"), isOn: Binding(get: { s.lockOnLidClose }, set: { store.dispatch(.setLockOnLidClose($0)) }))
                                    .toggleStyle(RowSwitch(
                                        symbol: "lock",
                                        title: L("Lock when the lid closes", "合盖立即锁屏"),
                                        tone: Pal.awake,
                                        subtitle: L("Background work keeps running", "合上就锁，后台任务不受影响"),
                                        divider: false
                                    ))
                            }
                        }

                        Card(title: L("Scheduled Wake", "定时唤醒"), pad: 0) {
                            VStack(spacing: 0) {
                                Toggle(L("Only While Plugged In", "仅插电时生效"), isOn: Binding(
                                    get: { !s.allowScheduledWakeOnBattery || s.isAcOnly },
                                    set: { store.setScheduledWakeOnlyWhilePluggedIn($0) }
                                ))
                                    .toggleStyle(RowSwitch(
                                        symbol: "bolt.fill",
                                        title: L("Only While Plugged In", "仅插电时生效"),
                                        tone: Pal.awake,
                                        subtitle: WakePowerCopy.subtitle(for: s),
                                        subtitleLineLimit: nil,
                                        divider: false
                                    ))
                                    .disabled(s.isAcOnly)
                                    .help(WakePowerCopy.helpText(for: s, passwordlessWakeOn: ruleMode2OnNow))

                                if s.allowScheduledWakeOnBattery && !s.isAcOnly {
                                    WakeBatteryLimitsWell(
                                        state: s,
                                        onSelectBattery: { store.setScheduledWakeMinBattery($0) },
                                        onSelectThermal: { store.setScheduledWakeStopOnSeriousThermal($0) }
                                    )
                                    .id("wakeBatteryLimits")
                                    .transition(Motion.drawerSlide)
                                }
                            }
                            .animation(Motion.layoutAnim, value: s.allowScheduledWakeOnBattery && !s.isAcOnly)
                        }
                    }
                    .padding(.bottom, 4)
                }
                .onChange(of: s.allowScheduledWakeOnBattery) { allowed in
                    guard allowed && !s.isAcOnly else { return }
                    DispatchQueue.main.async {
                        withAnimation(Motion.layoutAnim) {
                            scrollProxy.scrollTo("wakeBatteryLimits", anchor: .bottom)
                        }
                    }
                }
            }
            .padding(.top, 10)

            Spacer(minLength: 8)

            Text(L("Reopen this guide in Settings › General. Uninstalling removes your settings, and the wake component once no other account uses it.", "以后可在「设置 › 通用」重看本向导。卸载会清除你的配置，并在没有其他账户使用时一并移除唤醒组件。"))
                .font(.system(size: 11))
                .foregroundColor(Pal.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
        }
    }

    private var stepDots: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { idx in
                let isCur = idx == step
                let isPast = idx < step
                let canJump = idx <= maxStep || idx < step
                Button(action: {
                    guard canJump else { return }
                    withAnimation(Motion.layoutAnim) { step = idx }
                }) {
                    Capsule()
                        .fill(isCur ? Pal.awake.fill : (isPast ? Pal.awake.fill.opacity(0.35) : Pal.controlHover))
                        .frame(width: isCur ? 16 : 6, height: 6)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!canJump)
                .accessibility(label: Text(L("Step \(idx + 1) of 3", "第 \(idx + 1)/3 步")))
            }
        }
    }

    private var footerBar: some View {
        let step1Ready = step1Settled
        return ZStack {
            stepDots
            HStack(spacing: 8) {
                if step == 0 {
                    if !step1Ready {
                        Button(action: {
                            withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 1); step = 1 }
                        }) {
                            Text(L("Not now", "稍后")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                        }.buttonStyle(Press(kind: .plain)).disabled(authWorking)
                    }
                    Spacer()
                    if step1Ready {
                        Button(action: {
                            withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 1); step = 1 }
                        }) {
                            Text(L("Continue", "继续")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                        }.buttonStyle(Press(kind: .primary))
                    } else {
                        Button(action: { runChecklistAuthorize() }) {
                            HStack(spacing: 5) {
                                if needsAdmin {
                                    Image(systemName: "lock.shield").font(.system(size: 12, weight: .medium))
                                }
                                Text(authWorking
                                     ? L("Setting up…", "正在设置…")
                                     : (needsAdmin
                                        ? L("Authorize…", "授权…")
                                        : L("Finish \(selectedActionCount)", "完成 \(selectedActionCount) 项")))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }.padding(.horizontal, 16).frame(height: 29)
                        }.buttonStyle(Press(kind: .primary)).disabled(authWorking || !store.canRunPrivilegedOp)
                    }
                } else if step == 1 {
                    Button(action: { withAnimation(Motion.layoutAnim) { step = 0 } }) {
                        Text(L("Back", "上一步")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                    }.buttonStyle(Press(kind: .plain))
                    Spacer()
                    Button(action: {
                        withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 2); step = 2 }
                    }) {
                        Text(L("Continue", "继续")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                    }.buttonStyle(Press(kind: .primary))
                } else {
                    Button(action: { withAnimation(Motion.layoutAnim) { step = 1 } }) {
                        Text(L("Back", "上一步")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                    }.buttonStyle(Press(kind: .plain))
                    Spacer()
                    Button(action: { onComplete(true) }) {
                        Text(L("Start Using StayLid", "开始使用")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                    }.buttonStyle(Press(kind: .primary))
                }
            }
        }
    }
}

// MARK: - AppDelegate

@main
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static func main() {
        if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == CrashWatchdog.flag { CrashWatchdog.runChild() }
        if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == CLIClient.execHelperFlag { CLIClient.runExecHelper() }
        if CLIProtocol.shouldRunAsCLI() { CLIClient.main() }
        signal(SIGPIPE, SIG_IGN)
        WatchdogController.enabled = true; AppStore.cliServerEnabled = true
        let app = NSApplication.shared; let d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.accessory); app.run()
    }
    var store: AppStore?; var panel: StatusPanelController?; private var signals: [DispatchSourceSignal] = [], pendingURLs: [URL] = []
    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:withReply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = AppAppearance.current.nsAppearance
        Log.write("=== Launch StayLid v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") / macOS \(ProcessInfo.processInfo.operatingSystemVersionString) ===")
        guard checkLocation(), replaceOtherInstances() else { NSApp.terminate(nil); return }
        if Notifications.available {
            UNUserNotificationCenter.current().delegate = self
            Notifications.registerCategories()
        }
        let s = AppStore(); let p = StatusPanelController(store: s); s.surface = p; store = s; panel = p
        let willShowOnboarding = AppStore.shouldAutoShowOnboarding(
            onboardingCompleted: UserDefaults.standard.bool(forKey: "onboardingCompleted"),
            anyRuleAvailable: Privileged.anyRuleAvailable
        )
        if !willShowOnboarding { s.requestNotificationAuthIfNeeded() }
        Alerts.dismissSurface = { [weak p] in p?.dismiss(animated: false) }
        DispatchQueue.main.async { [weak self] in
            p.prewarm()
            let queued = self?.pendingURLs ?? []; self?.pendingURLs = []
            queued.forEach { s.handleURL($0) }
            if willShowOnboarding { s.openOnboarding() }
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] { signal(sig, SIG_IGN); let src = DispatchSource.makeSignalSource(signal: sig, queue: .main); src.setEventHandler { [weak self] in self?.store?.cleanupForExit(interactive: false); exit(0) }; src.resume(); signals.append(src) }
    }
    @objc private func handleGetURL(_ e: NSAppleEventDescriptor, withReply r: NSAppleEventDescriptor) {
        guard let str = e.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let u = URL(string: str) else { return }
        if let st = store { st.handleURL(u) } else if pendingURLs.count < 8 { pendingURLs.append(u) }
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
        guard Alerts.ask(L("Another StayLid Is Already Running", "另一个「StayLid」正在菜单栏运行"), L("Click 'Switch to This Version' to quit the running instance and start this one.", "点「改用这个版本」会先让正在运行的那个退出，再启动当前这个。"), buttons: [L("Switch to This Version", "改用这个版本"), L("Cancel", "取消")]).0 == .alertFirstButtonReturn else { return false }
        others.forEach { $0.terminate() }; let until = Date().addingTimeInterval(8)
        while others.contains(where: { !$0.isTerminated }) && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        guard !others.contains(where: { !$0.isTerminated }) else { Alerts.ask(L("Previous Version Still Running", "旧版尚未退出"), L("Please wait for the previous version to quit, then open StayLid again.", "请等旧版退出后，再打开 StayLid。")); return false }
        return true
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h(n.request.content.sound != nil ? [.banner, .sound] : [.banner]) }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler h: @escaping () -> Void) {
        guard response.actionIdentifier == CLIProtocol.actionTurnOffID else { h(); return }
        DispatchQueue.main.async { [weak self] in
            self?.store?.disableFromNotification()
            h()
        }
    }
    func applicationWillTerminate(_ n: Notification) { store?.cleanupForExit(interactive: store?.state.userQuit ?? false) }
}
