// Shell & Packaging Integration Checks (Zero host mutations)
import Cocoa

@main
enum ShellChecks {
    static func main() {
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
            srv.onLeasesChanged = { labels, gen in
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

        print(String(format: "4. Shell & Security Integration Checks: %d/%d passed (IOKit %.4fms vs pmset %.2fms -> %.0fx faster; sudoers cache %.0fns vs disk %.0fns -> %.0fx faster)",
                     shellPass, shellPass + shellFail.count, ioPerCallMs, pmPerCallMs, pmPerCallMs / max(0.0001, ioPerCallMs), cachedNs, diskNs, sudoCacheSpeedup))
        for f in shellFail { print("   ❌ FAIL: \(f)") }
        exit(shellFail.isEmpty ? 0 : 1)
    }
}
