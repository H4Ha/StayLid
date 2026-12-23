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

