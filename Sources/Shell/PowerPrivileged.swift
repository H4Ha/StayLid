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

