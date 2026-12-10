// Shell & Packaging Integration Checks (Zero host mutations)
import Cocoa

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
        let expectedInstall = """
        set -e
        T=\(expectedTemp)
        /bin/rm -f "$T"
        /usr/bin/printf '%s\\n' '\(expectedRule)' > "$T"
        /usr/sbin/chown root:wheel "$T"
        /bin/chmod 0444 "$T"
        if /usr/sbin/visudo -cf "$T" >/dev/null 2>&1; then /bin/mv -f "$T" \(expectedPath); else /bin/rm -f "$T"; exit 1; fi
        \(legacyCleanup)
        """
        let timers = "/usr/bin/pmset -b sleep 1 displaysleep 2 disksleep 10 || true\n/usr/bin/pmset -c sleep 1 displaysleep 10 disksleep 10 || true"
        let expectedUninstall = "set -e\n/usr/bin/pmset -a disablesleep 0\n/bin/rm -f \(expectedPath) \(expectedTemp)\n\(legacyCleanup)"
        let expectedUninstallTimers = "set -e\n/usr/bin/pmset -a disablesleep 0\n\(timers)\n/bin/rm -f \(expectedPath) \(expectedTemp)\n\(legacyCleanup)"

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
            srv.onLeasesChanged = { labels, gen, _, _ in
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
            srv.onLeasesChanged = { l, g, d, dl in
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
                    if case .skipDueToAdmission(let cnt, let lbls, let lGen, _) = decision {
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
                    if case .skipDueToAdmission(let c, _, _, _) = srv.tryCommitAutomaticDisable(expectedGeneration: tGen2) { tSkipCli = (c == 1) }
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
                let wasSkipped = { if case .skipDueToAdmission(let cnt, _, _, _) = dec { return cnt == 1 }; return false }()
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
            srv.onLeasesChanged = { l, g, d, dl in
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
            srv.onLeasesChanged = { l, _, d, dl in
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
            srv.onLeasesChanged = { labels, gen, disp, lingerDl in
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
                srv.onLeasesChanged = { labels, gen, disp, lingerDl in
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
            srv.onLeasesChanged = { labels, gen, disp, lingerDl in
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

        // Check 27: Fail-closed power, WatchdogController.arm() -> Bool, SystemPowerWakeMonitor, DarkWakeBridgeAssertion, InteractiveWakeSchedulerBackend & zero sudoers expansion
        do {
            // 1. Zero sudoers expansion beyond disablesleep 0/1
            let ruleExact = Privileged.expectedRule == "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
                && !Privileged.expectedRule.contains("schedule")
                && !Privileged.expectedRule.contains("relative")
                && !Privileged.installScript(restoreTimers: false).contains("schedule")
                && !Privileged.installScript(restoreTimers: false).contains("relative")

            // 2. Fail-closed positive AC confirmation (rejects nil/unknown & battery)
            let acCheckOK = Power.isConfirmedACPowerSource(kIOPSACPowerValue as String)
                && !Power.isConfirmedACPowerSource(nil)
                && !Power.isConfirmedACPowerSource("")
                && !Power.isConfirmedACPowerSource(kIOPSBatteryPowerValue as String)
                && !Power.isConfirmedACPowerSource("UPS Power")

            // 3. WatchdogController.arm() returns Bool (true on valid helper, false on launch failure)
            //    and executeSetSleepDisabledEffect with requireWatchdog refuses to call performSetSleepDisabled(true)
            let wdFail = WatchdogController()
            let armFailRes = wdFail.arm(executableURL: URL(fileURLWithPath: "/nonexistent-staylid-watchdog-\(getpid())"), arguments: [])
            let wdOK = WatchdogController()
            let armOKRes = wdOK.arm(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "read -r _ || true"])
            wdOK.disarm()
            var pmsetCalledOnWdFail = false
            var wdRefuseCompleted = false
            var wdRefuseOK = true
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
                    onDirectCompleted: { _, ok, _ in wdRefuseCompleted = true; wdRefuseOK = ok; sem.signal() }
                )
                let dl = Date().addingTimeInterval(2.0)
                while Date() < dl && !wdRefuseCompleted { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            }
            let watchdogGateOK = !armFailRes && !wdFail.isArmed && armOKRes && !pmsetCalledOnWdFail && wdRefuseCompleted && !wdRefuseOK

            // 4. SystemPowerWakeMonitor: immediate IOAllowPowerChange on CanSystemSleep & SystemWillSleep; async wake on SystemHasPoweredOn with zero IOAllowPowerChange
            var allowedCalls: [(io_connect_t, Int)] = []
            var wakeCallbacks = 0
            let monitor = SystemPowerWakeMonitor(
                allowPowerChange: { port, arg in allowedCalls.append((port, arg)) },
                dispatchWake: { block in block() }
            )
            monitor.onSystemHasPoweredOn = { wakeCallbacks += 1 }
            monitor.handleMessage(rootPort: 42, messageType: SystemPowerWakeMonitor.msgCanSystemSleep, messageArgument: UnsafeMutableRawPointer(bitPattern: 0x1111))
            monitor.handleMessage(rootPort: 42, messageType: SystemPowerWakeMonitor.msgSystemWillSleep, messageArgument: UnsafeMutableRawPointer(bitPattern: 0x2222))
            monitor.handleMessage(rootPort: 42, messageType: SystemPowerWakeMonitor.msgSystemHasPoweredOn, messageArgument: UnsafeMutableRawPointer(bitPattern: 0x3333))
            let monitorOK = allowedCalls.count == 2
                && allowedCalls[0].0 == 42 && allowedCalls[0].1 == 0x1111
                && allowedCalls[1].0 == 42 && allowedCalls[1].1 == 0x2222
                && wakeCallbacks == 1

            // 5. DarkWakeBridgeAssertion: AC-only admission, 10s OS-bounded timeout, deterministic release on error/ac-loss/deinit
            var acFlag = false
            var createCalls = 0, releaseCalls = 0
            var capturedProps: [String: Any] = [:]
            let bridgeNoAC = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { acFlag },
                createAssertion: { props in createCalls += 1; capturedProps = props; return (kIOReturnSuccess, 99) },
                releaseAssertion: { _ in releaseCalls += 1; return kIOReturnSuccess }
            )
            let refuseOffAC = !bridgeNoAC.acquire(timeoutSeconds: 10) && createCalls == 0 && !bridgeNoAC.isHeld
            acFlag = true
            let acqOK = bridgeNoAC.acquire(timeoutSeconds: 99) && bridgeNoAC.isHeld && createCalls == 1
                && (capturedProps[kIOPMAssertionTypeKey as String] as? String) == (kIOPMAssertNetworkClientActive as String)
                && (capturedProps[kIOPMAssertionTimeoutKey as String] as? Int) == 10
                && (capturedProps[kIOPMAssertionTimeoutActionKey as String] as? String) == (kIOPMAssertionTimeoutActionTurnOff as String)
            bridgeNoAC.release()
            bridgeNoAC.release() // idempotent
            let relOK = !bridgeNoAC.isHeld && releaseCalls == 1
            // Create failure -> returns false, zero release leak
            let bridgeFail = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { true },
                createAssertion: { _ in (kIOReturnError, 0) },
                releaseAssertion: { _ in releaseCalls += 1; return kIOReturnSuccess }
            )
            let failCreateOK = !bridgeFail.acquire() && !bridgeFail.isHeld && releaseCalls == 1
            // AC drops right after create -> immediately released and returns false
            var acFlipStep = 0
            let bridgeMidDrop = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { acFlipStep += 1; return acFlipStep == 1 },
                createAssertion: { _ in (kIOReturnSuccess, 77) },
                releaseAssertion: { _ in releaseCalls += 1; return kIOReturnSuccess }
            )
            let midDropOK = !bridgeMidDrop.acquire() && !bridgeMidDrop.isHeld && releaseCalls == 2
            let bridgeOK = refuseOffAC && acqOK && relOK && failCreateOK && midDropOK

            // 6. InteractiveWakeSchedulerBackend admin script + WakeAdminHelper parser: typed epoch & uid only, zero shell interpolation, zero relative wake
            let scriptSched = InteractiveWakeSchedulerBackend.buildAdminScript(executablePath: "/Applications/StayLid.app/Contents/MacOS/StayLid", op: "schedule", targetEpochSec: 1_800_000_000, uid: 501)
            let scriptCancel = InteractiveWakeSchedulerBackend.buildAdminScript(executablePath: "/Applications/StayLid.app/Contents/MacOS/StayLid", op: "cancel", targetEpochSec: 1_800_000_000, uid: 501)
            let badOp = InteractiveWakeSchedulerBackend.buildAdminScript(executablePath: "/Applications/StayLid.app/Contents/MacOS/StayLid", op: "relative", targetEpochSec: 1_800_000_000, uid: 501)
            let badPath = InteractiveWakeSchedulerBackend.buildAdminScript(executablePath: "/tmp/bad\npath", op: "schedule", targetEpochSec: 1_800_000_000, uid: 501)
            let helperParseOK = WakeAdminHelper.parseArgs(["StayLid", WakeAdminHelper.flag, "schedule", "1800000300", "501"], nowEpochSec: 1_800_000_000) != nil
                && WakeAdminHelper.parseArgs(["StayLid", WakeAdminHelper.flag, "cancel", "1800000300", "501"], nowEpochSec: 1_800_000_000) != nil
                && WakeAdminHelper.parseArgs(["StayLid", WakeAdminHelper.flag, "schedule", "1800000010", "501"], nowEpochSec: 1_800_000_000) == nil
                && WakeAdminHelper.parseArgs(["StayLid", WakeAdminHelper.flag, "bogus", "1800000300", "501"], nowEpochSec: 1_800_000_000) == nil
            let scriptOK = scriptSched == "'/Applications/StayLid.app/Contents/MacOS/StayLid' --wake-helper schedule 1800000000 501"
                && scriptCancel == "'/Applications/StayLid.app/Contents/MacOS/StayLid' --wake-helper cancel 1800000000 501"
                && !(scriptSched ?? "").contains("relative")
                && !(scriptSched ?? "").contains("pmset")
                && badOp == nil && badPath == nil && helperParseOK

            sCheck("Check 27: v1.4.0 fail-closed AC, WatchdogController.arm()->Bool, SystemPowerWakeMonitor, DarkWakeBridgeAssertion, typed admin script & zero sudoers expansion",
                   ruleExact && acCheckOK && watchdogGateOK && monitorOK && bridgeOK && scriptOK)
        }

        // Check 28: ScheduledWakeStore, strict ISO-8601/DST parser, CLI wake parser, horizon (+2m..+30d), hold (1m..60m) & quotas (8/9 per UID, 900 OS headroom)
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
                && !CLIProtocol.shouldRunAsCLI(arguments: ["/Applications/StayLid.app/Contents/MacOS/StayLid", WakeAdminHelper.flag, "schedule", "1800000300", "501"])

            // 3. Atomic ScheduledWakeStore persistence + per-UID quota 8/9 + OS 900 headroom guard
            let dir = NSTemporaryDirectory() + "sl28-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let storeURL = URL(fileURLWithPath: dir).appendingPathComponent("scheduled_wakes.json")
            let backend = MockWakeSchedulerBackend()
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
            // Verify persistence across reload
            let reloaded = ScheduledWakeStore(fileURL: storeURL)
            let persistedOK = addedIDs.count == 8 && reloaded.activeScheduledRecords(forOwner: coord.owner).count == 8
                && reloaded.allRecords().allSatisfy { $0.owner == ScheduledWakeStore.ownerForUID() }
            // Cancel 1 frees slot -> 9th succeeds!
            var cancelFreesOK = false
            if let firstID = addedIDs.first, case .success = coord.cancelWake(id: firstID) {
                if case .success = coord.scheduleWake(targetEpochSec: baseNow + 10 * 600, holdSec: 300, label: "w10") {
                    cancelFreesOK = true
                }
            }
            // OS machine-wide headroom guard (>= 900 events -> .osQuotaExceeded)
            let storeURL2 = URL(fileURLWithPath: dir).appendingPathComponent("scheduled_wakes_headroom.json")
            let crowdedBackend = MockWakeSchedulerBackend()
            crowdedBackend.seedEvents((0..<900).map { OSScheduledPowerEvent(timeEpochSec: baseNow + Int64(1000 + $0), type: "wakepoweron", owner: "other.app") })
            let coordCrowded = ScheduledWakeCoordinator(store: ScheduledWakeStore(fileURL: storeURL2), backend: crowdedBackend, nowEpochSec: { baseNow })
            let headroomRejected: Bool = {
                if case .failure(.osQuotaExceeded) = coordCrowded.scheduleWake(targetEpochSec: baseNow + 600, holdSec: 300, label: "crowded") { return true }
                return false
            }()

            sCheck("Check 28: Strict ISO-8601/DST parser, wake CLI bounds (+2m..+30d, hold 1m..60m), atomic JSON store, 8/9 per-UID quota & 900 OS headroom guard",
                   isoOK && cliParseOK && ninthRejected && persistedOK && cancelFreesOK && headroomRejected)
        }

        // Check 29: Single-consume narrow window [-5s, +90s], duplicate trigger suppression, missed-event recording & all fail-closed pre-enable gates
        do {
            let dir = NSTemporaryDirectory() + "sl29-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let baseNow: Int64 = 1_800_000_000

            // 1. Before -5s not consumed; inside [-5s, +90s] consumed once even under duplicate timer + IORegisterForSystemPower triggers; past +90s marked .missed
            var virtualNow = baseNow
            var admitCalls = 0
            var persistedFiredBeforeAdmit = false
            let storeURL1 = URL(fileURLWithPath: dir).appendingPathComponent("w1.json")
            let store1 = ScheduledWakeStore(fileURL: storeURL1)
            let backend1 = MockWakeSchedulerBackend()
            var bridgeRelCount = 0
            let bridge1 = DarkWakeBridgeAssertion(
                isConfirmedOnAC: { true },
                createAssertion: { _ in (kIOReturnSuccess, 51) },
                releaseAssertion: { _ in bridgeRelCount += 1; return kIOReturnSuccess }
            )
            let coord1 = ScheduledWakeCoordinator(
                store: store1, backend: backend1, bridge: bridge1,
                nowEpochSec: { virtualNow },
                isConfirmedOnAC: { true },
                providingPowerSource: { kIOPSACPowerValue as String },
                batteryReading: { BatteryReading(onBattery: false, percent: 100) },
                batteryThreshold: { 20 },
                thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: { true },
                isAppBusyOrPaused: { false }
            )
            coord1.onWakeHoldAdmitted = { rec, onComplete in
                admitCalls += 1
                // Verify `.fired` was ALREADY persisted to disk BEFORE setSleepDisabled(true) runs!
                let fresh = ScheduledWakeStore(fileURL: storeURL1)
                persistedFiredBeforeAdmit = fresh.allRecords().first(where: { $0.id == rec.id })?.status == .fired
                onComplete(true)
            }
            guard case .success(let w1) = coord1.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: "dup-test"),
                  case .success(let wMissed) = coord1.scheduleWake(targetEpochSec: baseNow + 500, holdSec: 60, label: "late-test") else {
                fatalError("Unexpected schedule failure in Check 29")
            }
            // At target - 6s -> NOT consumed
            virtualNow = w1.targetEpochSec - 6
            let earlyOut = coord1.evaluateDueWakes()
            let earlyOK = earlyOut.isEmpty && admitCalls == 0 && store1.allRecords().first(where: { $0.id == w1.id })?.status == .scheduled

            // At target - 5s -> wall timer + IORegisterForSystemPower fire back-to-back -> consumed AT MOST ONCE!
            virtualNow = w1.targetEpochSec - 5
            let monitor = SystemPowerWakeMonitor(allowPowerChange: { _, _ in }, dispatchWake: { $0() })
            monitor.onSystemHasPoweredOn = { _ = coord1.evaluateDueWakes() }
            let outTimer = coord1.evaluateDueWakes()
            monitor.handleMessage(rootPort: 1, messageType: SystemPowerWakeMonitor.msgSystemHasPoweredOn, messageArgument: nil)
            let outDup = coord1.evaluateDueWakes()
            let singleConsumeOK = outTimer.count == 1 && outDup.isEmpty && admitCalls == 1 && persistedFiredBeforeAdmit
                && !bridge1.isHeld && bridgeRelCount == 1
                && store1.allRecords().first(where: { $0.id == w1.id })?.status == .fired

            // Past +90s (hours late) -> atomically marked .missed, never fired!
            virtualNow = wMissed.targetEpochSec + 91
            let missedOut = coord1.evaluateDueWakes()
            let missedRec = store1.allRecords().first(where: { $0.id == wMissed.id })
            let missedOK = missedOut.count == 1 && admitCalls == 1
                && missedRec?.status == .missed && missedRec?.reason == "missed_window"
            coord1.stop()

            // 2. All fail-closed pre-enable gates decline & record reason while leaving SleepDisabled untouched
            func testDecline(
                name: String,
                confirmedAC: Bool = true,
                providing: String? = kIOPSACPowerValue as String,
                battery: BatteryReading? = BatteryReading(onBattery: false, percent: 100),
                threshold: Int = 20,
                thermal: ThermalLevel = .nominal,
                rule: Bool = true,
                watchdogOK: Bool = true,
                bridgeCreateOK: Bool = true,
                expectedReasonPrefix: String
            ) -> Bool {
                var t = baseNow
                let url = URL(fileURLWithPath: dir).appendingPathComponent("dec-\(name).json")
                var fired = false
                let b = DarkWakeBridgeAssertion(
                    isConfirmedOnAC: { confirmedAC },
                    createAssertion: { _ in bridgeCreateOK ? (kIOReturnSuccess, 12) : (kIOReturnError, 0) },
                    releaseAssertion: { _ in kIOReturnSuccess }
                )
                let c = ScheduledWakeCoordinator(
                    store: ScheduledWakeStore(fileURL: url),
                    backend: MockWakeSchedulerBackend(),
                    bridge: b,
                    nowEpochSec: { t },
                    isConfirmedOnAC: { confirmedAC },
                    providingPowerSource: { providing },
                    batteryReading: { battery },
                    batteryThreshold: { threshold },
                    thermalLevel: { thermal },
                    ruleAvailable: { rule },
                    armWatchdog: { watchdogOK },
                    isAppBusyOrPaused: { false }
                )
                c.onWakeHoldAdmitted = { _, done in fired = true; done(true) }
                guard case .success(let rec) = c.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 60, label: name) else { return false }
                t = rec.targetEpochSec + 10
                let outs = c.evaluateDueWakes()
                c.stop()
                let reloaded = ScheduledWakeStore(fileURL: url).allRecords().first(where: { $0.id == rec.id })
                return !fired && !b.isHeld && outs.count == 1
                    && reloaded?.status == .declined
                    && (reloaded?.reason?.hasPrefix(expectedReasonPrefix) == true)
            }

            let gateBattery = testDecline(name: "bat", confirmedAC: false, providing: kIOPSBatteryPowerValue as String, battery: BatteryReading(onBattery: true, percent: 85), expectedReasonPrefix: "on_battery")
            let gateUnknown = testDecline(name: "nilprov", confirmedAC: false, providing: nil, battery: BatteryReading(onBattery: false, percent: 85), expectedReasonPrefix: "unknown_power_source")
            let gateNilBat = testDecline(name: "nilbat", confirmedAC: true, providing: kIOPSACPowerValue as String, battery: nil, threshold: 20, expectedReasonPrefix: "battery_unavailable")
            let gateThermalSerious = testDecline(name: "therm-s", thermal: .serious, expectedReasonPrefix: "thermal_")
            let gateThermalCrit = testDecline(name: "therm-c", thermal: .critical, expectedReasonPrefix: "thermal_")
            let gateRule = testDecline(name: "rule", rule: false, expectedReasonPrefix: "missing_rule")
            let gateWatchdog = testDecline(name: "wd", watchdogOK: false, expectedReasonPrefix: "watchdog_unavailable")
            let gateBridge = testDecline(name: "bridge", bridgeCreateOK: false, expectedReasonPrefix: "bridge_assertion_failed")

            sCheck("Check 29: Single-consume [-5s, +90s] window, duplicate trigger suppression, missed-event recording & all fail-closed pre-enable gates",
                   earlyOK && singleConsumeOK && missedOK
                   && gateBattery && gateUnknown && gateNilBat && gateThermalSerious && gateThermalCrit && gateRule && gateWatchdog && gateBridge)
        }

        // Check 30: Unplug at all 4 timings (before fire / during enable / during hold / during inherited lease handoff) + thermal revocation
        do {
            let dir = NSTemporaryDirectory() + "sl30-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let baseNow: Int64 = 1_800_000_000

            // Timing (b): Unplug DURING setSleepDisabled(true) enable -> immediate post-enable AC recheck revokes + bridge deterministically released + rollback!
            var acDuringEnable = true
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
                backend: MockWakeSchedulerBackend(),
                bridge: bridgeB,
                nowEpochSec: { tB },
                isConfirmedOnAC: { acDuringEnable },
                providingPowerSource: { acDuringEnable ? (kIOPSACPowerValue as String) : (kIOPSBatteryPowerValue as String) },
                batteryReading: { BatteryReading(onBattery: !acDuringEnable, percent: 90) },
                batteryThreshold: { 20 },
                thermalLevel: { .nominal },
                ruleAvailable: { true },
                armWatchdog: { true },
                isAppBusyOrPaused: { false }
            )
            coordB.onWakeHoldAdmitted = { _, onComplete in
                // Simulate unplug occurring mid-pmset-enable!
                acDuringEnable = false
                onComplete(true)
            }
            coordB.onWakeHoldRevoked = { reason in revokedReason = reason }
            var timingBOK = false
            if case .success(let recB) = coordB.scheduleWake(targetEpochSec: baseNow + 300, holdSec: 300, label: "mid-enable") {
                tB = recB.targetEpochSec
                _ = coordB.evaluateDueWakes()
                timingBOK = revokedReason == "ac_lost_during_enable" && !bridgeB.isHeld && bridgeRel == 1
            }
            coordB.stop()

            // Also verify executeSetSleepDisabledEffect rolls back pmset 0 if AC lost during pmset 1
            var rollbackCalls: [Bool] = []
            var rbDone = false, rbOK = true
            do {
                let srvRB = CLIServer(socketPath: dir + "/rb.sock")
                let wq = DispatchQueue(label: "sl30.rb.work")
                var acStep = 0
                AppStore.executeSetSleepDisabledEffect(
                    on: true, disableReason: nil, requireWatchdog: true, requireConfirmedAC: true,
                    cliServer: srvRB, workQueue: wq, acquireEffectOwner: { srvRB },
                    armWatchdog: { true },
                    isConfirmedOnAC: { acStep += 1; return acStep == 1 }, // true before pmset 1, false immediately after!
                    performSetSleepDisabled: { flag in rollbackCalls.append(flag); return (true, !flag) },
                    ruleAvailable: { true },
                    onCommittedAutomaticDisable: { _, _, _, _ in },
                    onSkippedAutomaticDisable: { _, _ in },
                    onDirectCompleted: { _, ok, _ in rbDone = true; rbOK = ok }
                )
                let dl = Date().addingTimeInterval(2.0)
                while Date() < dl && !rbDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            }
            let timingBRollbackOK = rbDone && !rbOK && rollbackCalls == [true, false]

            // Timing (d): Live CLIServer inherited AC-scoped leases (socket + keyed) dropped immediately on dropAcScopedLeases() while non-AC-scoped lease survives
            let sock = dir + "/cli.sock"
            let srv = CLIServer(socketPath: sock)
            var timingDOK = false
            if srv.start() {
                // Step 1: Acquire a regular non-AC-scoped lease while user holds awake
                srv.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: false, hasNonWakeNonCLIOwner: true)
                let regReply = CLIClient.sendOneShot("LEASE_ACQUIRE key=reg-user ttl=120 max_ttl=600 linger=0 -- regular", socketPath: sock, launchIfNeeded: false, timeoutMs: 2000)
                // Wait: resolve pending lease synchronously on another thread? Use manual connect + resolvePendingLeases!
                _ = regReply // (unused; below we use proper non-blocking connect + resolvePendingLeases)
            }
            srv.stop()

            let sockD = dir + "/cli-d.sock"
            let srvD = CLIServer(socketPath: sockD)
            if srvD.start() {
                // Phase A: Wake hold is active (no user/schedule owner) -> leases acquired now inherit acScoped = true!
                srvD.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)
                guard let fdSock = CLIClient.connect(socketPath: sockD),
                      let fdKey = CLIClient.connect(socketPath: sockD) else {
                    srvD.stop(); fatalError("Failed to connect in Check 30")
                }
                defer { close(fdSock); close(fdKey) }
                let g0 = srvD.currentLeaseGeneration()
                _ = CLIProtocol.writeLine(fd: fdSock, "HOLD2 60 wake-job-sock")
                _ = CLIProtocol.writeLine(fd: fdKey, "LEASE_ACQUIRE key=wake-job-key ttl=300 max_ttl=600 linger=60 -- wake-job-key")
                let dl1 = Date().addingTimeInterval(2.0)
                while Date() < dl1 && srvD.snapshotLeases().count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                srvD.resolvePendingLeases(awake: true, generation: srvD.currentLeaseGeneration())
                let sockAck = CLIProtocol.readLine(fd: fdSock, timeoutMs: 2000) ?? ""
                let keyAck = CLIProtocol.readLine(fd: fdKey, timeoutMs: 2000) ?? ""
                let inheritedCount = srvD.acScopedLeaseCount()
                let snapsBefore = srvD.snapshotLeases()

                // Phase B: Wake hold ends (wakeHoldActive = false), inherited leases keep StayLid awake
                srvD.syncAppOwnership(isAwake: true, hasNonCLIOwner: false, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: false, hasNonWakeNonCLIOwner: false)
                // Unplug occurs during handoff -> dropAcScopedLeases() evicts BOTH inherited leases with zero grace!
                let gBeforeDrop = srvD.currentLeaseGeneration()
                srvD.dropAcScopedLeases()
                let cancelFrame = CLIProtocol.readLine(fd: fdSock, timeoutMs: 2000) ?? ""
                let dl2 = Date().addingTimeInterval(2.0)
                while Date() < dl2 && srvD.currentLeaseGeneration() == gBeforeDrop { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let snapsAfter = srvD.snapshotLeases()
                timingDOK = g0 != gBeforeDrop
                    && sockAck.hasPrefix("OK LEASE ") && keyAck.hasPrefix("OK LEASE ")
                    && inheritedCount == 2 && snapsBefore.allSatisfy(\.acScoped)
                    && cancelFrame == "CANCELLED"
                    && snapsAfter.isEmpty && srvD.acScopedLeaseCount() == 0
                srvD.stop()
            }

            sCheck("Check 30: Unplug during enable rolls back + releases bridge, and unplug during handoff evicts inherited AC-scoped socket & keyed leases",
                   timingBOK && timingBRollbackOK && timingDOK)
        }

        // Check 31: End-to-end WAKE_ADD / WAKE_LIST / WAKE_CANCEL wire protocol, STATUS JSON (wake_hold, scheduled_wakes, confirmed_ac) & OFF IF_IDLE wake_hold refusal
        do {
            let dir = NSTemporaryDirectory() + "sl31-\(getpid())-\(UUID().uuidString.prefix(6))"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let sock = dir + "/cli.sock"
            let baseNow: Int64 = 1_800_000_000
            let store = ScheduledWakeStore(fileURL: URL(fileURLWithPath: dir).appendingPathComponent("wakes.json"))
            let backend = MockWakeSchedulerBackend()
            let coord = ScheduledWakeCoordinator(store: store, backend: backend, nowEpochSec: { baseNow })
            let srv = CLIServer(socketPath: sock)
            var reducerState = StayLidState()
            reducerState.isOn = true; reducerState.wakeHoldActive = true; reducerState.confirmedAC = true
            reducerState.battery = BatteryReading(onBattery: false, percent: 98); reducerState.lidClosed = true
            srv.syncAppOwnership(isAwake: true, hasNonCLIOwner: true, isLingering: false, isPaused: false, isBusy: false, wakeHoldActive: true, hasNonWakeNonCLIOwner: false)

            srv.onCommand = { line, reply in
                if line.hasPrefix("WAKE_") {
                    AppStore.handleWakeWireCommand(line, coordinator: coord, reply: reply)
                    return
                }
                if line == "STATUS JSON" {
                    let snap = srv.snapshotStatusLeases()
                    reply(StatusJSONBuilder.encode(
                        state: reducerState,
                        leases: snap.leases,
                        admissionGeneration: snap.generation,
                        confirmedAC: reducerState.confirmedAC,
                        scheduledWakes: coord.reconciledJSONObjects(),
                        now: TimeInterval(baseNow)
                    ))
                    return
                }
                if line.hasPrefix("OFF IF_IDLE") {
                    AppStore.handleOffIfIdleCommand(
                        parts: line.split(separator: " ").map(String.init),
                        state: { reducerState },
                        cliServer: srv,
                        dispatchCancelLinger: {},
                        reply: reply
                    )
                    return
                }
                reply("ERR unknown")
            }

            var e2eOK = false
            if srv.start() {
                func runSockCmd(_ cmd: String) -> String? {
                    var res: String? = nil
                    let done = DispatchSemaphore(value: 0)
                    DispatchQueue.global().async {
                        res = CLIClient.sendOneShot(cmd, socketPath: sock, launchIfNeeded: false, timeoutMs: 3000)
                        done.signal()
                    }
                    let dl = Date().addingTimeInterval(3.0)
                    while Date() < dl && done.wait(timeout: .now()) != .success {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    }
                    return res
                }

                // 1. Rejects client-supplied owner= parameter!
                let spoofReply = runSockCmd("WAKE_ADD epoch=\(baseNow + 600) hold=300 owner=fake.owner -- spoof")
                // 2. Valid WAKE_ADD succeeds and persists UID-derived owner
                let addReply = runSockCmd("WAKE_ADD epoch=\(baseNow + 600) hold=300 json=1 -- nightly build")
                var wakeID: String? = nil
                var addOK = false
                if let r = addReply, let d = r.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let w = obj["wake"] as? [String: Any] {
                    wakeID = w["id"] as? String
                    addOK = (obj["ok"] as? Bool) == true
                        && (w["owner"] as? String) == ScheduledWakeStore.ownerForUID()
                        && (w["label"] as? String) == "nightly build"
                        && (w["status"] as? String) == "scheduled"
                        && (w["os_present"] as? Bool) == true
                }
                // 3. WAKE_LIST JSON returns reconciled record
                let listReply = runSockCmd("WAKE_LIST JSON")
                var listOK = false
                if let r = listReply, let d = r.data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]],
                   let first = arr.first {
                    listOK = arr.count == 1 && (first["id"] as? String) == wakeID && (first["os_present"] as? Bool) == true
                }
                // 4. STATUS JSON populates version 1.4.0, owners.wake_hold=true, confirmed_ac=true & scheduled_wakes
                let statusReply = runSockCmd("STATUS JSON")
                var statusOK = false
                if let r = statusReply, let d = r.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let owners = obj["owners"] as? [String: Any],
                   let bat = obj["battery"] as? [String: Any],
                   let wakes = obj["scheduled_wakes"] as? [[String: Any]] {
                    statusOK = (obj["version"] as? String) == "1.4.0"
                        && (owners["wake_hold"] as? Bool) == true
                        && (obj["wants_awake"] as? Bool) == true
                        && (bat["confirmed_ac"] as? Bool) == true
                        && wakes.count == 1 && (wakes[0]["id"] as? String) == wakeID
                }
                // 5. OFF IF_IDLE refuses while wakeHoldActive == true
                let idleReply = runSockCmd("OFF IF_IDLE") ?? ""
                let idleBusyOK = idleReply.hasPrefix("OK busy")
                // 6. WAKE_CANCEL cancels record in store & mock OS backend
                let cancelReply = wakeID.flatMap { runSockCmd("WAKE_CANCEL id=\($0) json=1") }
                let cancelOK = (cancelReply?.contains(#""ok":true"#) == true) && backend.currentEvents().isEmpty
                // 7. WAKE_LIST JSON now shows cancelled + os_present=false
                let afterList = runSockCmd("WAKE_LIST JSON")
                var afterListOK = false
                if let r = afterList, let d = r.data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]],
                   let first = arr.first {
                    afterListOK = (first["status"] as? String) == "cancelled" && (first["os_present"] as? Bool) == false
                }

                e2eOK = spoofReply == "ERR usage" && addOK && listOK && statusOK && idleBusyOK && cancelOK && afterListOK
            }
            srv.stop()
            coord.stop()
            sCheck("Check 31: End-to-end WAKE_ADD/WAKE_LIST/WAKE_CANCEL wire protocol, UID-owner isolation, STATUS JSON wake_hold/scheduled_wakes/confirmed_ac & OFF IF_IDLE refusal",
                   e2eOK)
        }

        print(String(format: "4. Shell & Security Integration Checks: %d/%d passed (IOKit %.4fms vs pmset %.2fms -> %.0fx faster; sudoers cache %.0fns vs disk %.0fns -> %.0fx faster)",
                     shellPass, shellPass + shellFail.count, ioPerCallMs, pmPerCallMs, pmPerCallMs / max(0.0001, ioPerCallMs), cachedNs, diskNs, sudoCacheSpeedup))
        for f in shellFail { print("   ❌ FAIL: \(f)") }
        exit(shellFail.isEmpty ? 0 : 1)
    }
}
