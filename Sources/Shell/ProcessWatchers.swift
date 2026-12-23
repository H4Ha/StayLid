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

