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

