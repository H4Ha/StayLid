// Shell & Packaging Integration Checks (Zero host mutations)
import Cocoa
import CommonCrypto
import IOKit.pwr_mgt

final class MockWakeSchedulerBackend: WakeSchedulerBackend {
    private let lock = NSLock()
    private var events: [OSScheduledPowerEvent] = []
    var extraRawUnparsedEntries: Int = 0
    var failNextSchedule: WakeSchedulerBackendError? = nil
    var failNextCancel: WakeSchedulerBackendError? = nil
    var failCancelEpochs: Set<Int64> = []
    var copyReturnsNil = false
    var nowEpochSec: () -> Int64
    var onBeforeSchedule: (() -> Void)?
    var onBeforeCancel: (() -> Void)?
    private(set) var scheduleCalls = 0
    private(set) var cancelCalls = 0

    init(nowEpochSec: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
        self.nowEpochSec = nowEpochSec
    }

    func seedEvents(_ list: [OSScheduledPowerEvent]) {
        lock.lock(); events = list; lock.unlock()
    }

    func currentEvents() -> [OSScheduledPowerEvent] {
        lock.lock(); defer { lock.unlock() }; return events
    }

    private func snapshotLocked() -> OSScheduledPowerEventsSnapshot? {
        if copyReturnsNil { return nil }
        return OSScheduledPowerEventsSnapshot(
            rawCount: events.count + extraRawUnparsedEntries,
            events: events,
            decodeFailureCount: extraRawUnparsedEntries
        )
    }

    func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshotLocked()
    }

    func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
        onBeforeSchedule?()
        lock.lock(); defer { lock.unlock() }
        scheduleCalls += 1
        if let err = failNextSchedule { failNextSchedule = nil; return .failure(err) }
        return WakeAdminHelper.admitScheduleTransaction(
            targetEpochSec: targetEpochSec,
            owner: owner,
            nowEpochSec: nowEpochSec(),
            readSnapshot: { self.snapshotLocked() },
            scheduleOS: { epoch, ow in
                let ev = OSScheduledPowerEvent(timeEpochSec: epoch, type: kIOPMAutoWakeOrPowerOn as String, owner: ow)
                self.events.append(ev)
                return true
            }
        )
    }

    func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
        onBeforeCancel?()
        lock.lock(); defer { lock.unlock() }
        cancelCalls += 1
        if let err = failNextCancel { failNextCancel = nil; return .failure(err) }
        if failCancelEpochs.contains(targetEpochSec) {
            return .failure(.failed("injected_cancel_error"))
        }
        events.removeAll { ScheduledWakeStore.matchesOSIdentity($0, epoch: targetEpochSec, owner: owner) }
        return .success(())
    }
}

@main
enum ShellChecks {
    static func main() {
        if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == CLIClient.execHelperFlag { CLIClient.runExecHelper() }
        if CommandLine.arguments.count >= 6 && CommandLine.arguments[1] == "--test-watch-subproc" {
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
            let sock = CommandLine.arguments[2]
            let modeArg = CommandLine.arguments[3]
            let target = pid_t(CommandLine.arguments[4]) ?? 0
            let label = CommandLine.arguments[5]
            let readyMarkerPath = CommandLine.arguments.count >= 7 ? CommandLine.arguments[6] : nil
            let scope: CLIClient.WatchScope
            switch modeArg {
            case "pid": scope = .pid(target)
            case "tree": scope = .tree(target)
            case "pgid": scope = .pgid(target)
            default: exit(2)
            }
            let rc = CLIClient.runWatch(
                config: CLIClient.WatchConfig(scope: scope, label: label, lingerRaw: "60s"),
                socketPath: sock,
                launchIfNeeded: false,
                pollIntervalMs: 40,
                onLeaseAcquired: {
                    if let marker = readyMarkerPath, !marker.isEmpty {
                        let tmp = marker + ".tmp"
                        try? "acquired\n".write(toFile: tmp, atomically: false, encoding: .utf8)
                        _ = Darwin.rename(tmp, marker)
                    }
                }
            )
            exit(rc)
        }
        var shellPass = 0, shellFail: [String] = []
        func sCheck(_ name: String, _ ok: Bool) { if ok { shellPass += 1 } else { shellFail.append(name) } }

        // 1. Scoped sudoers path, rule, installScript, uninstallScript, and AppleScript escaping
        let uid = getuid()
        let expectedPath = "/etc/sudoers.d/staylid-\(uid)"
        let expectedTemp = "/etc/sudoers.d/.staylid-\(uid).tmp"
        let expectedRule = "#\(uid) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let legacyCleanup = "if [ \"$(/bin/cat /etc/sudoers.d/nosleep 2>/dev/null)\" = 'ALL ALL=NOPASSWD: /usr/bin/pmset' ]; then /bin/rm -f /etc/sudoers.d/nosleep; fi"
        // MARKED EDIT (2026-12-10, v1.5.0 security spec B6/B12.5/§5.1-5.2): updated byte-exact script assertions to the hardened §5.1 rule-only and §5.2 uninstall scripts.
        let expectedInstall = """
        set -e
        umask 077
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        export PATH
        T=\(expectedTemp)
        R=\(expectedPath)
        trap '/bin/rm -f "$T"' EXIT
        /bin/rm -f "$T"
        /usr/bin/printf '%s\\n' '\(expectedRule)' > "$T"
        /usr/sbin/chown root:wheel "$T"
        /bin/chmod 0444 "$T"
        /usr/sbin/visudo -cf "$T" >/dev/null 2>&1 || exit 1
        if [ -e "$R" ] || [ -L "$R" ]; then [ ! -L "$R" ] || exit 1; [ -f "$R" ] || exit 1; fi
        /bin/mv -f "$T" "$R"
        \(legacyCleanup)
        """
        let timers = "/usr/bin/pmset -b sleep 1 displaysleep 2 disksleep 10 || true\n/usr/bin/pmset -c sleep 1 displaysleep 10 disksleep 10 || true"
        let helperCleanup = """
        K=0
        for F in /etc/sudoers.d/staylid-*; do if [ -e "$F" ] || [ -L "$F" ]; then K=1; fi; done
        if [ "$K" = 0 ]; then /bin/rm -f /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper /Library/PrivilegedHelperTools/.io.github.h4ha.staylid.wake-helper.tmp.* || true; /bin/rm -f /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper.lock || true; fi
        """
        let expectedUninstall = "set -e\numask 077\nPATH=/usr/bin:/bin:/usr/sbin:/sbin\nexport PATH\n/usr/bin/pmset -a disablesleep 0\n/bin/rm -f \(expectedPath) \(expectedTemp)\n\(legacyCleanup)\n\(helperCleanup)"
        let expectedUninstallTimers = "set -e\numask 077\nPATH=/usr/bin:/bin:/usr/sbin:/sbin\nexport PATH\n/usr/bin/pmset -a disablesleep 0\n\(timers)\n/bin/rm -f \(expectedPath) \(expectedTemp)\n\(legacyCleanup)\n\(helperCleanup)"

        sCheck("Privileged.rulePath scoped to /etc/sudoers.d/staylid-<uid>", Privileged.rulePath == expectedPath)
        sCheck("Privileged.expectedRule allows only UID disablesleep 0/1", Privileged.expectedRule == expectedRule)
        sCheck("Privileged.installScript validates via visudo before atomic mv",
               Privileged.installScript(restoreTimers: false) == expectedInstall
               && Privileged.installScript(restoreTimers: true) == expectedInstall + "\n" + timers)
        sCheck("Privileged.uninstallScript sets -e, restores sleep first, checks exact legacy rule",
               Privileged.uninstallScript(restoreTimers: false) == expectedUninstall
               && Privileged.uninstallScript(restoreTimers: true) == expectedUninstallTimers)

        let shellIn = #"printf "%s\n" "ok""# + "\nexit 0"
        let promptIn = #"Prompt "StayLid" \ path"#
        let expectedAS = #"do shell script "printf \"%s\\n\" \"ok\"; exit 0" with prompt "Prompt \"StayLid\" \\ path" with administrator privileges"#
        sCheck("Privileged.appleScriptSource escapes quotes & backslashes", Privileged.appleScriptSource(shellIn, prompt: promptIn) == expectedAS)

        // 2. 3-State Vector Owl Menu Bar Icon distinctness & template flag
        func iconData(_ state: OwlIcon.State) -> Data? {
            let img = OwlIcon.menuBarImage(state: state, desc: "test")
            guard img.isTemplate, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return NSBitmapImageRep(cgImage: cg).tiffRepresentation
        }
        let dOn = iconData(.on), dOff = iconData(.off), dPaused = iconData(.paused)
        sCheck("OwlIcon renders 3 pixel-distinct template menu bar icons (on/off/paused)",
               dOn != nil && dOff != nil && dPaused != nil && dOn != dOff && dOn != dPaused && dOff != dPaused)

        // 3. Bilingual L() switching (in-memory) & Releases URL
        AppLanguage.current = .en
        let enStr = L("Enable StayLid", "开启 StayLid")
        AppLanguage.current = .zh
        let zhStr = L("Enable StayLid", "开启 StayLid")
        AppLanguage.current = .system
        sCheck("AppLanguage live switches EN <-> ZH", enStr == "Enable StayLid" && zhStr == "开启 StayLid")
        sCheck("AppStore.releasesURL points to H4Ha/StayLid", AppStore.releasesURL == "https://github.com/H4Ha/StayLid/releases")

        // 4. ManualEnableGate reentry guard (S50)
        for phase in ["busy", "on", "off"] {
            let gate = ManualEnableGate()
            var canEnable = true, requests = 0, reopened = false
            gate.run(canEnable: { canEnable }, prepare: {
                gate.run(canEnable: { true }, prepare: { reopened = true; return true }, submit: { _ in requests += 1 })
                canEnable = phase == "off"
                return true
            }, submit: { _ in requests += 1 })
            sCheck("S50 consent reentry (\(phase))", !reopened && !gate.isOpen && requests == (phase == "off" ? 1 : 0))
        }

        // 5. SF Symbols macOS 11.0 availability check (CoreGlyphs plist)
        let plistPath = "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"
        if let srcPath = ProcessInfo.processInfo.environment["STAYLID_SRC"],
           let src = try? String(contentsOfFile: srcPath, encoding: .utf8),
           let plist = NSDictionary(contentsOfFile: plistPath),
           let symbols = plist["symbols"] as? [String: String],
           let releases = plist["year_to_release"] as? [String: [String: String]] {
            let arguments = try! NSRegularExpression(pattern: #"\b(?:systemName|systemSymbolName|symbol):[ \t]*([^,\n;)]+)"#)
            let literals = try! NSRegularExpression(pattern: #""([a-z0-9.-]+)""#)
            let source = src as NSString
            var names = Set<String>()
            for match in arguments.matches(in: src, range: NSRange(location: 0, length: source.length)) {
                let argument = source.substring(with: match.range(at: 1))
                let nsArgument = argument as NSString
                for literal in literals.matches(in: argument, range: NSRange(location: 0, length: nsArgument.length)) {
                    names.insert(nsArgument.substring(with: literal.range(at: 1)))
                }
            }
            let bad = names.sorted().compactMap { name -> String? in
                guard let year = symbols[name], let version = releases[year]?["macOS"] else { return "\(name)(missing)" }
                return version.compare("11.0", options: .numeric) == .orderedDescending ? "\(name)(macOS \(version))" : nil
            }
            sCheck("SF Symbols satisfy macOS 11.0 (\(names.count) checked, \(bad.isEmpty ? "ok" : bad.joined(separator: ", ")))",
                   !names.isEmpty && bad.isEmpty)
        } else {
            sCheck("SF Symbols source and CoreGlyphs release catalog are readable", false)
        }

        // 6. Read-only IOKit vs pmset -g micro-benchmark + vnode-cached sudoers check micro-benchmark
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 { _ = Power.lidClosed }
        let ioPerCallMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 200_000_000
        let t1 = DispatchTime.now().uptimeNanoseconds
        var pmsetSucceeded = true
        for _ in 0..<5 {
            let result = run("/usr/bin/pmset", ["-g"])
            pmsetSucceeded = pmsetSucceeded && result.status == 0 && !result.output.isEmpty
        }
        let pmPerCallMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 5_000_000
        sCheck("pmset -g succeeds and the IOKit read is >100x faster",
               pmsetSucceeded && Power.rootDomain != 0 && pmPerCallMs / max(0.0001, ioPerCallMs) > 100)

        // 7. Vnode-cached Privileged.anyRuleAvailable vs uncached disk reads (demonstrates >100x speedup on sync hot path)
        _ = Privileged.anyRuleAvailable // warm cache
        let tCache0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<10_000 { _ = Privileged.anyRuleAvailable }
        let cachedNs = Double(DispatchTime.now().uptimeNanoseconds - tCache0) / 10_000.0
        let tDisk0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 { _ = Privileged.readUncached(Privileged.rulePath); _ = Privileged.readUncached(Privileged.legacyPath) }
        let diskNs = Double(DispatchTime.now().uptimeNanoseconds - tDisk0) / 200.0
        let sudoCacheSpeedup = diskNs / max(1.0, cachedNs)
        sCheck("Vnode-cached Privileged.anyRuleAvailable is >100x faster than uncached disk reads (\(String(format: "%.0fx", sudoCacheSpeedup)))",
               sudoCacheSpeedup > 100)

        // 8. Static cached menu-bar OwlIcon & Power.thermalLevel sanity
        let m1 = OwlIcon.menuBarImage(state: .on, desc: "a")
        let m2 = OwlIcon.menuBarImage(state: .on, desc: "b")
        sCheck("OwlIcon menuBarImage reuses static cached NSImage instance", m1 === m2)
        sCheck("Power.thermalLevel returns valid ThermalLevel", ThermalLevel.allCases.contains(Power.thermalLevel))

        // 9. CrashWatchdog.classify, isPipeFD, production runLoop over real pipes, and WatchdogController clean disarm
        sCheck("CrashWatchdog.classify distinguishes clean disarm, EOF crash recovery, keepWaiting, and error",
               CrashWatchdog.classify(bytesRead: 1, byte: CrashWatchdog.cleanByte) == .disarmed
               && CrashWatchdog.classify(bytesRead: 0, byte: 0) == .recover
               && CrashWatchdog.classify(bytesRead: -1, byte: 0) == .error
               && CrashWatchdog.classify(bytesRead: 1, byte: UInt8(ascii: "X")) == .keepWaiting)
        sCheck("WatchdogController is disabled by default in offline tests", !WatchdogController.enabled)

        // 9a. Production CrashWatchdog.runLoop: keepWaiting + clean 'C' disarm (no recovery)
        do {
            let p = Pipe()
            let isPipe = CrashWatchdog.isPipeFD(p.fileHandleForReading.fileDescriptor)
            let devNull = open("/dev/null", O_RDONLY); let nullIsPipe = devNull >= 0 ? CrashWatchdog.isPipeFD(devNull) : true; if devNull >= 0 { close(devNull) }
            var recovered = false
            var bytes: [UInt8] = [UInt8(ascii: "X"), CrashWatchdog.cleanByte]
            _ = Darwin.write(p.fileHandleForWriting.fileDescriptor, &bytes, bytes.count)
            try? p.fileHandleForWriting.close()
            let outcome = CrashWatchdog.runLoop(readFD: p.fileHandleForReading.fileDescriptor) { recovered = true }
            try? p.fileHandleForReading.close()
            sCheck("CrashWatchdog.runLoop ignores non-'C', exits cleanly on 'C', and rejects /dev/null",
                   isPipe && !nullIsPipe && outcome == .disarmed && !recovered)
        }

        // 9b. Production CrashWatchdog.runLoop: abrupt pipe EOF triggers recovery callback
        do {
            let p = Pipe()
            var recovered = false
            try? p.fileHandleForWriting.close()
            let outcome = CrashWatchdog.runLoop(readFD: p.fileHandleForReading.fileDescriptor) { recovered = true }
            try? p.fileHandleForReading.close()
            sCheck("CrashWatchdog.runLoop invokes recovery callback on abrupt pipe EOF", outcome == .recover && recovered)
        }

        // 9c. WatchdogController clean disarm writes 'C' before closing pipe (bounded wait against /bin/sh stand-in)
        let tmpDir = NSTemporaryDirectory() + "staylid-wd-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }
        let probeScript = #"b=$(dd bs=1 count=1 2>/dev/null); if [ "$b" = "C" ]; then r=clean; else r=recover; fi; printf %s "$r" > "$1.tmp" && mv -f "$1.tmp" "$1""#
        let cleanMarker = tmpDir + "/clean.txt"
        let wc = WatchdogController()
        wc.arm(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", probeScript, "wd", cleanMarker])
        let wasArmed = wc.isArmed
        wc.disarm()
        let deadline1 = Date().addingTimeInterval(2.0)
        while !FileManager.default.fileExists(atPath: cleanMarker) && Date() < deadline1 { Thread.sleep(forTimeInterval: 0.01) }
        let cleanResult = (try? String(contentsOfFile: cleanMarker, encoding: .utf8)) ?? ""
        sCheck("WatchdogController clean disarm writes 'C' and exits without recovery", wasArmed && !wc.isArmed && cleanResult == "clean")

        // 10. Privileged.waitForSleepDisabled monotonic polling & fail-closed nil behavior (injected clock/reader)
        do {
            var calls = 0, fakeNs: UInt64 = 1_000_000_000
            let okImmediate = Privileged.waitForSleepDisabled(true, timeout: 1.0, reader: { calls += 1; return calls >= 3 ? true : false },
                                                              nowNs: { fakeNs }, sleepFn: { fakeNs &+= UInt64($0 * 1_000_000_000) })
            var nilCalls = 0; fakeNs = 1_000_000_000
            let failOnNilOn = Privileged.waitForSleepDisabled(true, timeout: 0.1, reader: { nilCalls += 1; return nil },
                                                              nowNs: { fakeNs }, sleepFn: { fakeNs &+= UInt64($0 * 1_000_000_000) })
            fakeNs = 1_000_000_000
            let failOnNilOff = Privileged.waitForSleepDisabled(false, timeout: 0.1, reader: { nil },
                                                               nowNs: { fakeNs }, sleepFn: { fakeNs &+= UInt64($0 * 1_000_000_000) })
            sCheck("Privileged.waitForSleepDisabled returns on first matching read and fails closed on nil",
                   okImmediate && calls == 3 && !failOnNilOn && !failOnNilOff && nilCalls > 1)
        }

        // 11. CLI dispatch rules & offline server guard
        sCheck("CLIProtocol.shouldRunAsCLI distinguishes GUI launch, watchdog, and CLI subcommands",
               !CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid"])
               && !CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "-psn_0_12345"])
               && !CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "--watchdog"])
               && CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "--lease-parent", "123", "make"])
               && CLIProtocol.shouldRunAsCLI(arguments: ["/usr/local/bin/staylid"])
               && CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "status"])
               && CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "run", "--", "echo", "hi"]))
        sCheck("AppStore.cliServerEnabled is disabled by default in offline tests", !AppStore.cliServerEnabled)

        // 12. Real CLIServer + CLIClient Unix socket test: permissions, peer UID, command round-trip, deferred lease ack, EOF release & dropAllLeases
        do {
            let cliDir = NSTemporaryDirectory() + "slcli-\(getpid())"
            let sockPath = cliDir + "/cli.sock"
            try? FileManager.default.removeItem(atPath: cliDir)
            defer { try? FileManager.default.removeItem(atPath: cliDir) }

            let srv = CLIServer(socketPath: sockPath)
            var latestLabels: [String] = []
            var latestGen: UInt64 = 0
            let leaseLock = NSLock()
            srv.onLeasesChanged = { labels, gen, _, _, _ in
                leaseLock.lock(); latestLabels = labels; latestGen = gen; leaseLock.unlock()
            }
            srv.onCommand = { line, reply in reply(line == "STATUS" ? "OK status=off" : "ERR unknown") }
            let started = srv.start()
            var stSock = stat(), stDir = stat()
            let permsOK = lstat(sockPath, &stSock) == 0 && (stSock.st_mode & 0o777) == 0o600
                && lstat(cliDir, &stDir) == 0 && (stDir.st_mode & 0o777) == 0o700
            var statusReply: String? = nil, statusDone = false
            DispatchQueue.global().async {
                let r = CLIClient.sendOneShot("STATUS", socketPath: sockPath, launchIfNeeded: false)
                DispatchQueue.main.async { statusReply = r; statusDone = true }
            }
            let dl0 = Date().addingTimeInterval(2.0)
            while !statusDone && Date() < dl0 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

            // Hold lease: verify client receives NO reply before matching generation resolves, then receives OK LEASE
            var leaseAcquired = false, leaseReleased = false, cancelReceived = false
            if let fd = CLIClient.connect(socketPath: sockPath) {
                let wrote = CLIProtocol.writeLine(fd: fd, "HOLD xcodebuild")
                var deliveredGen: UInt64 = 0, gotLabels = false
                let dl1 = Date().addingTimeInterval(2.0)
                while Date() < dl1 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    leaseLock.lock(); let cur = latestLabels; let g = latestGen; leaseLock.unlock()
                    if cur == ["xcodebuild"] { gotLabels = true; deliveredGen = g; break }
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let silentBeforeResolve = Darwin.poll(&pfd, 1, 0) == 0
                srv.resolvePendingLeases(awake: true, generation: deliveredGen &- 1)
                let silentOnStaleGen = Darwin.poll(&pfd, 1, 0) == 0
                srv.resolvePendingLeases(awake: true, generation: deliveredGen)
                let rep = CLIProtocol.readLine(fd: fd, timeoutMs: 2000)
                leaseAcquired = wrote && gotLabels && silentBeforeResolve && silentOnStaleGen && rep == "OK LEASE xcodebuild"
                close(fd)
                let dl2 = Date().addingTimeInterval(1.5)
                while Date() < dl2 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    leaseLock.lock(); let cur = latestLabels; leaseLock.unlock()
                    if cur.isEmpty { leaseReleased = true; break }
                }
            }
            if let fd2 = CLIClient.connect(socketPath: sockPath) {
                _ = CLIProtocol.writeLine(fd: fd2, "HOLD build2")
                var gen2: UInt64 = 0, got2 = false
                let dl3 = Date().addingTimeInterval(2.0)
                while Date() < dl3 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    leaseLock.lock(); let cur = latestLabels; let g = latestGen; leaseLock.unlock()
                    if cur == ["build2"] { got2 = true; gen2 = g; break }
                }
                if got2 {
                    srv.resolvePendingLeases(awake: true, generation: gen2)
                    if CLIProtocol.readLine(fd: fd2, timeoutMs: 2000) == "OK LEASE build2" {
                        srv.dropAllLeases()
                        cancelReceived = CLIProtocol.readLine(fd: fd2, timeoutMs: 2000) == "CANCELLED"
                    }
                }
                close(fd2)
            }
            srv.stop()
            let cleanedUp = !FileManager.default.fileExists(atPath: sockPath)
            sCheck("CLIServer Unix socket enforces 0700/0600, handles commands, defers lease ack, tracks EOF, and cancels cleanly",
                   started && permsOK && statusReply == "OK status=off" && leaseAcquired && leaseReleased && cancelReceived && cleanedUp)
        }

        // 13. CLIClient.PIDWatcher (kqueue EVFILT_PROC/NOTE_EXIT + proc_bsdinfo identity) detects pipe-gated child exit
        do {
            let gate = Pipe()
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", "cat >/dev/null"]
            child.standardInput = gate
            do {
                try child.run()
                try gate.fileHandleForReading.close()
                let watcher = CLIClient.PIDWatcher(child.processIdentifier)
                let waitedWhileAlive = watcher?.wait(timeoutSeconds: 0) == false
                try gate.fileHandleForWriting.close()
                let sawExit = watcher?.wait(timeoutSeconds: 3) == true
                if child.isRunning { child.terminate() }
                child.waitUntilExit()
                sCheck("PIDWatcher waits for the registered process to exit", waitedWhileAlive && sawExit)
            } catch {
                try? gate.fileHandleForWriting.close()
                if child.isRunning { child.terminate(); child.waitUntilExit() }
                sCheck("PIDWatcher waits for the registered process to exit", false)
            }
        }

        // 14. Homebrew Cask template fails closed (placeholders, no :no_check) and links staylid binary
        if let srcPath = ProcessInfo.processInfo.environment["STAYLID_SRC"] {
            let repoRoot = ((srcPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let caskPath = repoRoot + "/packaging/homebrew/staylid.rb.in"
            let cask = (try? String(contentsOfFile: caskPath, encoding: .utf8)) ?? ""
            sCheck("Homebrew Cask template fails closed with placeholders and links staylid binary",
                   cask.contains("version \"@VERSION@\"") && cask.contains("sha256 \"@SHA256@\"")
                   && !cask.contains(":no_check") && cask.contains("StayLid_v#{version}.dmg")
                   && cask.contains("target: \"staylid\""))
        } else {
            sCheck("Homebrew Cask template fails closed with placeholders and links staylid binary", false)
        }

        // 15. CLIInstaller detects managed, external symlink, and external wrapper script without false positives
        do {
            let fm = FileManager.default
            let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("staylid-cli-detect-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmpRoot) }
            var setupOK = true
            let fakeApp = tmpRoot.appendingPathComponent("StayLid.app")
            let fakeContents = fakeApp.appendingPathComponent("Contents")
            let fakeAppBin = fakeContents.appendingPathComponent("MacOS")
            let fakeBinDir = tmpRoot.appendingPathComponent("bin")
            let fakeDirNamedStayLid = fakeBinDir.appendingPathComponent("staylid-dir")
            let fakeExe = fakeAppBin.appendingPathComponent("StayLid").path
            let fakePlist = fakeContents.appendingPathComponent("Info.plist").path
            let unrelated = fakeBinDir.appendingPathComponent("unrelated-staylid").path
            let brokenLink = fakeBinDir.appendingPathComponent("broken-staylid").path
            let loopA = fakeBinDir.appendingPathComponent("loop-a").path
            let loopB = fakeBinDir.appendingPathComponent("loop-b").path
            let commentWrapper = fakeBinDir.appendingPathComponent("comment-wrapper").path
            let badShebangWrapper = fakeBinDir.appendingPathComponent("bad-shebang-wrapper").path
            let extLink = fakeBinDir.appendingPathComponent("ext-link").path
            let wrapper = fakeBinDir.appendingPathComponent("ext-wrapper").path
            let occupiedFile = fakeBinDir.appendingPathComponent("occupied-staylid").path
            let installTarget = fakeBinDir.appendingPathComponent("managed-install").path
            let fallbackTarget = tmpRoot.appendingPathComponent("fallback/staylid").path
            do {
                try fm.createDirectory(at: fakeAppBin, withIntermediateDirectories: true)
                try fm.createDirectory(at: fakeDirNamedStayLid, withIntermediateDirectories: true)
                let plistXML = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict>
                    <key>CFBundleIdentifier</key><string>io.github.h4ha.staylid</string>
                    <key>CFBundleExecutable</key><string>StayLid</string>
                </dict></plist>
                """
                try plistXML.write(toFile: fakePlist, atomically: true, encoding: .utf8)
                try "#!/bin/sh\nexit 0\n".write(toFile: fakeExe, atomically: true, encoding: .utf8)
                guard chmod(fakeExe, 0o755) == 0 else { throw NSError(domain: "chmod", code: 1) }

                try "#!/bin/sh\necho other\n".write(toFile: unrelated, atomically: true, encoding: .utf8)
                guard chmod(unrelated, 0o755) == 0 else { throw NSError(domain: "chmod", code: 2) }

                try fm.createSymbolicLink(atPath: brokenLink, withDestinationPath: tmpRoot.appendingPathComponent("missing/StayLid.app/Contents/MacOS/StayLid").path)
                try fm.createSymbolicLink(atPath: loopA, withDestinationPath: loopB)
                try fm.createSymbolicLink(atPath: loopB, withDestinationPath: loopA)

                try "#!/bin/sh\n# StayLid.app/Contents/MacOS/StayLid\necho not-staylid\n".write(toFile: commentWrapper, atomically: true, encoding: .utf8)
                guard chmod(commentWrapper, 0o755) == 0 else { throw NSError(domain: "chmod", code: 3) }

                try "#!/usr/bin/true\nexec \"\(fakeExe)\" \"$@\"\n".write(toFile: badShebangWrapper, atomically: true, encoding: .utf8)
                guard chmod(badShebangWrapper, 0o755) == 0 else { throw NSError(domain: "chmod", code: 6) }

                try fm.createSymbolicLink(atPath: extLink, withDestinationPath: fakeExe)

                try "#!/bin/sh\nexec \"\(fakeExe)\" \"$@\"\n".write(toFile: wrapper, atomically: true, encoding: .utf8)
                guard chmod(wrapper, 0o755) == 0 else { throw NSError(domain: "chmod", code: 4) }

                try "#!/bin/sh\necho keep-me\n".write(toFile: occupiedFile, atomically: true, encoding: .utf8)
                guard chmod(occupiedFile, 0o755) == 0 else { throw NSError(domain: "chmod", code: 5) }
            } catch {
                setupOK = false
            }

            let emptyDefaults = _MemDefaults(suiteName: nil)!
            let sReject = CLIInstaller.detectState(
                defaults: emptyDefaults,
                managedCandidates: [installTarget],
                searchPaths: [unrelated, fakeDirNamedStayLid.path, brokenLink, loopA, commentWrapper, badShebangWrapper],
                currentExecutable: fakeExe
            )
            let legacyDefaults = _MemDefaults(suiteName: nil)!
            legacyDefaults.set(extLink, forKey: "cliManagedPath")
            legacyDefaults.set(fakeExe, forKey: "cliManagedDestination")
            let sLegacy = CLIInstaller.detectState(defaults: legacyDefaults, managedCandidates: [extLink], searchPaths: [extLink], currentExecutable: fakeExe)
            sCheck("CLIInstaller rejects directories, loops, dangling links, comment-only wrappers & unverified legacy records",
                   setupOK && sReject == .notInstalled && sLegacy == .external(path: extLink))

            let sExtLink = CLIInstaller.detectState(defaults: emptyDefaults, managedCandidates: [installTarget], searchPaths: [unrelated, extLink], currentExecutable: nil)
            let sExtWrapper = CLIInstaller.detectState(defaults: emptyDefaults, managedCandidates: [installTarget], searchPaths: [unrelated, wrapper], currentExecutable: nil)
            sCheck("CLIInstaller detects verified external StayLid bundle symlinks and exec wrappers as .external",
                   setupOK && sExtLink == .external(path: extLink) && sExtWrapper == .external(path: wrapper))

            // Production install & uninstall lifecycle + protection of external symlink and occupied file
            let prodDefaults = _MemDefaults(suiteName: nil)!
            let resInstall = CLIInstaller.install(defaults: prodDefaults, preferredPath: installTarget, fallbackPath: fallbackTarget, searchPaths: [installTarget], currentExecutable: fakeExe)
            let sAfterInstall = CLIInstaller.detectState(defaults: prodDefaults, managedCandidates: [installTarget, fallbackTarget], searchPaths: [installTarget], currentExecutable: fakeExe)
            CLIInstaller.uninstall(defaults: prodDefaults, managedCandidates: [installTarget, fallbackTarget])
            let sAfterUninstall = CLIInstaller.detectState(defaults: prodDefaults, managedCandidates: [installTarget, fallbackTarget], searchPaths: [installTarget], currentExecutable: fakeExe)

            // External symlink survives both install() and uninstall()
            let extDefaults = _MemDefaults(suiteName: nil)!
            let resExtInstall = CLIInstaller.install(defaults: extDefaults, preferredPath: installTarget, fallbackPath: fallbackTarget, searchPaths: [extLink], currentExecutable: fakeExe)
            CLIInstaller.uninstall(defaults: extDefaults, managedCandidates: [extLink, installTarget])
            let extSurvived = fm.fileExists(atPath: extLink) && !fm.fileExists(atPath: installTarget)

            // Occupied regular file causes install() to fail closed and survives both install() and uninstall()
            let occDefaults = _MemDefaults(suiteName: nil)!
            let resOccInstall = CLIInstaller.install(defaults: occDefaults, preferredPath: occupiedFile, fallbackPath: fallbackTarget, searchPaths: [occupiedFile], currentExecutable: fakeExe)
            CLIInstaller.uninstall(defaults: occDefaults, managedCandidates: [occupiedFile, fallbackTarget])
            let occSurvived = fm.fileExists(atPath: occupiedFile) && resOccInstall.error != nil

            AppLanguage.current = .en
            let enPrompt = CLIInstaller.agentPrompt
            AppLanguage.current = .zh
            let zhPrompt = CLIInstaller.agentPrompt
            AppLanguage.current = .system
            sCheck("CLIInstaller production install/uninstall protects external/occupied entries and exposes EN/ZH AI Agent prompts",
                   setupOK
                   && resInstall.path == installTarget && resInstall.error == nil
                   && sAfterInstall == .managed(path: installTarget)
                   && sAfterUninstall == .notInstalled
                   && resExtInstall.path == extLink && resExtInstall.error == nil && extSurvived
                   && occSurvived
                   && enPrompt.hasPrefix("Before running long builds") && enPrompt.contains("docs/AGENTS.md") && enPrompt.contains("staylid run")
                   && zhPrompt.hasPrefix("在这台 Mac 上") && zhPrompt.contains("docs/AGENTS.md") && zhPrompt.contains("staylid run"))
        }

        // 16. Notification sound policy & lock-screen preview category configuration
        do {
            let urgentOK = Notifications.shouldPlaySound(.unplugReminder(percent: 50))
                && Notifications.shouldPlaySound(.lowBatteryPaused(percent: 20, acOnly: false))
                && Notifications.shouldPlaySound(.lowBatteryOff)
                && Notifications.shouldPlaySound(.thermalPaused)
                && Notifications.shouldPlaySound(.thermalOff)
            let quietOK = !Notifications.shouldPlaySound(.timerEnded)
                && !Notifications.shouldPlaySound(.timerOffFailed)
                && !Notifications.shouldPlaySound(.missingRule)
                && !Notifications.shouldPlaySound(.autoResumed(fromPause: .battery, acOnly: false))
                && !Notifications.shouldPlaySound(.autoResumeFailed(fromPause: .thermal))
                && !Notifications.shouldPlaySound(.externallyDisabled)
            sCheck("Notifications plays sound only for urgent safety alerts (unplug/battery/thermal)", urgentOK && quietOK)

            AppLanguage.current = .en
            let enCat = Notifications.makeUnplugCategory()
            AppLanguage.current = .zh
            let zhCat = Notifications.makeUnplugCategory()
            AppLanguage.current = .system
            let catOK = enCat.identifier == CLIProtocol.unplugCategoryID
                && enCat.actions.map(\.identifier) == [CLIProtocol.actionTurnOffID, CLIProtocol.actionKeepAwakeID]
                && enCat.options.contains(.hiddenPreviewsShowTitle)
                && enCat.hiddenPreviewsBodyPlaceholder.contains("Power disconnected")
                && zhCat.hiddenPreviewsBodyPlaceholder.contains("已拔掉电源")
                && Notifications.mapStatus(.authorized) == .authorized
                && Notifications.mapStatus(.denied) == .denied
                && Notifications.mapStatus(.notDetermined) == .notDetermined
            sCheck("Notifications configures bilingual unplug category with lock-screen preview placeholder", catOK)
        }

        // 17. Property tests for v1.2.1 / v1.2.2 shell bugs (shebang/wrapper parser, symlink inode identity, PanelUI/Notifications invariants)
        do {
            // 33: CLIInstaller shebang & wrapper parser property fuzz (POSIX shells, Unicode whitespace, CRLF, quoting)
            let validShebangs = [
                "#!/bin/sh", "#!/bin/bash", "#!/bin/zsh",
                "#! /bin/sh ", "#!\t/usr/bin/env\tsh", "#!/usr/bin/env bash", "#!/usr/bin/env   zsh"
            ]
            let invalidShebangs = [
                "", "/bin/sh", "#!", "#!/bin/sh -e", "#!/usr/bin/python3", "#!/usr/bin/env python3",
                "#!/usr/bin/env -S sh", "#!/usr/bin/env sh -x", "#!/bin/sh\u{00A0}", "#!\u{00A0}/bin/sh",
                "#!/usr/bin/env\u{00A0}sh", "#!/usr/bin/env\u{2000}bash"
            ]
            var parseOK = validShebangs.allSatisfy { CLIInstaller.isValidShellShebang($0) }
                && invalidShebangs.allSatisfy { !CLIInstaller.isValidShellShebang($0) }
            for sh in validShebangs {
                let targetQuoted = "/Applications/My StayLid.app/Contents/MacOS/StayLid"
                let targetPlain = "/Applications/StayLid.app/Contents/MacOS/StayLid"
                for eol in ["\n", "\r\n"] {
                    for args in ["\"$@\"", "'$@'", "$@"] {
                        let s1 = "\(sh)\(eol)# comment\(eol)\(eol)exec \"\(targetQuoted)\" \(args)\(eol)"
                        let s2 = "\(sh)\(eol)exec '\(targetQuoted)' \(args)\(eol)"
                        let s3 = "\(sh)\(eol)exec \(targetPlain) \(args)\(eol)"
                        if CLIInstaller.parseWrapperTarget(s1) != targetQuoted { parseOK = false }
                        if CLIInstaller.parseWrapperTarget(s2) != targetQuoted { parseOK = false }
                        if CLIInstaller.parseWrapperTarget(s3) != targetPlain { parseOK = false }
                    }
                }
            }
            let badWrappers = [
                "#!/bin/sh\n# comment only\n",
                "#!/bin/sh\nexec relative/StayLid \"$@\"\n",
                "#!/bin/sh\nexec /Applications/My StayLid.app/Contents/MacOS/StayLid \"$@\"\n",
                "#!/bin/sh\necho hi\nexec /Applications/StayLid.app/Contents/MacOS/StayLid \"$@\"\n",
                "#!/bin/sh\nexec /Applications/StayLid.app/Contents/MacOS/StayLid\n",
                "#!/usr/bin/env\u{00A0}sh\nexec /Applications/StayLid.app/Contents/MacOS/StayLid \"$@\"\n",
                "#!/bin/sh\n\u{00A0}exec /Applications/StayLid.app/Contents/MacOS/StayLid \"$@\"\n",
                "#!/bin/sh\nexec \"\" \"$@\"\n"
            ]
            if badWrappers.contains(where: { CLIInstaller.parseWrapperTarget($0) != nil }) { parseOK = false }
            // Executable detector must reject CRLF wrappers on disk (since /bin/sh forwards trailing CR)
            let fmWrap = FileManager.default
            let tmpWrap = fmWrap.temporaryDirectory.appendingPathComponent("staylid-crlf-\(UUID().uuidString)", isDirectory: true)
            defer { try? fmWrap.removeItem(at: tmpWrap) }
            do {
                let appDirW = tmpWrap.appendingPathComponent("StayLid.app/Contents/MacOS", isDirectory: true)
                let binDirW = tmpWrap.appendingPathComponent("bin", isDirectory: true)
                let exeW = appDirW.appendingPathComponent("StayLid").path
                let crlfWrap = binDirW.appendingPathComponent("staylid").path
                try fmWrap.createDirectory(at: appDirW, withIntermediateDirectories: true)
                try fmWrap.createDirectory(at: binDirW, withIntermediateDirectories: true)
                try "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.staylid.app</string><key>CFBundleExecutable</key><string>StayLid</string></dict></plist>"
                    .write(to: tmpWrap.appendingPathComponent("StayLid.app/Contents/Info.plist"), atomically: true, encoding: .utf8)
                try "#!/bin/sh\nexit 0\n".write(toFile: exeW, atomically: true, encoding: .utf8)
                try "#!/bin/sh\r\nexec \"\(exeW)\" \"$@\"\r\n".write(toFile: crlfWrap, atomically: true, encoding: .utf8)
                guard chmod(exeW, 0o755) == 0, chmod(crlfWrap, 0o755) == 0 else { throw NSError(domain: "chmod", code: 1) }
                let det = CLIInstaller.detectState(defaults: _MemDefaults(suiteName: nil)!, managedCandidates: [], searchPaths: [crlfWrap], currentExecutable: exeW)
                if det != .notInstalled { parseOK = false }
            } catch { parseOK = false }
            sCheck("CLIInstaller shebang & wrapper parser fuzz enforces POSIX shells, ASCII blanks & rejects CRLF wrappers on disk", parseOK)

            // 34: Recreated symlink at identical path + destination (new inode/birthtime) is NEVER treated as .managed or unlinked
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("staylid-cli-inode-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tmp) }
            let appDir = tmp.appendingPathComponent("StayLid.app/Contents/MacOS", isDirectory: true)
            let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
            let fakeExe = appDir.appendingPathComponent("StayLid").path
            let linkPath = binDir.appendingPathComponent("staylid").path
            let fallbackPath = binDir.appendingPathComponent("staylid-fb").path
            var inodeOK = true
            do {
                try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
                try "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.staylid.app</string><key>CFBundleExecutable</key><string>StayLid</string></dict></plist>"
                    .write(to: tmp.appendingPathComponent("StayLid.app/Contents/Info.plist"), atomically: true, encoding: .utf8)
                try "#!/bin/sh\nexit 0\n".write(toFile: fakeExe, atomically: true, encoding: .utf8)
                guard chmod(fakeExe, 0o755) == 0 else { throw NSError(domain: "chmod", code: 1) }
                let defs = _MemDefaults(suiteName: nil)!
                let ins = CLIInstaller.install(defaults: defs, preferredPath: linkPath, fallbackPath: fallbackPath, searchPaths: [linkPath], currentExecutable: fakeExe)
                let installedManaged = CLIInstaller.detectState(defaults: defs, managedCandidates: [linkPath, fallbackPath], searchPaths: [linkPath], currentExecutable: fakeExe)
                guard ins.path == linkPath && ins.error == nil && installedManaged == .managed(path: linkPath) else { throw NSError(domain: "install", code: 1) }
                // Move original symlink aside (guaranteeing a strictly distinct inode) and create a fresh symlink at the exact same path & destination
                try fm.moveItem(atPath: linkPath, toPath: linkPath + ".original")
                try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: fakeExe)
                let detected = CLIInstaller.detectState(defaults: defs, managedCandidates: [linkPath, fallbackPath], searchPaths: [linkPath], currentExecutable: fakeExe)
                CLIInstaller.uninstall(defaults: defs, managedCandidates: [linkPath, fallbackPath])
                let survived = (try? fm.destinationOfSymbolicLink(atPath: linkPath)) == fakeExe
                inodeOK = (detected == .external(path: linkPath)) && survived
            } catch {
                inodeOK = false
            }
            sCheck("CLIInstaller refuses to classify or unlink a recreated symlink with same path/target but new inode", inodeOK)

            // 35: PanelUI navigation/tab/reopen state invariants & exhaustive Notifications.mapStatus mapping
            let ui = PanelUI()
            ui.drawerOpen = true; ui.showKeyHints = true; ui.recorderArmed = true
            ui.nav(.settings, forward: false)
            let navOK = ui.page == .settings && ui.settingsTab == .power && !ui.navForward && !ui.drawerOpen && !ui.showKeyHints && !ui.recorderArmed
            ui.selectSettingsTab(.general)
            let generalTabOK = ui.settingsTab == .general
            ui.recorderArmed = true
            ui.selectSettingsTab(.automation)
            let disarmOnTabSwitchOK = ui.settingsTab == .automation && !ui.recorderArmed
            ui.selectSettingsTab(.general)
            ui.nav(.about, forward: true)
            ui.nav(.settings, forward: false)
            let keepTabFromAboutOK = ui.page == .settings && ui.settingsTab == .general
            ui.nav(.home, forward: false)
            let resetTabOnHomeOK = ui.page == .home && ui.settingsTab == .power
            ui.nav(.settings, forward: true)
            ui.selectSettingsTab(.automation)
            let reenterAutoOK = ui.page == .settings && ui.settingsTab == .automation
            ui.drawerOpen = true; ui.showKeyHints = true; ui.recorderArmed = true
            ui.resetForNextOpen()
            let resetOK = ui.page == .home && ui.settingsTab == .power && ui.navForward && !ui.drawerOpen && !ui.showKeyHints && !ui.recorderArmed
            let mapOK = Notifications.mapStatus(.authorized) == .authorized
                && Notifications.mapStatus(.provisional) == .authorized
                && Notifications.mapStatus(.denied) == .denied
                && Notifications.mapStatus(.notDetermined) == .notDetermined
            sCheck("PanelUI nav/tab/reset clears transient overlays and Notifications.mapStatus maps all statuses cleanly", navOK && generalTabOK && disarmOnTabSwitchOK && keepTabFromAboutOK && resetTabOnHomeOK && reenterAutoOK && resetOK && mapOK)
        }

        // 18. Property tests for v1.2.3 (CLIProtocol.readLine MSG_PEEK/Pipe fuzz & HeroModel truthfulness)
        do {
            // 36: CLIProtocol.readLine MSG_PEEK socket streaming/pipelining/boundary/UTF-8 & Pipe ENOTSOCK fallback
            func writeAll(_ fd: Int32, _ data: [UInt8]) -> Bool {
                var off = 0
                while off < data.count {
                    let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: off), data.count - off) }
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { return false }
                    off += n
                }
                return true
            }
            var rlOK = true
            var sv: [Int32] = [-1, -1]
            if socketpair(AF_UNIX, SOCK_STREAM, 0, &sv) == 0 {
                defer { close(sv[0]); close(sv[1]) }
                _ = CLIProtocol.configureSocket(sv[0]); _ = CLIProtocol.configureSocket(sv[1])
                // Pipelined multi-line burst in a single write (verifies zero over-read past '\n' and CRLF stripping)
                let burst = Array("LINE1\nLINE2\r\nOK status=active battery=100%\n".utf8)
                if !writeAll(sv[0], burst) { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != "LINE1" { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != "LINE2" { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != "OK status=active battery=100%" { rlOK = false }
                // Exact maxBytes boundaries: 512+LF passes, 511+CRLF passes, CR/LF split across 256-byte chunk boundary passes
                let exact512 = String(repeating: "a", count: 512)
                if !writeAll(sv[0], Array((exact512 + "\n").utf8)) { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != exact512 { rlOK = false }
                let exact511 = String(repeating: "c", count: 511)
                if !writeAll(sv[0], Array((exact511 + "\r\n").utf8)) { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != exact511 { rlOK = false }
                let split255 = String(repeating: "b", count: 255)
                if !writeAll(sv[0], Array((split255 + "\r\n").utf8)) { rlOK = false }
                if CLIProtocol.readLine(fd: sv[1], maxBytes: 512, timeoutMs: 500) != split255 { rlOK = false }
                // Invalid UTF-8, embedded CR, empty line, 64+CRLF (>64), >64, and 512+CRLF (>512, spanning two 256-byte chunks) must all return nil
                let badLines: [[UInt8]] = [
                    [10], [13, 10], Array("a\rb\n".utf8), [0xFF, 0xFE, 10],
                    Array((String(repeating: "x", count: 65) + "\n").utf8),
                    Array((String(repeating: "y", count: 64) + "\r\n").utf8)
                ]
                let badCases = badLines.map { (bytes: $0, limit: 64) } + [
                    (bytes: Array((exact512 + "\r\n").utf8), limit: 512)
                ]
                for (bad, limit) in badCases {
                    var bsv: [Int32] = [-1, -1]
                    if socketpair(AF_UNIX, SOCK_STREAM, 0, &bsv) == 0 {
                        _ = CLIProtocol.configureSocket(bsv[1])
                        if !writeAll(bsv[0], bad) { rlOK = false }
                        if CLIProtocol.readLine(fd: bsv[1], maxBytes: limit, timeoutMs: 200) != nil { rlOK = false }
                        close(bsv[0]); close(bsv[1])
                    } else { rlOK = false }
                }
            } else { rlOK = false }
            // Pipe fallback (ENOTSOCK on recv MSG_PEEK falls back cleanly to 1-byte read)
            let p = Pipe()
            let pipeMsg = Array("OK\nSECOND\r\n".utf8)
            if !writeAll(p.fileHandleForWriting.fileDescriptor, pipeMsg) { rlOK = false }
            if CLIProtocol.readLine(fd: p.fileHandleForReading.fileDescriptor, maxBytes: 64, timeoutMs: 500) != "OK" { rlOK = false }
            if CLIProtocol.readLine(fd: p.fileHandleForReading.fileDescriptor, maxBytes: 64, timeoutMs: 500) != "SECOND" { rlOK = false }
            try? p.fileHandleForWriting.close(); try? p.fileHandleForReading.close()
            sCheck("CLIProtocol.readLine MSG_PEEK & Pipe fallback handle pipelining, exact maxBytes, CRLF, and reject bad UTF-8/CR", rlOK)

            // 37: HeroModel truthfulness — never reports display idle sleep prevented unless displayAssertionHeld is true
            var heroOK = true
            AppLanguage.current = .en
            for keepOpt in [false, true] {
                for held in [false, true] {
                    for lid: Bool? in [nil, false, true] {
                        for bw in [false, true] {
                            var s = StayLidState()
                            s.isOn = true; s.userHeld = true; s.lidClosed = lid
                            s.keepDisplayAwakeWhileOpen = keepOpt; s.displayAssertionHeld = held
                            let m = HeroModel(state: s, visual: .on, backlightWarning: bw)
                            let saysPrevented = m.subtitle == "Display idle sleep prevented"
                            let expectedPrevented = !bw && lid == false && held
                            if saysPrevented != expectedPrevented { heroOK = false }
                        }
                    }
                }
            }
            AppLanguage.current = .zh
            var sZh = StayLidState()
            sZh.isOn = true; sZh.userHeld = true; sZh.lidClosed = false; sZh.keepDisplayAwakeWhileOpen = true; sZh.displayAssertionHeld = true
            if HeroModel(state: sZh, visual: .on, backlightWarning: false).subtitle != "已阻止屏幕闲置息屏" { heroOK = false }
            sZh.displayAssertionHeld = false
            if HeroModel(state: sZh, visual: .on, backlightWarning: false).subtitle != "合盖后自动熄屏" { heroOK = false }
            AppLanguage.current = .system
            sCheck("HeroModel reports display idle sleep prevention iff displayAssertionHeld is actually held (EN & ZH)", heroOK)
        }

        // 19. Serialized sleep commitment, pre-disable/in-flight/pre-sleep admission races, timer expiry gate, idle-off reservation & safety-pause sleep
        do {
            let dir = NSTemporaryDirectory() + "sl19-\(getpid())-\(UUID().uuidString.prefix(6))"
            let sock = dir + "/cli.sock"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let srv = CLIServer(socketPath: sock)
            let lock = NSLock()
            var labels: [String] = [], gen: UInt64 = 0, lastDisp: CLIServer.LeaseReleaseDisposition = .none, lastLingerDeadline: TimeInterval? = nil
            srv.onLeasesChanged = { l, g, _, d, dl in
                lock.lock(); labels = l; gen = g; lastDisp = d; lastLingerDeadline = dl; lock.unlock()
            }

            // Production idle-Off & automatic-disable harness backed by StayLidCore + injected effect executor
            let harnessWorkQueue = DispatchQueue(label: "staylid.test19.work")
            var harnessState = StayLidState()
            var harnessAppliedGen: UInt64 = 0
            var harnessBeforeOffIfIdle: (() -> Void)? = nil
            var harnessHoldBeforeCommit: DispatchSemaphore? = nil
            var harnessInFlightEntered: DispatchSemaphore? = nil
            var harnessHoldDisableInFlight: DispatchSemaphore? = nil

            func syncHarnessOwnership() {
                let isExpiringUserTimerOnly: Bool = {
                    if case .disabling(.timer, _)? = harnessState.op {
                        return harnessState.userHeld && harnessState.scheduleHeldWindowID == nil
                    }
                    return false
                }()
                srv.syncAppOwnership(
                    isAwake: harnessState.isOn && !harnessState.isBusy,
                    hasNonCLIOwner: harnessState.userHeld || harnessState.scheduleHeldWindowID != nil,
                    isLingering: harnessState.isCliLingering,
                    isPaused: harnessState.isPaused,
                    isBusy: harnessState.isBusy,
                    isExpiringUserTimerOnly: isExpiringUserTimerOnly
                )
            }

            func harnessDispatch(_ event: StayLidEvent) {
                let now = MonotonicClock.continuousNowSeconds()
                let fx = StayLidCore.reduce(&harnessState, event: event, now: now, lingerNow: now)
                syncHarnessOwnership()
                for effect in fx {
                    if case .setSleepDisabled(let on) = effect {
                        let disableReason: OffReason? = { if case .disabling(let r, _) = harnessState.op { return r }; return nil }()
                        let preCommitSem = !on ? harnessHoldBeforeCommit : nil
                        let inFlightEnterSem = !on ? harnessInFlightEntered : nil
                        let inFlightHoldSem = !on ? harnessHoldDisableInFlight : nil
                        if !on {
                            harnessHoldBeforeCommit = nil
                            harnessInFlightEntered = nil
                            harnessHoldDisableInFlight = nil
                        }
                        if let sem = preCommitSem {
                            harnessWorkQueue.async { _ = sem.wait(timeout: .now() + 5.0) }
                        }
                        AppStore.executeSetSleepDisabledEffect(
                            on: on,
                            disableReason: disableReason,
                            cliServer: srv,
                            workQueue: harnessWorkQueue,
                            acquireEffectOwner: { srv },
                            armWatchdog: { true },
                            performSetSleepDisabled: { flag in
                                if !flag {
                                    inFlightEnterSem?.signal()
                                    if let hold = inFlightHoldSem { _ = hold.wait(timeout: .now() + 5.0) }
                                    return (true, true)
                                }
                                return (true, false)
                            },
                            ruleAvailable: { true },
                            onCommittedAutomaticDisable: { post, ok, confirmed, ruleAvail in
                                if post.activeCount > 0 && post.leaseGeneration > harnessAppliedGen {
                                    harnessAppliedGen = post.leaseGeneration
                                    harnessDispatch(.cliLeaseChanged(count: post.activeCount, ruleAvailable: ruleAvail, cleanFinalRelease: false, lingerSeconds: 0))
                                }
                                harnessDispatch(.disableCompleted(ok: ok, sleepConfirmedEnabled: confirmed))
                            },
                            onSkippedAutomaticDisable: { latest, ruleAvail in
                                harnessAppliedGen = latest.generation
                                harnessDispatch(.disableSkippedDueToAdmission(activeCliLeaseCount: latest.labels.count, ruleAvailable: ruleAvail))
                            },
                            onDirectCompleted: { flag, ok, confirmed in
                                harnessDispatch(flag ? .enableCompleted(ok: ok) : .disableCompleted(ok: ok, sleepConfirmedEnabled: confirmed))
                            }
                        )
                    }
                }
                if !harnessState.isBusy && harnessState.isOn {
                    srv.resolvePendingLeases(awake: true, generation: harnessAppliedGen)
                } else if !harnessState.isBusy && harnessState.isPaused {
                    srv.resolvePendingLeases(awake: false, generation: harnessAppliedGen)
                }
            }

            srv.onCommand = { line, reply in
                let parts = line.split(separator: " ").map(String.init)
                if parts.count >= 2 && parts[0].uppercased() == "OFF" && parts[1].uppercased() == "IF_IDLE" {
                    let hook = harnessBeforeOffIfIdle
                    harnessBeforeOffIfIdle = nil
                    hook?()
                    AppStore.handleOffIfIdleCommand(
                        parts: parts,
                        state: { harnessState },
                        cliServer: srv,
                        dispatchCancelLinger: { harnessDispatch(.cancelCliLinger) },
                        reply: reply
                    )
                } else {
                    reply("ERR unknown")
                }
            }
            let started = srv.start()
            func waitUntil(_ cond: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
                let dl = Date().addingTimeInterval(timeout)
                while Date() < dl {
                    if cond() { return true }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                return cond()
            }

            // 19a. Pre-disable admission (between validation/dispatch and effect start, before AppStore receives async count):
            // tryCommitAutomaticDisable aborts pmset, reducer clears .disabling via disableSkippedDueToAdmission, lease gets OK LEASE!
            var race19aOK = false
            if started, let fd1 = CLIClient.connect(socketPath: sock) {
                _ = CLIProtocol.writeLine(fd: fd1, "HOLD2 0 task1")
                let got1 = waitUntil { lock.lock(); defer { lock.unlock() }; return labels == ["task1"] }
                lock.lock(); let g1 = gen; lock.unlock()
                srv.resolvePendingLeases(awake: true, generation: g1)
                let rep1 = CLIProtocol.readLine(fd: fd1, timeoutMs: 2000)
                _ = CLIProtocol.writeLine(fd: fd1, "RELEASE")
                _ = CLIProtocol.readLine(fd: fd1, timeoutMs: 1000)
                close(fd1)
                let drained1 = waitUntil { lock.lock(); defer { lock.unlock() }; return labels.isEmpty }
                let expectedGen = srv.currentOwnershipGeneration()

                // Reducer enters .disabling(.cli)
                var core = StayLidState(); core.isOn = true; core.lidClosed = true; core.battery = BatteryReading(onBattery: false, percent: 100); core.cliLeaseCount = 1
                _ = StayLidCore.reduce(&core, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 100)
                // Now a new lease arrives in CLIServer BEFORE workQueue commits disable AND BEFORE AppStore drains main queue!
                if let fd2 = CLIClient.connect(socketPath: sock) {
                    _ = CLIProtocol.writeLine(fd: fd2, "HOLD2 0 task2")
                    let serverAdmitted = waitUntil { srv.currentOwnershipGeneration() > expectedGen }
                    let decision = srv.tryCommitAutomaticDisable(expectedGeneration: expectedGen)
                    var skippedOK = false
                    if case .skipDueToAdmission(let cnt, let lbls, let lGen, _, _) = decision {
                        let latest = srv.leaseOwnershipSnapshot()
                        let fxSkip = StayLidCore.reduce(&core, event: .disableSkippedDueToAdmission(activeCliLeaseCount: latest.labels.count, ruleAvailable: true), now: 101)
                        srv.resolvePendingLeases(awake: true, generation: latest.generation)
                        let rep2 = CLIProtocol.readLine(fd: fd2, timeoutMs: 2000)
                        skippedOK = cnt == 1 && lbls == ["task2"] && latest.generation == lGen
                            && core.isOn && !core.isBusy && core.cliLeaseCount == 1
                            && !fxSkip.contains(.sleepNow) && !fxSkip.contains(.setSleepDisabled(false))
                            && srv.currentDisableCommitPhase() == .idle && rep2 == "OK LEASE task2"
                    }
                    _ = CLIProtocol.writeLine(fd: fd2, "RELEASE")
                    _ = CLIProtocol.readLine(fd: fd2, timeoutMs: 1000)
                    close(fd2)
                    _ = waitUntil { lock.lock(); defer { lock.unlock() }; return labels.isEmpty }
                    race19aOK = got1 && rep1 == "OK LEASE task1" && drained1 && serverAdmitted && skippedOK
                }
            }

            // 19b. Admission WHILE OS disable is in flight (disablingInFlight):
            // resolvePendingLeases MUST NOT acknowledge prematurely; completeAutomaticDisable surfaces lease -> re-enable -> OK LEASE!
            var race19bOK = false
            if started {
                let genBefore = srv.currentOwnershipGeneration()
                let commitDec = srv.tryCommitAutomaticDisable(expectedGeneration: genBefore)
                let committed = { if case .commit = commitDec { return true }; return false }()
                if committed, let fd3 = CLIClient.connect(socketPath: sock) {
                    _ = CLIProtocol.writeLine(fd: fd3, "LEASE_ACQUIRE key=turn-race ttl=60 max_ttl=300 linger=0 -- race")
                    let admittedDuringDisable = waitUntil { srv.currentOwnershipGeneration() > genBefore }
                    let gDuring = srv.currentLeaseGeneration()
                    // Attempt resolve while disablingInFlight -> MUST stay silent (no premature OK LEASE!)
                    srv.resolvePendingLeases(awake: true, generation: gDuring)
                    var pfd = pollfd(fd: fd3, events: Int16(POLLIN), revents: 0)
                    let silentWhileDisabling = Darwin.poll(&pfd, 1, 50) == 0
                    // Complete OS disable -> surfaces admitted lease
                    let post = srv.completeAutomaticDisable()
                    var core = StayLidState(); core.isOn = true; core.lidClosed = true; core.battery = BatteryReading(onBattery: false, percent: 100)
                    core.op = .disabling(reason: .cli, thresholdAtStart: 20)
                    _ = StayLidCore.reduce(&core, event: .cliLeaseChanged(count: post.activeCount, ruleAvailable: true), now: 200)
                    let disFx = StayLidCore.reduce(&core, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 201)
                    _ = StayLidCore.reduce(&core, event: .enableCompleted(ok: true), now: 202)
                    srv.resolvePendingLeases(awake: true, generation: post.leaseGeneration)
                    let rep3 = CLIProtocol.readLine(fd: fd3, timeoutMs: 2000) ?? ""
                    close(fd3)
                    race19bOK = admittedDuringDisable && silentWhileDisabling && post.activeCount == 1
                        && !disFx.contains(.sleepNow) && disFx.contains(.setSleepDisabled(true))
                        && core.isOn && rep3.hasPrefix("OK LEASE key=turn-race incarnation=")
                    srv.dropAllLeases()
                    _ = waitUntil { lock.lock(); defer { lock.unlock() }; return labels.isEmpty }
                }
            }

            // 19c. Admission AFTER .sleepNow is queued -> tryCommitAutomaticSleep returns false (suppresses sleepnow)
            var race19cOK = false
            if started {
                let sleepGen = srv.currentOwnershipGeneration()
                if let fd4 = CLIClient.connect(socketPath: sock) {
                    _ = CLIProtocol.writeLine(fd: fd4, "HOLD2 0 pre-sleep")
                    let admitted = waitUntil { srv.currentOwnershipGeneration() > sleepGen }
                    let sleepAllowed = srv.tryCommitAutomaticSleep(expectedGeneration: sleepGen)
                    close(fd4)
                    _ = waitUntil { lock.lock(); defer { lock.unlock() }; return labels.isEmpty }
                    race19cOK = admitted && !sleepAllowed
                }
            }

            // 19d. OFF IF_IDLE shares the exact same admission boundary through production AppStore.handleOffIfIdleCommand
            var offIfIdleOK = false
            if started {
                harnessState = StayLidState()
                syncHarnessOwnership()
                var rIdle: String? = nil, doneIdle = false
                DispatchQueue.global().async {
                    let r = CLIClient.sendOneShot("OFF IF_IDLE", socketPath: sock, launchIfNeeded: false)
                    DispatchQueue.main.async { rIdle = r; doneIdle = true }
                }
                _ = waitUntil { doneIdle }
                var rBusyCli: String? = nil
                if let fd5 = CLIClient.connect(socketPath: sock) {
                    _ = CLIProtocol.writeLine(fd: fd5, "HOLD2 0 busy-task")
                    _ = waitUntil { srv.checkIdleBoundary().activeCount == 1 }
                    rBusyCli = CLIClient.sendOneShot("OFF IF_IDLE", socketPath: sock, launchIfNeeded: false)
                    close(fd5)
                    _ = waitUntil { srv.checkIdleBoundary().activeCount == 0 }
                }
                harnessState.isOn = true; harnessState.userHeld = true
                syncHarnessOwnership()
                let rBusyOwner = CLIClient.sendOneShot("OFF IF_IDLE", socketPath: sock, launchIfNeeded: false)
                harnessState = StayLidState()
                syncHarnessOwnership()
                offIfIdleOK = rIdle == "OK off" && (rBusyCli?.hasPrefix("OK busy ") == true) && (rBusyOwner?.hasPrefix("OK busy ") == true)
            }

            // 19e. Expiring user timer alone commits; pending CLI lease or added schedule owner vetoes it
            var timerGateOK = false
            if started {
                var tCore = StayLidState(); tCore.isOn = true; tCore.userHeld = true; tCore.deadline = 100; tCore.battery = BatteryReading(onBattery: false, percent: 100)
                let tFx = StayLidCore.reduce(&tCore, event: .timerTick, now: 100)
                let expiringOnly: Bool = { if case .disabling(.timer, _)? = tCore.op { return tCore.userHeld && tCore.scheduleHeldWindowID == nil }; return false }()
                srv.syncAppOwnership(isAwake: false, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: true, isExpiringUserTimerOnly: expiringOnly)
                let tGen1 = srv.currentOwnershipGeneration()
                let tCommit1 = { if case .commit = srv.tryCommitAutomaticDisable(expectedGeneration: tGen1) { return true }; return false }()
                _ = srv.completeAutomaticDisable()

                // Repeat with a pending CLI lease -> MUST skip!
                var tSkipCli = false
                if let fdT = CLIClient.connect(socketPath: sock) {
                    let tGen2 = srv.currentOwnershipGeneration()
                    _ = CLIProtocol.writeLine(fd: fdT, "HOLD2 0 timer-race")
                    _ = waitUntil { srv.currentOwnershipGeneration() > tGen2 }
                    if case .skipDueToAdmission(let c, _, _, _, _) = srv.tryCommitAutomaticDisable(expectedGeneration: tGen2) { tSkipCli = (c == 1) }
                    close(fdT)
                    _ = waitUntil { srv.checkIdleBoundary().activeCount == 0 }
                }

                // Repeat with added schedule owner (isExpiringUserTimerOnly == false) -> MUST skip!
                srv.syncAppOwnership(isAwake: false, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: true, isExpiringUserTimerOnly: false)
                let tGen3 = srv.currentOwnershipGeneration()
                let tSkipSched = { if case .skipDueToAdmission = srv.tryCommitAutomaticDisable(expectedGeneration: tGen3) { return true }; return false }()
                srv.syncAppOwnership(isAwake: false, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: false)
                timerGateOK = tFx.contains(.setSleepDisabled(false)) && expiringOnly && tCommit1 && tSkipCli && tSkipSched
            }

            // 19f. Production OFF IF_IDLE decision through Unix socket with injected effect executor:
            // asserts pre-reservation refusal, reserved retry (ERR transition_retry), and post-commit reconfirmation for BOTH linger and ownerless recovery!
            var reserve19fOK = false
            if started {
                func sendOffIfIdleAsync() -> String? {
                    var reply: String? = nil, done = false
                    DispatchQueue.global().async {
                        let r = CLIClient.sendOneShot("OFF IF_IDLE", socketPath: sock, launchIfNeeded: false)
                        DispatchQueue.main.async { reply = r; done = true }
                    }
                    _ = waitUntil { done }
                    return reply
                }

                func setupIdleOffState(recovery: Bool) {
                    let now = MonotonicClock.continuousNowSeconds()
                    var s = StayLidState()
                    s.isOn = true; s.lidClosed = true; s.battery = BatteryReading(onBattery: false, percent: 100); s.cliLeaseCount = 1
                    if recovery {
                        _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: now, lingerNow: now)
                        _ = StayLidCore.reduce(&s, event: .disableCompleted(ok: false, sleepConfirmedEnabled: false), now: now + 1, lingerNow: now + 1)
                    } else {
                        _ = StayLidCore.reduce(&s, event: .cliLeaseChanged(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerSeconds: 60), now: now, lingerNow: now)
                    }
                    harnessState = s
                    harnessAppliedGen = srv.currentLeaseGeneration()
                    syncHarnessOwnership()
                }

                func runIdleOffFlow(recovery: Bool) -> Bool {
                    let tag = recovery ? "rec" : "linger"
                    // (1) Pre-reservation refusal: admission arrives after socket fast-check & before handleOffIfIdleCommand reserves
                    setupIdleOffState(recovery: recovery)
                    var preFD: Int32 = -1
                    let genBeforePre = srv.currentOwnershipGeneration()
                    harnessBeforeOffIfIdle = {
                        if let fdPre = CLIClient.connect(socketPath: sock) {
                            preFD = fdPre
                            _ = CLIProtocol.writeLine(fd: fdPre, "HOLD2 0 pre-reserve-\(tag)")
                            _ = waitUntil { srv.currentOwnershipGeneration() > genBeforePre }
                        }
                    }
                    let preReply = sendOffIfIdleAsync()
                    let preRefused = preFD >= 0 && srv.checkIdleBoundary().activeCount == 1 && (preReply?.hasPrefix("OK busy ") == true) && !srv.reserveIdleOff(expectedGeneration: genBeforePre) && srv.currentDisableCommitPhase() == .idle
                    if preFD >= 0 { close(preFD); preFD = -1 }
                    _ = waitUntil { srv.checkIdleBoundary().activeCount == 0 }

                    // (2) Reserved retry (ERR transition_retry) + (3) Post-commit reconfirmation through injected effect executor
                    setupIdleOffState(recovery: recovery)
                    let preCommitGate = DispatchSemaphore(value: 0)
                    let inFlightEntered = DispatchSemaphore(value: 0)
                    let inFlightHold = DispatchSemaphore(value: 0)
                    harnessHoldBeforeCommit = preCommitGate
                    harnessInFlightEntered = inFlightEntered
                    harnessHoldDisableInFlight = inFlightHold

                    let acceptedReply = sendOffIfIdleAsync()
                    let phaseReserved: Bool = {
                        if case .idleOffReserved = srv.currentDisableCommitPhase() { return true }
                        return false
                    }()
                    let retryReply = CLIClient.sendOneShot("LEASE_ACQUIRE key=during-res-\(tag) ttl=60 max_ttl=300 linger=0 -- res", socketPath: sock, launchIfNeeded: false)
                    let reservedRetryOK = acceptedReply == "OK accepted" && phaseReserved && retryReply == "ERR transition_retry"

                    // Release commit gate -> enters .disablingInFlight and pauses inside injected performSetSleepDisabled(false)
                    preCommitGate.signal()
                    let enteredInFlight = inFlightEntered.wait(timeout: .now() + 2.0) == .success
                    var postCommitOK = false
                    if enteredInFlight, let fdPost = CLIClient.connect(socketPath: sock) {
                        let genBeforePost = srv.currentOwnershipGeneration()
                        _ = CLIProtocol.writeLine(fd: fdPost, "HOLD2 0 post-commit-\(tag)")
                        let admittedInFlight = waitUntil { srv.currentOwnershipGeneration() > genBeforePost }
                        var pfd = pollfd(fd: fdPost, events: Int16(POLLIN), revents: 0)
                        let silentWhileDisabling = Darwin.poll(&pfd, 1, 40) == 0
                        // Release injected disable -> completeAutomaticDisable -> re-enable -> resolvePendingLeases -> OK LEASE!
                        inFlightHold.signal()
                        var postReply: String? = nil, postDone = false
                        DispatchQueue.global().async {
                            let r = CLIProtocol.readLine(fd: fdPost, timeoutMs: 3000)
                            DispatchQueue.main.async { postReply = r; postDone = true }
                        }
                        _ = waitUntil { postDone }
                        let settledAwake = waitUntil { harnessState.isOn && !harnessState.isBusy && harnessState.cliLeaseCount == 1 }
                        close(fdPost)
                        _ = waitUntil { srv.checkIdleBoundary().activeCount == 0 }
                        postCommitOK = admittedInFlight && silentWhileDisabling
                            && postReply == "OK LEASE post-commit-\(tag)" && settledAwake
                    } else {
                        inFlightHold.signal()
                    }
                    harnessState = StayLidState()
                    syncHarnessOwnership()
                    return preRefused && reservedRetryOK && postCommitOK
                }

                let lingerFlowOK = runIdleOffFlow(recovery: false)
                let recoveryFlowOK = runIdleOffFlow(recovery: true)

                // Also verify a skipped tryCommitAutomaticDisable clears a still-reserved phase back to .idle
                let gSkip = srv.currentOwnershipGeneration()
                let resSkip = srv.reserveIdleOff(expectedGeneration: gSkip)
                let skippedClearsRes = { if case .skipDueToAdmission = srv.tryCommitAutomaticDisable(expectedGeneration: gSkip &+ 99) { return srv.currentDisableCommitPhase() == .idle }; return false }()

                reserve19fOK = lingerFlowOK && recoveryFlowOK && resSkip && skippedClearsRes
            }

            // 19g. Late skip phantom owner: commit skipped -> lease removed -> removal applied -> skip applied => zero owners & resumed disable
            var lateSkip19gOK = false
            if started, let fdLate = CLIClient.connect(socketPath: sock) {
                var core = StayLidState(); core.isOn = true; core.lidClosed = true; core.battery = BatteryReading(onBattery: false, percent: 100); core.cliLeaseCount = 1
                _ = StayLidCore.reduce(&core, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 500)
                let expectedGen = srv.currentOwnershipGeneration()
                _ = CLIProtocol.writeLine(fd: fdLate, "HOLD2 0 transient")
                let sawPending = waitUntil { srv.currentOwnershipGeneration() > expectedGen }
                let dec = srv.tryCommitAutomaticDisable(expectedGeneration: expectedGen)
                let wasSkipped = { if case .skipDueToAdmission(let cnt, _, _, _, _) = dec { return cnt == 1 }; return false }()
                // Before skip callback runs on main, transient lease drops & removal is applied!
                close(fdLate)
                let removedOnSrv = waitUntil { srv.leaseOwnershipSnapshot().labels.isEmpty }
                _ = StayLidCore.reduce(&core, event: .cliLeaseChanged(count: 0, ruleAvailable: true), now: 501)
                // Now late skip callback runs on main: reads fresh leaseOwnershipSnapshot (0) instead of stale (1)!
                let fresh = srv.leaseOwnershipSnapshot()
                let skipFx = StayLidCore.reduce(&core, event: .disableSkippedDueToAdmission(activeCliLeaseCount: fresh.labels.count, ruleAvailable: true), now: 502)
                let resumedCli: Bool = { if case .disabling(.cli, _) = core.op { return true }; return false }()
                lateSkip19gOK = sawPending && wasSkipped && removedOnSrv && fresh.labels.isEmpty
                    && core.cliLeaseCount == 0 && !core.wantsAwake && resumedCli && skipFx.contains(.setSleepDisabled(false))
            }

            // 19h. Safety-pause sleep allows acknowledged owners when appIsPaused & no pending admission, rejects pending admission / ordinary sleep
            var safetySleep19hOK = false
            if started, let fdAck = CLIClient.connect(socketPath: sock) {
                _ = CLIProtocol.writeLine(fd: fdAck, "HOLD2 0 ack-owner")
                _ = waitUntil { srv.checkIdleBoundary().activeCount == 1 }
                srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                let ackRep = CLIProtocol.readLine(fd: fdAck, timeoutMs: 2000)
                srv.syncAppOwnership(isAwake: false, hasNonCLIOwner: true, isLingering: false, isPaused: true, isBusy: false)
                let gPaused = srv.currentOwnershipGeneration()
                let ordDenied = !srv.tryCommitAutomaticSleep(expectedGeneration: gPaused, allowPausedOwners: false)
                let pausedAllowed = srv.tryCommitAutomaticSleep(expectedGeneration: gPaused, allowPausedOwners: true)
                srv.clearCommitPhase()
                // With a pending admission -> MUST deny even when allowPausedOwners == true!
                var pendingDenied = false
                if let fdPend = CLIClient.connect(socketPath: sock) {
                    _ = CLIProtocol.writeLine(fd: fdPend, "HOLD2 0 pending-owner")
                    _ = waitUntil { srv.currentOwnershipGeneration() > gPaused }
                    let gWithPend = srv.currentOwnershipGeneration()
                    pendingDenied = !srv.tryCommitAutomaticSleep(expectedGeneration: gWithPend, allowPausedOwners: true)
                    close(fdPend)
                    _ = waitUntil { srv.checkIdleBoundary().activeCount == 1 }
                }
                // With appIsPaused == false -> MUST deny even when allowPausedOwners == true!
                srv.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false)
                let unpausedDenied = !srv.tryCommitAutomaticSleep(expectedGeneration: srv.currentOwnershipGeneration(), allowPausedOwners: true)
                close(fdAck)
                _ = waitUntil { srv.checkIdleBoundary().activeCount == 0 }
                srv.syncAppOwnership(isAwake: false, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: false)
                safetySleep19hOK = ackRep == "OK LEASE ack-owner" && ordDenied && pausedAllowed && pendingDenied && unpausedDenied
            }

            _ = (lastDisp, lastLingerDeadline)
            srv.stop()
            sCheck("Check 19: Serialized disable/sleep/OFF IF_IDLE gates, timer-expiry gate, idle-off reservation, late-skip snapshot & safety-pause sleep",
                   started && race19aOK && race19bOK && race19cOK && offIfIdleOK && timerGateOK && reserve19fOK && lateSkip19gOK && safetySleep19hOK)
        }

        // 20. CLILeaseRegistry dual expiry, two-sample boundary, silent-reap emit, grace floor, monotonic deadline, legacy EOF & supervised `staylid run`
        do {
            let dir = NSTemporaryDirectory() + "sl20-\(getpid())-\(UUID().uuidString.prefix(6))"
            let sock = dir + "/cli.sock"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let clockLock = NSLock()
            var monoNow: TimeInterval = 10_000
            var clockOverrides: [TimeInterval] = []
            let srv = CLIServer(socketPath: sock, nowMonoSec: {
                clockLock.lock(); defer { clockLock.unlock() }
                if !clockOverrides.isEmpty { return clockOverrides.removeFirst() }
                return monoNow
            })
            srv.defaultLingerSeconds = 120
            let stateLock = NSLock()
            var lastLabels: [String] = [], lastGen: UInt64 = 0, lastDisp: CLIServer.LeaseReleaseDisposition = .none, lastLingerDeadline: TimeInterval? = nil, lastLingerSet = false
            srv.onLeasesChanged = { l, g, _, d, dl in
                stateLock.lock(); lastLabels = l; lastGen = g; lastDisp = d; lastLingerDeadline = dl; lastLingerSet = true; stateLock.unlock()
            }
            let started = srv.start()
            func waitUntil(_ cond: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
                let dl = Date().addingTimeInterval(timeout)
                while Date() < dl {
                    if cond() { return true }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                return cond()
            }
            func acquireKeyed(_ wire: String) -> String? {
                guard let fd = CLIClient.connect(socketPath: sock) else { return nil }
                defer { close(fd) }
                let prevGen = srv.currentLeaseGeneration()
                guard CLIProtocol.writeLine(fd: fd, wire) else { return nil }
                _ = waitUntil { srv.currentLeaseGeneration() > prevGen }
                srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                return CLIProtocol.readLine(fd: fd, timeoutMs: 2000)
            }
            func parseField(_ reply: String, _ name: String) -> String? {
                for tok in reply.split(separator: " ") {
                    if tok.hasPrefix("\(name)=") { return String(tok.dropFirst(name.count + 1)) }
                }
                return nil
            }

            // 20a. Continuous renew clamped strictly by fixed hardExpiresAt
            let rAcq = acquireKeyed("LEASE_ACQUIRE key=agent-1 ttl=60 max_ttl=180 linger=0 -- agent-1") ?? ""
            let inc1 = parseField(rAcq, "incarnation") ?? ""
            clockLock.lock(); monoNow += 50; clockLock.unlock()
            let rRen1 = CLIClient.sendOneShot("LEASE_RENEW key=agent-1 incarnation=\(inc1) ttl=60", socketPath: sock, launchIfNeeded: false) ?? ""
            clockLock.lock(); monoNow += 50; clockLock.unlock()
            let rRen2 = CLIClient.sendOneShot("LEASE_RENEW key=agent-1 incarnation=\(inc1) ttl=60", socketPath: sock, launchIfNeeded: false) ?? ""
            clockLock.lock(); monoNow += 50; clockLock.unlock()
            let rRen3 = CLIClient.sendOneShot("LEASE_RENEW key=agent-1 incarnation=\(inc1) ttl=60", socketPath: sock, launchIfNeeded: false) ?? ""
            // At t=+150, hard remaining is 30s -> sliding_remaining MUST be clamped to 30, NOT 60!
            let clampedAtHardCap = parseField(rRen3, "sliding_remaining") == "30" && parseField(rRen3, "hard_remaining") == "30"
            clockLock.lock(); monoNow += 31; clockLock.unlock()
            let rRenAfterHard = CLIClient.sendOneShot("LEASE_RENEW key=agent-1 incarnation=\(inc1) ttl=60", socketPath: sock, launchIfNeeded: false) ?? ""
            let dualExpiryOK = !inc1.isEmpty && rRen1.hasPrefix("OK RENEWED") && rRen2.hasPrefix("OK RENEWED")
                && clampedAtHardCap && (rRenAfterHard == "ERR not_found" || rRenAfterHard == "ERR hard_expired")
                && srv.snapshotLeases().isEmpty

            // 20a2. Two-sample renewal boundary (crosses slidingExpiresAt between reap sample and renew check) -> ERR expired + evicted
            clockLock.lock(); monoNow = 15_000; clockLock.unlock()
            let rTwo = acquireKeyed("LEASE_ACQUIRE key=two-sample ttl=60 max_ttl=300 linger=60 -- two-sample") ?? ""
            let incTwo = parseField(rTwo, "incarnation") ?? ""
            _ = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels == ["two-sample"] }
            // Sample 1 (expireDueKeyedLeasesLocked): 15059 (< 15060); Sample 2 (handleLeaseRenewLocked): 15060 (>= 15060, < 15300)
            clockLock.lock(); monoNow = 15_060; clockOverrides = [15_059, 15_060]; clockLock.unlock()
            let rTwoRen = CLIClient.sendOneShot("LEASE_RENEW key=two-sample incarnation=\(incTwo) ttl=60", socketPath: sock, launchIfNeeded: false) ?? ""
            let twoSampleEvicted = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .none }
            let twoSampleRenewOK = rTwoRen == "ERR expired" && twoSampleEvicted && srv.snapshotLeases().isEmpty

            // 20a3. Last lease expires -> invalid acquire still emits removal so reducer count reaches zero
            clockLock.lock(); monoNow = 16_000; clockLock.unlock()
            let rLastExp = acquireKeyed("LEASE_ACQUIRE key=last-exp ttl=30 max_ttl=300 linger=0 -- last-exp") ?? ""
            let gotLastExp = rLastExp.hasPrefix("OK LEASE ") && waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels == ["last-exp"] }
            var expCore = StayLidState(); expCore.isOn = true; expCore.cliLeaseCount = 1; expCore.battery = BatteryReading(onBattery: false, percent: 100)
            clockLock.lock(); monoNow = 16_040; clockLock.unlock()
            let rBadAcq = CLIClient.sendOneShot("LEASE_ACQUIRE key=bad ttl=5 max_ttl=300 linger=0 -- bad", socketPath: sock, launchIfNeeded: false) ?? ""
            let emittedEmptyAfterBadAcq = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty }
            _ = StayLidCore.reduce(&expCore, event: .cliLeaseChanged(count: lastLabels.count, ruleAvailable: true), now: 16_040)
            let invalidAcqEmitsReapOK = gotLastExp && rBadAcq == "ERR invalid_ttl" && emittedEmptyAfterBadAcq && expCore.cliLeaseCount == 0

            // 20b. Delayed Stop (stale incarnation) is a safe no-op; renew after manual Off cannot resurrect
            let rTurn1 = acquireKeyed("LEASE_ACQUIRE key=sess-x ttl=300 max_ttl=600 linger=60 -- turn1") ?? ""
            let tok1 = parseField(rTurn1, "incarnation") ?? ""
            let rTurn2 = acquireKeyed("LEASE_ACQUIRE key=sess-x ttl=300 max_ttl=600 linger=60 -- turn2") ?? ""
            let tok2 = parseField(rTurn2, "incarnation") ?? ""
            let rStaleStop = CLIClient.sendOneShot("LEASE_RELEASE key=sess-x incarnation=\(tok1)", socketPath: sock, launchIfNeeded: false) ?? ""
            let rStaleRenew = CLIClient.sendOneShot("LEASE_RENEW key=sess-x incarnation=\(tok1)", socketPath: sock, launchIfNeeded: false) ?? ""
            let turn2StillAlive = srv.snapshotLeases().count == 1 && srv.snapshotLeases().first?.incarnation == tok2
            srv.dropAllLeases()
            let rRenewAfterOff = CLIClient.sendOneShot("LEASE_RENEW key=sess-x incarnation=\(tok2)", socketPath: sock, launchIfNeeded: false) ?? ""
            let incarnationSafetyOK = !tok1.isEmpty && !tok2.isEmpty && tok1 != tok2
                && rStaleStop == "OK RELEASED noop" && rStaleRenew == "ERR incarnation_mismatch"
                && turn2StillAlive && rRenewAfterOff == "ERR not_found" && srv.snapshotLeases().isEmpty

            // 20c. Response loss rollback of unacknowledged acquisition
            var rollbackOK = false
            if let fdGhost = CLIClient.connect(socketPath: sock) {
                let prevG = srv.currentLeaseGeneration()
                _ = CLIProtocol.writeLine(fd: fdGhost, "LEASE_ACQUIRE key=ghost ttl=120 max_ttl=600 linger=0 -- ghost")
                _ = waitUntil { srv.currentLeaseGeneration() > prevG }
                close(fdGhost) // client drops before ack
                srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                rollbackOK = srv.snapshotLeases().isEmpty
            }

            // 20d. Overlapping clean-release grace floor: clean A (120s) -> zero-linger B -> acquire C -> last clean exit C preserves A's grace floor; final crash C bypasses all grace!
            clockLock.lock(); monoNow = 20_100; clockLock.unlock()
            let rA = acquireKeyed("LEASE_ACQUIRE key=leaseA ttl=300 max_ttl=600 linger=120 -- A") ?? ""
            let tokA = parseField(rA, "incarnation") ?? ""
            let rB = acquireKeyed("LEASE_ACQUIRE key=leaseB ttl=300 max_ttl=600 linger=0 -- B") ?? ""
            let tokB = parseField(rB, "incarnation") ?? ""
            // Clean release A at t=20100 -> cleanGraceUntil = 20220
            _ = CLIClient.sendOneShot("LEASE_RELEASE key=leaseA incarnation=\(tokA)", socketPath: sock, launchIfNeeded: false)
            // Acquire C at t=20105 (MUST NOT reset cleanGraceUntil!)
            clockLock.lock(); monoNow = 20_105; clockLock.unlock()
            let rC = acquireKeyed("LEASE_ACQUIRE key=leaseC ttl=300 max_ttl=600 linger=0 -- C") ?? ""
            let tokC = parseField(rC, "incarnation") ?? ""
            // Clean release B at t=20108
            clockLock.lock(); monoNow = 20_108; clockLock.unlock()
            _ = CLIClient.sendOneShot("LEASE_RELEASE key=leaseB incarnation=\(tokB)", socketPath: sock, launchIfNeeded: false)
            // Clean release C at t=20110 -> final lease! Must preserve remaining 110s of A's grace floor (deadline = 20220)!
            clockLock.lock(); monoNow = 20_110; clockLock.unlock()
            _ = CLIClient.sendOneShot("LEASE_RELEASE key=leaseC incarnation=\(tokC)", socketPath: sock, launchIfNeeded: false)
            let gotFloor = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .explicitClean && lastLingerDeadline.map({ abs($0 - 20_220.0) < 0.5 }) == true }

            // 20d2. Fake-clock advance between callback emission and reduction MUST NOT drift cliLingerDeadline forward
            stateLock.lock(); let emittedDeadline = lastLingerDeadline; stateLock.unlock()
            clockLock.lock(); monoNow = 20_125; let reducedAt = monoNow; clockLock.unlock()
            var driftCore = StayLidState(); driftCore.isOn = true; driftCore.lidClosed = true; driftCore.battery = BatteryReading(onBattery: false, percent: 100); driftCore.cliLeaseCount = 1
            let driftEv = AppStore.resolveCliLeaseEvent(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerDeadlineMono: emittedDeadline, monoNow: reducedAt)
            _ = StayLidCore.reduce(&driftCore, event: driftEv, now: reducedAt, lingerNow: reducedAt)
            var expiredCore = StayLidState(); expiredCore.isOn = true; expiredCore.lidClosed = true; expiredCore.battery = BatteryReading(onBattery: false, percent: 100); expiredCore.cliLeaseCount = 1
            let expiredEv = AppStore.resolveCliLeaseEvent(count: 0, ruleAvailable: true, cleanFinalRelease: true, lingerDeadlineMono: emittedDeadline, monoNow: 20_225)
            let expiredFx = StayLidCore.reduce(&expiredCore, event: expiredEv, now: 20_225, lingerNow: 20_225)
            let noDeadlineDriftOK = driftCore.isCliLingering && driftCore.cliLingerDeadline.map({ abs($0 - 20_220.0) < 0.5 }) == true
                && !expiredCore.isCliLingering && expiredFx.contains(.setSleepDisabled(false))

            // Repeat with final crash (HOLD2 abrupt EOF without RELEASE): MUST bypass all grace!
            clockLock.lock(); monoNow = 30_100; clockLock.unlock()
            let rA2 = acquireKeyed("LEASE_ACQUIRE key=leaseA2 ttl=300 max_ttl=600 linger=120 -- A2") ?? ""
            let tokA2 = parseField(rA2, "incarnation") ?? ""
            var crashBypassOK = false
            if let fdCrash = CLIClient.connect(socketPath: sock) {
                let pg = srv.currentLeaseGeneration()
                _ = CLIProtocol.writeLine(fd: fdCrash, "HOLD2 0 crashC")
                _ = waitUntil { srv.currentLeaseGeneration() > pg }
                srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                _ = CLIProtocol.readLine(fd: fdCrash, timeoutMs: 2000)
                _ = CLIClient.sendOneShot("LEASE_RELEASE key=leaseA2 incarnation=\(tokA2)", socketPath: sock, launchIfNeeded: false)
                _ = waitUntil { srv.snapshotLeases().count == 1 }
                stateLock.lock(); lastDisp = .explicitClean; lastLingerDeadline = 99_999; stateLock.unlock()
                close(fdCrash) // abrupt EOF without RELEASE -> crash!
                crashBypassOK = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .none && lastLingerDeadline == nil }
            }

            // Legacy HOLD EOF bounded compatibility grace (distinct .legacyCompatEOF classification; capped at 60s; 0s when Off)
            var legacyCompatOK = false
            if let fdLeg = CLIClient.connect(socketPath: sock) {
                let pg = srv.currentLeaseGeneration()
                _ = CLIProtocol.writeLine(fd: fdLeg, "HOLD legacy-cmd")
                _ = waitUntil { srv.currentLeaseGeneration() > pg }
                srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                _ = CLIProtocol.readLine(fd: fdLeg, timeoutMs: 2000)
                close(fdLeg)
                let capped60 = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .legacyCompatEOF && lastLingerDeadline.map({ abs($0 - 30_160.0) < 0.5 }) == true }
                srv.defaultLingerSeconds = 0
                if let fdLeg0 = CLIClient.connect(socketPath: sock) {
                    let pg0 = srv.currentLeaseGeneration()
                    _ = CLIProtocol.writeLine(fd: fdLeg0, "HOLD legacy-off")
                    _ = waitUntil { srv.currentLeaseGeneration() > pg0 }
                    srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                    _ = CLIProtocol.readLine(fd: fdLeg0, timeoutMs: 2000)
                    close(fdLeg0)
                    let zeroWhenOff = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .none && lastLingerDeadline == nil }
                    legacyCompatOK = capped60 && zeroWhenOff
                }
            }

            // 20e. Supervised `staylid run`: normal exit (0 + PATH), nonzero exit (42), ENOEXEC no-shebang script,
            // exit 126/127 vs exec failure 126/127 (CLOEXEC error pipe), terminal interrupt at launch, signal forwarding & foreground dedup
            srv.defaultLingerSeconds = 60
            var runNormalOK = false, runNonzeroOK = false, runNoShebangOK = false, runExit126OK = false, runExecErrOK = false, runSignalOK = false
            do {
                func runCase(
                    cmdArgs: [String],
                    onBeforeSpawn: (() -> Void)? = nil,
                    onAfterSpawnBeforeAck: ((pid_t) -> Void)? = nil,
                    onChild: ((pid_t) -> Void)? = nil
                ) -> (Int32, CLIServer.LeaseReleaseDisposition, TimeInterval?) {
                    var exitCode: Int32 = -1
                    var done = false
                    let prevG = srv.currentLeaseGeneration()
                    stateLock.lock(); lastDisp = .none; lastLingerDeadline = nil; lastLingerSet = false; stateLock.unlock()
                    DispatchQueue.global().async {
                        let code = CLIClient.runSupervisedCommand(
                            cmdArgs: cmdArgs,
                            label: "run-test",
                            lingerSec: 60,
                            socketPath: sock,
                            launchIfNeeded: false,
                            onBeforeSpawn: onBeforeSpawn,
                            onAfterSpawnBeforeAck: onAfterSpawnBeforeAck,
                            onChildStarted: onChild
                        )
                        DispatchQueue.main.async { exitCode = code; done = true }
                    }
                    _ = waitUntil { srv.currentLeaseGeneration() > prevG }
                    srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                    _ = waitUntil { done }
                    _ = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastLingerSet }
                    stateLock.lock(); let d = lastDisp; let dl = lastLingerDeadline; stateLock.unlock()
                    return (exitCode, d, dl)
                }
                clockLock.lock(); monoNow = 40_000; clockLock.unlock()
                let r0 = runCase(cmdArgs: ["true"]) // PATH resolution + exit 0
                runNormalOK = r0.0 == 0 && r0.1 == .explicitClean && r0.2 == 40_060
                let r42 = runCase(cmdArgs: ["/bin/sh", "-c", "exit 42"])
                runNonzeroOK = r42.0 == 42 && r42.1 == .explicitClean && r42.2 == 40_060
                // (a) Executable script without a shebang (Darwin execvp ENOEXEC -> /bin/sh fallback)
                let noShebang = dir + "/no-shebang.sh"
                try? "exit 17\n".write(toFile: noShebang, atomically: true, encoding: .utf8)
                chmod(noShebang, 0o700)
                let rNoShebang = runCase(cmdArgs: [noShebang])
                runNoShebangOK = rNoShebang.0 == 17 && rNoShebang.1 == .explicitClean && rNoShebang.2 == 40_060
                // (b) Command exiting 126/127 after successful exec MUST send RELEASE (distinguished by CLOEXEC error pipe)
                let rExit126 = runCase(cmdArgs: ["/bin/sh", "-c", "exit 126"])
                let rExit127 = runCase(cmdArgs: ["/bin/sh", "-c", "exit 127"])
                runExit126OK = rExit126.0 == 126 && rExit126.1 == .explicitClean && rExit126.2 == 40_060
                    && rExit127.0 == 127 && rExit127.1 == .explicitClean && rExit127.2 == 40_060
                // Exec failures (127 ENOENT / 126 EACCES) MUST NOT send RELEASE
                let r127 = runCase(cmdArgs: ["/nonexistent-staylid-cmd-\(getpid())"])
                let nonExec = dir + "/not-exec.sh"
                try? "#!/bin/sh\n".write(toFile: nonExec, atomically: true, encoding: .utf8)
                chmod(nonExec, 0o600)
                let r126 = runCase(cmdArgs: [nonExec])
                runExecErrOK = r127.0 == 127 && r127.1 == .none && r127.2 == nil
                    && r126.0 == 126 && r126.1 == .none && r126.2 == nil
                // (c) Terminal interrupt at launch (before spawn AND after spawn / before parent ack) MUST abort without exec or RELEASE
                let launchMarker = dir + "/should-not-exist"
                let rLaunchInt = runCase(
                    cmdArgs: ["/bin/sh", "-c", "touch '\(launchMarker)'"],
                    onBeforeSpawn: { CLIClient.injectSupervisedSignalForTesting(SIGINT, senderPID: 0) }
                )
                let postSpawnMarker = dir + "/should-not-exist-post-spawn"
                let rPostSpawnInt = runCase(
                    cmdArgs: ["/bin/sh", "-c", "touch '\(postSpawnMarker)'"],
                    onAfterSpawnBeforeAck: { _ in CLIClient.injectSupervisedSignalForTesting(SIGINT, senderPID: 0) }
                )
                let launchIntOK = rLaunchInt.0 == (128 + SIGINT) && rLaunchInt.1 == .none && rLaunchInt.2 == nil
                    && !FileManager.default.fileExists(atPath: launchMarker)
                    && rPostSpawnInt.0 == (128 + SIGINT) && rPostSpawnInt.1 == .none && rPostSpawnInt.2 == nil
                    && !FileManager.default.fileExists(atPath: postSpawnMarker)
                // Directed signal sent to supervisor itself MUST be forwarded to child (no RELEASE)
                let rFwdTerm = runCase(cmdArgs: ["/bin/sleep", "30"], onChild: { _ in
                    _ = Darwin.kill(getpid(), SIGTERM)
                })
                let fwdTermOK = rFwdTerm.0 == (128 + SIGTERM) && rFwdTerm.1 == .none && rFwdTerm.2 == nil
                // Terminal SIGINT (si_pid == 0) once child is running in same foreground group is deduplicated
                let rDedup = runCase(cmdArgs: ["/bin/sh", "-c", "trap 'exit 99' INT; sleep 0.25; exit 0"], onChild: { _ in
                    CLIClient.injectSupervisedSignalForTesting(SIGINT, senderPID: 0)
                })
                let dedupOK = rDedup.0 == 0 && rDedup.1 == .explicitClean && rDedup.2 == 40_060
                // Direct child SIGKILL bypasses RELEASE
                let rSig = runCase(cmdArgs: ["/bin/sleep", "30"], onChild: { pid in
                    _ = Darwin.kill(pid, SIGKILL)
                })
                runSignalOK = launchIntOK && fwdTermOK && dedupOK
                    && rSig.0 == (128 + SIGKILL) && rSig.1 == .none && rSig.2 == nil
            }

            _ = lastGen
            srv.stop()
            sCheck("Check 20: CLILeaseRegistry dual expiry, two-sample boundary, silent-reap emit, grace floor, no-drift deadline, legacy EOF & supervised staylid run",
                   started && dualExpiryOK && twoSampleRenewOK && invalidAcqEmitsReapOK && incarnationSafetyOK && rollbackOK && gotFloor && noDeadlineDriftOK && crashBypassOK && legacyCompatOK
                   && runNormalOK && runNonzeroOK && runNoShebangOK && runExit126OK && runExecErrOK && runSignalOK)
        }

        // 21. Generation-safe shared kqueue PID watcher, checked EV_DELETE tombstone, same-slot rebind, incomplete anchor rejection, 32-slot & pending reap
        do {
            let dir = NSTemporaryDirectory() + "sl21-\(getpid())-\(UUID().uuidString.prefix(6))"
            let sock = dir + "/cli.sock"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let clockLock = NSLock()
            var monoNow: TimeInterval = 50_000
            let srv = CLIServer(socketPath: sock, nowMonoSec: { clockLock.lock(); defer { clockLock.unlock() }; return monoNow })
            let stateLock = NSLock()
            var lastLabels: [String] = [], lastDisp: CLIServer.LeaseReleaseDisposition = .explicitClean, lastLingerDeadline: TimeInterval? = 99
            srv.onLeasesChanged = { l, _, _, d, dl in
                stateLock.lock(); lastLabels = l; lastDisp = d; lastLingerDeadline = dl; stateLock.unlock()
            }
            let started = srv.start()
            func waitUntil(_ cond: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
                let dl = Date().addingTimeInterval(timeout)
                while Date() < dl {
                    if cond() { return true }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                return cond()
            }
            func acquireKeyed(_ wire: String) -> String? {
                guard let fd = CLIClient.connect(socketPath: sock) else { return nil }
                defer { close(fd) }
                let prevGen = srv.currentLeaseGeneration()
                guard CLIProtocol.writeLine(fd: fd, wire) else { return nil }
                // Wait either for reply (immediate error) or lease gen change (accepted)
                let dl = Date().addingTimeInterval(1.0)
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                while Date() < dl {
                    if Darwin.poll(&pfd, 1, 5) > 0 { break }
                    if srv.currentLeaseGeneration() > prevGen {
                        srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                        break
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                }
                return CLIProtocol.readLine(fd: fd, timeoutMs: 2000)
            }
            func parseField(_ reply: String, _ name: String) -> String? {
                for tok in reply.split(separator: " ") {
                    if tok.hasPrefix("\(name)=") { return String(tok.dropFirst(name.count + 1)) }
                }
                return nil
            }

            let gate1 = Pipe(), child1 = Process()
            child1.executableURL = URL(fileURLWithPath: "/bin/sh"); child1.arguments = ["-c", "cat >/dev/null"]; child1.standardInput = gate1
            let gate2 = Pipe(), child2 = Process()
            child2.executableURL = URL(fileURLWithPath: "/bin/sh"); child2.arguments = ["-c", "cat >/dev/null"]; child2.standardInput = gate2
            var multiKeyOK = false, exitEvictOK = false, staleGenOK = false, failedDeleteOK = false, incompleteAnchorOK = false, cap32OK = false, reapDuringEnableOK = false
            do {
                try child1.run(); try gate1.fileHandleForReading.close()
                try child2.run(); try gate2.fileHandleForReading.close()
                let pid1 = child1.processIdentifier, pid2 = child2.processIdentifier
                let id1 = ProcessIdentity.live(pid1), id2 = ProcessIdentity.live(pid2)

                if let id1 = id1, let id2 = id2 {
                    // 21a. Multiple keys on ONE PID + EV_DELETE only on last reference
                    let del0 = srv.evDeleteCountForTesting()
                    let rk1 = acquireKeyed("LEASE_ACQUIRE key=k1 ttl=120 max_ttl=600 linger=0 pid=\(pid1) pbirth=\(id1.wireBirth) -- k1") ?? ""
                    let rk2 = acquireKeyed("LEASE_ACQUIRE key=k2 ttl=120 max_ttl=600 linger=0 pid=\(pid1) pbirth=\(id1.wireBirth) -- k2") ?? ""
                    let tok1 = parseField(rk1, "incarnation") ?? "", tok2 = parseField(rk2, "incarnation") ?? ""
                    let singleWatch = srv.watchedPIDCountForTesting() == 1
                    _ = CLIClient.sendOneShot("LEASE_RELEASE key=k1 incarnation=\(tok1)", socketPath: sock, launchIfNeeded: false)
                    let stillWatchedAfter1 = srv.watchedPIDCountForTesting() == 1 && srv.evDeleteCountForTesting() == del0
                    _ = CLIClient.sendOneShot("LEASE_RELEASE key=k2 incarnation=\(tok2)", socketPath: sock, launchIfNeeded: false)
                    let cleanedAfterLast = srv.watchedPIDCountForTesting() == 0 && srv.evDeleteCountForTesting() == del0 + 1
                    multiKeyOK = !tok1.isEmpty && !tok2.isEmpty && singleWatch && stillWatchedAfter1 && cleanedAfterLast

                    // 21b. Rebind & real kqueue NOTE_EXIT eviction (with 0s grace)
                    let rk3 = acquireKeyed("LEASE_ACQUIRE key=k3 ttl=120 max_ttl=600 linger=60 pid=\(pid1) pbirth=\(id1.wireBirth) -- k3") ?? ""
                    let bound3 = rk3.hasPrefix("OK LEASE ") && srv.watchedPIDCountForTesting() == 1
                    try gate1.fileHandleForWriting.close()
                    child1.waitUntilExit()
                    let evicted = waitUntil { srv.snapshotLeases().isEmpty && srv.watchedPIDCountForTesting() == 0 }
                    let zeroGraceOnCrash = waitUntil { stateLock.lock(); defer { stateLock.unlock() }; return lastLabels.isEmpty && lastDisp == .none && lastLingerDeadline == nil }
                    exitEvictOK = bound3 && evicted && zeroGraceOnCrash

                    // 21c. Same-numeric-slot rebind: old generation ignored, new generation evicts
                    let rk4a = acquireKeyed("LEASE_ACQUIRE key=k4 ttl=120 max_ttl=600 linger=0 pid=\(pid2) pbirth=\(id2.wireBirth) -- k4a") ?? ""
                    let tok4a = parseField(rk4a, "incarnation") ?? ""
                    let genOld = srv.currentPIDGenerationForTesting(pid2) ?? 0
                    _ = CLIClient.sendOneShot("LEASE_RELEASE key=k4 incarnation=\(tok4a)", socketPath: sock, launchIfNeeded: false)
                    let rk4b = acquireKeyed("LEASE_ACQUIRE key=k4 ttl=120 max_ttl=600 linger=0 pid=\(pid2) pbirth=\(id2.wireBirth) -- k4b") ?? ""
                    let tok4b = parseField(rk4b, "incarnation") ?? ""
                    let genNew = srv.currentPIDGenerationForTesting(pid2) ?? 0
                    srv.injectPIDExitForTesting(pid: pid2, regGen: genOld) // old gen on same numeric slot -> ignored!
                    let noopOld = CLIClient.sendOneShot("LEASE_RELEASE key=k4 incarnation=\(tok4a)", socketPath: sock, launchIfNeeded: false) == "OK RELEASED noop"
                    let ignoredOld = srv.snapshotLeases().count == 1 && srv.snapshotLeases().first?.incarnation == tok4b && srv.watchedPIDCountForTesting() == 1
                    srv.injectPIDExitForTesting(pid: pid2, regGen: genNew) // new gen on same numeric slot -> evicts!
                    let evictedNew = srv.snapshotLeases().isEmpty && srv.watchedPIDCountForTesting() == 0
                    staleGenOK = genOld > 0 && genNew > genOld && !tok4b.isEmpty && tok4a != tok4b && noopOld && ignoredOld && evictedNew

                    // 21c2. Failed kernel EV_DELETE retains tombstone slot and prevents same-slot replacement until delete succeeds
                    let rk5a = acquireKeyed("LEASE_ACQUIRE key=k5 ttl=120 max_ttl=600 linger=0 pid=\(pid2) pbirth=\(id2.wireBirth) -- k5a") ?? ""
                    let tok5a = parseField(rk5a, "incarnation") ?? ""
                    let gen5a = srv.currentPIDGenerationForTesting(pid2) ?? 0
                    let delBeforeFail = srv.evDeleteCountForTesting()
                    srv.setPIDDeleteOverrideForTesting { _, _ in (-1, EBADF) }
                    _ = CLIClient.sendOneShot("LEASE_RELEASE key=k5 incarnation=\(tok5a)", socketPath: sock, launchIfNeeded: false)
                    let tombstoneKept = srv.watchedPIDCountForTesting() == 1 && srv.currentPIDGenerationForTesting(pid2) == gen5a && srv.evDeleteCountForTesting() == delBeforeFail
                    let refuseReplace = acquireKeyed("LEASE_ACQUIRE key=k5b ttl=120 max_ttl=600 linger=0 pid=\(pid2) pbirth=\(id2.wireBirth) -- k5b") == "ERR bad_pid"
                    let stillTombstone = srv.snapshotLeases().isEmpty && srv.watchedPIDCountForTesting() == 1 && srv.evDeleteCountForTesting() == delBeforeFail
                    srv.setPIDDeleteOverrideForTesting(nil)
                    let rk5c = acquireKeyed("LEASE_ACQUIRE key=k5c ttl=120 max_ttl=600 linger=0 pid=\(pid2) pbirth=\(id2.wireBirth) -- k5c") ?? ""
                    let gen5c = srv.currentPIDGenerationForTesting(pid2) ?? 0
                    let recoveredAfterDelete = rk5c.hasPrefix("OK LEASE ") && gen5c > gen5a && srv.evDeleteCountForTesting() == delBeforeFail + 1
                    srv.dropAllLeases()
                    failedDeleteOK = tombstoneKept && refuseReplace && stillTombstone && recoveredAfterDelete

                    // 21c3. Incomplete anchored PID requests (missing pbirth or missing pid) rejected with ERR bad_pid
                    let rejectPidOnly = acquireKeyed("LEASE_ACQUIRE key=inc-pid ttl=120 max_ttl=600 linger=0 pid=\(pid2) -- inc-pid") == "ERR bad_pid"
                    let rejectBirthOnly = acquireKeyed("LEASE_ACQUIRE key=inc-birth ttl=120 max_ttl=600 linger=0 pbirth=\(id2.wireBirth) -- inc-birth") == "ERR bad_pid"
                    incompleteAnchorOK = rejectPidOnly && rejectBirthOnly

                    // 21d. 32-slot capacity & invalid replacement at 32/32 leaves existing slot intact
                    var slot0Tok = ""
                    var filled32 = true
                    for i in 0..<StayLidState.maxCliLeases {
                        let r = acquireKeyed("LEASE_ACQUIRE key=slot-\(i) ttl=300 max_ttl=600 linger=0 -- slot\(i)") ?? ""
                        if !r.hasPrefix("OK LEASE ") { filled32 = false; break }
                        if i == 0 { slot0Tok = parseField(r, "incarnation") ?? "" }
                    }
                    let reject33 = acquireKeyed("LEASE_ACQUIRE key=slot-32 ttl=300 max_ttl=600 linger=0 -- slot32") == "ERR max_leases"
                    let rejectBadReplace = acquireKeyed("LEASE_ACQUIRE key=slot-0 ttl=300 max_ttl=600 linger=0 pid=\(pid2) pbirth=1.1 -- bad") == "ERR bad_pid"
                    let slot0Intact = srv.snapshotLeases().first(where: { $0.key == "slot-0" })?.incarnation == slot0Tok && srv.snapshotLeases().count == 32
                    let validReplace = acquireKeyed("LEASE_ACQUIRE key=slot-0 ttl=300 max_ttl=600 linger=0 -- slot0-v2") ?? ""
                    let slot0NewTok = parseField(validReplace, "incarnation") ?? ""
                    let replacedCleanly = validReplace.hasPrefix("OK LEASE ") && !slot0NewTok.isEmpty && slot0NewTok != slot0Tok && srv.snapshotLeases().count == 32
                    cap32OK = filled32 && reject33 && rejectBadReplace && slot0Intact && replacedCleanly
                    srv.dropAllLeases()

                    // 21e. Reaping an expired pending record during enable before OK LEASE
                    if let fdShort = CLIClient.connect(socketPath: sock) {
                        let pg = srv.currentLeaseGeneration()
                        _ = CLIProtocol.writeLine(fd: fdShort, "LEASE_ACQUIRE key=short ttl=30 max_ttl=60 linger=0 -- short")
                        _ = waitUntil { srv.currentLeaseGeneration() > pg }
                        clockLock.lock(); monoNow += 35; clockLock.unlock() // expires before enable completes!
                        srv.resolvePendingLeases(awake: true, generation: srv.currentLeaseGeneration())
                        let repShort = CLIProtocol.readLine(fd: fdShort, timeoutMs: 2000)
                        close(fdShort)
                        reapDuringEnableOK = repShort == "ERR expired" && srv.snapshotLeases().isEmpty
                    }
                }
                try? gate2.fileHandleForWriting.close()
                if child2.isRunning { child2.terminate() }
                child2.waitUntilExit()
            } catch {
                try? gate1.fileHandleForWriting.close(); try? gate2.fileHandleForWriting.close()
                if child1.isRunning { child1.terminate(); child1.waitUntilExit() }
                if child2.isRunning { child2.terminate(); child2.waitUntilExit() }
            }
            srv.stop()
            sCheck("Check 21: SharedPIDWatcher enforces checked EV_DELETE tombstones, same-slot rebind, incomplete-anchor rejection, 32-slot & pending reap",
                   started && multiKeyOK && exitEvictOK && staleGenOK && failedDeleteOK && incompleteAnchorOK && cap32OK && reapDuringEnableOK)
        }

        // 22. STATUS JSON schema v1, atomic snapshot with pending admission, disable_recovery visibility, CLI dispatch & zero sudoers expansion
        do {
            var s = StayLidState()
            s.isOn = true; s.lidClosed = true; s.clamshellCausesSleep = true; s.ruleAvailable = true
            s.battery = BatteryReading(onBattery: false, percent: 94)
            s.cliLingerDeadline = 542
            s.ownerlessDisableFailedReason = nil
            let snap = CLIServer.LeaseSnapshot(kind: "keyed", key: "claude-8f3a12", incarnation: "4f9c2a1b8e7d6c5a0123456789abcdef",
                                               label: "claude-code", pid: 48210, slidingRemainingSec: 542, hardRemainingSec: 13920,
                                               lingerSec: 60, acquiredAtWall: 1_796_860_800)
            let json1 = StatusJSONBuilder.encode(state: s, leases: [snap], admissionGeneration: 7, confirmedAC: true, version: "1.4.0", now: 1_796_860_800, lingerNow: 500)
            var schemaOK = false
            if let data = json1.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let owners = obj["owners"] as? [String: Any],
               let leases = obj["leases"] as? [[String: Any]], let first = leases.first,
               let bat = obj["battery"] as? [String: Any],
               let thm = obj["thermal"] as? [String: Any] {
                schemaOK = (obj["schema_version"] as? Int) == 1
                    && (obj["version"] as? String) == "1.4.0"
                    && (obj["status"] as? String) == "active"
                    && (obj["wants_awake"] as? Bool) == true
                    && (obj["coverage_incomplete"] as? Bool) == false
                    && (obj["admission_generation"] as? Int) == 7
                    && (owners["cli_leases"] as? Int) == 1
                    && (owners["cli_lingering"] as? Bool) == true
                    && (obj["linger_remaining_sec"] as? Int) == 42
                    && (first["incarnation"] as? String) == "4f9c2a1b8e7d6c5a0123456789abcdef"
                    && (first["hard_remaining_sec"] as? Int) == 13920
                    && first["coverage_incomplete"] == nil
                    && (bat["confirmed_ac"] as? Bool) == true
                    && (thm["level"] as? String) == "nominal"
            }

            // Pending admission in CLIServer while reducer state still has cliLeaseCount == 0 -> atomic snapshotStatusLeases() keeps owners.cli_leases, leases, wants_awake & admission_generation consistent!
            var pendingStatusOK = false
            do {
                let dir = NSTemporaryDirectory() + "sl22-\(getpid())-\(UUID().uuidString.prefix(6))"
                let sock = dir + "/cli.sock"
                defer { try? FileManager.default.removeItem(atPath: dir) }
                let srv = CLIServer(socketPath: sock)
                if srv.start(), let fdP = CLIClient.connect(socketPath: sock) {
                    let g0 = srv.currentOwnershipGeneration()
                    _ = CLIProtocol.writeLine(fd: fdP, "HOLD2 0 pending-status")
                    let dl = Date().addingTimeInterval(2.0)
                    while Date() < dl && srv.currentOwnershipGeneration() == g0 {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    }
                    let atomSnap = srv.snapshotStatusLeases()
                    var idleState = StayLidState(); idleState.isOn = false; idleState.cliLeaseCount = 0
                    let jsonPend = StatusJSONBuilder.encode(state: idleState, leases: atomSnap.leases, admissionGeneration: atomSnap.generation, confirmedAC: true, version: "1.4.0", now: 1_796_860_800, lingerNow: 500)
                    if let data = jsonPend.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let owners = obj["owners"] as? [String: Any],
                       let leases = obj["leases"] as? [[String: Any]] {
                        pendingStatusOK = leases.count == 1
                            && (owners["cli_leases"] as? Int) == 1
                            && (obj["wants_awake"] as? Bool) == true
                            && (obj["admission_generation"] as? Int) == Int(atomSnap.generation)
                    }
                    close(fdP)
                }
                srv.stop()
            }

            var sRec = StayLidState(); sRec.isOn = true; sRec.ownerlessDisableFailedReason = .cli; sRec.disableRetryAttempt = 2; sRec.disableRetryAt = 1_796_860_805
            let jsonRec = StatusJSONBuilder.encode(state: sRec, leases: [], admissionGeneration: 9, confirmedAC: false, version: "1.4.0", now: 1_796_860_800)
            var recVisibleOK = false
            if let data = jsonRec.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rec = obj["disable_recovery"] as? [String: Any] {
                recVisibleOK = (rec["reason"] as? String) == "cli" && (rec["attempt"] as? Int) == 2 && (rec["retry_in_sec"] as? Int) == 5
            }

            let dispatchAndRuleOK = CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "lease", "list"])
                && CLIClient.resolveLingerArg("60s") == 60
                && CLIClient.resolveLingerArg("0") == 0
                && CLIClient.resolveLingerArg("-1") == nil
                && Privileged.expectedRule == "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"

            sCheck("Check 22: STATUS JSON schema v1, atomic pending-admission snapshot, disable_recovery visibility & zero sudoers expansion",
                   schemaOK && pendingStatusOK && recVisibleOK && dispatchAndRuleOK)
        }

        // 23. staylid watch CLI argument parsing & validation (--tree before/after pid, --pgid, conflict exit 2, invalid PID/PGID/linger)
        do {
            let pSingle = CLIClient.parseWatchArgs(["12345"])
                == CLIClient.WatchConfig(scope: .pid(12345), label: "pid 12345", lingerRaw: nil)
            let pTreeBefore = CLIClient.parseWatchArgs(["--tree", "12345", "--label", "build", "--linger", "60s"])
                == CLIClient.WatchConfig(scope: .tree(12345), label: "build", lingerRaw: "60s")
            let pTreeAfter = CLIClient.parseWatchArgs(["12345", "--tree"])
                == CLIClient.WatchConfig(scope: .tree(12345), label: "tree 12345", lingerRaw: nil)
            let pTreeMixed = CLIClient.parseWatchArgs(["12345", "--label", "x", "--tree", "--linger", "0"])
                == CLIClient.WatchConfig(scope: .tree(12345), label: "x", lingerRaw: "0")
            let pPgid = CLIClient.parseWatchArgs(["--pgid", "54321", "--label", "workers", "--linger", "30s"])
                == CLIClient.WatchConfig(scope: .pgid(54321), label: "workers", lingerRaw: "30s")
            let pPgidLabelFirst = CLIClient.parseWatchArgs(["--label", "grp", "--pgid", "54321"])
                == CLIClient.WatchConfig(scope: .pgid(54321), label: "grp", lingerRaw: nil)

            let rejectConflicts = CLIClient.parseWatchArgs(["--tree", "123", "--pgid", "123"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "123", "--tree"]) == nil
                && CLIClient.parseWatchArgs(["123", "--tree", "--pgid", "456"]) == nil
                && CLIClient.parseWatchArgs(["123", "--pgid", "456"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "456", "123"]) == nil
            let rejectInvalid = CLIClient.parseWatchArgs([]) == nil
                && CLIClient.parseWatchArgs(["--tree"]) == nil
                && CLIClient.parseWatchArgs(["--pgid"]) == nil
                && CLIClient.parseWatchArgs(["0"]) == nil
                && CLIClient.parseWatchArgs(["1"]) == nil
                && CLIClient.parseWatchArgs(["-5"]) == nil
                && CLIClient.parseWatchArgs(["--tree", "0"]) == nil
                && CLIClient.parseWatchArgs(["--tree", "1"]) == nil
                && CLIClient.parseWatchArgs(["--tree", "abc"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "0"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "1"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "-10"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "xyz"]) == nil
                && CLIClient.parseWatchArgs(["123", "456"]) == nil
                && CLIClient.parseWatchArgs(["--tree", "123", "456"]) == nil
                && CLIClient.parseWatchArgs(["--tree", "--tree", "123"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "123", "--pgid", "456"]) == nil
                && CLIClient.parseWatchArgs(["123", "--label"]) == nil
                && CLIClient.parseWatchArgs(["123", "--linger"]) == nil
                && CLIClient.parseWatchArgs(["123", "--unknown"]) == nil
                && CLIClient.parseWatchArgs(["123", "--label", "x", "--label", "y"]) == nil
                && CLIClient.parseWatchArgs(["123", "--linger", "bogus", "--linger", "0"]) == nil
                && CLIClient.parseWatchArgs(["123", "--label", "--tree"]) == nil
                && CLIClient.parseWatchArgs(["--pgid", "123", "--label", "--tree"]) == nil
                && CLIClient.parseWatchArgs(["--pid", "123"]) == nil

            let badLingerExit2 = CLIClient.runWatch(
                config: CLIClient.WatchConfig(scope: .tree(getpid()), label: "bad-linger", lingerRaw: "-5"),
                socketPath: "/nonexistent/staylid.sock",
                launchIfNeeded: false
            ) == 2 && CLIClient.runWatch(
                config: CLIClient.WatchConfig(scope: .pgid(getpgrp()), label: "bad-linger2", lingerRaw: "bogus"),
                socketPath: "/nonexistent/staylid.sock",
                launchIfNeeded: false
            ) == 2

            let rejectSelfTarget = CLIClient.PIDWatcher(getpid()) == nil
                && ProcessScopeWatcher(mode: .tree(getpid())) == nil
                && CLIClient.runWatch(
                    config: CLIClient.WatchConfig(scope: .pid(getpid()), label: "self-pid", lingerRaw: nil),
                    socketPath: "/nonexistent/staylid.sock",
                    launchIfNeeded: false
                ) == 1
                && CLIClient.runWatch(
                    config: CLIClient.WatchConfig(scope: .tree(getpid()), label: "self-tree", lingerRaw: nil),
                    socketPath: "/nonexistent/staylid.sock",
                    launchIfNeeded: false
                ) == 1

            sCheck("Check 23: staylid watch argument parser accepts --tree/--pgid forms, rejects duplicates/conflicts/invalid flags with exit 2 & rejects self-targets",
                   pSingle && pTreeBefore && pTreeAfter && pTreeMixed && pPgid && pPgidLabelFirst
                       && rejectConflicts && rejectInvalid && badLingerExit2 && rejectSelfTarget)
        }

        // 24. Real-process --tree watching: parent-exits-early survival, grandchild chain, post-attach NOTE_FORK discovery, observer exclusion & zero-grace lease release
        do {
            let dir = NSTemporaryDirectory() + "sl24-\(getpid())-\(UUID().uuidString.prefix(6))"
            let sock = dir + "/cli.sock"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let srv = CLIServer(socketPath: sock)
            let stateLock = NSLock()
            var lastLabels: [String] = []
            var lastDisp: CLIServer.LeaseReleaseDisposition = .none
            var lastLingerDeadline: TimeInterval? = nil
            srv.onLeasesChanged = { labels, gen, _, disp, lingerDl in
                stateLock.lock()
                lastLabels = labels; lastDisp = disp; lastLingerDeadline = lingerDl
                stateLock.unlock()
                if !labels.isEmpty { srv.resolvePendingLeases(awake: true, generation: gen) }
            }
            let started = srv.start()
            func waitUntil(_ timeout: TimeInterval = 5.0, _ pred: () -> Bool) -> Bool {
                let dl = Date().addingTimeInterval(timeout)
                while Date() < dl {
                    if pred() { return true }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.015))
                }
                return pred()
            }
            func waitProcessExit(_ proc: Process, timeout: TimeInterval = 5.0) -> Bool {
                guard proc.processIdentifier > 0 else { return true }
                if !waitUntil(timeout, { !proc.isRunning }) {
                    if proc.isRunning { proc.terminate() }
                    _ = waitUntil(2.0) { !proc.isRunning }
                }
                if !proc.isRunning { proc.waitUntilExit() }
                return !proc.isRunning
            }

            // 24a. Parent spawns child, parent exits early, child stays alive -> lease stays held until child exits (0s grace even with --linger 60s)
            var parentEarlyExitOK = false
            do {
                let parentGate = dir + "/p24a.gate"
                let childGate = dir + "/c24a.gate"
                let readyFile = dir + "/r24a.txt"
                let script = """
                import os, subprocess, sys, time
                child_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(childGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                c = subprocess.Popen([sys.executable, "-c", child_code])
                with open(r'\(readyFile).tmp', 'w') as f:
                    f.write(f"{os.getpid()} {c.pid}\\n")
                os.replace(r'\(readyFile).tmp', r'\(readyFile)')
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(parentGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                """
                let parent = Process()
                parent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                parent.arguments = ["-c", script]
                parent.standardOutput = FileHandle.nullDevice
                parent.standardError = FileHandle.nullDevice
                var childPID: pid_t = 0
                do {
                    try parent.run()
                    let ready = waitUntil { FileManager.default.fileExists(atPath: readyFile) }
                    if ready, let txt = try? String(contentsOfFile: readyFile, encoding: .utf8) {
                        let toks = txt.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                        if toks.count == 2, let cp = Int32(toks[1]) { childPID = cp }
                    }
                    var leaseAcquired = false
                    var watchResult: Int32 = -1
                    let watchDone = DispatchSemaphore(value: 0)
                    if started && childPID > 1 {
                        let pPID = parent.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(pPID), label: "tree-reparent", lingerRaw: "60s"),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                onLeaseAcquired: {
                                    stateLock.lock(); leaseAcquired = true; stateLock.unlock()
                                }
                            )
                            stateLock.lock(); watchResult = rc; stateLock.unlock()
                            watchDone.signal()
                        }
                        let gotLease = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseAcquired && srv.snapshotLeases().count == 1
                        }
                        // Parent exits early while child stays alive!
                        FileManager.default.createFile(atPath: parentGate, contents: Data())
                        _ = waitProcessExit(parent)
                        let parentGone = waitUntil { ProcessIdentity.live(parent.processIdentifier) == nil }
                        // Wait > 4 poll intervals to confirm reparented child keeps lease alive!
                        let holdCheckDeadline = Date().addingTimeInterval(0.30)
                        while Date() < holdCheckDeadline {
                            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        }
                        let stillHeldWhileChildAlive = srv.snapshotLeases().count == 1
                            && watchDone.wait(timeout: .now()) == .timedOut
                            && ProcessIdentity.live(childPID) != nil

                        // Now let child exit -> watcher finishes cleanly with 0s grace!
                        FileManager.default.createFile(atPath: childGate, contents: Data())
                        let exitedClean = waitUntil { watchDone.wait(timeout: .now()) == .success }
                        let leaseReleasedZeroGrace = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return srv.snapshotLeases().isEmpty && lastLabels.isEmpty && lastDisp == .none && lastLingerDeadline == nil
                        }
                        stateLock.lock(); let rc = watchResult; stateLock.unlock()
                        parentEarlyExitOK = gotLease && parentGone && stillHeldWhileChildAlive && exitedClean && rc == 0 && leaseReleasedZeroGrace
                    }
                } catch {}
                FileManager.default.createFile(atPath: parentGate, contents: Data())
                FileManager.default.createFile(atPath: childGate, contents: Data())
                _ = waitProcessExit(parent)
            }

            // 24b. Grandchild chain (parent -> child -> grandchild): parent & child exit early, grandchild holds lease until exit
            var grandchildOK = false
            do {
                let pGate = dir + "/p24b.gate"
                let cGate = dir + "/c24b.gate"
                let gGate = dir + "/g24b.gate"
                let readyFile = dir + "/r24b.txt"
                let script = """
                import os, subprocess, sys, time
                gc_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(gGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                child_code = (
                    "import os, subprocess, sys, time\\n"
                    f"g = subprocess.Popen([sys.executable, '-c', {gc_code!r}])\\n"
                    "with open(r'\(readyFile).tmp', 'w') as f:\\n"
                    "    f.write(f'{os.getppid()} {os.getpid()} {g.pid}\\\\n')\\n"
                    "os.replace(r'\(readyFile).tmp', r'\(readyFile)')\\n"
                    "deadline = time.monotonic() + 20\\n"
                    "while not os.path.exists(r'\(cGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                )
                c = subprocess.Popen([sys.executable, "-c", child_code])
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(pGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                """
                let parent = Process()
                parent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                parent.arguments = ["-c", script]
                parent.standardOutput = FileHandle.nullDevice
                parent.standardError = FileHandle.nullDevice
                var childPID: pid_t = 0
                var grandPID: pid_t = 0
                do {
                    try parent.run()
                    let ready = waitUntil { FileManager.default.fileExists(atPath: readyFile) }
                    if ready, let txt = try? String(contentsOfFile: readyFile, encoding: .utf8) {
                        let toks = txt.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                        if toks.count == 3, let cp = Int32(toks[1]), let gp = Int32(toks[2]) {
                            childPID = cp; grandPID = gp
                        }
                    }
                    var leaseAcquired = false
                    var watchResult: Int32 = -1
                    let watchDone = DispatchSemaphore(value: 0)
                    if started && childPID > 1 && grandPID > 1 {
                        let pPID = parent.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(pPID), label: "tree-grandchild", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                onLeaseAcquired: {
                                    stateLock.lock(); leaseAcquired = true; stateLock.unlock()
                                }
                            )
                            stateLock.lock(); watchResult = rc; stateLock.unlock()
                            watchDone.signal()
                        }
                        let gotLease = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseAcquired && srv.snapshotLeases().count == 1
                        }
                        // Exit parent first, then child; grandchild stays alive
                        FileManager.default.createFile(atPath: pGate, contents: Data())
                        _ = waitProcessExit(parent)
                        FileManager.default.createFile(atPath: cGate, contents: Data())
                        let parentAndChildGone = waitUntil {
                            ProcessIdentity.live(parent.processIdentifier) == nil && ProcessIdentity.live(childPID) == nil
                        }
                        let holdCheckDeadline = Date().addingTimeInterval(0.25)
                        while Date() < holdCheckDeadline {
                            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        }
                        let heldForGrandchild = srv.snapshotLeases().count == 1
                            && watchDone.wait(timeout: .now()) == .timedOut
                            && ProcessIdentity.live(grandPID) != nil

                        // Release grandchild -> lease ends cleanly with 0s grace
                        FileManager.default.createFile(atPath: gGate, contents: Data())
                        let finished = waitUntil { watchDone.wait(timeout: .now()) == .success }
                        let released = waitUntil { srv.snapshotLeases().isEmpty }
                        stateLock.lock(); let rc = watchResult; stateLock.unlock()
                        grandchildOK = gotLease && parentAndChildGone && heldForGrandchild && finished && rc == 0 && released
                    }
                } catch {}
                FileManager.default.createFile(atPath: pGate, contents: Data())
                FileManager.default.createFile(atPath: cGate, contents: Data())
                FileManager.default.createFile(atPath: gGate, contents: Data())
                _ = waitProcessExit(parent)
            }

            // 24c. Post-attach NOTE_FORK discovery: child is spawned ONLY AFTER watcher admission, then parent exits and reparented child keeps lease
            var postAttachForkOK = false
            do {
                let forkGate = dir + "/f24c.gate"
                let parentExitGate = dir + "/p24c.gate"
                let childGate = dir + "/c24c.gate"
                let childReady = dir + "/r24c.txt"
                let script = """
                import os, subprocess, sys, time
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(forkGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                child_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(childGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                c = subprocess.Popen([sys.executable, "-c", child_code])
                with open(r'\(childReady).tmp', 'w') as f:
                    f.write(f"{c.pid}\\n")
                os.replace(r'\(childReady).tmp', r'\(childReady)')
                while not os.path.exists(r'\(parentExitGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                """
                let parent = Process()
                parent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                parent.arguments = ["-c", script]
                parent.standardOutput = FileHandle.nullDevice
                parent.standardError = FileHandle.nullDevice
                var childPID: pid_t = 0
                do {
                    try parent.run()
                    var leaseAcquired = false
                    var watchResult: Int32 = -1
                    var attached24c = Set<pid_t>()
                    let watchDone = DispatchSemaphore(value: 0)
                    if started {
                        let pPID = parent.processIdentifier
                        var hooks24c = ProcessScopeWatcher.Hooks.live
                        hooks24c.onProcessAttached = { pid in
                            stateLock.lock(); attached24c.insert(pid); stateLock.unlock()
                        }
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(pPID), label: "tree-postfork", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                hooks: hooks24c,
                                onLeaseAcquired: {
                                    stateLock.lock(); leaseAcquired = true; stateLock.unlock()
                                }
                            )
                            stateLock.lock(); watchResult = rc; stateLock.unlock()
                            watchDone.signal()
                        }
                        let gotLease = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseAcquired && srv.snapshotLeases().count == 1
                        }
                        // Trigger fork ONLY AFTER watcher admission
                        FileManager.default.createFile(atPath: forkGate, contents: Data())
                        let ready = waitUntil { FileManager.default.fileExists(atPath: childReady) }
                        if ready, let txt = try? String(contentsOfFile: childReady, encoding: .utf8),
                           let cp = Int32(txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            childPID = cp
                        }
                        // Gate parent exit strictly on confirmed attachment of childPID (no timing sleep)
                        let childAttached = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return childPID > 1 && attached24c.contains(childPID)
                        }
                        // Now parent exits; observed reparented child must keep lease alive!
                        FileManager.default.createFile(atPath: parentExitGate, contents: Data())
                        _ = waitProcessExit(parent)
                        let parentGone = waitUntil { ProcessIdentity.live(parent.processIdentifier) == nil }
                        let holdDeadline = Date().addingTimeInterval(0.25)
                        while Date() < holdDeadline {
                            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        }
                        let heldForPostForkChild = srv.snapshotLeases().count == 1
                            && watchDone.wait(timeout: .now()) == .timedOut
                            && childPID > 1 && ProcessIdentity.live(childPID) != nil

                        FileManager.default.createFile(atPath: childGate, contents: Data())
                        let finished = waitUntil { watchDone.wait(timeout: .now()) == .success }
                        let released = waitUntil { srv.snapshotLeases().isEmpty }
                        stateLock.lock(); let rc = watchResult; stateLock.unlock()
                        postAttachForkOK = gotLease && ready && childAttached && parentGone && heldForPostForkChild && finished && rc == 0 && released
                    }
                } catch {}
                FileManager.default.createFile(atPath: forkGate, contents: Data())
                FileManager.default.createFile(atPath: parentExitGate, contents: Data())
                FileManager.default.createFile(atPath: childGate, contents: Data())
                _ = waitProcessExit(parent)
            }

            // 24d. Tree containing the observing CLI (getpid()) ignores observer and exits cleanly when workers exit
            var treeIgnoresObserverOK = false
            do {
                let uid = getuid()
                let selfPID = getpid()
                let rootID = ProcessIdentity(uid: uid, pid: 4100, birthSec: 10, birthUsec: 1)
                let workerID = ProcessIdentity(uid: uid, pid: 4101, birthSec: 11, birthUsec: 2)
                let selfID = ProcessIdentity(uid: uid, pid: selfPID, birthSec: 12, birthUsec: 3)
                var rootAlive = true
                var workerAlive = true
                let hooks = ProcessScopeWatcher.Hooks(
                    probeProcess: { pid in
                        switch pid {
                        case 4100: return rootAlive ? ProcessBSDInfo(identity: rootID, ppid: 1, pgid: 4100) : nil
                        case 4101: return workerAlive ? ProcessBSDInfo(identity: workerID, ppid: rootAlive ? 4100 : 1, pgid: 4100) : nil
                        case selfPID: return ProcessBSDInfo(identity: selfID, ppid: rootAlive ? 4100 : 1, pgid: 4100)
                        default: return nil
                        }
                    },
                    listChildPIDs: { ppid in ppid == 4100 ? .pids([selfPID, 4101]) : .pids([]) },
                    listPgrpPIDs: { _ in .pids([]) },
                    selfUID: { uid },
                    registerProcKnote: { _, _, _ in 0 }
                )
                if let w = ProcessScopeWatcher(mode: .tree(4100), pollIntervalMs: 20, hooks: hooks) {
                    let excludedSelf = w.trackedPIDs == Set([4100, 4101]) && !w.trackedPIDs.contains(selfPID)
                    rootAlive = false
                    workerAlive = false
                    w.pollOnce()
                    treeIgnoresObserverOK = excludedSelf && w.trackedPIDs.isEmpty
                    w.close()
                }
            }

            // 24e. Unseen immediate double-fork/detachment boundary:
            //   After watcher admission, root spawns an intermediate child that immediately forks a detached grandchild
            //   and exits before the watcher's next child scan runs. Once root exits, the watch ends cleanly (0s grace)
            //   while the unseen detached grandchild (ppid == 1) remains alive until its own gate opens.
            var unseenDoubleForkOK = false
            do {
                let forkGate = dir + "/f24e.gate"
                let rootExitGate = dir + "/p24e.gate"
                let grandGate = dir + "/g24e.gate"
                let grandReady = dir + "/r24e_grand.txt"
                let forkDone = dir + "/r24e_done.txt"
                let script = """
                import os, subprocess, sys, time
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(forkGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                gc_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(grandGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                inter_code = (
                    "import os, subprocess, sys\\n"
                    f"g = subprocess.Popen([sys.executable, '-c', {gc_code!r}], start_new_session=True)\\n"
                    "with open(r'\(grandReady).tmp', 'w') as f: f.write(f'{g.pid}\\\\n')\\n"
                    "os.replace(r'\(grandReady).tmp', r'\(grandReady)')\\n"
                )
                inter = subprocess.Popen([sys.executable, "-c", inter_code])
                inter.wait()
                with open(r'\(forkDone).tmp', 'w') as f:
                    f.write("done\\n")
                os.replace(r'\(forkDone).tmp', r'\(forkDone)')
                while not os.path.exists(r'\(rootExitGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                """
                let root = Process()
                root.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                root.arguments = ["-c", script]
                root.standardOutput = FileHandle.nullDevice
                root.standardError = FileHandle.nullDevice
                let scanCond = NSCondition()
                var blockPostForkScans = false
                var grandPID: pid_t = 0
                defer {
                    scanCond.lock()
                    blockPostForkScans = false
                    scanCond.broadcast()
                    scanCond.unlock()
                }
                do {
                    try root.run()
                    var leaseAcquired = false
                    var watchResult: Int32 = -1
                    var attached24e = Set<pid_t>()
                    let watchDone = DispatchSemaphore(value: 0)
                    if started {
                        let rPID = root.processIdentifier
                        var hooks24e = ProcessScopeWatcher.Hooks.live
                        hooks24e.onProcessAttached = { pid in
                            stateLock.lock(); attached24e.insert(pid); stateLock.unlock()
                        }
                        hooks24e.listChildPIDs = { parentPID in
                            scanCond.lock()
                            defer { scanCond.unlock() }
                            let waitDeadline = Date().addingTimeInterval(5.0)
                            while blockPostForkScans && Date() < waitDeadline {
                                scanCond.wait(until: waitDeadline)
                            }
                            return ProcessScopeWatcher.listPIDs(target: parentPID, using: proc_listchildpids)
                        }
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(rPID), label: "tree-doublefork", lingerRaw: "60s"),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                hooks: hooks24e,
                                onLeaseAcquired: {
                                    stateLock.lock(); leaseAcquired = true; stateLock.unlock()
                                }
                            )
                            stateLock.lock(); watchResult = rc; stateLock.unlock()
                            watchDone.signal()
                        }
                        let gotLease = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseAcquired && srv.snapshotLeases().count == 1
                        }
                        // Hold child scans across the immediate double-fork so intermediate exits & is reaped before discovery
                        scanCond.lock(); blockPostForkScans = true; scanCond.unlock()
                        FileManager.default.createFile(atPath: forkGate, contents: Data())
                        let doubleForked = waitUntil {
                            FileManager.default.fileExists(atPath: forkDone)
                                && FileManager.default.fileExists(atPath: grandReady)
                        }
                        if doubleForked, let txt = try? String(contentsOfFile: grandReady, encoding: .utf8),
                           let gp = Int32(txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            grandPID = gp
                        }
                        let grandOrphaned = waitUntil {
                            grandPID > 1 && ProcessBSDInfo.live(grandPID)?.ppid == 1
                        }
                        // Unblock watcher scans now that intermediate is gone and detached grandchild has ppid == 1
                        scanCond.lock(); blockPostForkScans = false; scanCond.broadcast(); scanCond.unlock()
                        FileManager.default.createFile(atPath: rootExitGate, contents: Data())
                        _ = waitProcessExit(root)
                        let finishedWhileGrandAlive = waitUntil { watchDone.wait(timeout: .now()) == .success }
                        let grandStillAliveAfterWatch = grandPID > 1 && ProcessIdentity.live(grandPID) != nil
                        let leaseReleasedZeroGrace = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return srv.snapshotLeases().isEmpty && lastLabels.isEmpty && lastDisp == .none && lastLingerDeadline == nil
                        }
                        stateLock.lock()
                        let rc = watchResult
                        let grandNeverTracked = !attached24e.contains(grandPID)
                        stateLock.unlock()
                        unseenDoubleForkOK = gotLease && doubleForked && grandOrphaned && grandNeverTracked
                            && finishedWhileGrandAlive && grandStillAliveAfterWatch && rc == 0 && leaseReleasedZeroGrace
                    }
                } catch {}
                FileManager.default.createFile(atPath: forkGate, contents: Data())
                FileManager.default.createFile(atPath: rootExitGate, contents: Data())
                FileManager.default.createFile(atPath: grandGate, contents: Data())
                _ = waitProcessExit(root)
                if grandPID > 1 {
                    _ = waitUntil(3.0) { ProcessIdentity.live(grandPID) == nil }
                }
            }

            srv.stop()
            sCheck("Check 24: Real-process --tree survives reparenting, tracks grandchild & post-attach forks, covers unseen double-fork boundary, ignores observer & releases with 0s grace",
                   started && parentEarlyExitOK && grandchildOK && postAttachForkOK && treeIgnoresObserverOK && unseenDoubleForkOK)
        }

        // 25. --tree identity/reused-PID/cross-UID rejection, Darwin zero-with-errno listPIDs, 256/257 cap, kqueue errors, HOLD2 WATCH / COVERAGE_INCOMPLETE wire handshake & CANCELLED teardown
        do {
            // 25a. Deterministic ProcessIdentity, mismatched-ppid, cross-UID, post-attach race, dead-root reuse & kqueue attach/detach/ESRCH failures
            var identitySecurityOK = false
            do {
                let uid = getuid()
                let rootID = ProcessIdentity(uid: uid, pid: 1000, birthSec: 100, birthUsec: 1)
                let rootReusedID = ProcessIdentity(uid: uid, pid: 1000, birthSec: 200, birthUsec: 9)
                let childID = ProcessIdentity(uid: uid, pid: 1001, birthSec: 101, birthUsec: 2)
                let unrelatedID = ProcessIdentity(uid: uid, pid: 1002, birthSec: 102, birthUsec: 3)
                let otherUIDID = ProcessIdentity(uid: uid + 1, pid: 1003, birthSec: 103, birthUsec: 4)
                let recycledChildID = ProcessIdentity(uid: uid, pid: 1005, birthSec: 205, birthUsec: 6)

                var rootAlive = true
                var rootRecycled = false
                var childAlive = true
                var raceProbeCount = 0
                var scannedRootAfterRecycle = false

                let hooks = ProcessScopeWatcher.Hooks(
                    probeProcess: { pid in
                        switch pid {
                        case 1000:
                            if rootAlive { return ProcessBSDInfo(identity: rootID, ppid: 1, pgid: 1000) }
                            if rootRecycled { return ProcessBSDInfo(identity: rootReusedID, ppid: 1, pgid: 1000) }
                            return nil
                        case 1001:
                            return childAlive ? ProcessBSDInfo(identity: childID, ppid: rootAlive ? 1000 : 1, pgid: 1000) : nil
                        case 1002:
                            return ProcessBSDInfo(identity: unrelatedID, ppid: 9999, pgid: 9999) // mismatched ppid!
                        case 1003:
                            return ProcessBSDInfo(identity: otherUIDID, ppid: 1000, pgid: 1000) // different UID!
                        case 1004:
                            raceProbeCount += 1
                            // Every probe returns a fresh birthUsec so pre-attach and post-attach identities always diverge (PID recycled mid-attach!)
                            let changingID = ProcessIdentity(uid: uid, pid: 1004, birthSec: 104, birthUsec: UInt64(raceProbeCount))
                            return ProcessBSDInfo(identity: changingID, ppid: 1000, pgid: 1000)
                        case 1005:
                            return rootRecycled ? ProcessBSDInfo(identity: recycledChildID, ppid: 1000, pgid: 1000) : nil
                        default:
                            return nil
                        }
                    },
                    listChildPIDs: { ppid in
                        if ppid == 1000 {
                            if rootRecycled {
                                scannedRootAfterRecycle = true
                                return .pids([1005])
                            }
                            return .pids([1001, 1002, 1003, 1004])
                        }
                        return .pids([])
                    },
                    listPgrpPIDs: { _ in .pids([]) },
                    selfUID: { uid },
                    registerProcKnote: { _, _, _ in 0 }
                )

                var baseIdentityOK = false
                if let w = ProcessScopeWatcher(mode: .tree(1000), maxTrackedPIDs: 256, pollIntervalMs: 20, hooks: hooks) {
                    let initialExact = w.trackedPIDs == Set([1000, 1001]) && !w.coverageIncomplete
                    // Root dies and numeric PID 1000 is recycled by an unrelated process with child 1005!
                    rootAlive = false
                    rootRecycled = true
                    w.pollOnce()
                    let rootRetiredChildKept = w.trackedPIDs == Set([1001]) && !scannedRootAfterRecycle
                    w.pollOnce()
                    let neverRediscoveredRoot = w.trackedPIDs == Set([1001]) && !scannedRootAfterRecycle
                    // Original child exits -> empty!
                    childAlive = false
                    w.pollOnce()
                    let drainedCleanly = w.trackedPIDs.isEmpty && !scannedRootAfterRecycle
                    w.close()
                    baseIdentityOK = initialExact && rootRetiredChildKept && neverRediscoveredRoot && drainedCleanly && !w.isOpen
                }

                // ESRCH with still-live identity must mark coverageIncomplete; ESRCH with exited identity is a normal race
                var esrchLiveOK = false
                do {
                    let rID = ProcessIdentity(uid: uid, pid: 1100, birthSec: 10, birthUsec: 1)
                    let cID = ProcessIdentity(uid: uid, pid: 1101, birthSec: 11, birthUsec: 2)
                    let h = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == 1100 { return ProcessBSDInfo(identity: rID, ppid: 1, pgid: 1100) }
                            if pid == 1101 { return ProcessBSDInfo(identity: cID, ppid: 1100, pgid: 1100) }
                            return nil
                        },
                        listChildPIDs: { ppid in ppid == 1100 ? .pids([1101]) : .pids([]) },
                        listPgrpPIDs: { _ in .pids([]) },
                        selfUID: { uid },
                        registerProcKnote: { _, pid, _ in pid == 1101 ? ESRCH : 0 }
                    )
                    if let w = ProcessScopeWatcher(mode: .tree(1100), hooks: h) {
                        esrchLiveOK = w.coverageIncomplete && w.trackedPIDs == Set([1100])
                        w.close()
                    }
                }
                var esrchGoneOK = false
                do {
                    let rID = ProcessIdentity(uid: uid, pid: 1110, birthSec: 10, birthUsec: 1)
                    let cID = ProcessIdentity(uid: uid, pid: 1111, birthSec: 11, birthUsec: 2)
                    var cAlive = true
                    let h = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == 1110 { return ProcessBSDInfo(identity: rID, ppid: 1, pgid: 1110) }
                            if pid == 1111 { return cAlive ? ProcessBSDInfo(identity: cID, ppid: 1110, pgid: 1110) : nil }
                            return nil
                        },
                        listChildPIDs: { ppid in ppid == 1110 ? .pids([1111]) : .pids([]) },
                        listPgrpPIDs: { _ in .pids([]) },
                        selfUID: { uid },
                        registerProcKnote: { _, pid, _ in
                            if pid == 1111 { cAlive = false; return ESRCH }
                            return 0
                        }
                    )
                    if let w = ProcessScopeWatcher(mode: .tree(1110), hooks: h) {
                        esrchGoneOK = !w.coverageIncomplete && w.trackedPIDs == Set([1110])
                        w.close()
                    }
                }

                // Initial root attach failure & initial PGID list failure emit diagnostic via initializer callback and return nil
                var initRootFailDiag: String? = nil
                let rootFailHooks = ProcessScopeWatcher.Hooks(
                    probeProcess: { pid in pid == 1120 ? ProcessBSDInfo(identity: ProcessIdentity(uid: uid, pid: 1120, birthSec: 1, birthUsec: 1), ppid: 1, pgid: 1120) : nil },
                    listChildPIDs: { _ in .pids([]) },
                    listPgrpPIDs: { _ in .pids([]) },
                    selfUID: { uid },
                    registerProcKnote: { _, _, _ in EPERM }
                )
                let rootFailNil = ProcessScopeWatcher(mode: .tree(1120), hooks: rootFailHooks, onCoverageIncomplete: { initRootFailDiag = $0 }) == nil

                var initPGIDFailDiag: String? = nil
                let pgidFailHooks = ProcessScopeWatcher.Hooks(
                    probeProcess: { _ in nil },
                    listChildPIDs: { _ in .pids([]) },
                    listPgrpPIDs: { _ in .error(EPERM) },
                    selfUID: { uid },
                    registerProcKnote: { _, _, _ in 0 }
                )
                let pgidFailNil = ProcessScopeWatcher(mode: .pgid(1121), hooks: pgidFailHooks, onCoverageIncomplete: { initPGIDFailDiag = $0 }) == nil

                // deleteKnote failure sets failed = true, blocks further registerKnote & makes wait() return .error
                var detachFailOK = false
                do {
                    let rID = ProcessIdentity(uid: uid, pid: 1130, birthSec: 10, birthUsec: 1)
                    let cID = ProcessIdentity(uid: uid, pid: 1131, birthSec: 11, birthUsec: 2)
                    var cAlive = true
                    var regCallsAfterFail = 0
                    var failTriggered = false
                    let h = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == 1130 { return ProcessBSDInfo(identity: rID, ppid: 1, pgid: 1130) }
                            if pid == 1131 { return cAlive ? ProcessBSDInfo(identity: cID, ppid: 1130, pgid: 1130) : nil }
                            return nil
                        },
                        listChildPIDs: { ppid in ppid == 1130 ? .pids([1131]) : .pids([]) },
                        listPgrpPIDs: { _ in .pids([]) },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in
                            if failTriggered { regCallsAfterFail += 1 }
                            return 0
                        },
                        deleteProcKnote: { _, pid in
                            if pid == 1131 { failTriggered = true; return EIO }
                            return 0
                        }
                    )
                    if let w = ProcessScopeWatcher(mode: .tree(1130), hooks: h) {
                        cAlive = false
                        w.pollOnce()
                        let outcome = w.wait()
                        detachFailOK = w.failed && w.coverageIncomplete && outcome == .error && regCallsAfterFail == 0
                        w.close()
                    }
                }

                // Synthetic 256/257 boundary: admits 256 validated entries cleanly, warns exactly once on 257th even after repeated over-cap rescans
                var cap256BoundaryOK = false
                do {
                    let rootPID: pid_t = 5000
                    var childCount = 255 // 1 root + 255 children = 256
                    var warnCount = 0
                    let h = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == rootPID {
                                return ProcessBSDInfo(identity: ProcessIdentity(uid: uid, pid: rootPID, birthSec: 1, birthUsec: 1), ppid: 1, pgid: rootPID)
                            }
                            if pid > rootPID && pid <= rootPID + pid_t(childCount) {
                                return ProcessBSDInfo(identity: ProcessIdentity(uid: uid, pid: pid, birthSec: 2, birthUsec: UInt64(pid)), ppid: rootPID, pgid: rootPID)
                            }
                            return nil
                        },
                        listChildPIDs: { ppid in
                            guard ppid == rootPID else { return .pids([]) }
                            return .pids((1...childCount).map { rootPID + pid_t($0) })
                        },
                        listPgrpPIDs: { _ in .pids([]) },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in 0 }
                    )
                    if let w = ProcessScopeWatcher(mode: .tree(rootPID), hooks: h, onCoverageIncomplete: { _ in warnCount += 1 }) {
                        let exact256Clean = w.trackedCount == 256 && !w.coverageIncomplete && warnCount == 0
                        childCount = 256 // 257th eligible process
                        w.pollOnce()
                        w.pollOnce()
                        w.pollOnce()
                        cap256BoundaryOK = exact256Clean && w.trackedCount == 256 && w.coverageIncomplete && warnCount == 1
                        w.close()
                    }
                }

                // Darwin listPIDs zero-with-errno fixtures
                let listZeroEpermOK: Bool = {
                    if case .error(let e) = ProcessScopeWatcher.listPIDs(target: 100, initialCapacity: 4, maxCapacity: 16, using: { _, _, _ in errno = EPERM; return 0 }) {
                        return e == EPERM
                    }
                    return false
                }()
                let listZeroEnomemThenSuccessOK: Bool = {
                    var calls = 0
                    let res = ProcessScopeWatcher.listPIDs(target: 100, initialCapacity: 1, maxCapacity: 8, using: { _, raw, byteSize in
                        calls += 1
                        if calls == 1 { errno = ENOMEM; return 0 }
                        if byteSize >= Int32(MemoryLayout<pid_t>.stride * 2), let ptr = raw?.assumingMemoryBound(to: pid_t.self) {
                            ptr[0] = 777
                            return 1
                        }
                        errno = ENOMEM
                        return 0
                    })
                    if case .pids(let pids) = res { return calls == 2 && pids == [777] }
                    return false
                }()
                let listPersistentEnomemOK: Bool = {
                    if case .error(let e) = ProcessScopeWatcher.listPIDs(target: 100, initialCapacity: 1, maxCapacity: 4, using: { _, _, _ in errno = ENOMEM; return 0 }) {
                        return e == ENOMEM
                    }
                    return false
                }()
                let listPersistentEintrOK: Bool = {
                    var calls = 0
                    if case .error(let e) = ProcessScopeWatcher.listPIDs(target: 100, initialCapacity: 4, maxCapacity: 16, using: { _, _, _ in calls += 1; errno = EINTR; return 0 }) {
                        return e == EINTR && calls == 8
                    }
                    return false
                }()
                let listZeroClearErrnoOK: Bool = {
                    errno = EPERM // stale errno before call must be cleared
                    if case .pids(let pids) = ProcessScopeWatcher.listPIDs(target: 100, initialCapacity: 4, maxCapacity: 16, using: { _, _, _ in return 0 }) {
                        return pids.isEmpty
                    }
                    return false
                }()

                // Tree proc_listchildpids error sets coverageIncomplete with proc_listchildpids diagnostic
                var errFlagOK = false
                do {
                    let errHooks = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in pid == 2000 ? ProcessBSDInfo(identity: ProcessIdentity(uid: uid, pid: 2000, birthSec: 1, birthUsec: 1), ppid: 1, pgid: 2000) : nil },
                        listChildPIDs: { _ in .error(EPERM) },
                        listPgrpPIDs: { _ in .error(EPERM) },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in 0 }
                    )
                    if let wErr = ProcessScopeWatcher(mode: .tree(2000), hooks: errHooks) {
                        errFlagOK = wErr.coverageIncomplete && (wErr.coverageIncompleteReason?.contains("proc_listchildpids") == true)
                        wErr.close()
                    }
                }

                identitySecurityOK = baseIdentityOK && esrchLiveOK && esrchGoneOK
                    && rootFailNil && (initRootFailDiag?.contains("kqueue attach failed") == true)
                    && pgidFailNil && (initPGIDFailDiag?.contains("proc_listpgrppids") == true)
                    && errFlagOK && detachFailOK && cap256BoundaryOK
                    && listZeroEpermOK && listZeroEnomemThenSuccessOK && listPersistentEnomemOK && listPersistentEintrOK && listZeroClearErrnoOK
            }

            // 25b. Real-process small-cap initial HOLD2 WATCH 1 snapshot, late COVERAGE_INCOMPLETE handshake over real STATUS JSON + LEASE_LIST JSON, old-peer/delivery failure & CANCELLED teardown
            var capAndStatusOK = false
            do {
                let defaultCap256 = ProcessScopeWatcher.defaultMaxTrackedPIDs == 256
                let dir = NSTemporaryDirectory() + "sl25-\(getpid())-\(UUID().uuidString.prefix(6))"
                let sock = dir + "/cli.sock"
                defer { try? FileManager.default.removeItem(atPath: dir) }
                let srv = CLIServer(socketPath: sock)
                let srvStateLock = NSLock()
                var srvEmptyCallbacks = 0
                var srvLastEmptyDisp: CLIServer.LeaseReleaseDisposition = .none
                var srvLastEmptyLinger: TimeInterval? = nil
                srv.onLeasesChanged = { labels, gen, _, disp, lingerDl in
                    if labels.isEmpty {
                        srvStateLock.lock()
                        srvEmptyCallbacks += 1
                        srvLastEmptyDisp = disp
                        srvLastEmptyLinger = lingerDl
                        srvStateLock.unlock()
                    } else {
                        srv.resolvePendingLeases(awake: true, generation: gen)
                    }
                }
                srv.onCommand = { cmd, reply in
                    if cmd == "STATUS JSON" {
                        let snap = srv.snapshotStatusLeases()
                        var st = StayLidState(); st.isOn = !snap.leases.isEmpty; st.cliLeaseCount = snap.leases.count
                        reply(StatusJSONBuilder.encode(state: st, leases: snap.leases, admissionGeneration: snap.generation, confirmedAC: true, version: "1.4.0"))
                    } else {
                        reply("ERR unknown")
                    }
                }
                let started = srv.start()
                func waitUntil(_ timeout: TimeInterval = 5.0, _ pred: () -> Bool) -> Bool {
                    let dl = Date().addingTimeInterval(timeout)
                    while Date() < dl {
                        if pred() { return true }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.015))
                    }
                    return pred()
                }
                func waitProcessExit(_ proc: Process, timeout: TimeInterval = 5.0) {
                    guard proc.processIdentifier > 0 else { return }
                    if !waitUntil(timeout, { !proc.isRunning }) {
                        if proc.isRunning { proc.terminate() }
                        _ = waitUntil(2.0) { !proc.isRunning }
                    }
                    if !proc.isRunning { proc.waitUntilExit() }
                }
                let querySocket: (String, String) -> String? = { path, cmd in
                    guard let fd = CLIClient.connect(socketPath: path) else { return nil }
                    defer { Darwin.close(fd) }
                    guard CLIProtocol.writeLine(fd: fd, cmd, timeoutMs: 1000) else { return nil }
                    return CLIProtocol.readLine(fd: fd, timeoutMs: 2000)
                }
                func querySocketFromMain(_ path: String, _ cmd: String) -> String? {
                    let lock = NSLock()
                    var done = false
                    var result: String? = nil
                    DispatchQueue.global(qos: .userInitiated).async {
                        let r = querySocket(path, cmd)
                        lock.lock(); result = r; done = true; lock.unlock()
                    }
                    _ = waitUntil(3.0) {
                        lock.lock(); defer { lock.unlock() }
                        return done
                    }
                    lock.lock(); defer { lock.unlock() }
                    return result
                }
                let parseStatusIncomplete: (String?) -> (top: Bool, firstLease: Bool)? = { raw in
                    guard let raw = raw, let data = raw.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let top = obj["coverage_incomplete"] as? Bool,
                          let leases = obj["leases"] as? [[String: Any]], let first = leases.first else { return nil }
                    return (top, (first["coverage_incomplete"] as? Bool) == true)
                }
                let parseListIncomplete: (String?) -> Bool? = { raw in
                    guard let raw = raw, let data = raw.data(using: .utf8),
                          let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                          let first = arr.first else { return nil }
                    return (first["coverage_incomplete"] as? Bool) == true
                }

                // Part 1: Initial partial coverage advertised in HOLD2 WATCH 1 -> visible on the VERY FIRST admitted STATUS JSON & LEASE_LIST JSON
                let gate = dir + "/g25.gate"
                let ready = dir + "/r25.txt"
                let script = """
                import os, subprocess, sys, time
                child_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(gate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                kids = [subprocess.Popen([sys.executable, "-c", child_code]) for _ in range(4)]
                with open(r'\(ready).tmp', 'w') as f:
                    f.write(" ".join(str(k.pid) for k in kids) + "\\n")
                os.replace(r'\(ready).tmp', r'\(ready)')
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(gate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                for k in kids:
                    k.wait()
                """
                let parent = Process()
                parent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                parent.arguments = ["-c", script]
                parent.standardOutput = FileHandle.nullDevice
                parent.standardError = FileHandle.nullDevice
                var initialPartialOK = false
                do {
                    try parent.run()
                    let isReady = waitUntil { FileManager.default.fileExists(atPath: ready) }
                    var bufferGrowthOK = false
                    var overflowDetectsError = false
                    if isReady {
                        if case .pids(let grown) = ProcessScopeWatcher.listPIDs(target: parent.processIdentifier, initialCapacity: 1, maxCapacity: 64, using: proc_listchildpids) {
                            bufferGrowthOK = grown.count == 4
                        }
                        if case .error(let err) = ProcessScopeWatcher.listPIDs(target: parent.processIdentifier, initialCapacity: 1, maxCapacity: 2, using: proc_listchildpids) {
                            overflowDetectsError = (err == EOVERFLOW)
                        }
                    }

                    let warnLock = NSLock()
                    var warnCount = 0
                    var watchRC: Int32 = -1
                    var firstSnapshotOK = false
                    let doneSem = DispatchSemaphore(value: 0)
                    if started && isReady {
                        let pPID = parent.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(pPID), label: "cap-tree", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                maxTrackedPIDs: 3,
                                pollIntervalMs: 40,
                                onLeaseAcquired: {
                                    // Query live STATUS JSON and LEASE_LIST JSON immediately on admission!
                                    let st = parseStatusIncomplete(querySocket(sock, "STATUS JSON"))
                                    let ls = parseListIncomplete(querySocket(sock, "LEASE_LIST JSON"))
                                    let ok = (st?.top == true) && (st?.firstLease == true) && (ls == true)
                                    warnLock.lock(); firstSnapshotOK = ok; warnLock.unlock()
                                },
                                onCoverageWarning: { _ in
                                    warnLock.lock(); warnCount += 1; warnLock.unlock()
                                }
                            )
                            warnLock.lock(); watchRC = rc; warnLock.unlock()
                            doneSem.signal()
                        }

                        let acquiredFirst = waitUntil {
                            warnLock.lock(); defer { warnLock.unlock() }
                            return firstSnapshotOK
                        }
                        FileManager.default.createFile(atPath: gate, contents: Data())
                        waitProcessExit(parent)
                        let watchDone = waitUntil { doneSem.wait(timeout: .now()) == .success }
                        let leaseCleaned = waitUntil { srv.snapshotLeases().isEmpty }
                        warnLock.lock(); let wc = warnCount; let rc = watchRC; warnLock.unlock()
                        initialPartialOK = bufferGrowthOK && overflowDetectsError && acquiredFirst && wc == 1 && watchDone && rc == 0 && leaseCleaned
                    }
                } catch {}
                FileManager.default.createFile(atPath: gate, contents: Data())
                waitProcessExit(parent)

                // Part 2: Late coverage_incomplete reporting via live STATUS JSON & LEASE_LIST JSON requests
                var lateReportOK = false
                do {
                    let spawnGate = dir + "/s25late.gate"
                    let exitGate = dir + "/e25late.gate"
                    let spawnedReady = dir + "/r25late.txt"
                    let lateScript = """
                    import os, subprocess, sys, time
                    deadline = time.monotonic() + 20
                    while not os.path.exists(r'\(spawnGate)') and time.monotonic() < deadline:
                        time.sleep(0.02)
                    child_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(exitGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                    kids = [subprocess.Popen([sys.executable, "-c", child_code]) for _ in range(2)]
                    with open(r'\(spawnedReady).tmp', 'w') as f:
                        f.write(" ".join(str(k.pid) for k in kids) + "\\n")
                    os.replace(r'\(spawnedReady).tmp', r'\(spawnedReady)')
                    while not os.path.exists(r'\(exitGate)') and time.monotonic() < deadline:
                        time.sleep(0.02)
                    for k in kids:
                        k.wait()
                    """
                    let lateParent = Process()
                    lateParent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    lateParent.arguments = ["-c", lateScript]
                    lateParent.standardOutput = FileHandle.nullDevice
                    lateParent.standardError = FileHandle.nullDevice
                    do {
                        try lateParent.run()
                        let lock = NSLock()
                        var acquired = false
                        var warnCount = 0
                        var rcVal: Int32 = -1
                        let done = DispatchSemaphore(value: 0)
                        let lpPID = lateParent.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(lpPID), label: "late-cap", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                maxTrackedPIDs: 2,
                                pollIntervalMs: 40,
                                onLeaseAcquired: { lock.lock(); acquired = true; lock.unlock() },
                                onCoverageWarning: { _ in lock.lock(); warnCount += 1; lock.unlock() }
                            )
                            lock.lock(); rcVal = rc; lock.unlock()
                            done.signal()
                        }
                        let gotLease = waitUntil { lock.lock(); defer { lock.unlock() }; return acquired }
                        let initClean = {
                            let st = parseStatusIncomplete(querySocketFromMain(sock, "STATUS JSON"))
                            let ls = parseListIncomplete(querySocketFromMain(sock, "LEASE_LIST JSON"))
                            return st?.top == false && st?.firstLease == false && ls == false
                        }()
                        // Now spawn 2 children (parent + 2 children = 3 > cap 2) -> late COVERAGE_INCOMPLETE handshake!
                        FileManager.default.createFile(atPath: spawnGate, contents: Data())
                        let spawned = waitUntil { FileManager.default.fileExists(atPath: spawnedReady) }
                        let lateVisibleOverSocket = waitUntil {
                            let st = parseStatusIncomplete(querySocketFromMain(sock, "STATUS JSON"))
                            let ls = parseListIncomplete(querySocketFromMain(sock, "LEASE_LIST JSON"))
                            return st?.top == true && st?.firstLease == true && ls == true
                        }
                        FileManager.default.createFile(atPath: exitGate, contents: Data())
                        waitProcessExit(lateParent)
                        let finished = waitUntil { done.wait(timeout: .now()) == .success }
                        let cleaned = waitUntil { srv.snapshotLeases().isEmpty }
                        lock.lock(); let wc = warnCount; let rc = rcVal; lock.unlock()
                        lateReportOK = gotLease && initClean && spawned && lateVisibleOverSocket && wc == 1 && finished && rc == 0 && cleaned
                    } catch {}
                    FileManager.default.createFile(atPath: spawnGate, contents: Data())
                    FileManager.default.createFile(atPath: exitGate, contents: Data())
                    waitProcessExit(lateParent)
                }

                // Part 3: Old-peer rejection (ERR usage on HOLD2 WATCH) & late marker ACK failure -> returns 1
                var oldPeerAndAckFailOK = false
                do {
                    final class MockPeerState {
                        let lock = NSLock()
                        var listenOK = false
                        var accepted = false
                        var firstLine: String? = nil
                        var firstResponseWriteOK = false
                        var secondLine: String? = nil
                        var secondResponseWriteOK = false
                    }
                    let runMockPeer: (String, String, Bool, Bool, DispatchSemaphore, DispatchSemaphore, DispatchSemaphore, MockPeerState) -> Void = {
                        path, expectedFirstLine, acceptHold, ackMarker, ready, stopSem, doneSem, state in
                        let lfd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                        guard lfd >= 0 else {
                            ready.signal()
                            doneSem.signal()
                            return
                        }
                        defer {
                            Darwin.close(lfd)
                            doneSem.signal()
                        }
                        guard let sa = CLIProtocol.makeSockAddr(path: path) else {
                            ready.signal()
                            return
                        }
                        var addr = sa.0
                        let bound = withUnsafePointer(to: &addr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(lfd, $0, sa.1) }
                        }
                        guard bound == 0, Darwin.listen(lfd, 4) == 0 else {
                            ready.signal()
                            return
                        }
                        state.lock.lock(); state.listenOK = true; state.lock.unlock()
                        ready.signal()

                        var pfd = pollfd(fd: lfd, events: Int16(POLLIN), revents: 0)
                        var prc: Int32
                        repeat {
                            prc = Darwin.poll(&pfd, 1, 4000)
                        } while prc < 0 && errno == EINTR
                        guard prc == 1, (pfd.revents & Int16(POLLIN)) != 0 else { return }

                        let cfd = Darwin.accept(lfd, nil, nil)
                        guard cfd >= 0 else { return }
                        defer { Darwin.close(cfd) }
                        state.lock.lock(); state.accepted = true; state.lock.unlock()
                        _ = CLIProtocol.configureSocket(cfd)

                        if let line = CLIProtocol.readLine(fd: cfd, timeoutMs: 2000) {
                            state.lock.lock(); state.firstLine = line; state.lock.unlock()
                            if line != expectedFirstLine {
                                _ = CLIProtocol.writeLine(fd: cfd, "ERR unexpected")
                            } else if !acceptHold {
                                let wrote = CLIProtocol.writeLine(fd: cfd, "ERR usage")
                                state.lock.lock(); state.firstResponseWriteOK = wrote; state.lock.unlock()
                            } else {
                                let wroteHold = CLIProtocol.writeLine(fd: cfd, "OK LEASE mock")
                                state.lock.lock(); state.firstResponseWriteOK = wroteHold; state.lock.unlock()
                                if wroteHold, let second = CLIProtocol.readLine(fd: cfd, timeoutMs: 3000) {
                                    state.lock.lock(); state.secondLine = second; state.lock.unlock()
                                    if second == "COVERAGE_INCOMPLETE" {
                                        let wroteSecond = ackMarker
                                            ? CLIProtocol.writeLine(fd: cfd, "OK COVERAGE_INCOMPLETE")
                                            : CLIProtocol.writeLine(fd: cfd, "ERR unsupported")
                                        state.lock.lock(); state.secondResponseWriteOK = wroteSecond; state.lock.unlock()
                                    }
                                }
                            }
                        }
                        _ = stopSem.wait(timeout: .now() + 2.0)
                    }

                    // 3a. Old peer rejects exact HOLD2 WATCH request with ERR usage
                    let oldSock = dir + "/old.sock"
                    let oldReady = DispatchSemaphore(value: 0)
                    let oldStop = DispatchSemaphore(value: 0)
                    let oldDone = DispatchSemaphore(value: 0)
                    let oldState = MockPeerState()
                    DispatchQueue.global().async {
                        runMockPeer(oldSock, "HOLD2 WATCH 0 old-peer", false, false, oldReady, oldStop, oldDone, oldState)
                    }
                    let oldReadyOK = (oldReady.wait(timeout: .now() + 3.0) == .success)
                    oldState.lock.lock(); let oldListenOK = oldState.listenOK; oldState.lock.unlock()
                    let sleeper1 = Process()
                    sleeper1.executableURL = URL(fileURLWithPath: "/bin/sleep")
                    sleeper1.arguments = ["10"]
                    var oldPeerRC: Int32 = 0
                    if oldReadyOK && oldListenOK {
                        do {
                            try sleeper1.run()
                            oldPeerRC = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(sleeper1.processIdentifier), label: "old-peer", lingerRaw: nil),
                                socketPath: oldSock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40
                            )
                        } catch {}
                    }
                    oldStop.signal()
                    let oldPeerDoneOK = (oldDone.wait(timeout: .now() + 3.0) == .success)
                    if sleeper1.isRunning { sleeper1.terminate() }
                    waitProcessExit(sleeper1)
                    oldState.lock.lock()
                    let oldAccepted = oldState.accepted
                    let oldFirstLine = oldState.firstLine
                    let oldFirstResponseWriteOK = oldState.firstResponseWriteOK
                    oldState.lock.unlock()
                    let oldPeerCaseOK = oldReadyOK && oldListenOK && oldPeerDoneOK
                        && oldAccepted && oldFirstLine == "HOLD2 WATCH 0 old-peer"
                        && oldFirstResponseWriteOK && oldPeerRC == 1

                    // 3b. Peer fails to ACK late COVERAGE_INCOMPLETE -> watch exits 1
                    let noAckSock = dir + "/noack.sock"
                    let noAckReady = DispatchSemaphore(value: 0)
                    let noAckStop = DispatchSemaphore(value: 0)
                    let noAckPeerDone = DispatchSemaphore(value: 0)
                    let noAckState = MockPeerState()
                    DispatchQueue.global().async {
                        runMockPeer(noAckSock, "HOLD2 WATCH 0 no-ack", true, false, noAckReady, noAckStop, noAckPeerDone, noAckState)
                    }
                    let noAckReadyOK = (noAckReady.wait(timeout: .now() + 3.0) == .success)
                    noAckState.lock.lock(); let noAckListenOK = noAckState.listenOK; noAckState.lock.unlock()
                    let spawnG = dir + "/s25noack.gate"
                    let exitG = dir + "/e25noack.gate"
                    let noAckScript = """
                    import os, subprocess, sys, time
                    deadline = time.monotonic() + 20
                    while not os.path.exists(r'\(spawnG)') and time.monotonic() < deadline:
                        time.sleep(0.02)
                    child_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(exitG)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                    kids = [subprocess.Popen([sys.executable, "-c", child_code]) for _ in range(2)]
                    while not os.path.exists(r'\(exitG)') and time.monotonic() < deadline:
                        time.sleep(0.02)
                    for k in kids:
                        k.wait()
                    """
                    let pNoAck = Process()
                    pNoAck.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    pNoAck.arguments = ["-c", noAckScript]
                    pNoAck.standardOutput = FileHandle.nullDevice
                    pNoAck.standardError = FileHandle.nullDevice
                    let noAckLock = NSLock()
                    var noAckRC: Int32 = 0
                    let noAckClientDone = DispatchSemaphore(value: 0)
                    var noAckClientCompleted = false
                    if noAckReadyOK && noAckListenOK {
                        do {
                            try pNoAck.run()
                            let pID = pNoAck.processIdentifier
                            DispatchQueue.global(qos: .userInitiated).async {
                                let rc = CLIClient.runWatch(
                                    config: CLIClient.WatchConfig(scope: .tree(pID), label: "no-ack", lingerRaw: nil),
                                    socketPath: noAckSock,
                                    launchIfNeeded: false,
                                    maxTrackedPIDs: 2,
                                    pollIntervalMs: 40,
                                    onLeaseAcquired: {
                                        FileManager.default.createFile(atPath: spawnG, contents: Data())
                                    }
                                )
                                noAckLock.lock(); noAckRC = rc; noAckLock.unlock()
                                noAckClientDone.signal()
                            }
                            noAckClientCompleted = waitUntil(5.0) { noAckClientDone.wait(timeout: .now()) == .success }
                        } catch {}
                    }
                    noAckStop.signal()
                    FileManager.default.createFile(atPath: spawnG, contents: Data())
                    FileManager.default.createFile(atPath: exitG, contents: Data())
                    waitProcessExit(pNoAck)
                    let noAckPeerCompleted = (noAckPeerDone.wait(timeout: .now() + 3.0) == .success)
                    noAckLock.lock(); let finalNoAckRC = noAckRC; noAckLock.unlock()
                    noAckState.lock.lock()
                    let noAckAccepted = noAckState.accepted
                    let noAckFirstLine = noAckState.firstLine
                    let noAckFirstResponseWriteOK = noAckState.firstResponseWriteOK
                    let noAckSecondLine = noAckState.secondLine
                    let noAckSecondResponseWriteOK = noAckState.secondResponseWriteOK
                    noAckState.lock.unlock()
                    let noAckCaseOK = noAckReadyOK && noAckListenOK && noAckClientCompleted && noAckPeerCompleted
                        && noAckAccepted && noAckFirstLine == "HOLD2 WATCH 0 no-ack"
                        && noAckFirstResponseWriteOK
                        && noAckSecondLine == "COVERAGE_INCOMPLETE"
                        && noAckSecondResponseWriteOK && finalNoAckRC == 1

                    oldPeerAndAckFailOK = oldPeerCaseOK && noAckCaseOK
                }

                // Part 4: Server CANCELLED (dropAllLeases) terminates scoped watch promptly with exit 1 while target is still alive
                var cancelledTeardownOK = false
                do {
                    let sleeper = Process()
                    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
                    sleeper.arguments = ["20"]
                    do {
                        try sleeper.run()
                        let lock = NSLock()
                        var acquired = false
                        var rcVal: Int32 = 0
                        let done = DispatchSemaphore(value: 0)
                        let sPID = sleeper.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(sPID), label: "cancel-test", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                onLeaseAcquired: { lock.lock(); acquired = true; lock.unlock() }
                            )
                            lock.lock(); rcVal = rc; lock.unlock()
                            done.signal()
                        }
                        let gotLease = waitUntil {
                            lock.lock(); defer { lock.unlock() }
                            return acquired && srv.snapshotLeases().count == 1
                        }
                        srv.dropAllLeases()
                        let exitedAfterCancel = waitUntil { done.wait(timeout: .now()) == .success }
                        let stillAlive = sleeper.isRunning
                        lock.lock(); let rc = rcVal; lock.unlock()
                        cancelledTeardownOK = gotLease && exitedAfterCancel && stillAlive && rc == 1 && srv.snapshotLeases().isEmpty
                    } catch {}
                    if sleeper.isRunning { sleeper.terminate() }
                    waitProcessExit(sleeper)
                }

                // Part 5: EV_ERROR event failure and kevent wait failure (with EINTR retry) both exit 1, emit diagnostics, and release socket lease with zero grace
                var kqueueFailPathsOK = false
                do {
                    let uid = getuid()

                    // 5a. EV_ERROR on tracked PID
                    var evErrorOK = false
                    do {
                        let rootPID: pid_t = 6100
                        let rootID = ProcessIdentity(uid: uid, pid: rootPID, birthSec: 50, birthUsec: 1)
                        let lock = NSLock()
                        var capturedGen: UInt64 = 0
                        var acquired = false
                        var warnReason: String? = nil
                        var rcVal: Int32 = 0
                        let fireSem = DispatchSemaphore(value: 0)
                        let doneSem = DispatchSemaphore(value: 0)
                        let hooks = ProcessScopeWatcher.Hooks(
                            probeProcess: { pid in pid == rootPID ? ProcessBSDInfo(identity: rootID, ppid: 1, pgid: rootPID) : nil },
                            listChildPIDs: { _ in .pids([]) },
                            listPgrpPIDs: { _ in .pids([]) },
                            selfUID: { uid },
                            registerProcKnote: { _, pid, gen in
                                if pid == rootPID {
                                    lock.lock(); capturedGen = gen; lock.unlock()
                                }
                                return 0
                            },
                            waitEvents: { _, events, _ in
                                _ = fireSem.wait(timeout: .now() + 5.0)
                                lock.lock(); let gen = capturedGen; lock.unlock()
                                events[0] = Darwin.kevent(
                                    ident: UInt(rootPID),
                                    filter: Int16(EVFILT_PROC),
                                    flags: UInt16(EV_ERROR),
                                    fflags: 0,
                                    data: Int(EIO),
                                    udata: UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: gen))
                                )
                                return (1, 0)
                            }
                        )
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(rootPID), label: "ev-error", lingerRaw: "60s"),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                hooks: hooks,
                                onLeaseAcquired: { lock.lock(); acquired = true; lock.unlock() },
                                onCoverageWarning: { reason in lock.lock(); warnReason = reason; lock.unlock() }
                            )
                            lock.lock(); rcVal = rc; lock.unlock()
                            doneSem.signal()
                        }
                        let gotLease = waitUntil {
                            lock.lock(); defer { lock.unlock() }
                            return acquired && !srv.hasPendingAdmission() && srv.snapshotLeases().count == 1
                        }
                        srvStateLock.lock(); let prevEmpty = srvEmptyCallbacks; srvStateLock.unlock()
                        fireSem.signal()
                        let finished = waitUntil { doneSem.wait(timeout: .now()) == .success }
                        let releasedZeroGrace = waitUntil {
                            srvStateLock.lock(); defer { srvStateLock.unlock() }
                            return srvEmptyCallbacks > prevEmpty && srv.snapshotLeases().isEmpty
                                && srvLastEmptyDisp == .none && srvLastEmptyLinger == nil
                        }
                        lock.lock(); let rc = rcVal; let reason = warnReason; lock.unlock()
                        evErrorOK = gotLease && finished && rc == 1
                            && (reason?.contains("kqueue event failed") == true)
                            && releasedZeroGrace
                    }

                    // 5b. kevent wait failure (retries EINTR, fails on EBADF)
                    var waitErrorOK = false
                    do {
                        let rootPID: pid_t = 6101
                        let rootID = ProcessIdentity(uid: uid, pid: rootPID, birthSec: 51, birthUsec: 2)
                        let lock = NSLock()
                        var waitCalls = 0
                        var acquired = false
                        var warnReason: String? = nil
                        var rcVal: Int32 = 0
                        let fireSem = DispatchSemaphore(value: 0)
                        let doneSem = DispatchSemaphore(value: 0)
                        let hooks = ProcessScopeWatcher.Hooks(
                            probeProcess: { pid in pid == rootPID ? ProcessBSDInfo(identity: rootID, ppid: 1, pgid: rootPID) : nil },
                            listChildPIDs: { _ in .pids([]) },
                            listPgrpPIDs: { _ in .pids([]) },
                            selfUID: { uid },
                            registerProcKnote: { _, _, _ in 0 },
                            waitEvents: { _, _, _ in
                                lock.lock()
                                waitCalls += 1
                                let call = waitCalls
                                lock.unlock()
                                if call == 1 {
                                    _ = fireSem.wait(timeout: .now() + 5.0)
                                    return (-1, EINTR)
                                }
                                return (-1, EBADF)
                            }
                        )
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(rootPID), label: "wait-error", lingerRaw: "60s"),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                hooks: hooks,
                                onLeaseAcquired: { lock.lock(); acquired = true; lock.unlock() },
                                onCoverageWarning: { reason in lock.lock(); warnReason = reason; lock.unlock() }
                            )
                            lock.lock(); rcVal = rc; lock.unlock()
                            doneSem.signal()
                        }
                        let gotLease = waitUntil {
                            lock.lock(); defer { lock.unlock() }
                            return acquired && !srv.hasPendingAdmission() && srv.snapshotLeases().count == 1
                        }
                        srvStateLock.lock(); let prevEmpty = srvEmptyCallbacks; srvStateLock.unlock()
                        fireSem.signal()
                        let finished = waitUntil { doneSem.wait(timeout: .now()) == .success }
                        let releasedZeroGrace = waitUntil {
                            srvStateLock.lock(); defer { srvStateLock.unlock() }
                            return srvEmptyCallbacks > prevEmpty && srv.snapshotLeases().isEmpty
                                && srvLastEmptyDisp == .none && srvLastEmptyLinger == nil
                        }
                        lock.lock(); let rc = rcVal; let reason = warnReason; let calls = waitCalls; lock.unlock()
                        waitErrorOK = gotLease && finished && calls == 2 && rc == 1
                            && (reason?.contains("kqueue wait failed") == true)
                            && releasedZeroGrace
                    }

                    kqueueFailPathsOK = evErrorOK && waitErrorOK
                }

                srv.stop()
                capAndStatusOK = defaultCap256 && initialPartialOK && lateReportOK && oldPeerAndAckFailOK && cancelledTeardownOK && kqueueFailPathsOK
            }

            sCheck("Check 25: --tree enforces identity/kqueue guards, Darwin zero-with-errno listPIDs, 256/257 cap, HOLD2 WATCH / COVERAGE_INCOMPLETE wire JSON & CANCELLED teardown",
                   identitySecurityOK && capAndStatusOK)
        }

        // 26. Real-process --pgid overlap continuity, unobserved fast-handoff closure, setsid departure, observer exclusion, replacement-group refusal & real SIGINT/SIGTERM teardown
        do {
            let dir = NSTemporaryDirectory() + "sl26-\(getpid())-\(UUID().uuidString.prefix(6))"
            let sock = dir + "/cli.sock"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let srv = CLIServer(socketPath: sock)
            let stateLock = NSLock()
            var holdPending = false
            var nonEmptyCallbacks = 0
            var emptyCallbacks = 0
            var lastEmptyDisp: CLIServer.LeaseReleaseDisposition = .none
            var lastEmptyLingerDeadline: TimeInterval? = nil
            srv.onLeasesChanged = { labels, gen, _, disp, lingerDl in
                stateLock.lock()
                if labels.isEmpty {
                    emptyCallbacks += 1
                    lastEmptyDisp = disp
                    lastEmptyLingerDeadline = lingerDl
                } else {
                    nonEmptyCallbacks += 1
                }
                let pending = holdPending
                stateLock.unlock()
                if !labels.isEmpty && !pending { srv.resolvePendingLeases(awake: true, generation: gen) }
            }
            let started = srv.start()
            func waitUntil(_ timeout: TimeInterval = 5.0, _ pred: () -> Bool) -> Bool {
                let dl = Date().addingTimeInterval(timeout)
                while Date() < dl {
                    if pred() { return true }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.015))
                }
                return pred()
            }
            func waitProcessExit(_ proc: Process, timeout: TimeInterval = 5.0) -> Bool {
                guard proc.processIdentifier > 0 else { return true }
                if !waitUntil(timeout, { !proc.isRunning }) {
                    if proc.isRunning { proc.terminate() }
                    _ = waitUntil(2.0) { !proc.isRunning }
                }
                if !proc.isRunning { proc.waitUntilExit() }
                return !proc.isRunning
            }

            // 26a. Reject empty/nonexistent PGID on attach without acquiring a lease
            let rejectEmptyPGID = ProcessScopeWatcher(mode: .pgid(999_991)) == nil
                && CLIClient.runWatch(
                    config: CLIClient.WatchConfig(scope: .pgid(999_991), label: "empty-pg", lingerRaw: nil),
                    socketPath: sock,
                    launchIfNeeded: false
                ) == 1
                && srv.snapshotLeases().isEmpty

            // 26b. Real PGID lifecycle with overlap-validated C1 -> C3 handoff:
            //   leader creates new pgrp G, forks member C1 (stays in G) and detached C2 (calls setsid() -> leaves G).
            //   C2 detaches, leader exits -> C1 forks C3 (in G) and waits on c1ExitGate until watcher observes C3 -> C1 exits -> lease stays held for C3.
            //   C3 exits while detached C2 is STILL ALIVE -> group G is empty -> watch exits 0 & releases lease with 0s grace!
            var realPGIDOK = false
            do {
                let pGate = dir + "/p26.gate"
                let c1ForkGate = dir + "/c1fork26.gate"
                let c1ExitGate = dir + "/c1exit26.gate"
                let c3Gate = dir + "/c326.gate"
                let c2DetachGate = dir + "/c2detach26.gate"
                let c2DetachedFlag = dir + "/c2detached26.txt"
                let c2Gate = dir + "/c226.gate"
                let readyFile = dir + "/r26.txt"
                let c3ReadyFile = dir + "/r26c3.txt"

                let script = """
                import os, subprocess, sys, time
                os.setpgid(0, 0)
                pgid = os.getpgrp()
                c2_code = (
                    "import os, time\\n"
                    "deadline = time.monotonic() + 20\\n"
                    "while not os.path.exists(r'\(c2DetachGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                    "os.setsid()\\n"
                    "with open(r'\(c2DetachedFlag).tmp', 'w') as f: f.write(str(os.getpgrp()))\\n"
                    "os.replace(r'\(c2DetachedFlag).tmp', r'\(c2DetachedFlag)')\\n"
                    "while not os.path.exists(r'\(c2Gate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                )
                c3_code = "import os, time\\ndeadline = time.monotonic() + 20\\nwhile not os.path.exists(r'\(c3Gate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                c1_code = (
                    "import os, subprocess, sys, time\\n"
                    "deadline = time.monotonic() + 20\\n"
                    "while not os.path.exists(r'\(c1ForkGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                    f"c3 = subprocess.Popen([sys.executable, '-c', {c3_code!r}])\\n"
                    "with open(r'\(c3ReadyFile).tmp', 'w') as f: f.write(str(c3.pid))\\n"
                    "os.replace(r'\(c3ReadyFile).tmp', r'\(c3ReadyFile)')\\n"
                    "while not os.path.exists(r'\(c1ExitGate)') and time.monotonic() < deadline: time.sleep(0.02)\\n"
                )
                c1 = subprocess.Popen([sys.executable, "-c", c1_code])
                c2 = subprocess.Popen([sys.executable, "-c", c2_code])
                with open(r'\(readyFile).tmp', 'w') as f:
                    f.write(f"{pgid} {c1.pid} {c2.pid}\\n")
                os.replace(r'\(readyFile).tmp', r'\(readyFile)')
                deadline = time.monotonic() + 20
                while not os.path.exists(r'\(pGate)') and time.monotonic() < deadline:
                    time.sleep(0.02)
                """
                let leader = Process()
                leader.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                leader.arguments = ["-c", script]
                leader.standardOutput = FileHandle.nullDevice
                leader.standardError = FileHandle.nullDevice
                var targetPGID: pid_t = 0
                var c1PID: pid_t = 0
                var c2PID: pid_t = 0
                var c3PID: pid_t = 0
                do {
                    try leader.run()
                    let ready = waitUntil { FileManager.default.fileExists(atPath: readyFile) }
                    if ready, let txt = try? String(contentsOfFile: readyFile, encoding: .utf8) {
                        let toks = txt.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                        if toks.count == 3, let pg = Int32(toks[0]), let p1 = Int32(toks[1]), let p2 = Int32(toks[2]) {
                            targetPGID = pg; c1PID = p1; c2PID = p2
                        }
                    }
                    var leaseAcquired = false
                    var watchRC: Int32 = -1
                    var attached26b = Set<pid_t>()
                    let doneSem = DispatchSemaphore(value: 0)
                    if started && targetPGID > 1 && c1PID > 1 && c2PID > 1 {
                        let pg = targetPGID
                        var hooks26b = ProcessScopeWatcher.Hooks.live
                        hooks26b.onProcessAttached = { pid in
                            stateLock.lock(); attached26b.insert(pid); stateLock.unlock()
                        }
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .pgid(pg), label: "pgid-live", lingerRaw: "60s"),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 40,
                                hooks: hooks26b,
                                onLeaseAcquired: {
                                    stateLock.lock(); leaseAcquired = true; stateLock.unlock()
                                }
                            )
                            stateLock.lock(); watchRC = rc; stateLock.unlock()
                            doneSem.signal()
                        }
                        let gotLease = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseAcquired && srv.snapshotLeases().count == 1
                        }
                        // Trigger C2 (already tracked in PGID) to call setsid() and leave the group
                        FileManager.default.createFile(atPath: c2DetachGate, contents: Data())
                        let c2Detached = waitUntil { FileManager.default.fileExists(atPath: c2DetachedFlag) }
                        // Leader exits while C1 remains in PGID
                        FileManager.default.createFile(atPath: pGate, contents: Data())
                        _ = waitProcessExit(leader)
                        let leaderGone = waitUntil { ProcessIdentity.live(leader.processIdentifier) == nil }
                        let heldForC1 = srv.snapshotLeases().count == 1 && doneSem.wait(timeout: .now()) == .timedOut

                        // C1 forks C3 in the same PGID and waits on c1ExitGate until watcher confirms C3 attachment (no timing sleep)
                        FileManager.default.createFile(atPath: c1ForkGate, contents: Data())
                        let c3Ready = waitUntil { FileManager.default.fileExists(atPath: c3ReadyFile) }
                        if c3Ready, let s3 = try? String(contentsOfFile: c3ReadyFile, encoding: .utf8),
                           let p3 = Int32(s3.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            c3PID = p3
                        }
                        let c3Attached = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return c3PID > 1 && attached26b.contains(c3PID)
                        }
                        // Now release C1 -> C3 keeps lease alive!
                        FileManager.default.createFile(atPath: c1ExitGate, contents: Data())
                        let c1Gone = waitUntil { ProcessIdentity.live(c1PID) == nil }
                        let holdDeadline = Date().addingTimeInterval(0.25)
                        while Date() < holdDeadline {
                            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        }
                        let heldForC3 = srv.snapshotLeases().count == 1
                            && doneSem.wait(timeout: .now()) == .timedOut
                            && c3PID > 1 && ProcessIdentity.live(c3PID) != nil

                        // C3 exits while detached C2 (setsid) is STILL ALIVE -> group empties -> watch exits 0!
                        let c2StillAliveBefore = ProcessIdentity.live(c2PID) != nil
                        stateLock.lock(); let prevEmpty = emptyCallbacks; stateLock.unlock()
                        FileManager.default.createFile(atPath: c3Gate, contents: Data())
                        let finishedWithC2Alive = waitUntil { doneSem.wait(timeout: .now()) == .success }
                        let c2StillAliveAfter = ProcessIdentity.live(c2PID) != nil
                        let zeroGraceReleased = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return emptyCallbacks > prevEmpty && srv.snapshotLeases().isEmpty
                                && lastEmptyDisp == .none && lastEmptyLingerDeadline == nil
                        }
                        stateLock.lock(); let rc = watchRC; stateLock.unlock()
                        realPGIDOK = gotLease && c2Detached && leaderGone && heldForC1 && c3Ready && c3Attached && c1Gone && heldForC3
                            && c2StillAliveBefore && finishedWithC2Alive && c2StillAliveAfter && rc == 0 && zeroGraceReleased
                    }
                } catch {}
                FileManager.default.createFile(atPath: pGate, contents: Data())
                FileManager.default.createFile(atPath: c1ForkGate, contents: Data())
                FileManager.default.createFile(atPath: c1ExitGate, contents: Data())
                FileManager.default.createFile(atPath: c3Gate, contents: Data())
                FileManager.default.createFile(atPath: c2DetachGate, contents: Data())
                FileManager.default.createFile(atPath: c2Gate, contents: Data())
                _ = waitProcessExit(leader)
            }

            // 26c. Deterministic PGID replacement-group (including nonleader) refusal after membership loss, unobserved fast-handoff closure, observer-in-group exclusion, injected interruptFD & real subprocess SIGINT/SIGTERM teardown
            var dropAndNoRecycleOK = false
            do {
                let uid = getuid()
                // Case 1: Replacement group AFTER loss of membership, including a replacement nonleader -> neither leader nor nonleader adopted!
                var replacementAfterDrainOK = false
                do {
                    let origLeader = ProcessIdentity(uid: uid, pid: 3000, birthSec: 10, birthUsec: 1)
                    let member = ProcessIdentity(uid: uid, pid: 3001, birthSec: 11, birthUsec: 2)
                    let recycledLeader = ProcessIdentity(uid: uid, pid: 3000, birthSec: 99, birthUsec: 9)
                    let replacementNonleader = ProcessIdentity(uid: uid, pid: 3002, birthSec: 100, birthUsec: 1)
                    var leaderAlive = true
                    var memberInGroup = true
                    var replacementGroupLive = false
                    var pgrpScanCount = 0

                    let hooks = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            switch pid {
                            case 3000:
                                if leaderAlive { return ProcessBSDInfo(identity: origLeader, ppid: 1, pgid: 3000) }
                                if replacementGroupLive { return ProcessBSDInfo(identity: recycledLeader, ppid: 1, pgid: 3000) }
                                return nil
                            case 3001:
                                return memberInGroup ? ProcessBSDInfo(identity: member, ppid: 1, pgid: 3000) : nil
                            case 3002:
                                return replacementGroupLive ? ProcessBSDInfo(identity: replacementNonleader, ppid: 3000, pgid: 3000) : nil
                            default:
                                return nil
                            }
                        },
                        listChildPIDs: { _ in .pids([]) },
                        listPgrpPIDs: { _ in
                            pgrpScanCount += 1
                            var out: [pid_t] = []
                            if leaderAlive || replacementGroupLive { out.append(3000) }
                            if memberInGroup { out.append(3001) }
                            if replacementGroupLive { out.append(3002) }
                            return .pids(out)
                        },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in 0 }
                    )

                    if let w = ProcessScopeWatcher(mode: .pgid(3000), pollIntervalMs: 20, hooks: hooks) {
                        let initBoth = w.trackedPIDs == Set([3000, 3001])
                        // Original leader exits while original member still holds group
                        leaderAlive = false
                        w.pollOnce()
                        let keptMember = w.trackedPIDs == Set([3001])
                        // Last original member exits AND replacement group (recycled leader 3000 + replacement nonleader 3002) takes over between observations
                        memberInGroup = false
                        replacementGroupLive = true
                        w.pollOnce()
                        let closedWithoutAdopting = w.trackedPIDs.isEmpty
                        let scansAtEmpty = pgrpScanCount
                        w.pollOnce()
                        let stayedClosed = w.trackedPIDs.isEmpty && pgrpScanCount == scansAtEmpty
                        w.close()
                        replacementAfterDrainOK = initBoth && keptMember && closedWithoutAdopting && stayedClosed
                    }
                }

                // Case 2: Unobserved fast handoff (last known member exits before overlap can be observed) closes watcher
                var unobservedHandoffClosesOK = false
                do {
                    let m1 = ProcessIdentity(uid: uid, pid: 3101, birthSec: 20, birthUsec: 1)
                    let m2 = ProcessIdentity(uid: uid, pid: 3102, birthSec: 21, birthUsec: 2)
                    var m1Alive = true
                    var m2Alive = false
                    let hooks = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == 3101 && m1Alive { return ProcessBSDInfo(identity: m1, ppid: 1, pgid: 3100) }
                            if pid == 3102 && m2Alive { return ProcessBSDInfo(identity: m2, ppid: 1, pgid: 3100) }
                            return nil
                        },
                        listChildPIDs: { _ in .pids([]) },
                        listPgrpPIDs: { _ in
                            var out: [pid_t] = []
                            if m1Alive { out.append(3101) }
                            if m2Alive { out.append(3102) }
                            return .pids(out)
                        },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in 0 }
                    )
                    if let w = ProcessScopeWatcher(mode: .pgid(3100), pollIntervalMs: 20, hooks: hooks) {
                        let initM1 = w.trackedPIDs == Set([3101])
                        m1Alive = false
                        m2Alive = true
                        w.pollOnce()
                        unobservedHandoffClosesOK = initM1 && w.trackedPIDs.isEmpty
                        w.close()
                    }
                }

                // Case 3: Group containing observing CLI (getpid()) and an exiting worker excludes observer and drains when worker exits
                var pgidIgnoresObserverOK = false
                do {
                    let selfPID = getpid()
                    let selfID = ProcessIdentity(uid: uid, pid: selfPID, birthSec: 30, birthUsec: 1)
                    let workerID = ProcessIdentity(uid: uid, pid: 3201, birthSec: 31, birthUsec: 2)
                    var workerAlive = true
                    let hooks = ProcessScopeWatcher.Hooks(
                        probeProcess: { pid in
                            if pid == selfPID { return ProcessBSDInfo(identity: selfID, ppid: 1, pgid: selfPID) }
                            if pid == 3201 && workerAlive { return ProcessBSDInfo(identity: workerID, ppid: selfPID, pgid: selfPID) }
                            return nil
                        },
                        listChildPIDs: { _ in .pids([]) },
                        listPgrpPIDs: { _ in workerAlive ? .pids([selfPID, 3201]) : .pids([selfPID]) },
                        selfUID: { uid },
                        registerProcKnote: { _, _, _ in 0 }
                    )
                    if let w = ProcessScopeWatcher(mode: .pgid(selfPID), pollIntervalMs: 20, hooks: hooks) {
                        let onlyWorker = w.trackedPIDs == Set([3201]) && !w.trackedPIDs.contains(selfPID)
                        workerAlive = false
                        w.pollOnce()
                        pgidIgnoresObserverOK = onlyWorker && w.trackedPIDs.isEmpty
                        w.close()
                    }
                }

                // Injected interruptFD wakeup closes kqueue & releases lease with 128 + SIGTERM
                var interruptOK = false
                var intPipe: [Int32] = [-1, -1]
                if started && Darwin.pipe(&intPipe) == 0 {
                    defer { Darwin.close(intPipe[0]); Darwin.close(intPipe[1]) }
                    let sleeper = Process()
                    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
                    sleeper.arguments = ["30"]
                    do {
                        try sleeper.run()
                        var leaseLive = false
                        var watchRC: Int32 = -1
                        let sem = DispatchSemaphore(value: 0)
                        let sPID = sleeper.processIdentifier
                        DispatchQueue.global(qos: .userInitiated).async {
                            let rc = CLIClient.runWatch(
                                config: CLIClient.WatchConfig(scope: .tree(sPID), label: "interrupt-test", lingerRaw: nil),
                                socketPath: sock,
                                launchIfNeeded: false,
                                pollIntervalMs: 100,
                                interruptFD: intPipe[0],
                                onLeaseAcquired: { stateLock.lock(); leaseLive = true; stateLock.unlock() }
                            )
                            stateLock.lock(); watchRC = rc; stateLock.unlock()
                            sem.signal()
                        }
                        let acquired = waitUntil {
                            stateLock.lock(); defer { stateLock.unlock() }
                            return leaseLive && srv.snapshotLeases().count == 1
                        }
                        var sig = Int32(SIGTERM)
                        _ = withUnsafeBytes(of: &sig) { Darwin.write(intPipe[1], $0.baseAddress!, $0.count) }
                        let woke = waitUntil { sem.wait(timeout: .now()) == .success }
                        let leaseFreed = waitUntil { srv.snapshotLeases().isEmpty }
                        stateLock.lock(); let rc = watchRC; stateLock.unlock()
                        interruptOK = acquired && woke && rc == (128 + SIGTERM) && leaseFreed
                    } catch {}
                    if sleeper.isRunning { sleeper.terminate() }
                    _ = waitProcessExit(sleeper)
                }

                // Real subprocess SIGINT & SIGTERM termination: once after admission, once while admission is held pending
                var subprocSignalsOK = false
                if started {
                    let selfBin = CommandLine.arguments[0]
                    func testSubprocSignal(_ sig: Int32, pendingOnly: Bool) -> Bool {
                        let sleeper = Process()
                        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
                        sleeper.arguments = ["30"]
                        let watchProc = Process()
                        watchProc.executableURL = URL(fileURLWithPath: selfBin)
                        watchProc.standardOutput = FileHandle.nullDevice
                        watchProc.standardError = FileHandle.nullDevice
                        let readyMarker = dir + "/subproc-ready-\(sig)-\(pendingOnly ? 1 : 0).txt"
                        try? FileManager.default.removeItem(atPath: readyMarker)
                        stateLock.lock()
                        holdPending = pendingOnly
                        let prevNonEmpty = nonEmptyCallbacks
                        let prevEmpty = emptyCallbacks
                        stateLock.unlock()
                        defer {
                            stateLock.lock(); holdPending = false; stateLock.unlock()
                            if watchProc.isRunning { watchProc.terminate(); _ = waitProcessExit(watchProc) }
                            if sleeper.isRunning { sleeper.terminate(); _ = waitProcessExit(sleeper) }
                        }
                        do {
                            try sleeper.run()
                            watchProc.arguments = ["--test-watch-subproc", sock, "tree", "\(sleeper.processIdentifier)", "subproc-sig-\(sig)-\(pendingOnly ? 1 : 0)", readyMarker]
                            try watchProc.run()
                            if pendingOnly {
                                let stillPending = waitUntil {
                                    stateLock.lock()
                                    let sawNonEmpty = nonEmptyCallbacks > prevNonEmpty
                                    stateLock.unlock()
                                    return sawNonEmpty && srv.hasPendingAdmission() && srv.snapshotLeases().count == 1
                                }
                                guard stillPending, !FileManager.default.fileExists(atPath: readyMarker) else { return false }
                            } else {
                                let admitted = waitUntil {
                                    FileManager.default.fileExists(atPath: readyMarker)
                                        && !srv.hasPendingAdmission()
                                        && srv.snapshotLeases().count == 1
                                }
                                guard admitted else { return false }
                            }
                            _ = Darwin.kill(watchProc.processIdentifier, sig)
                            let exitedPromptly = waitUntil(2.0) { !watchProc.isRunning }
                            guard exitedPromptly else { return false }
                            watchProc.waitUntilExit()
                            let sigOK = watchProc.terminationReason == .uncaughtSignal && watchProc.terminationStatus == sig
                            let leaseCleared = waitUntil {
                                stateLock.lock(); defer { stateLock.unlock() }
                                return emptyCallbacks > prevEmpty
                                    && !srv.hasPendingAdmission()
                                    && srv.snapshotLeases().isEmpty
                                    && lastEmptyDisp == .none
                                    && lastEmptyLingerDeadline == nil
                            }
                            return sigOK && leaseCleared
                        } catch {
                            return false
                        }
                    }
                    subprocSignalsOK = testSubprocSignal(SIGINT, pendingOnly: false)
                        && testSubprocSignal(SIGTERM, pendingOnly: false)
                        && testSubprocSignal(SIGINT, pendingOnly: true)
                        && testSubprocSignal(SIGTERM, pendingOnly: true)
                }

                dropAndNoRecycleOK = replacementAfterDrainOK && unobservedHandoffClosesOK && pgidIgnoresObserverOK && interruptOK && subprocSignalsOK
            }

            srv.stop()
            sCheck("Check 26: Real-process --pgid validates overlap, drops setsid, rejects replacement groups/nonleaders, excludes observer & terminates promptly on SIGINT/SIGTERM",
                   started && rejectEmptyPGID && realPGIDOK && dropAndNoRecycleOK)
        }

        // MARK: - v1.4.0 Experimental Scheduled Wake & DarkWake Bridge Checks (Checks 27–31)

        // Check 27: Fail-closed power/thermal, WatchdogController readiness & termination, async SystemPowerWakeMonitor + stop invalidation, record-scoped DarkWakeBridgeAssertion, fail-closed default InteractiveWakeSchedulerBackend & zero sudoers expansion
        do {
            // 1. Zero sudoers expansion beyond disablesleep 0/1
            let ruleExact = Privileged.expectedRule == "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
                && !Privileged.expectedRule.contains("schedule")
                && !Privileged.expectedRule.contains("relative")
                && !Privileged.installScript(restoreTimers: false).contains("schedule")
                && !Privileged.installScript(restoreTimers: false).contains("relative")

            // 2. Fail-closed positive AC confirmation (rejects nil/unknown & battery) + wake thermal mapping
            let acCheckOK = Power.isConfirmedACPowerSource(kIOPSACPowerValue as String)
                && !Power.isConfirmedACPowerSource(nil)
                && !Power.isConfirmedACPowerSource("")
                && !Power.isConfirmedACPowerSource(kIOPSBatteryPowerValue as String)
                && !Power.isConfirmedACPowerSource("UPS Power")
                && Power.mapThermalState(.nominal, unknownAsRestrictive: true) == .nominal
                && Power.mapThermalState(.fair, unknownAsRestrictive: true) == .fair
                && Power.mapThermalState(.serious, unknownAsRestrictive: true) == .serious
                && Power.mapThermalState(.critical, unknownAsRestrictive: true) == .critical

            // 3. WatchdogController.arm() returns Bool, enforces readiness handshake & liveness, and reports unexpected exit
            let wdFail = WatchdogController()
            let armFailRes = wdFail.arm(executableURL: URL(fileURLWithPath: "/nonexistent-staylid-watchdog-\(getpid())"), arguments: [])
            let wdImmediateExit = WatchdogController()
            let armExitRes = wdImmediateExit.arm(executableURL: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], requireReadiness: true, readinessTimeout: 1.0)
            let wdReady = WatchdogController()
            var unexpectedExitFired = false
            wdReady.onUnexpectedExit = { unexpectedExitFired = true }
            let armReadyRes = wdReady.arm(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf R; read -r _ || true"], requireReadiness: true, readinessTimeout: 2.0)
            wdReady.disarm()
            // Also verify unexpected exit triggers onUnexpectedExit when helper exits without disarm
            let wdCrash = WatchdogController()
            var crashExitFired = false
            wdCrash.onUnexpectedExit = { crashExitFired = true }
            let armCrashRes = wdCrash.arm(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf R; sleep 0.05; exit 1"], requireReadiness: true, readinessTimeout: 2.0)
            let crashDL = Date().addingTimeInterval(2.0)
            while Date() < crashDL && !crashExitFired { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            wdCrash.disarm()

            var pmsetCalledOnWdFail = false
            var wdRefuseCompleted = false
            var wdRefuseOK = true
            var wdRefuseConfirmed = false
            do {
                let dir = NSTemporaryDirectory() + "sl27-wd-\(getpid())-\(UUID().uuidString.prefix(6))"
                defer { try? FileManager.default.removeItem(atPath: dir) }
                let srv = CLIServer(socketPath: dir + "/cli.sock")
                let wq = DispatchQueue(label: "sl27.wd.work")
                let sem = DispatchSemaphore(value: 0)
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    cliServer: srv, workQueue: wq, acquireEffectOwner: { srv },
                    armWatchdog: { false }, isConfirmedOnAC: { true },
                    performSetSleepDisabled: { _ in pmsetCalledOnWdFail = true; return (true, false) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, ok, confirmed in wdRefuseCompleted = true; wdRefuseOK = ok; wdRefuseConfirmed = confirmed; sem.signal() }
                )
                let dl = Date().addingTimeInterval(2.0)
                while Date() < dl && !wdRefuseCompleted { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            }
            let watchdogGateOK = !armFailRes && !wdFail.isArmed
                && !armExitRes && !wdImmediateExit.isArmed
                && armReadyRes && !unexpectedExitFired
                && armCrashRes && crashExitFired && !wdCrash.isArmed
                && !pmsetCalledOnWdFail && wdRefuseCompleted && !wdRefuseOK && wdRefuseConfirmed

            // 4. SystemPowerWakeMonitor: real start()/stop() registration & teardown lifecycle, async wake dispatch, generation invalidation & restart
            var allowedCalls: [(io_connect_t, Int)] = []
            var wakeCallbacks = 0
            var pendingWake: (() -> Void)?
            var regCalls = 0
            var failNextRegister = true
            var teardownLog: [(io_object_t, io_connect_t)] = []
            var capturedRefcon: UnsafeMutableRawPointer?
            var capturedCallback: IOServiceInterestCallback?
            var capturedQueue: DispatchQueue?
            let monitor = SystemPowerWakeMonitor(
                allowPowerChange: { port, arg in allowedCalls.append((port, arg)) },
                dispatchWake: { pendingWake = $0 },
                registerPower: { refcon, cb, queue in
                    regCalls += 1
                    if failNextRegister { return nil }
                    capturedRefcon = refcon
                    capturedCallback = cb
                    capturedQueue = queue
                    return (rootPort: regCalls == 2 ? 42 : 99, notifyPort: nil, notifier: regCalls == 2 ? 7 : 8)
                },
                teardownPower: { notif, _, port in
                    teardownLog.append((notif, port))
                    notif = 0
                }
            )
            monitor.onSystemHasPoweredOn = { wakeCallbacks += 1 }
            // Failed registration returns false and stays not running
            let failedStartOK = !monitor.start() && !monitor.isRunning
            failNextRegister = false
            // Real start() registers callback & transitions isRunning -> true
            let started1 = monitor.start() && monitor.isRunning && capturedCallback != nil && capturedRefcon != nil && capturedQueue != nil
            // Deliver real IOKit callback messages on callbackQueue
            capturedQueue?.sync {
                capturedCallback?(capturedRefcon, 0, SystemPowerWakeMonitor.msgCanSystemSleep, UnsafeMutableRawPointer(bitPattern: 0x1111))
                capturedCallback?(capturedRefcon, 0, SystemPowerWakeMonitor.msgSystemWillSleep, UnsafeMutableRawPointer(bitPattern: 0x2222))
                capturedCallback?(capturedRefcon, 0, SystemPowerWakeMonitor.msgSystemHasPoweredOn, UnsafeMutableRawPointer(bitPattern: 0x3333))
            }
            let wasDeferred = wakeCallbacks == 0 && pendingWake != nil
            pendingWake?()
            // Queue another wake callback, then call stop() before executing it -> must tear down & NOT fire!
            pendingWake = nil
            capturedQueue?.sync {
                capturedCallback?(capturedRefcon, 0, SystemPowerWakeMonitor.msgSystemHasPoweredOn, UnsafeMutableRawPointer(bitPattern: 0x4444))
            }
            let queuedBeforeStop = pendingWake != nil
            monitor.stop()
            let stopped1 = !monitor.isRunning && teardownLog.count == 1 && teardownLog[0].0 == 7 && teardownLog[0].1 == 42
            pendingWake?() // stale queued block must be invalidated by generation bump!
            // Restart on new port -> works cleanly and tears down cleanly
            pendingWake = nil
            let restarted = monitor.start() && monitor.isRunning
            capturedQueue?.sync {
                capturedCallback?(capturedRefcon, 0, SystemPowerWakeMonitor.msgSystemHasPoweredOn, UnsafeMutableRawPointer(bitPattern: 0x6666))
            }
            pendingWake?()
            monitor.stop()
            let stopped2 = !monitor.isRunning && teardownLog.count == 2 && teardownLog[1].0 == 8 && teardownLog[1].1 == 99
            // Zero rootPort must never call IOAllowPowerChange
            monitor.handleMessage(rootPort: 0, messageType: SystemPowerWakeMonitor.msgSystemWillSleep, messageArgument: UnsafeMutableRawPointer(bitPattern: 0x5555))
            let monitorOK = failedStartOK && started1 && wasDeferred && queuedBeforeStop && stopped1
                && restarted && stopped2
                && allowedCalls.count == 2
                && allowedCalls[0].0 == 42 && allowedCalls[0].1 == 0x1111
                && allowedCalls[1].0 == 42 && allowedCalls[1].1 == 0x2222
                && wakeCallbacks == 2

            // 5. DarkWakeBridgeAssertion: AC-only admission, 10s OS-bounded timeout, record-scoped ownership & release-error logging
            var acFlag = false
            var createCalls = 0, releaseCalls = 0
            var failNextRelease = false
            var capturedProps: [String: Any] = [:]
            let bridgeNoAC = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { acFlag },
                createAssertion: { props in createCalls += 1; capturedProps = props; return (kIOReturnSuccess, 99) },
                releaseAssertion: { _ in releaseCalls += 1; return failNextRelease ? kIOReturnError : kIOReturnSuccess }
            )
            let refuseOffAC = !bridgeNoAC.acquire(forWakeID: "wake-a", timeoutSeconds: 10) && createCalls == 0 && !bridgeNoAC.isHeld
            acFlag = true
            let acqOK = bridgeNoAC.acquire(forWakeID: "wake-a", timeoutSeconds: 99) && bridgeNoAC.isHeld && createCalls == 1
                && bridgeNoAC.currentOwnerWakeID == "wake-a"
                && (capturedProps[kIOPMAssertionTypeKey as String] as? String) == (kIOPMAssertNetworkClientActive as String)
                && (capturedProps[kIOPMAssertionTimeoutKey as String] as? Int) == 10
                && (capturedProps[kIOPMAssertionTimeoutActionKey as String] as? String) == (kIOPMAssertionTimeoutActionTurnOff as String)
            // A second wake ID CANNOT steal a live bridge or release wake-a's assertion!
            let secondBlocked = !bridgeNoAC.acquire(forWakeID: "wake-b", timeoutSeconds: 10) && bridgeNoAC.currentOwnerWakeID == "wake-a"
            bridgeNoAC.release(forWakeID: "wake-b")
            let staleRelIgnored = bridgeNoAC.isHeld && releaseCalls == 0
            // Release failure is recorded with wake ID rather than silently ignored
            failNextRelease = true
            bridgeNoAC.release(forWakeID: "wake-a")
            let relFailLogged = !bridgeNoAC.isHeld && releaseCalls == 1
                && bridgeNoAC.lastReleaseFailure?.code == kIOReturnError
                && bridgeNoAC.lastReleaseFailure?.wakeID == "wake-a"
            failNextRelease = false
            bridgeNoAC.release(forWakeID: "wake-a") // idempotent
            let relOK = !bridgeNoAC.isHeld && releaseCalls == 1 && relFailLogged
            // Create failure -> returns false, zero release leak
            let bridgeFail = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { true },
                createAssertion: { _ in (kIOReturnError, 0) },
                releaseAssertion: { _ in releaseCalls += 1; return kIOReturnSuccess }
            )
            let failCreateOK = !bridgeFail.acquire(forWakeID: "wake-c") && !bridgeFail.isHeld && releaseCalls == 1
            // AC drops right after create -> immediately released and returns false
            var acFlipStep = 0
            let bridgeMidDrop = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { acFlipStep += 1; return acFlipStep == 1 },
                createAssertion: { _ in (kIOReturnSuccess, 77) },
                releaseAssertion: { _ in releaseCalls += 1; return kIOReturnSuccess }
            )
            let midDropOK = !bridgeMidDrop.acquire(forWakeID: "wake-d") && !bridgeMidDrop.isHeld && releaseCalls == 2
            let bridgeOK = refuseOffAC && acqOK && secondBlocked && staleRelIgnored && relOK && failCreateOK && midDropOK

            // 6. Default DualModeWakeSchedulerBackend fails closed (expectedSHA256 == nil) & WakeAdminHelper strict 4-arg horizon + overflow guards
            // MARKED EDIT (2026-12-10, v1.5.0 security spec B9/B12.2/B13): replaced removed InteractiveWakeSchedulerBackend/buildAdminScript(executablePath:)/--wake-helper with DualModeWakeSchedulerBackend & strict 4-arg parser while preserving all horizon/overflow boundaries.
            var adminRunnerInvoked = false
            let defaultBackend = DualModeWakeSchedulerBackend(
                mode1Runner: { _, _ in adminRunnerInvoked = true; return (0, .exit, "") },
                mode2Runner: { _ in adminRunnerInvoked = true; return (0, .exit, "") },
                uidProvider: { 501 }
            )
            let defaultSchedFail: Bool = {
                if case .failure(.failed("privileged_helper_unavailable")) = defaultBackend.scheduleWake(targetEpochSec: 1_800_000_300, owner: ScheduledWakeStore.ownerForUID(501)) { return true }
                return false
            }()
            let defaultCancelFail: Bool = {
                if case .failure(.failed("privileged_helper_unavailable")) = defaultBackend.cancelWake(targetEpochSec: 1_800_000_300, owner: ScheduledWakeStore.ownerForUID(501)) { return true }
                return false
            }()
            let scriptSched = DualModeWakeSchedulerBackend.mode1AdminScript(op: .schedule, targetEpochSec: 1_800_000_000, uid: 501)
            let scriptCancel = DualModeWakeSchedulerBackend.mode1AdminScript(op: .cancel, targetEpochSec: 1_800_000_000, uid: 501)
            let badUIDScript = DualModeWakeSchedulerBackend.mode1AdminScript(op: .schedule, targetEpochSec: 1_800_000_000, uid: 0)
            let badEpochScript = DualModeWakeSchedulerBackend.mode1AdminScript(op: .schedule, targetEpochSec: 999_999_999, uid: 501)
            let helperParseOK = WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "1800000120", "501"], nowEpochSec: 1_800_000_000) != nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "1802592000", "501"], nowEpochSec: 1_800_000_000) != nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "1800000119", "501"], nowEpochSec: 1_800_000_000) == nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "1802592001", "501"], nowEpochSec: 1_800_000_000) == nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "\(Int64.min)", "501"], nowEpochSec: 1_800_000_000) == nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "schedule", "\(Int64.max)", "501"], nowEpochSec: 1_800_000_000) == nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "cancel", "1800000300", "501"], nowEpochSec: 1_800_000_000) != nil
                && WakeAdminHelper.parseArgs(["staylid-wake-helper", "bogus", "1800000300", "501"], nowEpochSec: 1_800_000_000) == nil
            let scriptOK = defaultSchedFail && defaultCancelFail && !adminRunnerInvoked
                && scriptSched == "/usr/bin/env -i /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper schedule 1800000000 501"
                && scriptCancel == "/usr/bin/env -i /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper cancel 1800000000 501"
                && !(scriptSched ?? "").contains("relative")
                && !(scriptSched ?? "").contains("pmset")
                && badUIDScript == nil && badEpochScript == nil && helperParseOK

            sCheck("Check 27: v1.4.0 fail-closed AC/thermal, Watchdog readiness/exit, async SystemPowerWakeMonitor+stop, record-scoped DarkWakeBridgeAssertion, fail-closed helper default & zero sudoers expansion",
                   ruleExact && acCheckOK && watchdogGateOK && monitorOK && bridgeOK && scriptOK)
        }

        // Check 28: Strict ISO-8601/DST, wake CLI bounds, overflow/persisted validation, atomic store, and privileged-commit transaction (899/900 raw aggregate, wrong type, duplicates, concurrent snapshots)
        do {
            // 1. Strict ISO-8601 & DST fall-back disambiguation
            let dstPDT = ScheduledWakeStore.parseStrictISO8601("2026-11-01T01:30:00-07:00")
            let dstPST = ScheduledWakeStore.parseStrictISO8601("2026-11-01T01:30:00-08:00")
            let dstAmbiguous = ScheduledWakeStore.parseStrictISO8601("2026-11-01T01:30:00") // no TZ -> MUST reject
            let badSpace = ScheduledWakeStore.parseStrictISO8601("2026-12-10 03:00:00Z")
            let badFeb30 = ScheduledWakeStore.parseStrictISO8601("2026-02-30T10:00:00Z")
            let badNonLeap = ScheduledWakeStore.parseStrictISO8601("2026-02-29T10:00:00Z")
            let okLeap = ScheduledWakeStore.parseStrictISO8601("2028-02-29T10:00:00Z")
            let roundtripOK = dstPDT.map { ScheduledWakeStore.parseStrictISO8601(ScheduledWakeStore.formatISO8601UTC($0)) == $0 } == true
            let isoOK = dstPDT != nil && dstPST != nil && (dstPST! - dstPDT! == 3600)
                && dstAmbiguous == nil && badSpace == nil && badFeb30 == nil && badNonLeap == nil && okLeap != nil && roundtripOK

            // 2. CLI wake parser bounds (horizon +2m..+30d, hold 1m..60m, list, cancel, conflict rejection)
            let baseNow: Int64 = 1_800_000_000
            let minTargetISO = ScheduledWakeStore.formatISO8601UTC(baseNow + 120)
            let tooSoonISO = ScheduledWakeStore.formatISO8601UTC(baseNow + 119)
            let maxTargetISO = ScheduledWakeStore.formatISO8601UTC(baseNow + 2_592_000)
            let tooFarISO = ScheduledWakeStore.formatISO8601UTC(baseNow + 2_592_001)
            let cliParseOK = CLIClient.parseWakeArgs(["--at", minTargetISO, "--hold", "5m", "--label", "nightly"], nowEpochSec: baseNow) == .schedule(targetEpochSec: baseNow + 120, holdSec: 300, label: "nightly", json: false)
                && CLIClient.parseWakeArgs(["--at", maxTargetISO, "--hold", "60m", "--json"], nowEpochSec: baseNow) == .schedule(targetEpochSec: baseNow + 2_592_000, holdSec: 3600, label: "wake", json: true)
                && CLIClient.parseWakeArgs(["--in", "4h30m", "--hold", "1m", "--label", "job"], nowEpochSec: baseNow) == .schedule(targetEpochSec: baseNow + 16_200, holdSec: 60, label: "job", json: false)
                && CLIClient.parseWakeArgs(["--in", "30d"], nowEpochSec: baseNow) == .schedule(targetEpochSec: baseNow + 2_592_000, holdSec: 300, label: "wake", json: false)
                && CLIClient.parseWakeArgs(["--at", tooSoonISO], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--at", tooFarISO], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--in", "119s"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--in", "31d"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--in", "10m", "--hold", "59s"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--in", "10m", "--hold", "61m"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--at", minTargetISO, "--in", "10m"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["--at", "2026-12-10T03:00:00"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["list"], nowEpochSec: baseNow) == .list(json: false)
                && CLIClient.parseWakeArgs(["list", "--json"], nowEpochSec: baseNow) == .list(json: true)
                && CLIClient.parseWakeArgs(["cancel", "wake-1a2b3c4d5e6f"], nowEpochSec: baseNow) == .cancel(id: "wake-1a2b3c4d5e6f", all: false, json: false)
                && CLIClient.parseWakeArgs(["cancel", "--all", "--json"], nowEpochSec: baseNow) == .cancel(id: nil, all: true, json: true)
                && CLIClient.parseWakeArgs(["cancel"], nowEpochSec: baseNow) == nil
                && CLIClient.parseWakeArgs(["cancel", "wake-1a2b", "--all"], nowEpochSec: baseNow) == nil
                && CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "wake", "list"])
                // MARKED EDIT (2026-12-10, v1.5.0 security spec B13): WakeAdminHelper.flag removed; literal verifies removed flag is not treated as a CLI subcommand.
                && !CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", "--wake-helper", "schedule", "1800000300", "501"])

            // 3. Overflow guards (Int64.min/max) & validPersistedRecord rejection on load
            let dir = NSTemporaryDirectory() + "sl28-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let storeURL = URL(fileURLWithPath: dir).appendingPathComponent("scheduled_wakes.json")
            let rawStore = ScheduledWakeStore(fileURL: storeURL)
            let overflowOK = rawStore.validateAdd(targetEpochSec: Int64.min, holdSec: 300, owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) == .invalidTimestamp
                && rawStore.validateAdd(targetEpochSec: Int64.max, holdSec: 300, owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) == .invalidTimestamp
                && { if case .failure(.invalidTimestamp) = rawStore.addValidatedRecord(targetEpochSec: Int64.min, holdSec: 300, label: "x", owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) { return true }; return false }()
            // Write out-of-range epoch & invalid hold records to disk -> load() must reject entire corrupt file
            let corruptURL = URL(fileURLWithPath: dir).appendingPathComponent("corrupt.json")
            let badRec = ScheduledWakeRecord(id: "wake-bad1", targetEpochSec: Int64.max - 10, holdSec: 300, label: "ok", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            if let badData = try? JSONEncoder().encode([badRec]) { try? badData.write(to: corruptURL) }
            let badLoaded = ScheduledWakeStore(fileURL: corruptURL)
            let badHoldRec = ScheduledWakeRecord(id: "wake-bad2", targetEpochSec: baseNow + 300, holdSec: 999_999, label: "ok", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            let badLabelRec = ScheduledWakeRecord(id: "wake-bad3", targetEpochSec: baseNow + 300, holdSec: 300, label: "  bad\nlabel ", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            let badReasonRec = ScheduledWakeRecord(id: "wake-bad4", targetEpochSec: baseNow + 300, holdSec: 300, label: "ok", owner: ScheduledWakeStore.ownerForUID(), status: .declined, reason: String(repeating: "x", count: ScheduledWakeStore.maxReasonBytes + 1), createdAt: baseNow, resolvedAt: baseNow)
            let badOwnerRec = ScheduledWakeRecord(id: "wake-bad5", targetEpochSec: baseNow + 300, holdSec: 300, label: "ok", owner: "com.evil.other", status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            // Duplicate active OS identity (two distinct IDs sharing owner+targetEpochSec) must be rejected on load!
            let dupOSURL = URL(fileURLWithPath: dir).appendingPathComponent("dup-os.json")
            let dupA = ScheduledWakeRecord(id: "wake-dup0001", targetEpochSec: baseNow + 500, holdSec: 300, label: "a", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            let dupB = ScheduledWakeRecord(id: "wake-dup0002", targetEpochSec: baseNow + 500, holdSec: 300, label: "b", owner: ScheduledWakeStore.ownerForUID(), status: .pendingAdd, reason: nil, createdAt: baseNow, resolvedAt: nil)
            if let dupData = try? JSONEncoder().encode([dupA, dupB]) { try? dupData.write(to: dupOSURL) }
            let dupOSLoaded = ScheduledWakeStore(fileURL: dupOSURL)
            // Excess record count (> 64 history or > 9 active) must be rejected on load!
            let overHistURL = URL(fileURLWithPath: dir).appendingPathComponent("over-hist.json")
            let overHistRecs = (0..<65).map { i in
                ScheduledWakeRecord(id: String(format: "wake-oh%04d", i), targetEpochSec: baseNow - Int64(100 + i), holdSec: 60, label: "h\(i)", owner: ScheduledWakeStore.ownerForUID(), status: .declined, reason: "on_battery", createdAt: baseNow - 500, resolvedAt: baseNow - 100)
            }
            if let d = try? JSONEncoder().encode(overHistRecs) { try? d.write(to: overHistURL) }
            let overHistLoaded = ScheduledWakeStore(fileURL: overHistURL)
            let overActURL = URL(fileURLWithPath: dir).appendingPathComponent("over-act.json")
            let overActRecs = (0..<10).map { i in
                ScheduledWakeRecord(id: String(format: "wake-oa%04d", i), targetEpochSec: baseNow + Int64(600 + i * 60), holdSec: 60, label: "a\(i)", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            }
            if let d = try? JSONEncoder().encode(overActRecs) { try? d.write(to: overActURL) }
            let overActLoaded = ScheduledWakeStore(fileURL: overActURL)
            // 8-scheduled + 1-reserved accepted journal (9 active): convert 1 scheduled -> reserved (now 7 scheduled + 2 reserved = 9 active) ->
            // writer MUST refuse a 10th active record so reload never rejects the journal, and reload preserves all 9 records!
            let cap9URL = URL(fileURLWithPath: dir).appendingPathComponent("cap9.json")
            var cap9Recs: [ScheduledWakeRecord] = (0..<8).map { i in
                ScheduledWakeRecord(id: String(format: "wake-c9s%03d", i), targetEpochSec: baseNow + Int64(600 + i * 600), holdSec: 60, label: "s\(i)", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            }
            cap9Recs.append(ScheduledWakeRecord(id: "wake-c9r000", targetEpochSec: baseNow + 9000, holdSec: 60, label: "r0", owner: ScheduledWakeStore.ownerForUID(), status: .reserved, reason: nil, createdAt: baseNow, resolvedAt: baseNow))
            if let d = try? JSONEncoder().encode(cap9Recs) { try? d.write(to: cap9URL) }
            let cap9Store = ScheduledWakeStore(fileURL: cap9URL)
            let cap9LoadedInit = cap9Store.allRecords().count == 9
            let cap9ReservedOne: Bool = {
                if case .success(let r) = cap9Store.reserveRecord(id: "wake-c9s000", owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) {
                    return r.status == .reserved
                }
                return false
            }()
            let cap9ValRefused = cap9Store.validateAdd(targetEpochSec: baseNow + 12_000, holdSec: 60, owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) == .quotaExceeded
            let cap9PendRefused: Bool = {
                if case .failure(.quotaExceeded) = cap9Store.createPendingAdd(targetEpochSec: baseNow + 12_000, holdSec: 60, label: "ten", owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) { return true }
                return false
            }()
            let cap9AddRefused: Bool = {
                if case .failure(.quotaExceeded) = cap9Store.addValidatedRecord(targetEpochSec: baseNow + 12_000, holdSec: 60, label: "ten", owner: ScheduledWakeStore.ownerForUID(), nowEpochSec: baseNow) { return true }
                return false
            }()
            let cap9Reloaded = ScheduledWakeStore(fileURL: cap9URL).allRecords()
            let cap9ReloadOK = cap9LoadedInit && cap9ReservedOne && cap9ValRefused && cap9PendRefused && cap9AddRefused
                && cap9Reloaded.count == 9 && cap9Reloaded.filter({ $0.status == .reserved }).count == 2 && cap9Reloaded.filter({ $0.status == .scheduled }).count == 7

            let persistedGuardOK = badLoaded.allRecords().isEmpty
                && dupOSLoaded.allRecords().isEmpty
                && overHistLoaded.allRecords().isEmpty
                && overActLoaded.allRecords().isEmpty
                && cap9ReloadOK
                && !ScheduledWakeStore.validPersistedRecord(badRec)
                && !ScheduledWakeStore.validPersistedRecord(badHoldRec)
                && !ScheduledWakeStore.validPersistedRecord(badLabelRec)
                && !ScheduledWakeStore.validPersistedRecord(badReasonRec)
                && !ScheduledWakeStore.validPersistedRecord(badOwnerRec)

            // 4. Atomic ScheduledWakeStore persistence + per-UID quota 8/9 + cancel frees slot
            let backend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            let coord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: storeURL),
                backend: backend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 1) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowEpochSec: { baseNow }
            )
            var addedIDs: [String] = []
            for idx in 1...8 {
                if case .success(let rec) = coord.scheduleWake(targetEpochSec: baseNow + Int64(idx * 600), holdSec: 300, label: "w\(idx)") {
                    addedIDs.append(rec.id)
                }
            }
            let ninthRejected: Bool = {
                if case .failure(.quotaExceeded) = coord.scheduleWake(targetEpochSec: baseNow + 9 * 600, holdSec: 300, label: "w9") { return true }
                return false
            }()
            let reloaded = ScheduledWakeStore(fileURL: storeURL)
            let persistedOK = addedIDs.count == 8 && reloaded.activeScheduledRecords(forOwner: coord.owner).count == 8
                && reloaded.allRecords().allSatisfy { $0.owner == ScheduledWakeStore.ownerForUID() }
            var cancelFreesOK = false
            if let firstID = addedIDs.first, case .success = coord.cancelWake(id: firstID) {
                if case .success = coord.scheduleWake(targetEpochSec: baseNow + 10 * 600, holdSec: 300, label: "w10") {
                    cancelFreesOK = true
                }
            }

            // 5. Privileged-commit transaction fixture: last accepted aggregate slot (898 -> 899), next refusal (899 -> 900),
            //    undecodable raw OS entries counted against aggregate AND failing closed on per-UID headroom,
            //    wrong type ignored by matchesOSIdentity, duplicate refused, and two sequential commits from same pre-auth snapshot!
            let storeURL2 = URL(fileURLWithPath: dir).appendingPathComponent("tx.json")
            let txBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            // Seed 898 decoded entries (897 other + 1 wrong-type poweron owned by us at targetEpoch = baseNow + 600).
            let ourOwner = ScheduledWakeStore.ownerForUID()
            var seeded = (0..<897).map { OSScheduledPowerEvent(timeEpochSec: baseNow + Int64(2000 + $0), type: kIOPMAutoWakeOrPowerOn as String, owner: "other.app") }
            seeded.append(OSScheduledPowerEvent(timeEpochSec: baseNow + 600, type: kIOPMAutoPowerOn as String, owner: ourOwner))
            txBackend.seedEvents(seeded)
            let coordTx = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: storeURL2), backend: txBackend, nowEpochSec: { baseNow })
            // Slot 899 (last accepted aggregate slot; wrong-type event at same instant is NOT a duplicate!)
            var lastSlotID: String? = nil
            let lastSlotAccepted: Bool = {
                if case .success(let rec) = coordTx.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "slot899") {
                    lastSlotID = rec.id
                    return true
                }
                return false
            }()
            // Next schedule would leave 900 entries -> MUST refuse with .osQuotaExceeded!
            let nextSlotRefused: Bool = {
                if case .failure(.osQuotaExceeded) = coordTx.scheduleWake(targetEpochSec: baseNow + 900, holdSec: 300, label: "slot900") { return true }
                return false
            }()
            // Cancellation remains available even at 899/900 quota, and MUST NOT delete the wrong-type event!
            var cancelAtQuotaOK = false
            if let lid = lastSlotID, case .success = coordTx.cancelWake(id: lid) {
                let wrongTypeStillThere = txBackend.currentEvents().contains { $0.owner == ourOwner && $0.type == (kIOPMAutoPowerOn as String) && $0.timeEpochSec == baseNow + 600 }
                let wakeTypeGone = !txBackend.currentEvents().contains { ScheduledWakeStore.matchesOSIdentity($0, epoch: baseNow + 600, owner: ourOwner) }
                cancelAtQuotaOK = wrongTypeStillThere && wakeTypeGone
            }
            // Two sequential commits with the exact same pre-authorization snapshot:
            // Both pass pre-auth (rawCount == 898); first commits (rawCount -> 899); second MUST be refused inside the serialized transaction!
            let seq1 = txBackend.scheduleWake(targetEpochSec: baseNow + 1200, owner: ourOwner)
            let seq2SameTarget = txBackend.scheduleWake(targetEpochSec: baseNow + 1200, owner: ourOwner)
            // Free 1 slot so aggregate is 898, then test exact duplicate target
            var trimmed = txBackend.currentEvents()
            if let otherIdx = trimmed.firstIndex(where: { $0.owner == "other.app" }) { trimmed.remove(at: otherIdx) }
            txBackend.seedEvents(trimmed)
            let dupRefused = txBackend.scheduleWake(targetEpochSec: baseNow + 1200, owner: ourOwner)
            // Incomplete OS inventory (`decodeFailureCount > 0`):
            // (a) when rawCount + 1 >= 900 -> aggregate refusal `.osQuotaExceeded`
            txBackend.extraRawUnparsedEntries = 10 // 898 + 10 = 908 >= 900
            let unparsedAggRefused = txBackend.scheduleWake(targetEpochSec: baseNow + 1500, owner: ourOwner)
            // (b) when rawCount + 1 < 900 -> MUST still fail closed (`os_inventory_incomplete`) because per-UID headroom cannot be established!
            txBackend.seedEvents([])
            txBackend.extraRawUnparsedEntries = 1 // rawCount == 1 < 900, decodeFailureCount == 1
            let unparsedHeadroomRefused = txBackend.scheduleWake(targetEpochSec: baseNow + 1500, owner: ourOwner)
            let coordUnparsedRefused: Bool = {
                if case .failure(.backendFailed("os_inventory_incomplete")) = coordTx.scheduleWake(targetEpochSec: baseNow + 1500, holdSec: 300, label: "incomplete") { return true }
                return false
            }()
            let txCommitOK = lastSlotAccepted && nextSlotRefused && cancelAtQuotaOK
                && { if case .success = seq1 { return true }; return false }()
                && { if case .failure(.osQuotaExceeded) = seq2SameTarget { return true }; return false }()
                && { if case .failure(.duplicateTarget) = dupRefused { return true }; return false }()
                && { if case .failure(.osQuotaExceeded) = unparsedAggRefused { return true }; return false }()
                && { if case .failure(.failed("os_inventory_incomplete")) = unparsedHeadroomRefused { return true }; return false }()
                && coordUnparsedRefused

            sCheck("Check 28: ISO-8601/DST, wake CLI bounds, overflow & persisted validation, atomic store, 8/9 quota & privileged-commit 899/900 raw aggregate + wrong-type + duplicate transaction",
                   isoOK && cliParseOK && overflowOK && persistedGuardOK && ninthRejected && persistedOK && cancelFreesOK && txCommitOK)
        }

        // Check 29: Single-consume [-5s, +90s] fractional window, durable .reserved -> .fired after accept, +90->+91 worker delay, untrusted JSON rejection, reentrancy, write failure, stop invalidation & all pre-enable gates
        do {
            let dir = NSTemporaryDirectory() + "sl29-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let baseNow: Int64 = 1_800_000_000

            // 1. Fractional window [-5.0s, +90.0s], .reserved persisted BEFORE admit, .fired persisted ONLY AFTER accept, duplicate trigger suppression, and +90.5s missed
            var virtualWall: TimeInterval = TimeInterval(baseNow)
            var admitCalls = 0
            var persistedReservedBeforeAdmit = false
            var notYetFiredBeforeAdmit = false
            let storeURL1 = URL(fileURLWithPath: dir).appendingPathComponent("w1.json")
            let store1 = ScheduledWakeStore(fileURL: storeURL1)
            let backend1 = MockWakeSchedulerBackend(nowEpochSec: { Int64(floor(virtualWall)) })
            var bridgeRelCount = 0
            let bridge1 = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { true },
                createAssertion: { _ in (kIOReturnSuccess, 51) },
                releaseAssertion: { _ in bridgeRelCount += 1; return kIOReturnSuccess }
            )
            let coord1 = ScheduledWakeCoordinator(
                store: store1, backend: backend1, bridge: bridge1,
                nowWallSec: { virtualWall },
                isConfirmedOnAC: { true },
                providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) },
                batteryThreshold: { 20 },
                thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: { true },
                isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            coord1.onWakeHoldAdmitted = { rec, onComplete in
                admitCalls += 1
                let fresh = ScheduledWakeStore(fileURL: storeURL1).allRecords().first(where: { $0.id == rec.id })
                persistedReservedBeforeAdmit = (fresh?.status == .reserved)
                notYetFiredBeforeAdmit = (fresh?.status != .fired)
                onComplete(.accepted)
            }
            guard case .success(let w1) = coord1.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "dup-test"),
                  case .success(let wExact90) = coord1.scheduleWake(targetEpochSec: baseNow + 400, holdSec: 60, label: "exact90"),
                  case .success(let wMissed) = coord1.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 60, label: "late-test") else {
                fatalError("Unexpected schedule failure in Check 29")
            }
            // At target - 5.5s -> NOT consumed
            virtualWall = Double(w1.targetEpochSec) - 5.5
            let earlyOut = coord1.evaluateDueWakes()
            let earlyOK = earlyOut.isEmpty && admitCalls == 0 && store1.allRecords().first(where: { $0.id == w1.id })?.status == .scheduled

            // At target - 5.0s -> wall timer + async SystemPowerWakeMonitor -> consumed AT MOST ONCE!
            virtualWall = Double(w1.targetEpochSec) - 5.0
            var pendingMonWake: (() -> Void)?
            let monitor = SystemPowerWakeMonitor(allowPowerChange: { _, _ in }, dispatchWake: { pendingMonWake = $0 })
            monitor.onSystemHasPoweredOn = { _ = coord1.evaluateDueWakes() }
            let outTimer = coord1.evaluateDueWakes()
            monitor.handleMessage(rootPort: 1, messageType: SystemPowerWakeMonitor.msgSystemHasPoweredOn, messageArgument: nil)
            pendingMonWake?()
            let outDup = coord1.evaluateDueWakes()
            let singleConsumeOK = outTimer.count == 1 && outDup.isEmpty && admitCalls == 1
                && persistedReservedBeforeAdmit && notYetFiredBeforeAdmit
                && !bridge1.isHeld && bridgeRelCount == 1
                && store1.allRecords().first(where: { $0.id == w1.id })?.status == .fired

            // Clear w1 active hold so wExact90 can fire at exact +90.0s
            coord1.cancelActiveHoldTimer()
            virtualWall = Double(wExact90.targetEpochSec) + 90.0
            let exact90Out = coord1.evaluateDueWakes()
            let exact90OK = exact90Out.count == 1 && store1.allRecords().first(where: { $0.id == wExact90.id })?.status == .fired

            // At +90.5s (fractional past +90s) -> marked .missed, never fired!
            coord1.cancelActiveHoldTimer()
            virtualWall = Double(wMissed.targetEpochSec) + 90.5
            let missedOut = coord1.evaluateDueWakes()
            let missedRec = store1.allRecords().first(where: { $0.id == wMissed.id })
            let missedOK = missedOut.count == 1 && admitCalls == 2
                && missedRec?.status == .missed && missedRec?.reason == "missed_window"

            // After stop(), repeated evaluation is completely ignored
            guard case .success(let wAfterStop) = coord1.scheduleWake(targetEpochSec: Int64(floor(virtualWall)) + 300, holdSec: 60, label: "post-stop") else {
                fatalError("Unexpected schedule failure")
            }
            coord1.stop()
            virtualWall = Double(wAfterStop.targetEpochSec)
            let postStopOut = coord1.evaluateDueWakes()
            let stopOK = postStopOut.isEmpty && admitCalls == 2

            // 1b. Single-instance lock gate: evaluationPermitted == false blocks evaluateDueWakes() & rearmWallTimer() until acquired!
            var siWall: TimeInterval = TimeInterval(baseNow)
            let siURL = URL(fileURLWithPath: dir).appendingPathComponent("single-inst.json")
            let siBackend = MockWakeSchedulerBackend(nowEpochSec: { Int64(floor(siWall)) })
            var siAdmits = 0
            let siCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: siURL), backend: siBackend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 53) }, releaseAssertion: { _ in kIOReturnSuccess }),
                evaluationPermitted: false,
                nowWallSec: { siWall }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, batteryThreshold: { 20 },
                thermalLevel: { .nominal }, ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            siCoord.onWakeHoldAdmitted = { _, done in siAdmits += 1; done(.accepted) }
            var singleInstanceGateOK = false
            if case .success(let wSI) = siCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "si-gate") {
                siWall = Double(wSI.targetEpochSec)
                let blockedOut = siCoord.evaluateDueWakes()
                let stillSched = siCoord.store.allRecords().first(where: { $0.id == wSI.id })?.status == .scheduled
                siCoord.setSingleInstanceLockAcquired(true)
                let allowedOut = siCoord.evaluateDueWakes()
                singleInstanceGateOK = blockedOut.isEmpty && stillSched && siAdmits == 1 && allowedOut.count == 1
                    && siCoord.store.allRecords().first(where: { $0.id == wSI.id })?.status == .fired
            }
            siCoord.stop()

            // 2. Worker rechecks BOTH window bounds & current ID AFTER armWatchdog():
            //    (a) +90 -> +91 forward delay during armWatchdog -> .missed, zero pmset
            //    (b) backward clock step (< -5s) during armWatchdog -> .declined("before_window"), zero pmset
            //    (c) cancellation during armWatchdog -> .declined("cancelled_before_enable"), zero pmset
            var delayWall: TimeInterval = TimeInterval(baseNow)
            let delayURL = URL(fileURLWithPath: dir).appendingPathComponent("delay91.json")
            let delayBackend = MockWakeSchedulerBackend(nowEpochSec: { Int64(floor(delayWall)) })
            let delayCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: delayURL), backend: delayBackend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 52) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowWallSec: { delayWall },
                isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, batteryThreshold: { 20 },
                thermalLevel: { .nominal }, ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            var pmsetCalledAfter91 = false
            var delayDone = false
            let delaySrv = CLIServer(socketPath: dir + "/delay91.sock")
            let delayWQ = DispatchQueue(label: "sl29.delay91.work")
            let workerGate = DispatchSemaphore(value: 0)
            var stepDuringWatchdog: (() -> Void)? = nil
            var stepDuringACSample: (() -> Void)? = nil
            delayCoord.onWakeHoldAdmitted = { rec, onComplete in
                delayWQ.async { _ = workerGate.wait(timeout: .now() + 2.0) }
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    wakeAdmissionCheck: {
                        guard delayCoord.isCurrentActiveWake(rec.id) else { return .declined("cancelled_before_enable") }
                        if delayWall > Double(rec.targetEpochSec + ScheduledWakeStore.windowLateSec) {
                            return .missed("missed_window")
                        }
                        if delayWall < Double(rec.targetEpochSec - ScheduledWakeStore.windowEarlySec) {
                            return .declined("before_window")
                        }
                        return nil
                    },
                    onWakePreEnableAbort: { abortRes in onComplete(abortRes); delayDone = true },
                    cliServer: delaySrv, workQueue: delayWQ, acquireEffectOwner: { delaySrv },
                    armWatchdog: { stepDuringWatchdog?(); return true },
                    isConfirmedOnAC: { stepDuringACSample?(); return true },
                    performSetSleepDisabled: { _ in pmsetCalledAfter91 = true; return (true, false) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, _, _ in }
                )
            }
            var workerDelay91OK = false
            var workerBackStepOK = false
            var workerCancelDuringWdOK = false
            var workerACStepClockOK = false
            var workerACRevokeIDOK = false
            if case .success(let wDel) = delayCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "delay91"),
               case .success(let wBack) = delayCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 60, label: "backstep"),
               case .success(let wCanWd) = delayCoord.scheduleWake(targetEpochSec: baseNow + 900, holdSec: 60, label: "can-wd"),
               case .success(let wACStep) = delayCoord.scheduleWake(targetEpochSec: baseNow + 1200, holdSec: 60, label: "ac-step"),
               case .success(let wACRev) = delayCoord.scheduleWake(targetEpochSec: baseNow + 1500, holdSec: 60, label: "ac-rev") {
                // (a) +90 -> +91 forward step during armWatchdog
                delayWall = Double(wDel.targetEpochSec) + 90.0
                stepDuringWatchdog = { delayWall = Double(wDel.targetEpochSec) + 91.0 }
                stepDuringACSample = nil
                _ = delayCoord.evaluateDueWakes()
                workerGate.signal()
                let dl = Date().addingTimeInterval(2.0)
                while Date() < dl && !delayDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let recA = ScheduledWakeStore(fileURL: delayURL).allRecords().first(where: { $0.id == wDel.id })
                workerDelay91OK = delayDone && !pmsetCalledAfter91 && recA?.status == .missed && recA?.reason == "missed_window"

                // (b) backward clock step before -5s during armWatchdog
                delayDone = false
                delayWall = Double(wBack.targetEpochSec)
                stepDuringWatchdog = { delayWall = Double(wBack.targetEpochSec) - 10.0 }
                stepDuringACSample = nil
                _ = delayCoord.evaluateDueWakes()
                workerGate.signal()
                let dlB = Date().addingTimeInterval(2.0)
                while Date() < dlB && !delayDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let recB = ScheduledWakeStore(fileURL: delayURL).allRecords().first(where: { $0.id == wBack.id })
                workerBackStepOK = delayDone && !pmsetCalledAfter91 && recB?.status == .declined && recB?.reason == "before_window"

                // (c) cancellation during armWatchdog
                delayDone = false
                delayWall = Double(wCanWd.targetEpochSec)
                stepDuringWatchdog = { delayCoord.invalidateActiveHold(forID: wCanWd.id) }
                stepDuringACSample = nil
                _ = delayCoord.evaluateDueWakes()
                workerGate.signal()
                let dlC = Date().addingTimeInterval(2.0)
                while Date() < dlC && !delayDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let recC = ScheduledWakeStore(fileURL: delayURL).allRecords().first(where: { $0.id == wCanWd.id })
                workerCancelDuringWdOK = delayDone && !pmsetCalledAfter91 && recC?.status == .declined && recC?.reason == "cancelled_before_enable"

                // (d) clock steps past +90s inside isConfirmedOnAC() AFTER armWatchdog, before final predicate -> zero mutator calls!
                delayDone = false
                delayWall = Double(wACStep.targetEpochSec) + 90.0
                stepDuringWatchdog = nil
                stepDuringACSample = { delayWall = Double(wACStep.targetEpochSec) + 91.0 }
                _ = delayCoord.evaluateDueWakes()
                workerGate.signal()
                let dlD = Date().addingTimeInterval(2.0)
                while Date() < dlD && !delayDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let recD = ScheduledWakeStore(fileURL: delayURL).allRecords().first(where: { $0.id == wACStep.id })
                workerACStepClockOK = delayDone && !pmsetCalledAfter91 && recD?.status == .missed && recD?.reason == "missed_window"

                // (e) ID revoked inside isConfirmedOnAC() AFTER armWatchdog, before final predicate -> zero mutator calls!
                delayDone = false
                delayWall = Double(wACRev.targetEpochSec)
                stepDuringWatchdog = nil
                stepDuringACSample = { delayCoord.invalidateActiveHold(forID: wACRev.id) }
                _ = delayCoord.evaluateDueWakes()
                workerGate.signal()
                let dlE = Date().addingTimeInterval(2.0)
                while Date() < dlE && !delayDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let recE = ScheduledWakeStore(fileURL: delayURL).allRecords().first(where: { $0.id == wACRev.id })
                workerACRevokeIDOK = delayDone && !pmsetCalledAfter91 && recE?.status == .declined && recE?.reason == "cancelled_before_enable"
            }
            delayCoord.stop()

            // 3. Untrusted locally-edited JSON record (not in OS inventory) refused; post-claim enable failure records .declined (never .fired);
            //    reentrant evaluation while admission pending never steals bridge; failed reserve write skips watchdog/bridge; failed terminal write keeps .reserved!
            var secWall: TimeInterval = TimeInterval(baseNow)
            let forgedURL = URL(fileURLWithPath: dir).appendingPathComponent("forged.json")
            let forgedRec = ScheduledWakeRecord(id: "wake-forged01", targetEpochSec: baseNow + 300, holdSec: 60, label: "forged", owner: ScheduledWakeStore.ownerForUID(), status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            if let d = try? JSONEncoder().encode([forgedRec]) { try? d.write(to: forgedURL) }
            var forgedAdmitted = false
            let forgedCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: forgedURL), backend: MockWakeSchedulerBackend(nowEpochSec: { baseNow }),
                nowWallSec: { secWall }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            forgedCoord.onWakeHoldAdmitted = { _, done in forgedAdmitted = true; done(.accepted) }
            secWall = Double(forgedRec.targetEpochSec)
            _ = forgedCoord.evaluateDueWakes()
            let forgedReloaded = ScheduledWakeStore(fileURL: forgedURL).allRecords().first(where: { $0.id == forgedRec.id })
            let forgedRejectedOK = !forgedAdmitted && forgedReloaded?.status == .declined && forgedReloaded?.reason == "unverified_record"
            forgedCoord.stop()

            // Post-claim enable failure + reentrancy + write failure during reserve & terminal update
            var edgeWall: TimeInterval = TimeInterval(baseNow)
            let edgeURL = URL(fileURLWithPath: dir).appendingPathComponent("edge.json")
            let edgeStore = ScheduledWakeStore(fileURL: edgeURL)
            let edgeBackend = MockWakeSchedulerBackend(nowEpochSec: { Int64(floor(edgeWall)) })
            var edgeWdCalls = 0, edgeBridgeCreates = 0, edgeRevoked = false
            let edgeBridge = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { true },
                createAssertion: { _ in edgeBridgeCreates += 1; return (kIOReturnSuccess, IOPMAssertionID(edgeBridgeCreates)) },
                releaseAssertion: { _ in kIOReturnSuccess }
            )
            let edgeCoord = ScheduledWakeCoordinator(
                store: edgeStore, backend: edgeBackend, bridge: edgeBridge,
                nowWallSec: { edgeWall }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { edgeWdCalls += 1; return true }, isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            edgeCoord.onWakeHoldRevoked = { _, _ in edgeRevoked = true }
            guard case .success(let wFailEnable) = edgeCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "fail-en"),
                  case .success(let wReentrant) = edgeCoord.scheduleWake(targetEpochSec: baseNow + 301, holdSec: 60, label: "reent"),
                  case .success(let wWriteFailReserve) = edgeCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 60, label: "wf-res"),
                  case .success(let wWriteFailTerm) = edgeCoord.scheduleWake(targetEpochSec: baseNow + 900, holdSec: 60, label: "wf-term") else {
                fatalError("Unexpected schedule failure in Check 29 edge")
            }
            var pendingCompletion: ((ScheduledWakeCoordinator.WakeAdmissionResult) -> Void)?
            var reentrantSecondAdmit = false
            edgeCoord.onWakeHoldAdmitted = { rec, done in
                if rec.id == wFailEnable.id {
                    pendingCompletion = done
                    // Reentrant evaluation while wFailEnable is still pending -> wReentrant MUST NOT steal bridge!
                    _ = edgeCoord.evaluateDueWakes()
                } else if rec.id == wReentrant.id {
                    reentrantSecondAdmit = true
                    done(.accepted)
                } else {
                    done(.accepted)
                }
            }
            edgeWall = Double(wFailEnable.targetEpochSec)
            _ = edgeCoord.evaluateDueWakes()
            let reentrantDeclined = edgeStore.allRecords().first(where: { $0.id == wReentrant.id })?.status == .declined && !reentrantSecondAdmit
            pendingCompletion?(.declined("enable_failed"))
            let postClaimFailOK = edgeStore.allRecords().first(where: { $0.id == wFailEnable.id })?.status == .declined
                && edgeStore.allRecords().first(where: { $0.id == wFailEnable.id })?.reason == "enable_failed"
                && !edgeBridge.isHeld && reentrantDeclined

            // Write failure during reserve -> zero watchdog, zero bridge
            let wdBefore = edgeWdCalls, brBefore = edgeBridgeCreates
            edgeStore.writeHookForTesting = { _ in false }
            edgeWall = Double(wWriteFailReserve.targetEpochSec)
            _ = edgeCoord.evaluateDueWakes()
            let writeFailReserveOK = edgeWdCalls == wdBefore && edgeBridgeCreates == brBefore
                && edgeStore.allRecords().first(where: { $0.id == wWriteFailReserve.id })?.status == .scheduled
            edgeStore.writeHookForTesting = nil

            // Write failure during terminal `.fired` update -> durable `.reserved` stays on disk & hold is revoked!
            var allowReserveOnly = true
            edgeCoord.onWakeHoldAdmitted = { _, done in
                edgeStore.writeHookForTesting = { _ in false } // fail terminal .fired write!
                done(.accepted)
            }
            edgeWall = Double(wWriteFailTerm.targetEpochSec)
            _ = edgeCoord.evaluateDueWakes()
            edgeStore.writeHookForTesting = nil
            allowReserveOnly = false
            _ = allowReserveOnly
            let writeFailTermOK = edgeRevoked && edgeStore.allRecords().first(where: { $0.id == wWriteFailTerm.id })?.status == .reserved
            edgeCoord.stop()

            // 4. All fail-closed pre-enable gates (feeding providing == nil through Power.isConfirmedACPowerSource directly!)
            func testDecline(
                name: String,
                providing: String? = kIOPSACPowerValue as String,
                battery: BatteryReading? = BatteryReading(onBattery: false, percent: 100),
                threshold: Int = 20,
                thermal: ThermalLevel = .nominal,
                rule: Bool = true,
                watchdogOK: Bool = true,
                bridgeCreateOK: Bool = true,
                busyOrPaused: Bool = false,
                expectedReasonPrefix: String
            ) -> Bool {
                var t = baseNow
                let url = URL(fileURLWithPath: dir).appendingPathComponent("dec-\(name).json")
                var fired = false
                let acProvider: () -> Bool = { Power.isConfirmedACPowerSource(providing) && (battery?.onBattery != true) }
                let b = DarkWakeBridgeAssertion(
                    isConfirmedOnAC: acProvider,
                    createAssertion: { _ in bridgeCreateOK ? (kIOReturnSuccess, 12) : (kIOReturnError, 0) },
                    releaseAssertion: { _ in kIOReturnSuccess }
                )
                let c = ScheduledWakeCoordinator(
                    store: ScheduledWakeStore(fileURL: url),
                    backend: MockWakeSchedulerBackend(nowEpochSec: { t }),
                    bridge: b,
                    nowEpochSec: { t },
                    isConfirmedOnAC: acProvider,
                    providingPowerSource: { providing },
                    batteryReading: { battery },
                    batteryThreshold: { threshold },
                    thermalLevel: { thermal },
                    ruleAvailable: { rule },
                    armWatchdog: { watchdogOK },
                    isAppBusyOrPaused: { busyOrPaused },
                    dispatchMain: { $0() }
                )
                c.onWakeHoldAdmitted = { _, done in fired = true; done(.accepted) }
                guard case .success(let rec) = c.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: name) else { return false }
                t = rec.targetEpochSec + 10
                let outs = c.evaluateDueWakes()
                c.stop()
                let reloaded = ScheduledWakeStore(fileURL: url).allRecords().first(where: { $0.id == rec.id })
                return !fired && !b.isHeld && outs.count == 1
                    && reloaded?.status == .declined
                    && (reloaded?.reason?.hasPrefix(expectedReasonPrefix) == true)
            }

            let gateBattery = testDecline(name: "bat", providing: kIOPSBatteryPowerValue as String, battery: BatteryReading(onBattery: true, percent: 85), expectedReasonPrefix: "on_battery")
            let gateUnknown = testDecline(name: "nilprov", providing: nil, battery: BatteryReading(onBattery: false, percent: 85), expectedReasonPrefix: "unknown_power_source")
            let gateNilBat = testDecline(name: "nilbat", providing: kIOPSACPowerValue as String, battery: nil, threshold: 20, expectedReasonPrefix: "battery_unavailable")
            let gateThermalSerious = testDecline(name: "therm-s", thermal: .serious, expectedReasonPrefix: "thermal_")
            let gateThermalCrit = testDecline(name: "therm-c", thermal: .critical, expectedReasonPrefix: "thermal_")
            let gateRule = testDecline(name: "rule", rule: false, expectedReasonPrefix: "missing_rule")
            let gateWatchdog = testDecline(name: "wd", watchdogOK: false, expectedReasonPrefix: "watchdog_unavailable")
            let gateBridge = testDecline(name: "bridge", bridgeCreateOK: false, expectedReasonPrefix: "bridge_assertion_failed")
            let gateBusy = testDecline(name: "busy", busyOrPaused: true, expectedReasonPrefix: "app_busy_or_paused")

            sCheck("Check 29: Single-instance gate, fractional [-5s,+90s] window, durable .reserved->.fired, post-watchdog/post-AC +91/backstep/cancel abort, untrusted JSON refusal, reentrancy, write failures, stop invalidation & all decline gates",
                   earlyOK && singleConsumeOK && exact90OK && missedOK && stopOK && singleInstanceGateOK
                   && workerDelay91OK && workerBackStepOK && workerCancelDuringWdOK && workerACStepClockOK && workerACRevokeIDOK
                   && forgedRejectedOK && postClaimFailOK && writeFailReserveOK && writeFailTermOK
                   && gateBattery && gateUnknown && gateNilBat && gateThermalSerious && gateThermalCrit && gateRule && gateWatchdog && gateBridge && gateBusy)
        }

        // Check 30: Integrated unplug at all 4 timings, rollback failure -> recovery without userHeld, Off before worker entry, critical thermal, mixed-ownership + pending AC-scoped eviction, AC-linger pre-callback gap & stale expiry ID
        do {
            let dir = NSTemporaryDirectory() + "sl30-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let baseNow: Int64 = 1_800_000_000

            // Timing (a): Unplug BEFORE scheduled clock fires (battery AND unknown power source) -> declined pre-fire, zero bridge, zero enable!
            var tA = baseNow
            var provA: String? = kIOPSBatteryPowerValue as String
            var batA: BatteryReading? = BatteryReading(onBattery: true, percent: 85)
            var admitCallsA = 0, bridgeCreatesA = 0
            let acCheckA: () -> Bool = { Power.isConfirmedACPowerSource(provA) && batA?.onBattery != true }
            let bridgeA = DarkWakeBridgeAssertion(
                isConfirmedOnAC: acCheckA,
                createAssertion: { _ in bridgeCreatesA += 1; return (kIOReturnSuccess, 31) },
                releaseAssertion: { _ in kIOReturnSuccess }
            )
            let coordA = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: URL(fileURLWithPath: dir).appendingPathComponent("ta.json")),
                backend: MockWakeSchedulerBackend(nowEpochSec: { tA }),
                bridge: bridgeA, nowEpochSec: { tA },
                isConfirmedOnAC: acCheckA,
                providingPowerSource: { provA },
                batteryReading: { batA },
                batteryThreshold: { 20 }, thermalLevel: { .nominal }, ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            coordA.onWakeHoldAdmitted = { _, onComplete in admitCallsA += 1; onComplete(.accepted) }
            var timingAOK = false
            if case .success(let recABat) = coordA.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "pre-bat"),
               case .success(let recAUnk) = coordA.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "pre-unk") {
                tA = recABat.targetEpochSec
                _ = coordA.evaluateDueWakes()
                provA = nil; batA = BatteryReading(onBattery: false, percent: 85)
                tA = recAUnk.targetEpochSec
                _ = coordA.evaluateDueWakes()
                let stBat = coordA.store.allRecords().first(where: { $0.id == recABat.id })
                let stUnk = coordA.store.allRecords().first(where: { $0.id == recAUnk.id })
                timingAOK = admitCallsA == 0 && bridgeCreatesA == 0 && !bridgeA.isHeld
                    && stBat?.status == .declined && stBat?.reason == "on_battery"
                    && stUnk?.status == .declined && stUnk?.reason == "unknown_power_source"
            }
            coordA.stop()

            // Timing (b1): Unplug DURING setSleepDisabled(true) enable -> rollback + bridge release + wake revoked
            var acDuringEnable = true
            var revokedRecordID: String? = nil
            var revokedReason: String? = nil
            var bridgeRel = 0
            let bridgeB = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { acDuringEnable },
                createAssertion: { _ in (kIOReturnSuccess, 33) },
                releaseAssertion: { _ in bridgeRel += 1; return kIOReturnSuccess }
            )
            var tB = baseNow
            let coordB = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: URL(fileURLWithPath: dir).appendingPathComponent("tb.json")),
                backend: MockWakeSchedulerBackend(nowEpochSec: { tB }),
                bridge: bridgeB, nowEpochSec: { tB },
                isConfirmedOnAC: { acDuringEnable },
                providingPowerSource: { acDuringEnable ? (kIOPSACPowerValue as String) : (kIOPSBatteryPowerValue as String) },
                batteryReading: { BatteryReading(onBattery: !acDuringEnable, percent: 90) },
                batteryThreshold: { 20 }, thermalLevel: { .nominal }, ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            coordB.onWakeHoldAdmitted = { _, onComplete in
                acDuringEnable = false
                onComplete(.accepted)
            }
            coordB.onWakeHoldRevoked = { recID, reason in revokedRecordID = recID; revokedReason = reason }
            var timingBOK = false
            if case .success(let recB) = coordB.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "mid-enable") {
                tB = recB.targetEpochSec
                _ = coordB.evaluateDueWakes()
                let st = coordB.store.allRecords().first(where: { $0.id == recB.id })
                timingBOK = revokedRecordID == recB.id && revokedReason == "ac_lost_during_enable" && !bridgeB.isHeld && bridgeRel == 1 && st?.status == .declined
            }
            coordB.stop()

            // Timing (b2): executeSetSleepDisabledEffect confirmed rollback AND failed rollback -> reducer enters ownerless recovery with zero implicit userHeld!
            var rollbackCalls: [Bool] = []
            var rbDone = false, rbOK = true, rbConfirmed = false
            var failRbDone = false, failRbConfirmed = true
            var offBeforeWorkerPmsetCalled = false, offBeforeWorkerDone = false
            do {
                let srvRB = CLIServer(socketPath: dir + "/rb.sock")
                let wq = DispatchQueue(label: "sl30.rb.work")
                var acStep = 0
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    cliServer: srvRB, workQueue: wq, acquireEffectOwner: { srvRB },
                    armWatchdog: { true },
                    isConfirmedOnAC: { acStep += 1; return acStep == 1 },
                    performSetSleepDisabled: { flag in rollbackCalls.append(flag); return (true, !flag) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, ok, conf in rbDone = true; rbOK = ok; rbConfirmed = conf }
                )
                let dl = Date().addingTimeInterval(2.0)
                while Date() < dl && !rbDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

                // Failed rollback case: pmset 1 succeeds, AC drops, pmset 0 FAILS (confirmedEnabled == false)!
                var failState = StayLidState()
                failState.battery = BatteryReading(onBattery: false, percent: 95); failState.confirmedAC = true; failState.lidClosed = true
                _ = StayLidCore.reduce(&failState, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
                var acStep2 = 0
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    cliServer: srvRB, workQueue: wq, acquireEffectOwner: { srvRB },
                    armWatchdog: { true },
                    isConfirmedOnAC: { acStep2 += 1; return acStep2 == 1 },
                    performSetSleepDisabled: { flag in flag ? (true, false) : (false, false) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, ok, conf in
                        failRbConfirmed = conf
                        _ = StayLidCore.reduce(&failState, event: .enableCompleted(ok: ok, rollbackConfirmed: conf), now: 101)
                        _ = StayLidCore.reduce(&failState, event: .systemSync(sleepDisabled: true, ruleAvailable: true), now: 102)
                        failRbDone = !failState.userHeld && failState.isOn && failState.isRecoveringOwnerlessDisable && !failState.wakeHoldActive
                    }
                )
                let dl2 = Date().addingTimeInterval(2.0)
                while Date() < dl2 && !failRbDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

                // Off accepted between work enqueue and worker entry -> wakeAdmissionCheck aborts BEFORE pmset!
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    wakeAdmissionCheck: { .declined("cancelled_before_enable") },
                    cliServer: srvRB, workQueue: wq, acquireEffectOwner: { srvRB },
                    armWatchdog: { true }, isConfirmedOnAC: { true },
                    performSetSleepDisabled: { _ in offBeforeWorkerPmsetCalled = true; return (true, false) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, ok, conf in offBeforeWorkerDone = !ok && conf }
                )
                let dl3 = Date().addingTimeInterval(2.0)
                while Date() < dl3 && !offBeforeWorkerDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            }
            let timingBRollbackOK = rbDone && !rbOK && rbConfirmed && rollbackCalls == [true, false]
                && failRbDone && !failRbConfirmed
                && offBeforeWorkerDone && !offBeforeWorkerPmsetCalled

            // Timing (c) & (d): Integrated live CLIServer + StayLidCore mixed ownership, pending AC-scoped eviction,
            // steady-hold unplug, critical thermal revocation, AC-only linger pre-callback gap & stale hold expiry ID!
            let sockD = dir + "/cli-d.sock"
            let monoClock: TimeInterval = 10_000
            let srvD = CLIServer(socketPath: sockD, nowMonoSec: { monoClock })
            var timingCDOK = false
            if srvD.start() {
                // Phase 1: Admit a REGULAR lease while user owns awake state
                srvD.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: false, hasNonWakeNonCLIOwner: true)
                guard let fdReg = CLIClient.connect(socketPath: sockD) else { srvD.stop(); fatalError("connect reg failed") }
                defer { close(fdReg) }
                _ = CLIProtocol.writeLine(fd: fdReg, "LEASE_ACQUIRE key=reg-user ttl=300 max_ttl=600 linger=0 -- regular-user")
                let dlReg = Date().addingTimeInterval(2.0)
                while Date() < dlReg && srvD.snapshotLeases().count < 1 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                srvD.resolvePendingLeases(awake: true, generation: srvD.currentLeaseGeneration())
                let regAck = CLIProtocol.readLine(fd: fdReg, timeoutMs: 2000) ?? ""

                // Phase 2: User owner ends (only regular lease remains) -> verify regular lease is NOT acScoped
                let regSnap = srvD.snapshotLeases()
                let regNotScoped = regAck.hasPrefix("OK LEASE ") && regSnap.count == 1 && regSnap[0].key == "reg-user" && !regSnap[0].acScoped

                // Phase 3: Wake-hold-only scenario on a fresh server for pure steady-hold unplug + critical thermal + AC-linger pre-callback gap
                let sockC = dir + "/cli-c.sock"
                let srvC = CLIServer(socketPath: sockC, nowMonoSec: { monoClock })
                var steadyUnplugAndThermalOK = false
                var acLingerGapOK = false
                if srvC.start() {
                    var coreC = StayLidState()
                    coreC.battery = BatteryReading(onBattery: false, percent: 95); coreC.confirmedAC = true; coreC.lidClosed = true
                    _ = StayLidCore.reduce(&coreC, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 100)
                    _ = StayLidCore.reduce(&coreC, event: .enableCompleted(ok: true), now: 101)
                    srvC.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)

                    // Connect active socket + active keyed + PENDING unacknowledged socket lease (reducer hasn't seen pending yet!)
                    guard let fdSockA = CLIClient.connect(socketPath: sockC),
                          let fdKeyA = CLIClient.connect(socketPath: sockC),
                          let fdPending = CLIClient.connect(socketPath: sockC) else {
                        srvC.stop(); srvD.stop(); fatalError("connect C failed")
                    }
                    defer { close(fdSockA); close(fdKeyA); close(fdPending) }
                    _ = CLIProtocol.writeLine(fd: fdSockA, "HOLD2 60 wake-sock")
                    _ = CLIProtocol.writeLine(fd: fdKeyA, "LEASE_ACQUIRE key=wake-key ttl=300 max_ttl=600 linger=60 -- wake-key")
                    let dlC1 = Date().addingTimeInterval(2.0)
                    while Date() < dlC1 && srvC.snapshotLeases().count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    srvC.resolvePendingLeases(awake: true, generation: srvC.currentLeaseGeneration())
                    let ackS = CLIProtocol.readLine(fd: fdSockA, timeoutMs: 2000) ?? ""
                    let ackK = CLIProtocol.readLine(fd: fdKeyA, timeoutMs: 2000) ?? ""
                    let snap2 = srvC.leaseOwnershipSnapshot()
                    _ = StayLidCore.reduce(&coreC, event: .cliLeaseChanged(count: snap2.labels.count, ruleAvailable: true, acScopedCount: snap2.acScopedCount), now: 102)
                    // Admit 3rd PENDING lease WITHOUT notifying reducer yet!
                    _ = CLIProtocol.writeLine(fd: fdPending, "HOLD2 60 pending-wake-sock")
                    let dlC2 = Date().addingTimeInterval(2.0)
                    while Date() < dlC2 && srvC.snapshotLeases().count < 3 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

                    // Drive steady-hold unplug into StayLidCore + atomic syncAppOwnership(evictAcScopedLeases: true)!
                    let unplugFx = StayLidCore.reduce(&coreC, event: .batteryChanged(BatteryReading(onBattery: true, percent: 95), ruleAvailable: true, confirmedAC: false), now: 120)
                    let postEvict = srvC.syncAppOwnership(isAwake: false, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: true, wakeHoldActive: false, hasNonWakeNonCLIOwner: false, evictAcScopedLeases: unplugFx.contains(.dropAcScopedWakeLeases))
                    let doneUnplug = StayLidCore.reduce(&coreC, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 121)
                    let sockCancel = CLIProtocol.readLine(fd: fdSockA, timeoutMs: 2000) ?? ""
                    let pendErr = CLIProtocol.readLine(fd: fdPending, timeoutMs: 2000) ?? ""

                    // Also test integrated critical thermal trip on steady wake hold!
                    var coreT = StayLidState()
                    coreT.battery = BatteryReading(onBattery: false, percent: 95); coreT.confirmedAC = true; coreT.lidClosed = true; coreT.thermalGuardEnabled = false
                    _ = StayLidCore.reduce(&coreT, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: 200)
                    _ = StayLidCore.reduce(&coreT, event: .enableCompleted(ok: true), now: 201)
                    let thermFx = StayLidCore.reduce(&coreT, event: .thermalChanged(.critical, ruleAvailable: true), now: 210)
                    let thermDone = StayLidCore.reduce(&coreT, event: .disableCompleted(ok: true, sleepConfirmedEnabled: true), now: 211)

                    steadyUnplugAndThermalOK = ackS.hasPrefix("OK LEASE ") && ackK.hasPrefix("OK LEASE ")
                        && snap2.acScopedCount == 2 && unplugFx.contains(.dropAcScopedWakeLeases) && unplugFx.contains(.setSleepDisabled(false))
                        && postEvict.labels.isEmpty && postEvict.acScopedCount == 0
                        && sockCancel == "CANCELLED" && pendErr == "ERR ac_lost"
                        && !coreC.isOn && doneUnplug.contains(.sleepNow)
                        && thermFx.contains(.dropAcScopedWakeLeases) && thermFx.contains(.setSleepDisabled(false))
                        && !coreT.isOn && !coreT.isPaused && thermDone.contains(.sleepNow)

                    // AC-only linger PRE-CALLBACK GAP test:
                    // Acquire 1 AC-scoped socket lease -> release cleanly with linger=60 -> BEFORE main applies callback, acquire 2nd lease -> MUST inherit acScoped == true!
                    srvC.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)
                    guard let fdL1 = CLIClient.connect(socketPath: sockC) else { srvC.stop(); srvD.stop(); fatalError("connect L1 failed") }
                    defer { close(fdL1) }
                    _ = CLIProtocol.writeLine(fd: fdL1, "HOLD2 60 ac-first")
                    let dlL1 = Date().addingTimeInterval(2.0)
                    while Date() < dlL1 && srvC.snapshotLeases().count < 1 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    srvC.resolvePendingLeases(awake: true, generation: srvC.currentLeaseGeneration())
                    _ = CLIProtocol.readLine(fd: fdL1, timeoutMs: 2000)
                    // Switch app ownership so ONLY the AC-scoped lease owns awake (wakeHoldActive = false)
                    srvC.syncAppOwnership(isAwake: true, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: false, hasNonWakeNonCLIOwner: false)
                    // Release fdL1 cleanly -> triggers pendingCleanLingerAcScoped BEFORE onLeasesChanged runs on main!
                    _ = CLIProtocol.writeLine(fd: fdL1, "RELEASE")
                    _ = CLIProtocol.readLine(fd: fdL1, timeoutMs: 2000) // "OK RELEASED"
                    // Immediately acquire fdL2 in the pre-callback gap (appIsLingering is STILL false!)
                    guard let fdL2 = CLIClient.connect(socketPath: sockC) else { srvC.stop(); srvD.stop(); fatalError("connect L2 failed") }
                    defer { close(fdL2) }
                    _ = CLIProtocol.writeLine(fd: fdL2, "HOLD2 60 ac-reacquired-in-gap")
                    let dlL2 = Date().addingTimeInterval(2.0)
                    while Date() < dlL2 && srvC.snapshotLeases().isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    let gapSnap = srvC.leaseOwnershipSnapshot()
                    // Also test reacquire during confirmed appIsLingering && appLingerAcScoped
                    srvC.dropAllLeases()
                    srvC.syncAppOwnership(isAwake: true, hasNonCLIOwner: false, isLingering: true, isPaused: false, isBusy: false, wakeHoldActive: false, hasNonWakeNonCLIOwner: false, lingerAcScoped: true)
                    guard let fdL3 = CLIClient.connect(socketPath: sockC) else { srvC.stop(); srvD.stop(); fatalError("connect L3 failed") }
                    defer { close(fdL3) }
                    _ = CLIProtocol.writeLine(fd: fdL3, "HOLD2 60 ac-reacquired-linger")
                    let dlL3 = Date().addingTimeInterval(2.0)
                    while Date() < dlL3 && srvC.snapshotLeases().isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    let lingerSnap = srvC.leaseOwnershipSnapshot()
                    acLingerGapOK = gapSnap.labels == ["ac-reacquired-in-gap"] && gapSnap.acScopedCount == 1
                        && lingerSnap.labels == ["ac-reacquired-linger"] && lingerSnap.acScopedCount == 1
                    srvC.stop()
                }

                // Phase 4a: On srvD (which ALREADY holds regular lease `reg-user`), publish wakeHoldActive = true.
                // Because a regular CLI owner already keeps the app awake, a NEW lease (`reg-alongside-wake`) MUST NOT inherit revocable AC scope!
                srvD.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)
                guard let fdAlongside = CLIClient.connect(socketPath: sockD) else { srvD.stop(); fatalError("connect alongside failed") }
                defer { close(fdAlongside) }
                _ = CLIProtocol.writeLine(fd: fdAlongside, "HOLD2 60 reg-alongside-wake")
                let dlAlong = Date().addingTimeInterval(2.0)
                while Date() < dlAlong && srvD.snapshotLeases().count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                srvD.resolvePendingLeases(awake: true, generation: srvD.currentLeaseGeneration())
                let alongAck = CLIProtocol.readLine(fd: fdAlongside, timeoutMs: 2000) ?? ""
                let alongSnap = srvD.leaseOwnershipSnapshot()
                let regularBlocksInheritanceOK = alongAck.hasPrefix("OK LEASE ")
                    && alongSnap.labels.count == 2 && alongSnap.acScopedCount == 0
                srvD.stop()

                // Phase 4b: True mixed ownership (AC-scoped lease inherited under pure wake hold + regular lease acquired after user claim)
                // AND atomic eviction surviving-ownership count sync (queued regular acquisition whose callback is superseded by eviction)!
                let sockM = dir + "/cli-m.sock"
                let srvM = CLIServer(socketPath: sockM, nowMonoSec: { monoClock })
                var mixedSurvivalOK = false
                var evictionSyncOK = false
                if srvM.start() {
                    // Step 1: Wake hold alone -> acquire `mix-ac-sock` (inherits acScoped == true)
                    srvM.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)
                    guard let fdMixAC = CLIClient.connect(socketPath: sockM) else { srvM.stop(); fatalError("connect mixAC failed") }
                    defer { close(fdMixAC) }
                    _ = CLIProtocol.writeLine(fd: fdMixAC, "HOLD2 60 mix-ac-sock")
                    let dlM1 = Date().addingTimeInterval(2.0)
                    while Date() < dlM1 && srvM.snapshotLeases().count < 1 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    srvM.resolvePendingLeases(awake: true, generation: srvM.currentLeaseGeneration())
                    let mixACAck = CLIProtocol.readLine(fd: fdMixAC, timeoutMs: 2000) ?? ""

                    // Step 2: User claims manual hold -> acquire regular lease `reg-mixed` (acScoped == false)
                    srvM.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: true)
                    guard let fdMixReg = CLIClient.connect(socketPath: sockM) else { srvM.stop(); fatalError("connect mixReg failed") }
                    defer { close(fdMixReg) }
                    _ = CLIProtocol.writeLine(fd: fdMixReg, "LEASE_ACQUIRE key=reg-mixed ttl=300 max_ttl=600 linger=0 -- reg-mixed")
                    let dlM2 = Date().addingTimeInterval(2.0)
                    while Date() < dlM2 && srvM.snapshotLeases().count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    srvM.resolvePendingLeases(awake: true, generation: srvM.currentLeaseGeneration())
                    let mixRegAck = CLIProtocol.readLine(fd: fdMixReg, timeoutMs: 2000) ?? ""

                    // Step 3: User hold ends; reducer knows BOTH leases (count=2, acScoped=1) -> unplug evicts `mix-ac-sock` while `reg-mixed` survives!
                    var coreM = StayLidState()
                    coreM.isOn = true; coreM.confirmedAC = true; coreM.battery = BatteryReading(onBattery: false, percent: 95)
                    coreM.wakeHoldActive = true; coreM.cliLeaseCount = 2; coreM.acScopedCliLeaseCount = 1; coreM.lidWatcherActive = true; coreM.powerWatcherActive = true
                    let mixSnapBefore = srvM.leaseOwnershipSnapshot()
                    let mixUnplugFx = StayLidCore.reduce(&coreM, event: .batteryChanged(BatteryReading(onBattery: true, percent: 95), ruleAvailable: true, confirmedAC: false), now: 310)
                    let mixSnapAfter = srvM.syncAppOwnership(isAwake: coreM.isOn, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: coreM.isBusy, wakeHoldActive: false, hasNonWakeNonCLIOwner: false, evictAcScopedLeases: mixUnplugFx.contains(.dropAcScopedWakeLeases))
                    let mixCancelFrame = CLIProtocol.readLine(fd: fdMixAC, timeoutMs: 2000) ?? ""
                    let surviving = srvM.snapshotLeases()
                    mixedSurvivalOK = regNotScoped && regularBlocksInheritanceOK
                        && mixACAck.hasPrefix("OK LEASE ") && mixRegAck.hasPrefix("OK LEASE ")
                        && mixSnapBefore.labels.count == 2 && mixSnapBefore.acScopedCount == 1
                        && mixUnplugFx.contains(.dropAcScopedWakeLeases) && !mixUnplugFx.contains(.setSleepDisabled(false))
                        && mixCancelFrame == "CANCELLED"
                        && mixSnapAfter.labels.count == 1 && mixSnapAfter.acScopedCount == 0
                        && surviving.count == 1 && surviving[0].key == "reg-mixed" && !surviving[0].acScoped
                        && coreM.isOn && !coreM.isBusy && coreM.cliLeaseCount == 1 && coreM.acScopedCliLeaseCount == 0

                    // Step 4: Queued regular acquisition racing with eviction (`applyEvictionOwnershipSnapshot`):
                    // Reducer believes only 1 AC-scoped lease exists (`cliLeaseCount == 1, acScoped == 1`),
                    // while registry ALREADY holds a newly queued regular lease (`reg-queued`, not yet delivered to reducer).
                    // Eviction supersedes the queued callback; `applyEvictionOwnershipSnapshot` MUST apply the surviving regular lease count to reducer!
                    srvM.dropAllLeases()
                    srvM.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)
                    guard let fdEvAC = CLIClient.connect(socketPath: sockM) else { srvM.stop(); fatalError("connect evAC failed") }
                    defer { close(fdEvAC) }
                    _ = CLIProtocol.writeLine(fd: fdEvAC, "HOLD2 60 ev-ac")
                    let dlE1 = Date().addingTimeInterval(2.0)
                    while Date() < dlE1 && srvM.snapshotLeases().count < 1 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    srvM.resolvePendingLeases(awake: true, generation: srvM.currentLeaseGeneration())
                    _ = CLIProtocol.readLine(fd: fdEvAC, timeoutMs: 2000)
                    var appliedGen = srvM.currentLeaseGeneration()
                    var labelsTrack = ["ev-ac"]
                    // Independent regular lease arrives on registry queue while user flag briefly present, BEFORE reducer observes it!
                    srvM.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: true)
                    guard let fdEvReg = CLIClient.connect(socketPath: sockM) else { srvM.stop(); fatalError("connect evReg failed") }
                    defer { close(fdEvReg) }
                    _ = CLIProtocol.writeLine(fd: fdEvReg, "HOLD2 60 reg-queued")
                    let dlE2 = Date().addingTimeInterval(2.0)
                    while Date() < dlE2 && srvM.snapshotLeases().count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    // Reducer STILL only knows cliLeaseCount=1, acScoped=1 -> unplug starts .disabling(.wakeHold) and emits .dropAcScopedWakeLeases!
                    var coreEv = StayLidState()
                    coreEv.isOn = true; coreEv.confirmedAC = true; coreEv.battery = BatteryReading(onBattery: false, percent: 95)
                    coreEv.wakeHoldActive = true; coreEv.cliLeaseCount = 1; coreEv.acScopedCliLeaseCount = 1; coreEv.lidWatcherActive = true; coreEv.powerWatcherActive = true
                    let evUnplugFx = StayLidCore.reduce(&coreEv, event: .batteryChanged(BatteryReading(onBattery: true, percent: 95), ruleAvailable: true, confirmedAC: false), now: 400)
                    let evSnap = srvM.syncAppOwnership(isAwake: coreEv.isOn && !coreEv.isBusy, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: coreEv.isBusy, wakeHoldActive: false, hasNonWakeNonCLIOwner: false, evictAcScopedLeases: evUnplugFx.contains(.dropAcScopedWakeLeases))
                    _ = AppStore.applyEvictionOwnershipSnapshot(
                        state: &coreEv,
                        cliLeaseLabels: &labelsTrack,
                        appliedCliLeaseGeneration: &appliedGen,
                        ownershipSnap: evSnap,
                        ruleAvailable: true,
                        nowEpoch: 400,
                        monoNow: monoClock
                    )
                    evictionSyncOK = evUnplugFx.contains(.dropAcScopedWakeLeases)
                        && coreEv.cliLeaseCount == 1 && coreEv.acScopedCliLeaseCount == 0 && coreEv.wantsAwake
                        && labelsTrack == ["reg-queued"] && appliedGen == evSnap.generation
                    srvM.stop()
                }

                // Phase 5: Stale hold expiry AND stale tagged revocation for record A queued before admitting record B -> ZERO effect on B!
                var expiredIDs: [String] = []
                var queuedRevocations: [() -> Void] = []
                var activeAdmittedID: String? = nil
                var appliedRevokedIDs: [String] = []
                var tStale = baseNow
                let staleCoord = ScheduledWakeCoordinator(
                    store: ScheduledWakeStore(fileURL: URL(fileURLWithPath: dir).appendingPathComponent("stale.json")),
                    backend: MockWakeSchedulerBackend(nowEpochSec: { tStale }),
                    bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 61) }, releaseAssertion: { _ in kIOReturnSuccess }),
                    nowEpochSec: { tStale }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                    batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                    ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                    dispatchMain: { block in queuedRevocations.append(block) }
                )
                staleCoord.onWakeHoldAdmitted = { rec, done in activeAdmittedID = rec.id; done(.accepted) }
                staleCoord.onWakeHoldExpired = { rec in
                    guard activeAdmittedID == rec.id else { return }
                    activeAdmittedID = nil
                    expiredIDs.append(rec.id)
                }
                staleCoord.onWakeHoldRevoked = { recID, _ in
                    guard activeAdmittedID == recID else { return }
                    activeAdmittedID = nil
                    appliedRevokedIDs.append(recID)
                }
                var staleExpiryOK = false
                if case .success(let recA) = staleCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "A"),
                   case .success(let recB) = staleCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "B") {
                    tStale = recA.targetEpochSec
                    _ = staleCoord.evaluateDueWakes() // admits A
                    _ = staleCoord.cancelWake(id: recA.id) // queues deferred tagged onWakeHoldRevoked(recA.id, "user_cancelled")
                    let queuedAfterCancelA = queuedRevocations.count
                    tStale = recB.targetEpochSec
                    _ = staleCoord.evaluateDueWakes() // admits B BEFORE A's queued revocation runs!
                    // Now deliver stale tagged revocation for A AND stale expiry for A -> MUST NOT affect B!
                    let blocks = queuedRevocations
                    queuedRevocations.removeAll()
                    blocks.forEach { $0() }
                    staleCoord.handleHoldTimerExpiredOnMain(record: recA)
                    let bStillActive = staleCoord.currentActiveHoldRecordID == recB.id
                        && activeAdmittedID == recB.id && expiredIDs.isEmpty && appliedRevokedIDs.isEmpty
                    // Real expiry for B runs -> expires B!
                    staleCoord.handleHoldTimerExpiredOnMain(record: recB)
                    staleExpiryOK = queuedAfterCancelA == 1 && bStillActive
                        && staleCoord.currentActiveHoldRecordID == nil && activeAdmittedID == nil && expiredIDs == [recB.id]
                }
                staleCoord.stop()

                timingCDOK = steadyUnplugAndThermalOK && acLingerGapOK && mixedSurvivalOK && evictionSyncOK && staleExpiryOK
            }

            sCheck("Check 30: All 4 unplug timings (a-d), failed rollback recovery w/o userHeld, Off pre-worker abort, critical thermal, mixed-ownership regular survival + eviction count sync, AC-linger gap & stale expiry/revocation IDs",
                   timingAOK && timingBOK && timingBRollbackOK && timingCDOK)
        }

        // Check 31: Durable pending/restart reconciliation, failure-injection cancel-all/uninstall/active-hold cancel, strict wire validation, max-history 64KiB framing, plain STATUS grammar & off-main blocking admin queue
        do {
            let dir = NSTemporaryDirectory() + "sl31-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let baseNow: Int64 = 1_800_000_000
            let ourOwner = ScheduledWakeStore.ownerForUID()

            // 1. Failure-injection: OS add succeeds -> promotion write fails -> .pendingAdd persisted -> restart reconciles to .scheduled!
            let recURL = URL(fileURLWithPath: dir).appendingPathComponent("reconcile.json")
            let recStore = ScheduledWakeStore(fileURL: recURL)
            let recBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            let recCoord = ScheduledWakeCoordinator(store: recStore, backend: recBackend, nowEpochSec: { baseNow }, dispatchMain: { $0() })
            var writeCount = 0
            recStore.writeHookForTesting = { data in
                writeCount += 1
                if writeCount == 1 {
                    try? data.write(to: recURL, options: .atomic)
                    return true // write 1 (.pendingAdd) succeeds
                }
                return false // write 2 (promote to .scheduled) fails!
            }
            let failedPromRes = recCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "write-fail-add")
            recStore.writeHookForTesting = nil
            let promFailedCleanly: Bool = { if case .failure(.persistenceFailed) = failedPromRes { return true }; return false }()
            let pendingAfterFail = ScheduledWakeStore(fileURL: recURL).allRecords().first
            // Simulate process restart -> reconcileWithOSInventory promotes .pendingAdd (present in OS) -> .scheduled!
            let restartedCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: recURL), backend: recBackend, nowEpochSec: { baseNow }, dispatchMain: { $0() })
            let reconOK1 = restartedCoord.reconcileWithOSInventory()
            let promotedOnRestart = restartedCoord.store.allRecords().first
            restartedCoord.stop()
            recCoord.stop()

            // Process restart in .pendingAdd (OS absent -> .cancelled), .pendingCancel (OS absent -> .cancelled), .pendingCancel (OS present -> stays ineligible), .reserved (stays consumed)
            let phaseURL = URL(fileURLWithPath: dir).appendingPathComponent("phases.json")
            let pAddAbsent = ScheduledWakeRecord(id: "wake-padd01", targetEpochSec: baseNow + 300, holdSec: 60, label: "padd", owner: ourOwner, status: .pendingAdd, reason: nil, createdAt: baseNow, resolvedAt: nil)
            let pCanAbsent = ScheduledWakeRecord(id: "wake-pcan01", targetEpochSec: baseNow + 400, holdSec: 60, label: "pcan-abs", owner: ourOwner, status: .pendingCancel, reason: "cancelling", createdAt: baseNow, resolvedAt: nil)
            let pCanPresent = ScheduledWakeRecord(id: "wake-pcan02", targetEpochSec: baseNow + 500, holdSec: 60, label: "pcan-pres", owner: ourOwner, status: .pendingCancel, reason: "cancelling", createdAt: baseNow, resolvedAt: nil)
            let pReserved = ScheduledWakeRecord(id: "wake-pres01", targetEpochSec: baseNow + 501, holdSec: 60, label: "pres", owner: ourOwner, status: .reserved, reason: nil, createdAt: baseNow, resolvedAt: baseNow)
            if let d = try? JSONEncoder().encode([pAddAbsent, pCanAbsent, pCanPresent, pReserved]) { try? d.write(to: phaseURL) }
            let phaseBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            phaseBackend.seedEvents([OSScheduledPowerEvent(timeEpochSec: baseNow + 500, type: kIOPMAutoWakeOrPowerOn as String, owner: ourOwner)])
            // Incomplete OS inventory (`decodeFailureCount > 0`) MUST NOT treat absence from decoded events as confirmed absence!
            phaseBackend.extraRawUnparsedEntries = 1
            var phaseWall = TimeInterval(baseNow)
            let phaseCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: phaseURL), backend: phaseBackend, nowWallSec: { phaseWall }, isConfirmedOnAC: { true }, dispatchMain: { $0() })
            _ = phaseCoord.reconcileWithOSInventory()
            let pRecsIncomplete = phaseCoord.store.allRecords()
            let incompletePreservesPendingOK = pRecsIncomplete.first(where: { $0.id == "wake-padd01" })?.status == .pendingAdd
                && pRecsIncomplete.first(where: { $0.id == "wake-pcan01" })?.status == .pendingCancel
            // Once inventory is complete (`decodeFailureCount == 0`), absence IS confirmed and reconciles cleanly!
            phaseBackend.extraRawUnparsedEntries = 0
            _ = phaseCoord.reconcileWithOSInventory()
            phaseWall = TimeInterval(baseNow + 501)
            let phaseEvalOut = phaseCoord.evaluateDueWakes() // NEITHER pendingCancel NOR reserved may fire!
            let pRecs = phaseCoord.store.allRecords()
            let restartPhasesOK = promFailedCleanly && pendingAfterFail?.status == .pendingAdd && reconOK1 && promotedOnRestart?.status == .scheduled
                && incompletePreservesPendingOK
                && pRecs.first(where: { $0.id == "wake-padd01" })?.status == .cancelled
                && pRecs.first(where: { $0.id == "wake-pcan01" })?.status == .cancelled
                && pRecs.first(where: { $0.id == "wake-pcan02" })?.status == .pendingCancel
                && pRecs.first(where: { $0.id == "wake-pres01" })?.status == .reserved
                && phaseEvalOut.isEmpty
            phaseCoord.stop()

            // Unavailable OS snapshot AFTER backend.scheduleWake -> MUST NOT promote .pendingAdd to .scheduled!
            let nilConfirmURL = URL(fileURLWithPath: dir).appendingPathComponent("nil-confirm.json")
            let nilConfirmBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            final class PostAddNilBackend: WakeSchedulerBackend {
                let inner: MockWakeSchedulerBackend
                var scheduled = false
                init(_ inner: MockWakeSchedulerBackend) { self.inner = inner }
                func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
                    scheduled ? nil : inner.copyScheduledPowerEventsSnapshot()
                }
                func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    let res = inner.scheduleWake(targetEpochSec: targetEpochSec, owner: owner)
                    if case .success = res { scheduled = true }
                    return res
                }
                func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    inner.cancelWake(targetEpochSec: targetEpochSec, owner: owner)
                }
            }
            let postAddNilWrapper = PostAddNilBackend(nilConfirmBackend)
            let postAddNilCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: nilConfirmURL), backend: postAddNilWrapper, nowEpochSec: { baseNow }, dispatchMain: { $0() })
            let postAddNilRes = postAddNilCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "nil-confirm")
            let postAddNilOK: Bool = {
                guard case .failure(.osInventoryUnavailable) = postAddNilRes else { return false }
                return postAddNilCoord.store.allRecords().first?.status == .pendingAdd
            }()
            postAddNilCoord.stop()

            // Incomplete OS snapshot CONTAINING the matching event:
            // Must keep record `.pendingAdd` through post-add confirmation AND reconciliation, and reject due-time partial trust,
            // until complete OS inventory (`decodeFailureCount == 0`) is available!
            let incMatchURL = URL(fileURLWithPath: dir).appendingPathComponent("inc-match.json")
            let incMatchInner = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            final class PostAddIncompleteMatchBackend: WakeSchedulerBackend {
                let inner: MockWakeSchedulerBackend
                var forceIncomplete = false
                init(_ inner: MockWakeSchedulerBackend) { self.inner = inner }
                func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
                    guard let s = inner.copyScheduledPowerEventsSnapshot() else { return nil }
                    guard forceIncomplete else { return s }
                    return OSScheduledPowerEventsSnapshot(rawCount: s.rawCount + 1, events: s.events, decodeFailureCount: 1)
                }
                func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    let res = inner.scheduleWake(targetEpochSec: targetEpochSec, owner: owner)
                    if case .success = res { forceIncomplete = true }
                    return res
                }
                func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    inner.cancelWake(targetEpochSec: targetEpochSec, owner: owner)
                }
            }
            let incMatchWrapper = PostAddIncompleteMatchBackend(incMatchInner)
            let incMatchCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: incMatchURL), backend: incMatchWrapper, nowEpochSec: { baseNow }, dispatchMain: { $0() })
            let incAddRes = incMatchCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "inc-match")
            let incAddRefusedPending: Bool = {
                guard case .failure(.backendFailed("os_inventory_incomplete")) = incAddRes else { return false }
                return incMatchCoord.store.allRecords().first?.status == .pendingAdd
            }()
            // Reconciliation with incomplete snapshot (still containing matching event) MUST return false and keep `.pendingAdd`!
            let incReconSkipped = !incMatchCoord.reconcileWithOSInventory()
                && incMatchCoord.store.allRecords().first?.status == .pendingAdd
            // Complete inventory -> reconciliation now returns true and promotes `.pendingAdd` -> `.scheduled`!
            incMatchWrapper.forceIncomplete = false
            let incReconPromoted = incMatchCoord.reconcileWithOSInventory()
                && incMatchCoord.store.allRecords().first?.status == .scheduled
            incMatchCoord.stop()
            // Due-time trust check (`isRecordTrusted`) MUST also reject an incomplete snapshot even when it contains the matching event!
            let incTrustURL = URL(fileURLWithPath: dir).appendingPathComponent("inc-trust.json")
            let incTrustRec = ScheduledWakeRecord(id: "wake-inctrst1", targetEpochSec: baseNow + 600, holdSec: 60, label: "inc-trust", owner: ourOwner, status: .scheduled, reason: nil, createdAt: baseNow, resolvedAt: nil)
            if let d = try? JSONEncoder().encode([incTrustRec]) { try? d.write(to: incTrustURL) }
            let incTrustBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            incTrustBackend.seedEvents([OSScheduledPowerEvent(timeEpochSec: baseNow + 600, type: kIOPMAutoWakeOrPowerOn as String, owner: ourOwner)])
            incTrustBackend.extraRawUnparsedEntries = 1
            var incTrustAdmitted = false
            let incTrustCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: incTrustURL), backend: incTrustBackend,
                nowEpochSec: { baseNow + 600 }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            incTrustCoord.onWakeHoldAdmitted = { _, done in incTrustAdmitted = true; done(.accepted) }
            _ = incTrustCoord.evaluateDueWakes()
            let incTrustDeclined = !incTrustAdmitted
                && incTrustCoord.store.allRecords().first(where: { $0.id == incTrustRec.id })?.status == .declined
                && incTrustCoord.store.allRecords().first(where: { $0.id == incTrustRec.id })?.reason == "unverified_record"
            incTrustCoord.stop()
            let incompleteMatchOK = incAddRefusedPending && incReconSkipped && incReconPromoted && incTrustDeclined

            // Cancel-all during `.reserved` gap (after durable reservation, before activeHoldRecordID is set) ->
            // transitions `.reserved` to `.cancelled`, blocks in-flight worker from starting a hold!
            let resGapURL = URL(fileURLWithPath: dir).appendingPathComponent("res-gap.json")
            var resGapNow = baseNow
            let resGapBackend = MockWakeSchedulerBackend(nowEpochSec: { resGapNow })
            var resGapAdmitted = false
            var resGapCancelResult: Result<[ScheduledWakeRecord], WakeScheduleError>? = nil
            var resGapCoordRef: ScheduledWakeCoordinator? = nil
            let resGapCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: resGapURL), backend: resGapBackend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 75) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowEpochSec: { resGapNow }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: {
                    // Called AFTER store.reserveRecord (.reserved on disk) and BEFORE activeHoldRecordID is assigned!
                    resGapCancelResult = resGapCoordRef?.cancelAllWakes()
                    return true
                },
                isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            resGapCoordRef = resGapCoord
            resGapCoord.onWakeHoldAdmitted = { _, done in resGapAdmitted = true; done(.accepted) }
            var reservedGapCancelOK = false
            if case .success(let wGap) = resGapCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "res-gap") {
                resGapNow = wGap.targetEpochSec
                _ = resGapCoord.evaluateDueWakes()
                let cancelAllSucceeded: Bool = {
                    if case .success(let list)? = resGapCancelResult { return list.contains(where: { $0.id == wGap.id }) }
                    return false
                }()
                let recGap = resGapCoord.store.allRecords().first(where: { $0.id == wGap.id })
                reservedGapCancelOK = cancelAllSucceeded && !resGapAdmitted
                    && resGapCoord.currentActiveHoldRecordID == nil
                    && recGap?.status == .cancelled && resGapBackend.currentEvents().isEmpty
            }
            resGapCoord.stop()

            // Inverse-order cancel-all race: evaluateDueWakes() runs during cancelAllWakes()'s initial OS-inventory read
            // (AFTER cancelReservedRecords sweep, BEFORE markAllPendingCancel) -> nested evaluation MUST NOT reserve/admit, target ends `.cancelled`!
            let invGapURL = URL(fileURLWithPath: dir).appendingPathComponent("inv-gap.json")
            var invGapNow = baseNow
            let invGapInner = MockWakeSchedulerBackend(nowEpochSec: { invGapNow })
            final class CancelAllReadHookBackend: WakeSchedulerBackend {
                let inner: MockWakeSchedulerBackend
                var onCopySnapshot: (() -> Void)? = nil
                init(_ inner: MockWakeSchedulerBackend) { self.inner = inner }
                func copyScheduledPowerEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
                    if let hook = onCopySnapshot {
                        onCopySnapshot = nil
                        hook()
                    }
                    return inner.copyScheduledPowerEventsSnapshot()
                }
                func scheduleWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    inner.scheduleWake(targetEpochSec: targetEpochSec, owner: owner)
                }
                func cancelWake(targetEpochSec: Int64, owner: String) -> Result<Void, WakeSchedulerBackendError> {
                    inner.cancelWake(targetEpochSec: targetEpochSec, owner: owner)
                }
            }
            let invGapBackend = CancelAllReadHookBackend(invGapInner)
            var invGapAdmitted = false
            var nestedEvalOutcomes: [ScheduledWakeCoordinator.EvaluationOutcome] = []
            let invGapCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: invGapURL), backend: invGapBackend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 76) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowEpochSec: { invGapNow }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            invGapCoord.onWakeHoldAdmitted = { _, done in invGapAdmitted = true; done(.accepted) }
            var inverseCancelRaceOK = false
            if case .success(let wInv) = invGapCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "inv-gap") {
                invGapNow = wInv.targetEpochSec
                invGapBackend.onCopySnapshot = {
                    nestedEvalOutcomes = invGapCoord.evaluateDueWakes()
                }
                let invRes = invGapCoord.cancelAllWakes()
                let invSucceeded: Bool = {
                    if case .success(let list) = invRes { return list.contains(where: { $0.id == wInv.id }) }
                    return false
                }()
                let recInv = invGapCoord.store.allRecords().first(where: { $0.id == wInv.id })
                inverseCancelRaceOK = invSucceeded && nestedEvalOutcomes.isEmpty && !invGapAdmitted
                    && invGapCoord.currentActiveHoldRecordID == nil
                    && recInv?.status == .cancelled && invGapInner.currentEvents().isEmpty
            }
            invGapCoord.stop()

            // 2. Partial cancelAllWakes, uninstall guard with orphaned OS event & incomplete OS decode, and cancelling active consumed (.fired) hold ID without OS cancel!
            let partURL = URL(fileURLWithPath: dir).appendingPathComponent("partial.json")
            let partBackend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            let partCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: partURL), backend: partBackend, nowEpochSec: { baseNow }, dispatchMain: { $0() })
            guard case .success(let pw1) = partCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "p1"),
                  case .success(let pw2) = partCoord.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 60, label: "p2") else {
                fatalError("partial schedule failed")
            }
            partBackend.failCancelEpochs = [pw2.targetEpochSec]
            let partRes = partCoord.cancelAllWakes()
            let partialFailOK: Bool = {
                if case .failure(.partialCancelFailed(let cancelled, let failed, _)) = partRes {
                    return cancelled == [pw1.id] && failed == [pw2.id]
                }
                return false
            }()
            let partReloaded = ScheduledWakeStore(fileURL: partURL).allRecords()
            let partialPersistedOK = partReloaded.first(where: { $0.id == pw1.id })?.status == .cancelled
                && partReloaded.first(where: { $0.id == pw2.id })?.status == .pendingCancel
            // Add an orphaned OS event (not in local store) and clear pw2 failure, then block orphan cancel -> uninstall guard blocks!
            partBackend.failCancelEpochs = [baseNow + 900]
            var evs = partBackend.currentEvents()
            evs.append(OSScheduledPowerEvent(timeEpochSec: baseNow + 900, type: kIOPMAutoWakeOrPowerOn as String, owner: ourOwner))
            partBackend.seedEvents(evs)
            let orphanBlocksUninstall: Bool = { if case .failure = partCoord.cancelAllWakes() { return true }; return false }()
            // Allow orphan cancel, but inject decodeFailureCount == 1 -> uninstall MUST STILL BLOCK (`os_inventory_incomplete`)!
            partBackend.failCancelEpochs = []
            partBackend.extraRawUnparsedEntries = 1
            let incompleteBlocksUninstall: Bool = {
                if case .failure(.backendFailed("os_inventory_incomplete")) = partCoord.cancelAllWakes() { return true }
                return false
            }()
            // Restore complete inventory -> cancelAllWakes confirms OS absence and succeeds!
            partBackend.extraRawUnparsedEntries = 0
            let orphanClearedOK: Bool = { if case .success = partCoord.cancelAllWakes() { return true }; return false }()
                && partBackend.currentEvents().isEmpty && incompleteBlocksUninstall
            partCoord.stop()

            // Cancelling the active consumed (.fired) hold ID revokes local hold with tagged ID without calling backend.cancelWake!
            let actURL = URL(fileURLWithPath: dir).appendingPathComponent("active-cancel.json")
            var actNow = baseNow
            let actBackend = MockWakeSchedulerBackend(nowEpochSec: { actNow })
            var actRevokedID: String? = nil
            let actCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: actURL), backend: actBackend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 71) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowEpochSec: { actNow }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false }, dispatchMain: { $0() }
            )
            actCoord.onWakeHoldAdmitted = { _, done in done(.accepted) }
            actCoord.onWakeHoldRevoked = { recID, _ in actRevokedID = recID }
            var activeCancelOK = false
            if case .success(let aw) = actCoord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "active-hold") {
                actNow = aw.targetEpochSec
                _ = actCoord.evaluateDueWakes()
                let cancelCallsBefore = actBackend.cancelCalls
                if case .success(let cancelledRec) = actCoord.cancelWake(id: aw.id) {
                    activeCancelOK = cancelledRec.id == aw.id && actRevokedID == aw.id && actBackend.cancelCalls == cancelCallsBefore && actCoord.currentActiveHoldRecordID == nil
                }
            }
            actCoord.stop()

            // 3. Real socket end-to-end: production AppStore.routeWakeCommand & AppStore.formatPlainStatusLine,
            //    strict wire validation, real AC loss & hold expiry on main while authorization is deferred,
            //    mismatched peer-UID refusal over live Unix socket, and max-accepted 64KiB framing!
            let sock = dir + "/cli.sock"
            let store = ScheduledWakeStore(fileURL: URL(fileURLWithPath: dir).appendingPathComponent("wakes.json"))
            let backend = MockWakeSchedulerBackend(nowEpochSec: { baseNow })
            var liveWall: TimeInterval = TimeInterval(baseNow)
            let coord = ScheduledWakeCoordinator(
                store: store, backend: backend,
                bridge: DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 79) }, releaseAssertion: { _ in kIOReturnSuccess }),
                nowWallSec: { liveWall }, isConfirmedOnAC: { true }, providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 98) }, thermalLevel: { .nominal },
                ruleAvailable: { true }, armWatchdog: { true }, isAppBusyOrPaused: { false },
                dispatchMain: { DispatchQueue.main.async(execute: $0) }
            )
            let srv = CLIServer(socketPath: sock)
            let adminQueue = DispatchQueue(label: "sl31.wake.admin")
            var reducerState = StayLidState()
            reducerState.isOn = true; reducerState.wakeHoldActive = true; reducerState.confirmedAC = true
            reducerState.battery = BatteryReading(onBattery: false, percent: 98); reducerState.lidClosed = true
            srv.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)

            srv.onCommand = { line, reply in
                let parts = line.split(separator: " ").map(String.init)
                guard let cmd = parts.first?.uppercased() else { reply("ERR empty"); return }
                if AppStore.routeWakeCommand(cmd: cmd, line: line, coordinator: coord, wakeAdminQueue: adminQueue, reply: reply) {
                    return
                }
                if line == "STATUS JSON" {
                    let snap = srv.snapshotStatusLeases()
                    reply(StatusJSONBuilder.encode(
                        state: reducerState, leases: snap.leases, admissionGeneration: snap.generation,
                        confirmedAC: reducerState.confirmedAC, scheduledWakes: coord.reconciledJSONObjects(),
                        now: TimeInterval(baseNow)
                    ))
                    return
                }
                if line == "STATUS" {
                    reply(AppStore.formatPlainStatusLine(
                        state: reducerState,
                        cliLeaseLabels: [],
                        nowTs: TimeInterval(baseNow),
                        monoNow: TimeInterval(baseNow)
                    ))
                    return
                }
                if line.hasPrefix("OFF IF_IDLE") {
                    AppStore.handleOffIfIdleCommand(
                        parts: parts,
                        state: { reducerState }, cliServer: srv, dispatchCancelLinger: {}, reply: reply
                    )
                    return
                }
                reply("ERR unknown")
            }

            var e2eOK = false
            if srv.start() {
                func runSockCmd(_ cmd: String) -> String? {
                    let lock = NSLock()
                    var res: String? = nil
                    let done = DispatchSemaphore(value: 0)
                    DispatchQueue.global().async {
                        let r = CLIClient.sendOneShot(cmd, socketPath: sock, launchIfNeeded: false, timeoutMs: 3000)
                        lock.lock(); res = r; lock.unlock()
                        done.signal()
                    }
                    let deadline = DispatchTime.now() + .seconds(3)
                    while done.wait(timeout: .now()) != .success {
                        guard DispatchTime.now() < deadline else { return nil }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    }
                    lock.lock(); defer { lock.unlock() }
                    return res
                }

                // Strict wire token validation: spoofed owner, duplicate keys, non-boolean json=0/all=0, conflicting id+all
                let spoofReply = runSockCmd("WAKE_ADD epoch=\(baseNow + 600) hold=300 owner=fake.owner -- spoof")
                let dupKeyReply = runSockCmd("WAKE_ADD epoch=\(baseNow + 600) epoch=\(baseNow + 700) hold=300 -- dup")
                let badJsonBoolReply = runSockCmd("WAKE_ADD epoch=\(baseNow + 600) hold=300 json=0 -- badbool")
                let badAllBoolReply = runSockCmd("WAKE_CANCEL all=0")
                let conflictCancelReply = runSockCmd("WAKE_CANCEL id=wake-1234567890ab all=1")
                let wireStrictOK = spoofReply == "ERR usage" && dupKeyReply == "ERR usage"
                    && badJsonBoolReply == "ERR usage" && badAllBoolReply == "ERR usage" && conflictCancelReply == "ERR usage"

                // Admit an active wake hold BEFORE starting deferred auth, so we can drive REAL hold expiry AND REAL AC loss on main while auth is blocked!
                var expReducerState = StayLidState()
                expReducerState.battery = BatteryReading(onBattery: false, percent: 98); expReducerState.confirmedAC = true; expReducerState.lidClosed = true
                var expFX: [StayLidEffect] = []
                var activeRecForExpiry: ScheduledWakeRecord? = nil
                coord.onWakeHoldAdmitted = { _, done in
                    _ = StayLidCore.reduce(&expReducerState, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: TimeInterval(baseNow + 300))
                    _ = StayLidCore.reduce(&expReducerState, event: .enableCompleted(ok: true), now: TimeInterval(baseNow + 301))
                    done(.accepted)
                }
                coord.onWakeHoldExpired = { _ in
                    expFX = StayLidCore.reduce(&expReducerState, event: .wakeHoldEnded, now: TimeInterval(baseNow + 360))
                }
                if case .success(let rExp) = coord.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "active-during-auth") {
                    activeRecForExpiry = rExp
                    liveWall = TimeInterval(rExp.targetEpochSec)
                    _ = coord.evaluateDueWakes()
                }
                liveWall = TimeInterval(baseNow)

                // Valid WAKE_ADD + deferred-blocking admin check: block admin backend on wakeAdminQueue while expiry & AC loss execute on main!
                let adminEntered = DispatchSemaphore(value: 0)
                let adminRelease = DispatchSemaphore(value: 0)
                let adminReleasedOnTime = DispatchSemaphore(value: 0)
                backend.onBeforeSchedule = {
                    adminEntered.signal()
                    if adminRelease.wait(timeout: .now() + .seconds(5)) == .success {
                        adminReleasedOnTime.signal()
                    }
                }
                let bgLock = NSLock()
                var deferredAddReply: String? = nil
                let bgDone = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let r = CLIClient.sendOneShot("WAKE_ADD epoch=\(baseNow + 600) hold=300 json=1 -- nightly build", socketPath: sock, launchIfNeeded: false, timeoutMs: 3000)
                    bgLock.lock(); deferredAddReply = r; bgLock.unlock()
                    bgDone.signal()
                }
                let enterDL = Date().addingTimeInterval(2.0)
                var sawAdminEnter = adminEntered.wait(timeout: .now()) == .success
                while !sawAdminEnter && Date() < enterDL {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                    sawAdminEnter = adminEntered.wait(timeout: .now()) == .success
                }
                // While admin authorization is STILL blocked off-main:
                // (a) Drive coordinator hold expiry on main!
                var expiryWhileBlockedOK = false
                if let expRec = activeRecForExpiry {
                    DispatchQueue.main.async { coord.handleHoldTimerExpiredOnMain(record: expRec) }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    expiryWhileBlockedOK = !expReducerState.wakeHoldActive && expFX.contains(.setSleepDisabled(false)) && coord.currentActiveHoldRecordID == nil
                }
                // (b) Drive AC-loss reducer event on main!
                var acLossState = StayLidState()
                acLossState.battery = BatteryReading(onBattery: false, percent: 95); acLossState.confirmedAC = true; acLossState.lidClosed = true
                _ = StayLidCore.reduce(&acLossState, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: TimeInterval(baseNow + 10))
                _ = StayLidCore.reduce(&acLossState, event: .enableCompleted(ok: true), now: TimeInterval(baseNow + 11))
                var acLossFX: [StayLidEffect] = []
                DispatchQueue.main.async {
                    acLossFX = StayLidCore.reduce(&acLossState, event: .batteryChanged(BatteryReading(onBattery: true, percent: 95), ruleAvailable: true, confirmedAC: false), now: TimeInterval(baseNow + 12))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                let acLossWhileBlockedOK = !acLossState.wakeHoldActive && !acLossState.confirmedAC
                    && acLossFX.contains(.dropAcScopedWakeLeases) && acLossFX.contains(.setSleepDisabled(false))
                let mainResponsiveWhileBlocked = sawAdminEnter && expiryWhileBlockedOK && acLossWhileBlockedOK

                adminRelease.signal()
                let bgDL = Date().addingTimeInterval(2.0)
                while Date() < bgDL && bgDone.wait(timeout: .now()) != .success {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                adminQueue.sync { backend.onBeforeSchedule = nil }
                let adminBarrierOK = adminReleasedOnTime.wait(timeout: .now()) == .success
                bgLock.lock(); let addReply = deferredAddReply; bgLock.unlock()

                var wakeID: String? = nil
                var addOK = false
                if let r = addReply, let d = r.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let w = obj["wake"] as? [String: Any] {
                    wakeID = w["id"] as? String
                    addOK = (obj["ok"] as? Bool) == true
                        && (w["owner"] as? String) == ourOwner
                        && (w["label"] as? String) == "nightly build"
                        && (w["status"] as? String) == "scheduled"
                        && (w["os_present"] as? Bool) == true
                }
                let listReply = runSockCmd("WAKE_LIST JSON")
                let listOK = listReply.map { CLIClient.classifyWakeListReply($0, wantJSON: true).ok } == true
                let plainStatus = runSockCmd("STATUS") ?? ""
                let plainStatusOK = plainStatus == "OK status=active battery=98%" && !plainStatus.contains("wake_hold=")
                let idleReply = runSockCmd("OFF IF_IDLE") ?? ""
                let idleBusyOK = idleReply.hasPrefix("OK busy")
                let cancelReply = wakeID.flatMap { runSockCmd("WAKE_CANCEL id=\($0) json=1") }
                let cancelOK = cancelReply.map { CLIClient.classifyWakeMutationReply($0, wantJSON: true).ok } == true
                    && !backend.currentEvents().contains { ScheduledWakeStore.matchesOSIdentity($0, epoch: baseNow + 600, owner: ourOwner) }

                // Mismatched peer-UID refusal over a real Unix domain socket (real getpeereid vs mismatched expected UID)!
                let uidSock = dir + "/uid-mismatch.sock"
                var uidMismatchCmds = 0
                let uidSrv = CLIServer(socketPath: uidSock, peerUIDChecker: { fd in
                    CLIProtocol.peerUIDMatches(fd: fd, expectedUID: getuid() &+ 1)
                })
                uidSrv.onCommand = { _, reply in uidMismatchCmds += 1; reply("OK") }
                var peerUIDRefusalOK = false
                if uidSrv.start() {
                    let uLock = NSLock()
                    var uReply: String? = "sentinel"
                    let uDone = DispatchSemaphore(value: 0)
                    DispatchQueue.global().async {
                        let r = CLIClient.sendOneShot("WAKE_LIST", socketPath: uidSock, launchIfNeeded: false, timeoutMs: 1000)
                        uLock.lock(); uReply = r; uLock.unlock()
                        uDone.signal()
                    }
                    let udl = DispatchTime.now() + .seconds(2)
                    while uDone.wait(timeout: .now()) != .success && DispatchTime.now() < udl {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    }
                    uLock.lock(); let ur = uReply; uLock.unlock()
                    peerUIDRefusalOK = (ur == nil) && (uidMismatchCmds == 0)
                }
                uidSrv.stop()

                // CLIClient JSON decoder rejects malformed replies & non-array list / ok:false
                let clientClassOK = !CLIClient.classifyWakeListReply("ERR failed", wantJSON: true).ok
                    && !CLIClient.classifyWakeListReply(#"{"not":"array"}"#, wantJSON: true).ok
                    && !CLIClient.classifyWakeMutationReply(#"{"ok":false}"#, wantJSON: true).ok
                    && !CLIClient.classifyWakeMutationReply("garbage", wantJSON: true).ok

                // Maximum valid accepted journal framing test: 64 resolved history + 9 active (8 scheduled + 1 reserved)
                // with max-width 96-byte reasons, 48-byte IDs & labels + 32 max-width leases over live socket under 64 KiB!
                let maxURL = URL(fileURLWithPath: dir).appendingPathComponent("max-wakes.json")
                let maxReason = String(repeating: "r", count: ScheduledWakeStore.maxReasonBytes)
                var maxRecs: [ScheduledWakeRecord] = []
                for idx in 0..<64 {
                    maxRecs.append(ScheduledWakeRecord(
                        id: String(format: "wake-hist-%02d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", idx),
                        targetEpochSec: baseNow - Int64(1000 + idx * 60),
                        holdSec: 3600,
                        label: StayLidCore.sanitizeLeaseLabel(String(format: "history-label-max-width-%02d-xxxxxxxxxxxxxxxxxxxxx", idx)),
                        owner: ourOwner,
                        status: .declined,
                        reason: maxReason,
                        createdAt: baseNow - Int64(2000 + idx * 60),
                        resolvedAt: baseNow - Int64(1000 + idx * 60)
                    ))
                }
                for idx in 0..<9 {
                    maxRecs.append(ScheduledWakeRecord(
                        id: String(format: "wake-actv-%02d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", idx),
                        targetEpochSec: baseNow + Int64(600 + idx * 600),
                        holdSec: 3600,
                        label: StayLidCore.sanitizeLeaseLabel(String(format: "active-label-max-width-%02d-xxxxxxxxxxxxxxxxxxxxxx", idx)),
                        owner: ourOwner,
                        status: idx == 8 ? .reserved : .scheduled,
                        reason: nil,
                        createdAt: baseNow,
                        resolvedAt: idx == 8 ? baseNow : nil
                    ))
                }
                if let d = try? JSONEncoder().encode(maxRecs) { try? d.write(to: maxURL) }
                let maxCoord = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: maxURL), backend: backend, nowEpochSec: { baseNow })
                let maxLeases: [CLIServer.LeaseSnapshot] = (0..<32).map { i in
                    CLIServer.LeaseSnapshot(
                        kind: "keyed", key: String(format: "max-lease-key-%02d", i),
                        incarnation: "0123456789abcdef0123456789abcdef",
                        label: StayLidCore.sanitizeLeaseLabel(String(format: "lease-label-max-width-%02d-xxxxxxxxxxxxxxxxxxxxxxx", i)),
                        pid: getpid(), slidingRemainingSec: 3600, hardRemainingSec: 14400,
                        lingerSec: 600, acquiredAtWall: Int(baseNow), coverageIncomplete: true, acScoped: true
                    )
                }
                let maxSock = dir + "/max-cli.sock"
                let maxSrv = CLIServer(socketPath: maxSock)
                maxSrv.onCommand = { line, reply in
                    if line == "STATUS JSON" {
                        reply(StatusJSONBuilder.encode(state: reducerState, leases: maxLeases, admissionGeneration: 99, confirmedAC: true, scheduledWakes: maxCoord.reconciledJSONObjects(), now: TimeInterval(baseNow)))
                    } else if line == "WAKE_LIST JSON" {
                        reply(maxCoord.listJSON())
                    } else { reply("ERR unknown") }
                }
                var maxFrameOK = false
                if maxSrv.start() {
                    let sDone = DispatchSemaphore(value: 0)
                    let mLock = NSLock()
                    var maxStatusReply: String? = nil, maxListReply: String? = nil
                    DispatchQueue.global().async {
                        let sr = CLIClient.sendOneShot("STATUS JSON", socketPath: maxSock, launchIfNeeded: false, timeoutMs: 3000)
                        let lr = CLIClient.sendOneShot("WAKE_LIST JSON", socketPath: maxSock, launchIfNeeded: false, timeoutMs: 3000)
                        mLock.lock(); maxStatusReply = sr; maxListReply = lr; mLock.unlock()
                        sDone.signal()
                    }
                    let mdl = DispatchTime.now() + .seconds(3)
                    while sDone.wait(timeout: .now()) != .success && DispatchTime.now() < mdl {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    }
                    mLock.lock(); let sr = maxStatusReply; let lr = maxListReply; mLock.unlock()
                    if let sr = sr, let sd = sr.data(using: .utf8),
                       let sObj = try? JSONSerialization.jsonObject(with: sd) as? [String: Any],
                       let wakesArr = sObj["scheduled_wakes"] as? [[String: Any]],
                       let leasesArr = sObj["leases"] as? [[String: Any]],
                       let lr = lr, let ld = lr.data(using: .utf8),
                       let lArr = try? JSONSerialization.jsonObject(with: ld) as? [[String: Any]] {
                        maxFrameOK = sr.utf8.count < CLIProtocol.maxReplyBytes
                            && wakesArr.count == 73 && leasesArr.count == 32 && lArr.count == 73
                    }
                }
                maxSrv.stop()
                maxCoord.stop()

                e2eOK = wireStrictOK && mainResponsiveWhileBlocked && adminBarrierOK && addOK && listOK && plainStatusOK
                    && idleBusyOK && cancelOK && peerUIDRefusalOK && clientClassOK && maxFrameOK
            }
            srv.stop()
            coord.stop()
            sCheck("Check 31: Pending/incomplete-match/nil-confirm reconciliation, .reserved & inverse cancel-all races, uninstall orphan/incomplete guard, tagged active-hold cancel, production routing & STATUS format, AC-loss/expiry during blocked auth, mismatched peer-UID refusal & 64KiB max-accepted framing",
                   restartPhasesOK && postAddNilOK && incompleteMatchOK && reservedGapCancelOK && inverseCancelRaceOK && partialFailOK && partialPersistedOK && orphanBlocksUninstall && orphanClearedOK && activeCancelOK && e2eOK)
        }

        // Check 51: Randomized CLI wire framing (512B/1024B CRLF boundaries), FastJSONWriter vs JSONSerialization bijectivity, max-frame 64KiB bound & 2,000-sample ISO-8601 oracle
        do {
            var rngState: UInt64 = 0x5151_2026_1209
            func nextRand() -> UInt64 {
                rngState &+= 0x9e3779b97f4a7c15
                var z = rngState; z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9; z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
                return z ^ (z >> 31)
            }
            // 1. Wire framing CRLF / maxBytes boundary fuzzer (512B, 1024B, overflow, embedded CR)
            var framingOK = true
            let testLimits = [64, 512, 1024]
            for lim in testLimits {
                for kind in 0..<6 {
                    var fds: [Int32] = [-1, -1]
                    guard Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { framingOK = false; break }
                    defer { Darwin.close(fds[0]); Darwin.close(fds[1]) }
                    _ = CLIProtocol.configureSocket(fds[0]); _ = CLIProtocol.configureSocket(fds[1])
                    let payload: String
                    let expectOK: Bool
                    switch kind {
                    case 0: payload = String(repeating: "A", count: lim) + "\n"; expectOK = true
                    case 1: payload = String(repeating: "B", count: lim - 1) + "\r\n"; expectOK = true
                    case 2: payload = String(repeating: "C", count: lim) + "\r\n"; expectOK = false // lim+1 bytes before \n
                    case 3: payload = String(repeating: "D", count: lim + 1) + "\n"; expectOK = false
                    case 4: payload = "hello\rworld\n"; expectOK = false // embedded CR rejected
                    default: payload = "\r\n"; expectOK = false // empty line rejected
                    }
                    let bytes = Array(payload.utf8)
                    _ = bytes.withUnsafeBytes { Darwin.write(fds[1], $0.baseAddress!, $0.count) }
                    let got = CLIProtocol.readLine(fd: fds[0], maxBytes: lim, timeoutMs: 500)
                    if expectOK {
                        let expected = String(decoding: bytes.dropLast(kind == 1 ? 2 : 1), as: UTF8.self)
                        if got != expected { framingOK = false }
                    } else if got != nil {
                        framingOK = false
                    }
                }
            }
            // 2. FastJSONWriter round-trip equivalence vs JSONSerialization over 500 randomized strings (ASCII, control chars, quotes, backslashes, CJK/emoji)
            var jsonOK = true
            let alphabet: [UnicodeScalar] = Array("abcXYZ0123\"\\\n\r\t\u{0000}\u{0001}\u{0008}\u{000C}\u{001F}中文🚀".unicodeScalars)
            for i in 0..<500 {
                let len = 1 + Int(nextRand() % 40)
                var s = ""
                for _ in 0..<len { s.unicodeScalars.append(alphabet[Int(nextRand() % UInt64(alphabet.count))]) }
                let number = i == 0 ? Int64.min : (i == 1 ? Int64.max : Int64(bitPattern: nextRand()))
                let encoded = FastJSONWriter.object { w in
                    w.field("a_num", number)
                    w.field("b_bool", (i & 1) == 0)
                    w.field("c_null", nil as String?)
                    w.field("d_str", s)
                }
                guard let data = encoded.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      obj["d_str"] as? String == s,
                      (obj["a_num"] as? NSNumber)?.stringValue == String(number),
                      obj["b_bool"] as? Bool == ((i & 1) == 0),
                      obj["c_null"] is NSNull else { jsonOK = false; break }
            }
            // Legacy scheduledWakes compatibility: preserve fractional numbers and fail-closed on non-JSON values
            let fracJSON = StatusJSONBuilder.encode(state: StayLidState(), leases: [], admissionGeneration: 1, confirmedAC: false, scheduledWakes: [["v": 1.5]], now: 1_796_900_100)
            let nanJSON = StatusJSONBuilder.encode(state: StayLidState(), leases: [], admissionGeneration: 1, confirmedAC: false, scheduledWakes: [["v": Double.nan]], now: 1_796_900_100)
            let fractionalRoot = (try? JSONSerialization.jsonObject(with: Data(fracJSON.utf8))) as? [String: Any]
            let fractionalWakes = fractionalRoot?["scheduled_wakes"] as? [[String: Any]]
            let fractionalValue = fractionalWakes?.first?["v"] as? NSNumber
            if fractionalValue?.doubleValue != 1.5 || nanJSON != #"{"error":"encode_failed","schema_version":1}"# { jsonOK = false }
            // Parsed-object parity between typed scheduledWakeRecords and dict scheduledWakes + 64 KiB check for an escape-heavy 32-lease, 73-wake fixture
            var st = StayLidState(); st.isOn = true; st.userHeld = true; st.wakeHoldActive = true; st.confirmedAC = true
            st.battery = BatteryReading(onBattery: false, percent: 100, isCharging: false)
            let maxLabel = String(repeating: "\"", count: 32)
            let maxReason = String(repeating: "\\", count: ScheduledWakeStore.maxReasonBytes)
            let maxLeases: [CLIServer.LeaseSnapshot] = (0..<StayLidState.maxCliLeases).map { i in
                CLIServer.LeaseSnapshot(kind: "keyed", key: String(repeating: "k", count: 56) + String(format: "%08d", i),
                                        incarnation: String(repeating: "a", count: 32), label: maxLabel, pid: pid_t(10000 + i),
                                        slidingRemainingSec: 3600, hardRemainingSec: 14400, lingerSec: 600, acquiredAtWall: 1_796_900_000,
                                        coverageIncomplete: true, acScoped: true)
            }
            let maxWakeRecs: [(record: ScheduledWakeRecord, osPresent: Bool?)] = (0..<(ScheduledWakeStore.maxLoadedActiveRecords + ScheduledWakeStore.maxHistoryRecords)).map { i in
                (ScheduledWakeRecord(id: String(repeating: "w", count: 40) + String(format: "%08d", i), targetEpochSec: 1_796_900_000 + Int64(i * 60),
                                     holdSec: 3600, label: maxLabel, owner: "io.github.h4ha.staylid.uid.501",
                                     status: i < 9 ? .scheduled : .declined, reason: maxReason,
                                     createdAt: 1_796_800_000, resolvedAt: 1_796_850_000), true)
            }
            let typedJSON = StatusJSONBuilder.encode(state: st, leases: maxLeases, admissionGeneration: 99, confirmedAC: true, scheduledWakeRecords: maxWakeRecs, now: 1_796_900_100)
            let dictJSON = StatusJSONBuilder.encode(state: st, leases: maxLeases, admissionGeneration: 99, confirmedAC: true, scheduledWakes: maxWakeRecs.map { $0.record.toJSONObject(osPresent: $0.osPresent) }, now: 1_796_900_100)
            let typedObject = (try? JSONSerialization.jsonObject(with: Data(typedJSON.utf8))) as? NSDictionary
            let dictObject = (try? JSONSerialization.jsonObject(with: Data(dictJSON.utf8))) as? NSDictionary
            let maxFrameBoundOK = typedObject != nil && typedObject == dictObject
                && typedJSON.utf8.count <= CLIProtocol.maxReplyBytes

            // 3. 2,000-sample ISO-8601 format <-> parse bijectivity + invalid calendar rejection oracle
            var isoOK = true
            let refFmt = ISO8601DateFormatter()
            refFmt.timeZone = TimeZone(secondsFromGMT: 0)
            refFmt.formatOptions = [.withInternetDateTime]
            for i in 0..<2_000 {
                let epoch = 86_400 + Int64(nextRand() % 4_102_200_000) // strictly inside 1970..2099 even with +-7h offset
                let formatted = ScheduledWakeStore.formatISO8601UTC(epoch)
                if ScheduledWakeStore.parseStrictISO8601(formatted) != epoch { isoOK = false; break }
                if i < 200 && formatted != refFmt.string(from: Date(timeIntervalSince1970: TimeInterval(epoch))) { isoOK = false; break }
                // Offset round-trip check (+05:30 / -0700)
                let offMin = (i % 2 == 0) ? 330 : -420
                let shifted = ScheduledWakeStore.formatISO8601UTC(epoch + Int64(offMin * 60))
                let withTZ = String(shifted.dropLast()) + (i % 2 == 0 ? "+05:30" : "-0700")
                if ScheduledWakeStore.parseStrictISO8601(withTZ) != epoch { isoOK = false; break }
            }
            let badDates = ["2026-02-29T12:00:00Z", "2100-02-29T00:00:00Z", "2026-04-31T00:00:00Z", "2026-12-09T12:00:00", "2026-12-09T24:00:00Z", "2026-12-09T12:00:00+25:00"]
            for bd in badDates where ScheduledWakeStore.parseStrictISO8601(bd) != nil { isoOK = false }
            if ScheduledWakeStore.parseStrictISO8601("2024-02-29T23:59:59.123456Z") == nil { isoOK = false }
            if ScheduledWakeStore.parseStrictISO8601("\u{00A0}2024-02-29T23:59:59.123456Z\u{00A0}") != ScheduledWakeStore.parseStrictISO8601("2024-02-29T23:59:59Z") { isoOK = false }
            var pairs: [String] = []
            let validWire = CLIProtocol.parseWireKV(" key=alpha ttl=30 -- \"夜间\"\\ 🚀 "[...], allowLabel: true, rejectDuplicates: true) { key, value in
                pairs.append("\(key)=\(value)")
                return nil
            }
            var unicodePairs: [String] = []
            let unicodeWire = CLIProtocol.parseWireKV("\u{3000}key=alpha\u{3000}"[...], allowLabel: true, rejectDuplicates: true) { key, value in
                unicodePairs.append("\(key)=\(value)")
                return nil
            }
            let malformedWire = ["=alpha", "key=", "key", "key=a key=b", "key=a --"]
            let wireKVOK = validWire.error == nil && validWire.label == "\"夜间\"\\ 🚀"
                && pairs == ["key=alpha", "ttl=30"]
                && unicodeWire.error == nil && unicodePairs == ["key=alpha"]
                && malformedWire.allSatisfy {
                    CLIProtocol.parseWireKV($0[...], allowLabel: true, rejectDuplicates: true) { _, _ in nil }.error == "ERR usage"
                }
            sCheck("Check 51: Wire framing 512B/1024B CRLF fuzzer, FastJSONWriter vs JSONSerialization bijectivity, 64 KiB check for an escape-heavy 32-lease, 73-wake fixture, parseWireKV & 2,000-sample ISO-8601 oracle",
                   framingOK && jsonOK && maxFrameBoundOK && isoOK && wireKVOK)
        }

        // Check 52: Randomized CLIServer ownership-generation monotonicity & ProcessScopeWatcher listPIDs/self-watch invariants
        do {
            let dir = NSTemporaryDirectory() + "sl52-\(getpid())-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let srv = CLIServer(socketPath: dir + "/cli.sock")
            var rng: UInt64 = 0x5252_2026_1209
            func rnd() -> UInt64 { rng &+= 0x9e3779b97f4a7c15; var z = rng; z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9; return z ^ (z >> 27) }
            var monoOK = true
            var prevOwnerGen = srv.currentOwnershipGeneration()
            let initialLeaseGen = srv.currentLeaseGeneration()
            var previouslyOwned = false
            for _ in 0..<100 {
                let awake = (rnd() & 1) == 1
                let nonCli = (rnd() & 1) == 1
                let wakeHold = (rnd() & 1) == 1
                let evict = (rnd() & 3) == 0
                let snap = srv.syncAppOwnership(isAwake: awake, hasNonCLIOwner: nonCli || wakeHold, isLingering: false, isPaused: !awake && (rnd() & 1) == 1, isBusy: false, wakeHoldActive: wakeHold, hasNonWakeNonCLIOwner: nonCli, evictAcScopedLeases: evict)
                let owned = nonCli || wakeHold
                let expectedOwnerGen = previouslyOwned || !owned ? prevOwnerGen : prevOwnerGen &+ 1
                if snap.ownershipGeneration != expectedOwnerGen || snap.generation != initialLeaseGen || snap.acScopedCount != 0 {
                    monoOK = false; break
                }
                prevOwnerGen = snap.ownershipGeneration
                previouslyOwned = owned
            }
            // ProcessScopeWatcher.listPIDs scratch-reuse equivalence + errno handling + self-watch exclusion
            var listOK = true
            var scratch = [pid_t](repeating: 0, count: 4)
            for trial in 0..<40 {
                let count = Int(rnd() % 180)
                let expected = (0..<count).map { pid_t(2000 + trial * 200 + $0) }
                let fn: (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32 = { _, buf, bytes in
                    let cap = Int(bytes) / MemoryLayout<pid_t>.stride
                    let toWrite = min(cap, expected.count)
                    if let p = buf?.assumingMemoryBound(to: pid_t.self) {
                        for i in 0..<toWrite { p[i] = expected[i] }
                    }
                    return Int32(toWrite)
                }
                let r1 = ProcessScopeWatcher.listPIDs(target: 42, scratch: &scratch, initialCapacity: 4, using: fn)
                let r2 = ProcessScopeWatcher.listPIDs(target: 42, initialCapacity: 4, using: fn)
                if case .pids(let a) = r1, case .pids(let b) = r2, a == expected && b == expected {} else { listOK = false; break }
            }
            // Zero-with-errno & EOVERFLOW cap
            let errRes = ProcessScopeWatcher.listPIDs(target: 42, initialCapacity: 4) { _, _, _ in errno = EPERM; return 0 }
            if case .error(EPERM) = errRes {} else { listOK = false }
            let ovRes = ProcessScopeWatcher.listPIDs(target: 42, initialCapacity: 4, maxCapacity: 8) { _, _, bytes in
                Int32(Int(bytes) / MemoryLayout<pid_t>.stride)
            }
            if case .error(EOVERFLOW) = ovRes {} else { listOK = false }
            let selfExcluded = CLIClient.PIDWatcher(getpid()) == nil
                && ProcessScopeWatcher(mode: .tree(getpid())) == nil
            sCheck("Check 52: CLIServer ownership-generation monotonicity, ProcessScopeWatcher scratch-reuse/errno/EOVERFLOW & self-watch exclusion",
                   monoOK && listOK && selfExcluded)
        }

        // Check 53: Randomized 300-step ScheduledWakeStore journal bijectivity & 9-record active-cap prover + off-main AppKit-free adminRunner check
        do {
            let dir = NSTemporaryDirectory() + "sl53-\(getpid())-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let storeURL = URL(fileURLWithPath: dir).appendingPathComponent("fuzz_wakes.json")
            let owner = ScheduledWakeStore.ownerForUID()
            let store = ScheduledWakeStore(fileURL: storeURL)
            let baseNow: Int64 = 1_796_900_000
            var rng: UInt64 = 0x5353_2026_1209
            func rnd() -> UInt64 { rng &+= 0x9e3779b97f4a7c15; var z = rng; z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9; return z ^ (z >> 27) }
            var storeInvariantsOK = true
            var epochCursor = baseNow + 600
            for step in 0..<300 {
                let op = Int(rnd() % 7)
                let recs = store.allRecords()
                switch op {
                case 0, 1:
                    epochCursor += 120
                    _ = store.createPendingAdd(targetEpochSec: epochCursor, holdSec: 60 + Int(rnd() % 3540), label: "fuzz-\(step)", owner: owner, nowEpochSec: baseNow)
                case 2:
                    if let p = recs.first(where: { $0.status == .pendingAdd }) {
                        if (rnd() & 1) == 0 { _ = store.promotePendingAdd(id: p.id, owner: owner) }
                        else { _ = store.removePendingAdd(id: p.id, owner: owner) }
                    }
                case 3:
                    if let sc = recs.first(where: { $0.status == .scheduled }) {
                        _ = store.reserveRecord(id: sc.id, owner: owner, nowEpochSec: baseNow + 10)
                    }
                case 4:
                    if let rv = recs.first(where: { $0.status == .reserved }) {
                        let st: ScheduledWakeStatus = (rnd() & 2) == 0 ? .fired : ((rnd() & 1) == 0 ? .declined : .missed)
                        _ = store.finalizeRecord(id: rv.id, owner: owner, fromReservedOnly: true, status: st, reason: st == .fired ? nil : "fuzz_end", nowEpochSec: baseNow + 20)
                    }
                case 5:
                    if let c = recs.first(where: { $0.status == .scheduled || $0.status == .pendingAdd }) {
                        _ = store.markPendingCancel(id: c.id, owner: owner)
                    }
                default:
                    if let pc = recs.first(where: { $0.status == .pendingCancel }) {
                        _ = store.markCancelled(id: pc.id, owner: owner, nowEpochSec: baseNow + 30)
                    }
                }
                let after = store.allRecords()
                let active = after.filter { $0.status == .pendingAdd || $0.status == .scheduled || $0.status == .pendingCancel || $0.status == .reserved }
                let quota = after.filter { $0.status == .pendingAdd || $0.status == .scheduled || $0.status == .pendingCancel }
                let history = after.count - active.count
                // Invariants: active <= 9, quota <= 8, history <= 64, unique IDs, unique active (owner, epoch)
                if active.count > ScheduledWakeStore.maxLoadedActiveRecords
                    || quota.count > ScheduledWakeStore.maxActivePerUID
                    || history > ScheduledWakeStore.maxHistoryRecords
                    || Set(after.map(\.id)).count != after.count
                    || Set(active.map { "\($0.owner)#\($0.targetEpochSec)" }).count != active.count {
                    storeInvariantsOK = false; break
                }
                // Bijective persistence check every 15 steps
                if step % 15 == 0 && !after.isEmpty {
                    let reloaded = ScheduledWakeStore(fileURL: storeURL)
                    if reloaded.allRecords() != after { storeInvariantsOK = false; break }
                }
            }
            let capURL = URL(fileURLWithPath: dir).appendingPathComponent("cap.json")
            let capStore = ScheduledWakeStore(fileURL: capURL)
            let capOK: Bool = {
                guard case .success(let first) = capStore.addValidatedRecord(targetEpochSec: baseNow + 600, holdSec: 300, label: "reserved", owner: owner, nowEpochSec: baseNow),
                      case .success = capStore.reserveRecord(id: first.id, owner: owner, nowEpochSec: baseNow) else { return false }
                for i in 0..<8 {
                    guard case .success = capStore.createPendingAdd(targetEpochSec: baseNow + 720 + Int64(i * 120), holdSec: 300, label: "quota", owner: owner, nowEpochSec: baseNow) else { return false }
                }
                let nine = capStore.allRecords()
                guard nine.count == 9, ScheduledWakeStore(fileURL: capURL).allRecords() == nine,
                      case .failure(.quotaExceeded) = capStore.createPendingAdd(targetEpochSec: baseNow + 1800, holdSec: 300, label: "overflow", owner: ScheduledWakeStore.ownerForUID(getuid() ^ 1), nowEpochSec: baseNow),
                      capStore.allRecords() == nine else { return false }
                let tenth = ScheduledWakeRecord(id: "overflow-test", targetEpochSec: baseNow + 1800, holdSec: 300, label: "overflow", owner: owner,
                                                status: .reserved, reason: nil, createdAt: baseNow, resolvedAt: baseNow)
                guard let invalid = try? JSONEncoder().encode(nine + [tenth]),
                      (try? invalid.write(to: capURL, options: .atomic)) != nil else { return false }
                return ScheduledWakeStore(fileURL: capURL).allRecords().isEmpty
            }()
            // Verify InteractiveWakeSchedulerBackend fails closed off-main when helper path is missing without touching Alerts
            var dismissTouched = false
            let prevDismiss = Alerts.dismissSurface
            Alerts.dismissSurface = { dismissTouched = true }
            defer { Alerts.dismissSurface = prevDismiss }
            let bgDone = DispatchSemaphore(value: 0)
            var modalDepthWasZero = false
            // MARKED EDIT (2026-12-10, v1.5.0 security spec B13): InteractiveWakeSchedulerBackend replaced by DualModeWakeSchedulerBackend (fails closed off-main when expectedSHA256 == nil without touching Alerts).
            DispatchQueue.global().async {
                let backend = DualModeWakeSchedulerBackend()
                let result = backend.scheduleWake(targetEpochSec: baseNow + 600, owner: owner)
                if case .failure(.failed("privileged_helper_unavailable")) = result {
                    modalDepthWasZero = !Thread.isMainThread && Alerts.modalDepth == 0
                }
                bgDone.signal()
            }
            let completed = bgDone.wait(timeout: .now() + .seconds(2)) == .success
            let offMainSafeOK = completed && !dismissTouched && modalDepthWasZero
            sCheck("Check 53: 300-step ScheduledWakeStore journal bijectivity & 9-record writer/loader cap prover + off-main missing-helper refusal",
                   storeInvariantsOK && capOK && offMainSafeOK)
        }

        // MARK: - v1.5.0 Standalone Root Wake Helper, Dual-Mode Auth & Verifier Checks (B1-B13, Checks 54-59)

        // Check 54: Strict UTF-8 parsers (B8.4 negatives), SUDO_UID binding (B8.5) & root-only lock path (B3)
        do {
            let badEpochs = ["", "0", "0180000000", "180000000", "18000000000", "+180000000", " 1800000000", "1800000000 ", "0x6b49d200", "١٨٠٠٠٠٠٣٠٠", "4134067201", "9999999999", "-180000000"]
            let badEpochOK = badEpochs.allSatisfy { WakeHelperShared.parseCanonicalEpoch($0) == nil }
            let goodEpochOK = WakeHelperShared.parseCanonicalEpoch("1000000000") == 1_000_000_000
                && WakeHelperShared.parseCanonicalEpoch("4134067200") == 4_134_067_200
            let badUIDs = ["", "0", "01", "0501", "+5", " 5", "5 ", "0x10", "٥٠١", "4294967294", "4294967295", "4294967296", "99999999999", "-1", "abc"]
            let badUIDOK = badUIDs.allSatisfy { WakeHelperShared.parseCanonicalUID($0) == nil }
            let goodUIDOK = WakeHelperShared.parseCanonicalUID("1") == 1
                && WakeHelperShared.parseCanonicalUID("501") == 501
                && WakeHelperShared.parseCanonicalUID("4294967293") == 4_294_967_293
            let opOK = WakeHelperShared.parseOp("schedule") == .schedule
                && WakeHelperShared.parseOp("cancel") == .cancel
                && WakeHelperShared.parseOp("schedule ") == nil
                && WakeHelperShared.parseOp("SCHEDULE") == nil
                && WakeHelperShared.parseOp("relative") == nil
            let sudoUIDOK = WakeHelperShared.validateSudoUID(envValue: nil, targetUID: 501)
                && WakeHelperShared.validateSudoUID(envValue: "501", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: "502", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: "+501", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: " 501", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: "0501", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: "0", targetUID: 501)
                && !WakeHelperShared.validateSudoUID(envValue: "", targetUID: 501)
            let lockPathOK = WakeAdminHelper.txLockPath == "/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper.lock"
                && WakeHelperShared.wakeEventType == (kIOPMAutoWakeOrPowerOn as String)
            sCheck("Check 54: Strict UTF-8 parsers (B8.4 negatives), SUDO_UID binding (B8.5), shared event type (B1) & root-only lock path (B3)",
                   badEpochOK && goodEpochOK && badUIDOK && goodUIDOK && opOK && sudoUIDOK && lockPathOK)
        }

        // Check 55: Pure CoreFoundation snapshot decoder fixtures (B2), cancel postcondition table (B8.8) & exit-code bijection (B8)
        do {
            // 1. Snapshot decoder: NULL -> empty complete; empty CFArray -> empty complete; non-array -> nil; bad elements -> decodeFailureCount
            let nilSnap = WakeHelperShared.decodeScheduledPowerEventsSnapshot(cfValue: nil)
            let nilOK = nilSnap == OSScheduledPowerEventsSnapshot(rawCount: 0, events: [], decodeFailureCount: 0)

            let emptyArr = CFArrayCreate(kCFAllocatorDefault, nil, 0, nil)
            let emptySnap = WakeHelperShared.decodeScheduledPowerEventsSnapshot(cfValue: emptyArr)
            let emptyOK = emptySnap == OSScheduledPowerEventsSnapshot(rawCount: 0, events: [], decodeFailureCount: 0)

            let nonArr: CFString = "not_an_array" as CFString
            let nonArrOK = WakeHelperShared.decodeScheduledPowerEventsSnapshot(cfValue: nonArr) == nil

            let validEpoch: Int64 = 1_800_000_500
            let validDict: [String: Any] = [
                kIOPMPowerEventTimeKey as String: Date(timeIntervalSince1970: TimeInterval(validEpoch)),
                kIOPMPowerEventTypeKey as String: WakeHelperShared.wakeEventType,
                kIOPMPowerEventAppNameKey as String: WakeHelperShared.ownerForUID(501)
            ]
            let wrongTypeDict: [String: Any] = [
                kIOPMPowerEventTimeKey as String: "not_a_date",
                kIOPMPowerEventTypeKey as String: WakeHelperShared.wakeEventType,
                kIOPMPowerEventAppNameKey as String: WakeHelperShared.ownerForUID(501)
            ]
            let mixedArray: CFArray = [validDict, "bogus_element", wrongTypeDict] as CFArray
            let mixedSnap = WakeHelperShared.decodeScheduledPowerEventsSnapshot(cfValue: mixedArray)
            let mixedOK = mixedSnap?.rawCount == 3
                && mixedSnap?.decodeFailureCount == 2
                && mixedSnap?.events == [OSScheduledPowerEvent(timeEpochSec: validEpoch, type: WakeHelperShared.wakeEventType, owner: WakeHelperShared.ownerForUID(501))]

            // 2. Cancel postcondition table (B8.8)
            let owner501 = WakeHelperShared.ownerForUID(501)
            let presentSnap = OSScheduledPowerEventsSnapshot(
                rawCount: 1,
                events: [OSScheduledPowerEvent(timeEpochSec: validEpoch, type: WakeHelperShared.wakeEventType, owner: owner501)],
                decodeFailureCount: 0
            )
            let absentSnap = OSScheduledPowerEventsSnapshot(rawCount: 0, events: [], decodeFailureCount: 0)
            let incompleteSnap = OSScheduledPowerEventsSnapshot(rawCount: 1, events: [], decodeFailureCount: 1)
            let cancelPostOK = WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: true, snapshot: nil, targetEpochSec: validEpoch, owner: owner501) == .osInventoryUnavailable
                && WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: true, snapshot: incompleteSnap, targetEpochSec: validEpoch, owner: owner501) == .osInventoryIncomplete
                && WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: true, snapshot: absentSnap, targetEpochSec: validEpoch, owner: owner501) == nil
                && WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: false, snapshot: absentSnap, targetEpochSec: validEpoch, owner: owner501) == nil
                && WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: true, snapshot: presentSnap, targetEpochSec: validEpoch, owner: owner501) == .osAbsenceUnconfirmed
                && WakeHelperShared.evaluateCancelPostcondition(cancelSucceeded: false, snapshot: presentSnap, targetEpochSec: validEpoch, owner: owner501) == .ioCancelFailed

            // 3. Exit-code table bijection and reserved-code avoidance
            let allCodes = WakeHelperExitCode.allCases
            let rawValues = allCodes.map(\.rawValue)
            let tokens = allCodes.map(\.token)
            let reserved: Set<Int32> = [0, 1, 2, 126, 127]
            let tableOK = allCodes.count == 14
                && Set(rawValues).count == allCodes.count
                && Set(tokens).count == allCodes.count
                && rawValues.allSatisfy { !reserved.contains($0) && $0 > 0 && $0 <= 127 }
            // 4. Length-based UTF-16 CFString conversion preserves embedded U+0000 without truncation
            let nulChars: [UniChar] = [0x61, 0x62, 0x00, 0x63, 0x64]
            let nulCFStr = CFStringCreateWithCharacters(kCFAllocatorDefault, nulChars, nulChars.count)!
            let nulDecoded = WakeHelperShared.cfStringToSwiftString(nulCFStr)
            let nulPreservedOK = nulDecoded == "ab\0cd" && nulDecoded?.utf16.count == 5
            sCheck("Check 55: Pure CFArray snapshot decoder fixtures (B2), embedded-NUL CFString fidelity, cancel postcondition table (B8.8) & exit-code bijection (B8)",
                   nilOK && emptyOK && nonArrOK && mixedOK && cancelPostOK && tableOK && nulPreservedOK)
        }

        // Check 56: Privileged.RuleState parser (B4, B7) — Mode 1, Mode 2, mismatched digests, wrong UID, trailing text, uppercase hex
        do {
            let dA = String(repeating: "a", count: 64)
            let dB = String(repeating: "b", count: 64)
            let dUpper = String(repeating: "A", count: 64)
            let m1 = Privileged.mode1Rule(uid: 501)
            let m2 = Privileged.mode2Rule(uid: 501, digest: dA)!
            let m2DiffDigests = "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, NOSETENV: sha256:\(dA) \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) 501, sha256:\(dB) \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) 501"
            let m2UpperHex = "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, NOSETENV: sha256:\(dUpper) \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) 501, sha256:\(dUpper) \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) 501"
            let m2NoSetenvMissing = "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, sha256:\(dA) \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) 501, sha256:\(dA) \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) 501"
            let ruleParseOK = Privileged.parseRuleState(nil, uid: 501) == .absent
                && Privileged.parseRuleState(m1, uid: 501) == .pmsetOnly
                && Privileged.parseRuleState(m1 + "\n", uid: 501) == .pmsetOnly
                && Privileged.parseRuleState(m2, uid: 501) == .pmsetPlusWake(digest: dA)
                && Privileged.parseRuleState(m2 + "\n", uid: 501) == .pmsetPlusWake(digest: dA)
                && Privileged.parseRuleState(m2DiffDigests, uid: 501) == .unrecognized
                && Privileged.parseRuleState(m2, uid: 502) == .unrecognized
                && Privileged.parseRuleState(m1, uid: 502) == .unrecognized
                && Privileged.parseRuleState(m2 + " extra", uid: 501) == .unrecognized
                && Privileged.parseRuleState(m1 + " extra", uid: 501) == .unrecognized
                && Privileged.parseRuleState(m2UpperHex, uid: 501) == .unrecognized
                && Privileged.parseRuleState(m2NoSetenvMissing, uid: 501) == .unrecognized
                && Privileged.mode2Rule(uid: 0, digest: dA) == nil
                && Privileged.mode2Rule(uid: 501, digest: dUpper) == nil
                && Privileged.mode2Rule(uid: 501, digest: "short") == nil
            // Malformed combining-Unicode inner payload (exact innerByteCount UTF-8 bytes, <64 Characters) returns .unrecognized without trapping
            let combiningPrefix = "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, NOSETENV: sha256:"
            let combiningMid = " \(WakeHelperShared.helperInstallPath) schedule \(WakeHelperShared.epochGlobPattern) 501, sha256:"
            let combiningSuffix = " \(WakeHelperShared.helperInstallPath) cancel \(WakeHelperShared.epochGlobPattern) 501"
            let innerByteCount = 64 + combiningMid.utf8.count + 64
            let combiningPayload = "a" + String(repeating: "\u{0301}", count: (innerByteCount - 1) / 2) + (innerByteCount % 2 == 0 ? "x" : "")
            let malformedCombining = combiningPrefix + combiningPayload + combiningSuffix
            let combiningSafeOK = combiningPayload.utf8.count == innerByteCount
                && combiningPayload.count < 64
                && Privileged.parseRuleState(malformedCombining, uid: 501) == .unrecognized
            sCheck("Check 56: Privileged.RuleState parser (Mode 1, Mode 2, mismatched digests, wrong UID, trailing text, uppercase hex, malformed combining Unicode)",
                   ruleParseOK && combiningSafeOK)
        }

        // Check 57: DualModeWakeSchedulerBackend routing (B4) & mapWakeHelperOutcome fixtures (B9)
        do {
            let d1 = String(repeating: "1", count: 64)
            let d2 = String(repeating: "2", count: 64)
            let owner501 = WakeHelperShared.ownerForUID(501)
            let epoch: Int64 = 1_800_000_600

            // 1. Outcome mapper fixtures (Mode 1 localized (-128), table codes, 126/127, negative auth, unknown, signal; Mode 2 exit 1, table, other, signal)
            let m1CancelZH = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: 用户已取消。 (-128)\n") == .cancelled
            let m1CancelEN = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: User canceled. (-128)") == .cancelled
            let m1TableOK = WakeHelperExitCode.allCases.allSatisfy { code in
                DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: failed (\(code.rawValue))\n") == code.clientError
            }
            let m1Missing126 = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: perm (126)") == .failed("privileged_helper_unavailable")
            let m1Missing127 = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: not found (127)") == .failed("privileged_helper_unavailable")
            let m1AuthNeg = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: auth (-60005)") == .failed("admin_auth_failed_60005")
            let m1Unknown = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: no code") == .failed("helper_unknown_failure")
                && DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 1, terminationReason: .exit, output: "execution error: (1234567)") == .failed("helper_unknown_failure")
            let m1Signal = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode1Interactive, exitStatus: 15, terminationReason: .uncaughtSignal, output: "") == .failed("helper_terminated")

            let m2AuthReq = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode2Passwordless, exitStatus: 1, terminationReason: .exit, output: "sudo: a password is required") == .failed("wake_auth_required")
            let m2TableOK = WakeHelperExitCode.allCases.allSatisfy { code in
                DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode2Passwordless, exitStatus: code.rawValue, terminationReason: .exit, output: code.token) == code.clientError
            }
            let m2Other = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode2Passwordless, exitStatus: 42, terminationReason: .exit, output: "weird") == .failed("helper_exit_42")
            let m2Signal = DualModeWakeSchedulerBackend.mapWakeHelperOutcome(mode: .mode2Passwordless, exitStatus: 9, terminationReason: .uncaughtSignal, output: "") == .failed("helper_terminated")

            // 2. Routing: Mode 2 matching digest uses sudo -n; exit 1 invalidates rule cache & NEVER falls back to Mode 1!
            var m1Calls = 0, m2Calls = 0, cacheInvalidations = 0
            var capturedM2Args: [String] = []
            let m2Exit1Backend = DualModeWakeSchedulerBackend(
                verifyHelper: { .verified(digest: d1) },
                ruleStateProvider: { .pmsetPlusWake(digest: d1) },
                invalidateRuleCache: { cacheInvalidations += 1 },
                mode1Runner: { _, _ in m1Calls += 1; return (0, .exit, "") },
                mode2Runner: { args in m2Calls += 1; capturedM2Args = args; return (1, .exit, "sudo: a password is required") },
                uidProvider: { 501 }
            )
            let m2RefusalOK: Bool = {
                if case .failure(.failed("wake_auth_required")) = m2Exit1Backend.scheduleWake(targetEpochSec: epoch, owner: owner501) {
                    return m1Calls == 0 && m2Calls == 1 && cacheInvalidations == 1
                        && capturedM2Args == ["-n", WakeHelperShared.helperInstallPath, "schedule", "\(epoch)", "501"]
                }
                return false
            }()

            // 3. Routing: Mode 2 stale digest fails closed with wake_rule_outdated & NEVER falls back to Mode 1!
            var staleM1 = 0, staleM2 = 0
            let staleBackend = DualModeWakeSchedulerBackend(
                verifyHelper: { .verified(digest: d2) },
                ruleStateProvider: { .pmsetPlusWake(digest: d1) },
                mode1Runner: { _, _ in staleM1 += 1; return (0, .exit, "") },
                mode2Runner: { _ in staleM2 += 1; return (0, .exit, "") },
                uidProvider: { 501 }
            )
            let staleOK: Bool = {
                if case .failure(.failed("wake_rule_outdated")) = staleBackend.scheduleWake(targetEpochSec: epoch, owner: owner501) {
                    return staleM1 == 0 && staleM2 == 0
                }
                return false
            }()

            // 4. Routing: Mode 1 (.pmsetOnly) invokes mode1Runner with /usr/bin/env -i <helper> <op> <epoch> <uid>
            var m1ScriptCaptured = ""
            let m1Backend = DualModeWakeSchedulerBackend(
                verifyHelper: { .verified(digest: d1) },
                ruleStateProvider: { .pmsetOnly },
                mode1Runner: { script, _ in m1ScriptCaptured = script; return (0, .exit, "") },
                mode2Runner: { _ in return (1, .exit, "") },
                uidProvider: { 501 }
            )
            let m1RouteOK: Bool = {
                if case .success = m1Backend.cancelWake(targetEpochSec: epoch, owner: owner501) {
                    return m1ScriptCaptured == "/usr/bin/env -i \(WakeHelperShared.helperInstallPath) cancel \(epoch) 501"
                }
                return false
            }()

            // 5. Verifier fail-closed tokens: unsafePermissions -> privileged_helper_untrusted, outdated -> privileged_helper_outdated
            let untrustedBackend = DualModeWakeSchedulerBackend(verifyHelper: { .unsafePermissions }, uidProvider: { 501 })
            let outdatedBackend = DualModeWakeSchedulerBackend(verifyHelper: { .outdated }, uidProvider: { 501 })
            let verifyFailOK: Bool = {
                guard case .failure(.failed("privileged_helper_untrusted")) = untrustedBackend.scheduleWake(targetEpochSec: epoch, owner: owner501),
                      case .failure(.failed("privileged_helper_outdated")) = outdatedBackend.scheduleWake(targetEpochSec: epoch, owner: owner501) else { return false }
                return true
            }()

            sCheck("Check 57: DualModeWakeSchedulerBackend Mode 1/2 routing (no modal fallback) & mapWakeHelperOutcome fixtures (B4, B9)",
                   m1CancelZH && m1CancelEN && m1TableOK && m1Missing126 && m1Missing127 && m1AuthNeg && m1Unknown && m1Signal
                   && m2AuthReq && m2TableOK && m2Other && m2Signal && m2RefusalOK && staleOK && m1RouteOK && verifyFailOK)
        }

        // Check 58: Byte-exact §5.1/§5.2 install & uninstall scripts, `/bin/sh -n` on `; `-joined forms & `visudo -cf` on Mode 1/Mode 2 rules (B6, B7, B12.5)
        do {
            let dir = NSTemporaryDirectory() + "sl58-\(getpid())-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(atPath: dir) }

            let d = String(repeating: "a", count: 64)
            let helperSrc = "/Applications/StayLid.app/Contents/Helpers/staylid-wake-helper"
            let helperQuoteSrc = "/Applications/Stay's Lid.app/Contents/Helpers/staylid-wake-helper"
            let sHelperM1 = Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: helperSrc, expectedDigest: d, uid: 501)
            let sHelperM2 = Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: true, bundledHelperPath: helperSrc, expectedDigest: d, uid: 501)
            let sHelperTimers = Privileged.buildInstallScript(restoreTimers: true, passwordlessWake: true, bundledHelperPath: helperQuoteSrc, expectedDigest: d, uid: 501)
            let sRuleOnly = Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: nil, expectedDigest: nil, uid: 501)
            let sRuleOnlyTimers = Privileged.buildInstallScript(restoreTimers: true, passwordlessWake: false, bundledHelperPath: nil, expectedDigest: nil, uid: 501)
            let sUninstall = Privileged.uninstallScript(restoreTimers: false, uid: 501)
            let sUninstallTimers = Privileged.uninstallScript(restoreTimers: true, uid: 501)

            // Refusals: Mode 2 without helper, uid 0, bad digest, NUL/LF/CR in helper path
            let refusalsOK = Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: true, bundledHelperPath: nil, expectedDigest: nil, uid: 501) == nil
                && Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: true, bundledHelperPath: helperSrc, expectedDigest: d, uid: 0) == nil
                && Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: helperSrc, expectedDigest: "nothex", uid: 501) == nil
                && Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: "/tmp/a\nb", expectedDigest: d, uid: 501) == nil
                && Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: "/tmp/a\rb", expectedDigest: d, uid: 501) == nil
                && Privileged.buildInstallScript(restoreTimers: false, passwordlessWake: false, bundledHelperPath: "/tmp/a\0b", expectedDigest: d, uid: 501) == nil

            // Byte-exact check on helper+Mode2 script (§5.1)
            let m2Rule = Privileged.mode2Rule(uid: 501, digest: d)!
            let expectedHelperM2 = """
            set -e
            umask 077
            PATH=/usr/bin:/bin:/usr/sbin:/sbin
            export PATH
            D=/Library/PrivilegedHelperTools
            H=$D/io.github.h4ha.staylid.wake-helper
            HT=$D/.io.github.h4ha.staylid.wake-helper.tmp.$$
            T=/etc/sudoers.d/.staylid-501.tmp
            R=/etc/sudoers.d/staylid-501
            SRC='/Applications/StayLid.app/Contents/Helpers/staylid-wake-helper'
            EXPECTED=\(d)
            trap '/bin/rm -f "$HT" "$T"' EXIT
            okdir() { case "$(/usr/bin/stat -f '%u %Sp' "$1" 2>/dev/null)" in 0\\ d????-??-?) return 0;; esac; return 1; }
            okdir / || exit 1
            okdir /Library || exit 1
            if [ -e "$D" ] || [ -L "$D" ]; then okdir "$D" || exit 1; else /bin/mkdir "$D" || exit 1; /usr/sbin/chown root:wheel "$D" || exit 1; /bin/chmod 1755 "$D" || exit 1; okdir "$D" || exit 1; fi
            if [ -e "$H" ] || [ -L "$H" ]; then [ ! -L "$H" ] || exit 1; [ -f "$H" ] || exit 1; fi
            [ ! -L "$SRC" ] || exit 1
            [ -f "$SRC" ] || exit 1
            /bin/rm -f "$HT"
            /usr/bin/head -c 16777216 "$SRC" > "$HT"
            /usr/sbin/chown root:wheel "$HT"
            /bin/chmod 0555 "$HT"
            A=$(/usr/bin/env -i /usr/bin/shasum -a 256 "$HT") || exit 1
            [ "${A%% *}" = "$EXPECTED" ] || exit 1
            /bin/rm -f "$T"
            /usr/bin/printf '%s\\n' '\(m2Rule)' > "$T"
            /usr/sbin/chown root:wheel "$T"
            /bin/chmod 0444 "$T"
            /usr/sbin/visudo -cf "$T" >/dev/null 2>&1 || exit 1
            if [ -e "$R" ] || [ -L "$R" ]; then [ ! -L "$R" ] || exit 1; [ -f "$R" ] || exit 1; fi
            /bin/mv -f "$HT" "$H"
            /bin/mv -f "$T" "$R"
            if [ "$(/bin/cat /etc/sudoers.d/nosleep 2>/dev/null)" = 'ALL ALL=NOPASSWD: /usr/bin/pmset' ]; then /bin/rm -f /etc/sudoers.d/nosleep; fi
            """
            let byteExactOK = sHelperM2 == expectedHelperM2

            // `/bin/sh -n` on the exact `; `-joined form of EVERY script variant (B6.2, B12.5)
            let variants: [String] = [sHelperM1, sHelperM2, sHelperTimers, sRuleOnly, sRuleOnlyTimers, sUninstall, sUninstallTimers].compactMap { $0 }
            var shSyntaxOK = variants.count == 7
            for (idx, script) in variants.enumerated() {
                let joined = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "; ")
                let path = dir + "/script-\(idx).sh"
                try? (joined + "\n").write(toFile: path, atomically: true, encoding: .utf8)
                let res = run("/bin/sh", ["-n", path])
                if res.status != 0 { shSyntaxOK = false; break }
            }

            // `visudo -cf` on generated Mode 1 & Mode 2 rule files in temp dir (zero host mutations)
            let m1File = dir + "/mode1.sudoers"
            let m2File = dir + "/mode2.sudoers"
            try? (Privileged.mode1Rule(uid: 501) + "\n").write(toFile: m1File, atomically: true, encoding: .utf8)
            try? (m2Rule + "\n").write(toFile: m2File, atomically: true, encoding: .utf8)
            let visudoOK = run("/usr/sbin/visudo", ["-cf", m1File]).status == 0
                && run("/usr/sbin/visudo", ["-cf", m2File]).status == 0

            sCheck("Check 58: Byte-exact §5.1/§5.2 install/uninstall scripts, `/bin/sh -n` on `; `-joined variants & `visudo -cf` on Mode 1/Mode 2 rules",
                   refusalsOK && byteExactOK && shSyntaxOK && visudoOK)
        }

        // Check 59: WakeHelperVerifier parameterized temp-dir checks (valid, missing, symlink, writable dir, wrong mode, mismatch, compatibleReleasedSHA256s)
        do {
            let dir = NSTemporaryDirectory() + "sl59-\(getpid())-\(UUID().uuidString.prefix(6))"
            let rootDir = dir + "/root"
            let libDir = rootDir + "/Library"
            let helpersDir = libDir + "/PrivilegedHelperTools"
            try? FileManager.default.createDirectory(atPath: helpersDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            defer {
                _ = Darwin.chmod(helpersDir, 0o755)
                _ = Darwin.chmod(helpersDir + "/helper", 0o644)
                try? FileManager.default.removeItem(atPath: dir)
            }
            _ = Darwin.chmod(rootDir, 0o755)
            _ = Darwin.chmod(libDir, 0o755)
            _ = Darwin.chmod(helpersDir, 0o755)

            let myUID = getuid()
            let myGID = getgid()
            let helperPath = helpersDir + "/helper"
            let payload = Data("staylid-wake-helper-fixture-bytes-v1.5.0".utf8)
            var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            payload.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(payload.count), &hash) }
            let expectedHex = hash.map { String(format: "%02x", $0) }.joined()
            let otherHex = String(repeating: "f", count: 64)
            let chain = [rootDir, libDir, helpersDir]

            // 1. Missing helper -> .missing; nil expected -> .unavailableInBuild
            let missingOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .missing
                && WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: nil, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .unavailableInBuild

            // 2. Valid 0555 regular file -> .verified(digest:)
            try? payload.write(to: URL(fileURLWithPath: helperPath))
            _ = Darwin.chmod(helperPath, 0o555)
            let validOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .verified(digest: expectedHex)

            // 3. Digest mismatch -> .outdated; D3 compatibleReleasedSHA256s hit -> .verified(digest:)
            let outdatedOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: otherHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .outdated
            let compatOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: otherHex, compatibleSHA256s: [expectedHex], requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .verified(digest: expectedHex)

            // 4. Wrong file mode (0755) -> .unsafePermissions; wrong uid/gid -> .unsafePermissions
            _ = Darwin.chmod(helperPath, 0o755)
            let badModeOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .unsafePermissions
            _ = Darwin.chmod(helperPath, 0o555)
            let badOwnerOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID &+ 1, requiredFileUID: myUID, requiredFileGID: myGID) == .unsafePermissions
                && WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID &+ 1, requiredFileGID: myGID) == .unsafePermissions
                && WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID &+ 1) == .unsafePermissions

            // 5. Group-writable directory (0775) -> .unsafePermissions
            _ = Darwin.chmod(helpersDir, 0o775)
            let writableDirOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: helperPath, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .unsafePermissions
            _ = Darwin.chmod(helpersDir, 0o755)

            // 6. Symlink helper -> .unsafePermissions; symlink directory -> .unsafePermissions
            let linkHelper = helpersDir + "/helper-link"
            _ = Darwin.symlink(helperPath, linkHelper)
            let symlinkFileOK = WakeHelperVerifier.verify(directoryChain: chain, helperPath: linkHelper, expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .unsafePermissions
            let linkDir = dir + "/link-dir"
            _ = Darwin.symlink(helpersDir, linkDir)
            let symlinkDirOK = WakeHelperVerifier.verify(directoryChain: [rootDir, libDir, linkDir], helperPath: linkDir + "/helper", expectedSHA256: expectedHex, requiredDirUID: myUID, requiredFileUID: myUID, requiredFileGID: myGID) == .unsafePermissions

            sCheck("Check 59: WakeHelperVerifier parameterized temp-dir checks (valid, missing, symlink, writable dir, wrong mode/owner, mismatch, D3 compat)",
                   missingOK && validOK && outdatedOK && compatOK && badModeOK && badOwnerOK && writableDirOK && symlinkFileOK && symlinkDirOK)
        }

        // Check 60: Onboarding auto-show gate, existing-user upgrade card eligibility & B11.6 prompt truthfulness
        do {
            let d1 = String(repeating: "c", count: 64)
            let d2 = String(repeating: "d", count: 64)
            let onboardOK = AppStore.shouldAutoShowOnboarding(onboardingCompleted: false, anyRuleAvailable: false)
                && !AppStore.shouldAutoShowOnboarding(onboardingCompleted: true, anyRuleAvailable: false)
                && !AppStore.shouldAutoShowOnboarding(onboardingCompleted: false, anyRuleAvailable: true)
                && !AppStore.shouldAutoShowOnboarding(onboardingCompleted: true, anyRuleAvailable: true)
            let upgradeOK = AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .missing, dismissedDigest: nil)
                && AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .outdated, dismissedDigest: nil)
                && AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .unsafePermissions, dismissedDigest: nil)
                && !AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .verified(digest: d1), dismissedDigest: nil)
                && !AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: false, helperStatus: .missing, dismissedDigest: nil)
                && !AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: false, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .missing, dismissedDigest: nil)
                && !AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: nil, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .missing, dismissedDigest: nil)
                && !AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d1, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .missing, dismissedDigest: d1)
                && AppStore.shouldShowHelperUpgradeCard(anyRuleAvailable: true, expectedDigest: d2, hasBundledHelper: true, helperStatusChecked: true, helperStatus: .outdated, dismissedDigest: d1)
            AppLanguage.current = .en
            let pFirst = AppStore.firstEnableAdminPrompt(includesHelper: true)
            let pMode2 = AppStore.helperInstallAdminPrompt(passwordlessWake: true)
            let pMode1 = AppStore.helperInstallAdminPrompt(passwordlessWake: false)
            AppLanguage.current = .system
            let promptsOK = pFirst.contains(WakeHelperShared.helperInstallPath)
                // MARKED EDIT 2026-12-10: owner graduated Scheduled Wake out of [Experimental] label; assert non-experimental prompt text instead
                && pFirst.contains("scheduled wake or power-on")
                && !pFirst.contains("[Experimental]")
                && pFirst.contains("2 minutes to 30 days")
                && pFirst.contains("8")
                && pFirst.contains("wake or power-on")
                && pMode2.contains(WakeHelperShared.helperInstallPath)
                && pMode2.contains("any program running under this account")
                && pMode2.contains("wake or power-on")
                && pMode1.contains("'pmset -a disablesleep 0' and '1'")
            // URL no-admin-prompt guard (B11.4): enabling URL commands dropped when off and no rule installed; off always allowed
            let urlGuardOK = AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .on(minutes: nil))
                && AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .toggle)
                && AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .timer(minutes: 30))
                && AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .dim)
                && AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .untilOpen)
                && !AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: false, command: .off)
                && !AppStore.shouldIgnoreURLCommandWithoutRule(isOn: false, anyRuleAvailable: true, command: .on(minutes: nil))
                && !AppStore.shouldIgnoreURLCommandWithoutRule(isOn: true, anyRuleAvailable: false, command: .toggle)
            // Uninstall helper recovery (B10): triggers when helper not verified OR Mode 2 rule pins a different digest
            let recoveryOK = AppStore.needsUninstallHelperRecovery(verifyResult: .verified(digest: d1), ruleState: .pmsetPlusWake(digest: d2))
                && !AppStore.needsUninstallHelperRecovery(verifyResult: .verified(digest: d1), ruleState: .pmsetPlusWake(digest: d1))
                && !AppStore.needsUninstallHelperRecovery(verifyResult: .verified(digest: d1), ruleState: .pmsetOnly)
                && AppStore.needsUninstallHelperRecovery(verifyResult: .missing, ruleState: .pmsetOnly)
                && AppStore.needsUninstallHelperRecovery(verifyResult: .outdated, ruleState: .pmsetPlusWake(digest: d1))
                && AppStore.needsUninstallHelperRecovery(verifyResult: .unsafePermissions, ruleState: .pmsetOnly)
            sCheck("Check 60: Onboarding auto-show, upgrade card eligibility, B11.6 prompts, URL B11.4 no-prompt guard & B10 uninstall digest-mismatch recovery",
                   onboardOK && upgradeOK && promptsOK && urlGuardOK && recoveryOK)
        }

        // MARKED EDIT 2026-12-11: owner decision 2026-12-11: no forced time limit / user fallback criteria (removed 30m cap, added 10/20/30/50% battery floor + thermal cutoff checks)
        // Check 61: Opt-in battery-allowed scheduled wake (verdict-to-token mapping, work-queue pre/post checks, no battery hold cap, StatusJSON fields, strict defaults loads & StayLidState size unchanged)
        do {
            let bat60 = BatteryReading(onBattery: true, percent: 60)
            let bat20 = BatteryReading(onBattery: true, percent: 20)
            let bat15 = BatteryReading(onBattery: true, percent: 15)
            let batAC = BatteryReading(onBattery: false, percent: 100)
            let provBat = kIOPSBatteryPowerValue as String
            let provAC = kIOPSACPowerValue as String

            // 1. Verdict-to-token mapping (flag-off byte-identical + flag-on custom floor tokens)
            let vFlagOffBat = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: false, batteryThreshold: 20, minWakeBattery: 20, battery: bat60)
            let vFlagOffUnk = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: false, batteryThreshold: 20, minWakeBattery: 20, battery: nil)
            let vFlagOnBatOK = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, battery: bat60)
            let vFlagOnLow = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, battery: bat20)
            let vFlagOnCustom10 = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 10, battery: bat15)
            let vFlagOnCustom50 = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 50, battery: bat20)
            let vFlagOnACOnly = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 100, minWakeBattery: 20, battery: bat60)
            let vFlagOnNil = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, battery: nil)
            let vFlagOnUnk = StayLidState.wakePowerVerdict(confirmedAC: false, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, battery: batAC)
            let vAC = StayLidState.wakePowerVerdict(confirmedAC: true, allowOnBattery: false, batteryThreshold: 20, minWakeBattery: 20, battery: batAC)
            let tokensOK = vAC == .ac && vFlagOffBat == .notAllowedOnBattery && vFlagOffUnk == .notAllowedOnBattery
                && vFlagOnBatOK == .battery && vFlagOnLow == .lowBattery
                && vFlagOnCustom10 == .battery && vFlagOnCustom50 == .lowBattery
                && vFlagOnACOnly == .acOnlyLimit
                && vFlagOnNil == .batteryUnavailable && vFlagOnUnk == .unknownPowerSource
                && ScheduledWakeCoordinator.declineToken(for: vAC, providing: provAC, battery: batAC) == nil
                && ScheduledWakeCoordinator.declineToken(for: vFlagOnBatOK, providing: provBat, battery: bat60) == nil
                && ScheduledWakeCoordinator.declineToken(for: vFlagOffBat, providing: provBat, battery: bat60) == "on_battery"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOffUnk, providing: nil, battery: nil) == "unknown_power_source"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOffBat, providing: provBat, battery: bat60, lostPhase: "ac_lost_before_enable") == "ac_lost_before_enable"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOffBat, providing: provBat, battery: bat60, lostPhase: "ac_lost_during_enable") == "ac_lost_during_enable"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOnLow, providing: provBat, battery: bat20, lostPhase: "ac_lost_during_enable") == "low_battery"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOnACOnly, providing: provBat, battery: bat60, lostPhase: "ac_lost_during_enable") == "on_battery_ac_only"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOnNil, providing: nil, battery: nil, lostPhase: "ac_lost_during_enable") == "battery_unavailable"
                && ScheduledWakeCoordinator.declineToken(for: vFlagOnUnk, providing: nil, battery: batAC, lostPhase: "ac_lost_during_enable") == "unknown_power_source"

            // 2. Work-queue pre & post checks with custom battery/thermal snapshots
            let snapBat60 = (battery: bat60 as BatteryReading?, confirmedAC: false, providing: provBat as String?)
            let snapBat20 = (battery: bat20 as BatteryReading?, confirmedAC: false, providing: provBat as String?)
            let snapBat15 = (battery: bat15 as BatteryReading?, confirmedAC: false, providing: provBat as String?)
            let snapNil = (battery: nil as BatteryReading?, confirmedAC: false, providing: nil as String?)
            let snapUnk = (battery: batAC as BatteryReading?, confirmedAC: false, providing: nil as String?)
            let snapAC = (battery: batAC as BatteryReading?, confirmedAC: true, providing: provAC as String?)
            let workQueueOK = AppStore.evaluateWakePreEnableCheck(snap: snapBat60, allowOnBattery: false, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == .declined("ac_lost_before_enable")
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == nil
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .serious) == .declined("thermal_serious")
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: false, thermal: .serious) == .declined("thermal_serious")
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat15, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 10, stopOnSerious: true, thermal: .nominal) == nil
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat20, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == .declined("low_battery")
                && AppStore.evaluateWakePreEnableCheck(snap: snapBat60, allowOnBattery: true, batteryThreshold: 100, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == .declined("on_battery_ac_only")
                && AppStore.evaluateWakePreEnableCheck(snap: snapNil, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == .declined("battery_unavailable")
                && AppStore.evaluateWakePreEnableCheck(snap: snapUnk, allowOnBattery: true, batteryThreshold: 0, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == .declined("unknown_power_source")
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat60, allowOnBattery: false, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == "ac_lost_during_enable"
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .fair) == nil
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .serious) == "thermal_serious"
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: false, thermal: .serious) == nil
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat60, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: false, thermal: .critical) == "thermal_critical"
                && AppStore.evaluateWakePostEnableDecline(snap: snapAC, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .serious) == nil
                && AppStore.evaluateWakePostEnableDecline(snap: snapAC, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .critical) == "thermal_critical"
                && AppStore.evaluateWakePostEnableDecline(snap: snapBat20, allowOnBattery: true, batteryThreshold: 20, minWakeBattery: 20, stopOnSerious: true, thermal: .nominal) == "low_battery"

            // 3. Coordinator battery wake admission honors full 3600s hold (no battery hold cap) + bridge wiring pin + removed cap symbols absent
            let batDir = NSTemporaryDirectory() + "sl-batwake-\(getpid())-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: batDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: batDir) }
            var bwNow: TimeInterval = 1_800_000_000
            let bwBackend = MockWakeSchedulerBackend(nowEpochSec: { Int64(bwNow) })
            let bwBridge = DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 91) }, releaseAssertion: { _ in kIOReturnSuccess })
            let bwCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: URL(fileURLWithPath: batDir).appendingPathComponent("w.json")),
                backend: bwBackend,
                bridge: bwBridge,
                nowWallSec: { bwNow },
                isConfirmedOnAC: { false },
                providingPowerSource: { provBat },
                batteryReading: { bat60 },
                batteryThreshold: { 20 },
                minWakeBattery: { 20 },
                allowWakeOnBattery: { true },
                stopOnSeriousThermal: { true },
                thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: { true },
                isAppBusyOrPaused: { false },
                dispatchMain: { $0() }
            )
            bwCoord.onWakeHoldAdmitted = { _, done in done(.accepted) }
            var coordCapOK = false
            if case .success(let rec) = bwCoord.scheduleWake(targetEpochSec: Int64(bwNow) + 600, holdSec: 3600, label: "bat-nocap") {
                bwNow = Double(rec.targetEpochSec)
                let outcomes = bwCoord.evaluateDueWakes()
                if case .fired(let fired)? = outcomes.first, fired.id == rec.id, bwCoord.lastArmedHoldSeconds == 3600 {
                    coordCapOK = true
                }
            }
            bwCoord.stop()

            // 3b. Overlapping wake B while wake A's handed-off scoped lease is live declines with app_busy_or_paused, and cancelling B never revokes A's lease
            var overlapNow: TimeInterval = 1_800_200_000
            var overlapState = StayLidState()
            overlapState.battery = bat60; overlapState.confirmedAC = false; overlapState.allowScheduledWakeOnBattery = true
            let overlapBridge = DarkWakeBridgeAssertion(isConfirmedOnAC: { true }, createAssertion: { _ in (kIOReturnSuccess, 93) }, releaseAssertion: { _ in kIOReturnSuccess })
            let overlapCoord = ScheduledWakeCoordinator(
                store: ScheduledWakeStore(fileURL: URL(fileURLWithPath: batDir).appendingPathComponent("overlap.json")),
                backend: MockWakeSchedulerBackend(nowEpochSec: { Int64(overlapNow) }),
                bridge: overlapBridge,
                nowWallSec: { overlapNow },
                isConfirmedOnAC: { false },
                providingPowerSource: { provBat },
                batteryReading: { bat60 },
                batteryThreshold: { 20 },
                minWakeBattery: { 20 },
                allowWakeOnBattery: { true },
                stopOnSeriousThermal: { true },
                thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: { true },
                isAppBusyOrPaused: { overlapState.isPaused || overlapState.terminating || overlapState.uninstalled || overlapState.isBusy || overlapState.pendingRestore != nil || overlapState.wakeHoldActive || overlapState.acScopedCliLeaseCount > 0 },
                dispatchMain: { $0() }
            )
            var overlapAdmittedID: String? = nil
            overlapCoord.onWakeHoldAdmitted = { rec, done in
                guard !overlapState.wakeHoldActive, overlapState.acScopedCliLeaseCount == 0 else { done(.declined("app_busy_or_paused")); return }
                overlapAdmittedID = rec.id
                _ = StayLidCore.reduce(&overlapState, event: .wakeHoldStarted(ruleAvailable: true, watchdogArmed: true), now: overlapNow)
                _ = StayLidCore.reduce(&overlapState, event: .enableCompleted(ok: true), now: overlapNow + 1)
                done(.accepted)
            }
            overlapCoord.onWakeHoldExpired = { rec in
                guard overlapAdmittedID == rec.id else { return }
                overlapAdmittedID = nil
                _ = StayLidCore.reduce(&overlapState, event: .wakeHoldEnded, now: overlapNow)
            }
            overlapCoord.onWakeHoldRevoked = { recID, _ in
                guard overlapAdmittedID == recID else { return }
                overlapAdmittedID = nil
                _ = StayLidCore.reduce(&overlapState, event: .wakeHoldRevoked, now: overlapNow)
            }
            var overlapOK = false
            if case .success(let recA) = overlapCoord.scheduleWake(targetEpochSec: Int64(overlapNow) + 600, holdSec: 300, label: "wake-a"),
               case .success(let recB) = overlapCoord.scheduleWake(targetEpochSec: Int64(overlapNow) + 1200, holdSec: 300, label: "wake-b") {
                overlapNow = Double(recA.targetEpochSec)
                let outA = overlapCoord.evaluateDueWakes()
                if case .fired(let firedA)? = outA.first, firedA.id == recA.id {
                    _ = StayLidCore.reduce(&overlapState, event: .cliLeaseChanged(count: 1, ruleAvailable: true, acScopedCount: 1), now: overlapNow + 10)
                    overlapNow += 300
                    overlapCoord.handleHoldTimerExpiredOnMain(record: firedA)
                    let aHandedOff = !overlapState.wakeHoldActive && overlapState.acScopedCliLeaseCount == 1 && overlapState.isOn && overlapState.hasAcScopedWakeOwnership
                    overlapNow = Double(recB.targetEpochSec)
                    let outB = overlapCoord.evaluateDueWakes()
                    let bDeclined: Bool = {
                        if case .declined(let decB, let reason)? = outB.first { return decB.id == recB.id && reason == "app_busy_or_paused" }
                        return false
                    }()
                    _ = overlapCoord.cancelWake(id: recB.id)
                    let aSurvived = overlapState.isOn && overlapState.acScopedCliLeaseCount == 1 && overlapState.cliLeaseCount == 1 && overlapState.hasAcScopedWakeOwnership
                    overlapOK = aHandedOff && bDeclined && aSurvived
                }
            }
            overlapCoord.stop()
            let wiringOK: Bool = {
                guard let p = ProcessInfo.processInfo.environment["STAYLID_SRC"], let src = try? String(contentsOfFile: p, encoding: .utf8) else { return false }
                return src.contains("resolvedBridge.isConfirmedOnAC = { [weak self] in self?.isPowerPermittedForWake() ?? false }")
                    && src.contains("|| s.state.pendingRestore != nil || s.state.wakeHoldActive || s.state.acScopedCliLeaseCount > 0")
                    && src.contains("!s.state.wakeHoldActive, s.state.acScopedCliLeaseCount == 0,")
                    && src.contains("s.cliServer.leaseOwnershipSnapshot().acScopedCount == 0")
                    && !src.contains("maxBatteryHoldSeconds")
                    && !src.contains("effectiveHoldSeconds")
                    && !src.contains("clampActiveHoldForBatteryIfNeeded")
            }()

            // 4. StatusJSONBuilder scheduled_wake_* fields (alphabetical between safety_pause and scheduled_wakes, schema_version 1)
            var stOff = StayLidState()
            let jsonOff = StatusJSONBuilder.encode(state: stOff, leases: [], admissionGeneration: 1, confirmedAC: true, now: 1000)
            stOff.allowScheduledWakeOnBattery = true
            stOff.scheduledWakeMinBattery = 30
            stOff.scheduledWakeStopOnSeriousThermal = false
            let jsonOn = StatusJSONBuilder.encode(state: stOff, leases: [], admissionGeneration: 1, confirmedAC: true, now: 1000)
            let orderOK: Bool = {
                guard let rPause = jsonOff.range(of: "\"safety_pause\":"),
                      let rAllow = jsonOff.range(of: "\"scheduled_wake_allow_battery\":false"),
                      let rMin = jsonOff.range(of: "\"scheduled_wake_min_battery\":20"),
                      let rTherm = jsonOff.range(of: "\"scheduled_wake_stop_on_serious_thermal\":true"),
                      let rWakes = jsonOff.range(of: "\"scheduled_wakes\":") else { return false }
                return rPause.lowerBound < rAllow.lowerBound
                    && rAllow.lowerBound < rMin.lowerBound
                    && rMin.lowerBound < rTherm.lowerBound
                    && rTherm.lowerBound < rWakes.lowerBound
            }()
            let statusJSONOK = orderOK
                && jsonOn.contains("\"scheduled_wake_allow_battery\":true")
                && jsonOn.contains("\"scheduled_wake_min_battery\":30")
                && jsonOn.contains("\"scheduled_wake_stop_on_serious_thermal\":false")
                && jsonOn.contains("\"schema_version\":1")

            // 5. Strict UserDefaults loads for all three battery-wake settings
            let suiteName = "staylid.test.batwake.\(getpid()).\(UUID().uuidString.prefix(6))"
            let ud = UserDefaults(suiteName: suiteName)!
            ud.removePersistentDomain(forName: suiteName)
            let loadAbsent = !AppStore.loadAllowScheduledWakeOnBattery(from: ud)
            ud.set("true", forKey: "allowScheduledWakeOnBattery")
            let loadString = !AppStore.loadAllowScheduledWakeOnBattery(from: ud)
            ud.set(1, forKey: "allowScheduledWakeOnBattery")
            let loadNumber = !AppStore.loadAllowScheduledWakeOnBattery(from: ud)
            ud.set(false, forKey: "allowScheduledWakeOnBattery")
            let loadFalse = !AppStore.loadAllowScheduledWakeOnBattery(from: ud)
            ud.set(true, forKey: "allowScheduledWakeOnBattery")
            let loadTrue = AppStore.loadAllowScheduledWakeOnBattery(from: ud)

            let minAbsent = AppStore.loadScheduledWakeMinBattery(from: ud) == 20
            ud.set(true, forKey: "scheduledWakeMinBattery")
            let minBool = AppStore.loadScheduledWakeMinBattery(from: ud) == 20
            ud.set("30", forKey: "scheduledWakeMinBattery")
            let minStr = AppStore.loadScheduledWakeMinBattery(from: ud) == 20
            ud.set(15, forKey: "scheduledWakeMinBattery")
            let minInvalidInt = AppStore.loadScheduledWakeMinBattery(from: ud) == 20
            ud.set(30.5, forKey: "scheduledWakeMinBattery")
            let minFloat = AppStore.loadScheduledWakeMinBattery(from: ud) == 20
            var minChoicesOK = true
            for choice in [10, 20, 30, 50] {
                ud.set(choice, forKey: "scheduledWakeMinBattery")
                if AppStore.loadScheduledWakeMinBattery(from: ud) != choice { minChoicesOK = false }
            }

            let thermAbsent = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == true
            ud.set("false", forKey: "scheduledWakeStopOnSeriousThermal")
            let thermStr = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == true
            ud.set(0, forKey: "scheduledWakeStopOnSeriousThermal")
            let thermZero = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == true
            ud.set(1, forKey: "scheduledWakeStopOnSeriousThermal")
            let thermOne = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == true
            ud.set(false, forKey: "scheduledWakeStopOnSeriousThermal")
            let thermFalse = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == false
            ud.set(true, forKey: "scheduledWakeStopOnSeriousThermal")
            let thermTrue = AppStore.loadScheduledWakeStopOnSeriousThermal(from: ud) == true

            ud.removePersistentDomain(forName: suiteName)
            let defaultsOK = loadAbsent && loadString && loadNumber && loadFalse && loadTrue
                && minAbsent && minBool && minStr && minInvalidInt && minFloat && minChoicesOK
                && thermAbsent && thermStr && thermZero && thermOne && thermFalse && thermTrue

            // 6. StayLidState memory layout unchanged (227 bytes size, 232 bytes stride)
            let layoutOK = MemoryLayout<StayLidState>.size == 227 && MemoryLayout<StayLidState>.stride == 232

            sCheck("Check 61: Battery-allowed wake verdict tokens, work-queue pre/post checks, no battery hold cap, overlapping-wake lease safety, StatusJSON fields, strict defaults loads & StayLidState size unchanged",
                   tokensOK && workQueueOK && coordCapOK && overlapOK && wiringOK && statusJSONOK && defaultsOK && layoutOK)
        }

        // Check 62: Apple Silicon / macOS 27 AppleClamshellCausesSleep=No standalone-MacBook fallback via CGGetOnlineDisplayList
        do {
            var queried = 0
            let rTrue = Power.resolveClamshellCausesSleep(ioKitValue: true) { queried += 1; return true }
            let rNil = Power.resolveClamshellCausesSleep(ioKitValue: nil) { queried += 1; return true }
            let lazyFastPathOK = rTrue && rNil && queried == 0
            let rFalseStandalone = Power.resolveClamshellCausesSleep(ioKitValue: false) { queried += 1; return false }
            let rFalseExternal = Power.resolveClamshellCausesSleep(ioKitValue: false) { queried += 1; return true }
            let liveExternal = Power.hasExternalOnlineDisplay()
            let liveResolved = Power.clamshellCausesSleep
            let liveConsistent = (liveExternal ? true : liveResolved)
            sCheck("Check 62: Clamshell sleep resolution treats AppleClamshellCausesSleep=No without an external online display as standalone clamshell sleep while preserving genuine external-display mode",
                   lazyFastPathOK && rFalseStandalone && !rFalseExternal && queried == 2 && liveConsistent)
        }

        print(String(format: "4. Shell & Security Integration Checks: %d/%d passed (IOKit %.4fms vs pmset %.2fms -> %.0fx faster; sudoers cache %.0fns vs disk %.0fns -> %.0fx faster)",
                     shellPass, shellPass + shellFail.count, ioPerCallMs, pmPerCallMs, pmPerCallMs / max(0.0001, ioPerCallMs), cachedNs, diskNs, sudoCacheSpeedup))
        for f in shellFail { print("   ❌ FAIL: \(f)") }
        exit(shellFail.isEmpty ? 0 : 1)
    }
}
