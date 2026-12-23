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

