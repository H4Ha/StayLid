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

