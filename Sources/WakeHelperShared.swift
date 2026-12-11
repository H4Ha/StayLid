// StayLid — Shared Wake Helper Constants, Parsers, Snapshot Decoder & Exit Codes
// Compiled into the standalone root wake helper, the main app, and the offline verification suite.
// Imports strictly limited to Darwin, CoreFoundation, IOKit, IOKit.pwr_mgt (no Foundation).

import Darwin
import CoreFoundation
import IOKit
import IOKit.pwr_mgt

struct OSScheduledPowerEvent: Equatable {
    let timeEpochSec: Int64
    let type: String
    let owner: String
}

struct OSScheduledPowerEventsSnapshot: Equatable {
    let rawCount: Int
    let events: [OSScheduledPowerEvent]
    let decodeFailureCount: Int
}

enum WakeSchedulerBackendError: Error, Equatable {
    case cancelled
    case quotaExceeded
    case osQuotaExceeded
    case duplicateTarget
    case invalidHorizon
    case failed(String)
}

enum WakeHelperOp: String, Equatable {
    case schedule
    case cancel
}

/// One-to-one helper exit code table (v1.5.0 security spec B8).
/// None of these codes collide with 0, 1, 2, 126, 127, or values > 127.
enum WakeHelperExitCode: Int32, CaseIterable, Equatable {
    case invalidArgs = 64
    case invalidHorizon = 65
    case duplicateTarget = 66
    case quotaExceeded = 67
    case osQuotaExceeded = 68
    case osInventoryUnavailable = 69
    case osInventoryIncomplete = 70
    case ioScheduleFailed = 71
    case ioCancelFailed = 72
    case osAbsenceUnconfirmed = 73
    case lockUnavailable = 74
    case lockBusy = 75
    case helperNotRoot = 77
    case uidMismatch = 78

    var token: String {
        switch self {
        case .invalidArgs: return "invalid_args"
        case .invalidHorizon: return "invalid_horizon"
        case .duplicateTarget: return "duplicate_target"
        case .quotaExceeded: return "quota_exceeded"
        case .osQuotaExceeded: return "os_quota_exceeded"
        case .osInventoryUnavailable: return "os_inventory_unavailable"
        case .osInventoryIncomplete: return "os_inventory_incomplete"
        case .ioScheduleFailed: return "io_schedule_failed"
        case .ioCancelFailed: return "io_cancel_failed"
        case .osAbsenceUnconfirmed: return "os_absence_unconfirmed"
        case .lockUnavailable: return "lock_unavailable"
        case .lockBusy: return "lock_busy"
        case .helperNotRoot: return "helper_not_root"
        case .uidMismatch: return "uid_mismatch"
        }
    }

    var clientError: WakeSchedulerBackendError {
        switch self {
        case .invalidArgs: return .failed("helper_invalid_args")
        case .invalidHorizon: return .invalidHorizon
        case .duplicateTarget: return .duplicateTarget
        case .quotaExceeded: return .quotaExceeded
        case .osQuotaExceeded: return .osQuotaExceeded
        case .osInventoryUnavailable: return .failed("os_inventory_unavailable")
        case .osInventoryIncomplete: return .failed("os_inventory_incomplete")
        case .ioScheduleFailed: return .failed("io_schedule_failed")
        case .ioCancelFailed: return .failed("io_cancel_failed")
        case .osAbsenceUnconfirmed: return .failed("os_absence_unconfirmed")
        case .lockUnavailable: return .failed("lock_unavailable")
        case .lockBusy: return .failed("lock_busy")
        case .helperNotRoot: return .failed("helper_not_root")
        case .uidMismatch: return .failed("uid_mismatch")
        }
    }

    static func fromBackendError(_ err: WakeSchedulerBackendError) -> WakeHelperExitCode {
        switch err {
        case .invalidHorizon: return .invalidHorizon
        case .duplicateTarget: return .duplicateTarget
        case .quotaExceeded: return .quotaExceeded
        case .osQuotaExceeded: return .osQuotaExceeded
        case .failed("os_inventory_unavailable"): return .osInventoryUnavailable
        case .failed("os_inventory_incomplete"): return .osInventoryIncomplete
        case .failed("io_schedule_failed"): return .ioScheduleFailed
        case .failed("io_cancel_failed"): return .ioCancelFailed
        case .failed("os_absence_unconfirmed"): return .osAbsenceUnconfirmed
        case .failed("lock_unavailable"): return .lockUnavailable
        case .failed("lock_busy"): return .lockBusy
        case .failed("helper_not_root"): return .helperNotRoot
        case .failed("uid_mismatch"): return .uidMismatch
        case .cancelled, .failed: return .invalidArgs
        }
    }
}

enum WakeHelperShared {
    static let wakeEventType: String = kIOPMAutoWakeOrPowerOn
    static let ownerPrefix = "io.github.h4ha.staylid.uid."
    static let helperDirectoryPath = "/Library/PrivilegedHelperTools"
    static let helperInstallPath = "/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper"
    static let helperLockPath = "/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper.lock"
    static let helperIdentifier = "io.github.h4ha.staylid.wake-helper"
    static let epochGlobPattern = "[1-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]"

    static let minHorizonSec: Int64 = 120
    static let maxHorizonSec: Int64 = 2_592_000
    static let maxActivePerUID: Int = 8
    static let maxTotalOSEvents: Int = 900
    static let persistedEpochMax: Int64 = 4_134_067_200
    static let maxHelperBytes: Int = 16_777_216

    static let nobodyUID: UInt32 = 4_294_967_294
    static let maxUID: UInt32 = 4_294_967_295

    static func ownerForUID(_ uid: uid_t) -> String {
        "\(ownerPrefix)\(uid)"
    }

    static func parseOp(_ raw: String) -> WakeHelperOp? {
        switch raw {
        case "schedule": return .schedule
        case "cancel": return .cancel
        default: return nil
        }
    }

    /// Strict 10-digit ASCII decimal epoch parser (0x30-0x39 only, first digit 1-9, <= persistedEpochMax).
    static func parseCanonicalEpoch(_ raw: String) -> Int64? {
        let utf8 = raw.utf8
        guard utf8.count == 10 else { return nil }
        var value: Int64 = 0
        var first = true
        for byte in utf8 {
            if first {
                guard byte >= 0x31 && byte <= 0x39 else { return nil }
                first = false
            } else {
                guard byte >= 0x30 && byte <= 0x39 else { return nil }
            }
            value = value * 10 + Int64(byte - 0x30)
        }
        guard value <= persistedEpochMax else { return nil }
        return value
    }

    /// Strict 1..10-digit ASCII decimal UID parser (0x30-0x39 only, no leading zero, fits UInt32, rejects 0 / nobody / UInt32.max).
    static func parseCanonicalUID(_ raw: String) -> uid_t? {
        let utf8 = raw.utf8
        guard utf8.count >= 1 && utf8.count <= 10 else { return nil }
        var value: UInt64 = 0
        var first = true
        for byte in utf8 {
            if first {
                guard byte >= 0x31 && byte <= 0x39 else { return nil }
                first = false
            } else {
                guard byte >= 0x30 && byte <= 0x39 else { return nil }
            }
            value = value * 10 + UInt64(byte - 0x30)
        }
        guard value <= UInt64(UInt32.max) else { return nil }
        let uid32 = UInt32(value)
        guard uid32 != 0 && uid32 != nobodyUID && uid32 != maxUID else { return nil }
        return uid_t(uid32)
    }

    static func parseHelperArgs(_ args: [String]) -> (op: WakeHelperOp, epoch: Int64, uid: uid_t)? {
        guard args.count == 4,
              let op = parseOp(args[1]),
              let epoch = parseCanonicalEpoch(args[2]),
              let uid = parseCanonicalUID(args[3]) else { return nil }
        return (op, epoch, uid)
    }

    /// Pure SUDO_UID binding check: nil (invoked as root without sudo) passes;
    /// non-nil must parse strictly as a canonical UID equal to targetUID.
    static func validateSudoUID(envValue: String?, targetUID: uid_t) -> Bool {
        guard let raw = envValue else { return true }
        guard let parsed = parseCanonicalUID(raw) else { return false }
        return parsed == targetUID
    }

    static func matchesOSIdentity(_ event: OSScheduledPowerEvent, epoch: Int64, owner: String) -> Bool {
        event.owner == owner && event.type == wakeEventType && event.timeEpochSec == epoch
    }

    static func makeCFDate(epochSec: Int64) -> CFDate? {
        CFDateCreate(kCFAllocatorDefault, CFAbsoluteTime(epochSec) - kCFAbsoluteTimeIntervalSince1970)
    }

    static func makeCFString(_ string: String) -> CFString? {
        string.withCString { cStr in
            CFStringCreateWithCString(kCFAllocatorDefault, cStr, CFStringBuiltInEncodings.UTF8.rawValue)
        }
    }

    static func cfStringToSwiftString(_ cfStr: CFString) -> String? {
        if let ptr = CFStringGetCStringPtr(cfStr, CFStringBuiltInEncodings.UTF8.rawValue) {
            return String(cString: ptr)
        }
        let length = CFStringGetLength(cfStr)
        let maxSize = CFStringGetMaximumSizeForEncoding(length, CFStringBuiltInEncodings.UTF8.rawValue) + 1
        guard maxSize > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: maxSize)
        guard CFStringGetCString(cfStr, &buf, maxSize, CFStringBuiltInEncodings.UTF8.rawValue) else { return nil }
        return String(cString: buf)
    }

    /// Pure CoreFoundation decoder for IOPMCopyScheduledPowerEvents() output (no Foundation bridging).
    /// - `nil` (IOPM NULL) -> empty, complete snapshot (`rawCount: 0, events: [], decodeFailureCount: 0`).
    /// - Non-CFArray -> `nil` (`os_inventory_unavailable`).
    /// - Undecodable elements increment `decodeFailureCount` (`os_inventory_incomplete`).
    static func decodeScheduledPowerEventsSnapshot(cfValue: CFTypeRef?) -> OSScheduledPowerEventsSnapshot? {
        guard let value = cfValue else {
            return OSScheduledPowerEventsSnapshot(rawCount: 0, events: [], decodeFailureCount: 0)
        }
        guard CFGetTypeID(value) == CFArrayGetTypeID() else {
            return nil
        }
        let array = unsafeBitCast(value, to: CFArray.self)
        let count = CFArrayGetCount(array)
        guard let timeKey = makeCFString(kIOPMPowerEventTimeKey),
              let typeKey = makeCFString(kIOPMPowerEventTypeKey),
              let appKey = makeCFString(kIOPMPowerEventAppNameKey) else {
            return nil
        }
        let timeKeyPtr = Unmanaged.passUnretained(timeKey).toOpaque()
        let typeKeyPtr = Unmanaged.passUnretained(typeKey).toOpaque()
        let appKeyPtr = Unmanaged.passUnretained(appKey).toOpaque()

        var out: [OSScheduledPowerEvent] = []
        out.reserveCapacity(count)
        var decodeFailures = 0

        for idx in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(array, idx) else {
                decodeFailures += 1
                continue
            }
            let itemRef = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()
            guard CFGetTypeID(itemRef) == CFDictionaryGetTypeID() else {
                decodeFailures += 1
                continue
            }
            let dict = unsafeBitCast(itemRef, to: CFDictionary.self)
            guard let rawTime = CFDictionaryGetValue(dict, timeKeyPtr),
                  let rawType = CFDictionaryGetValue(dict, typeKeyPtr),
                  let rawOwner = CFDictionaryGetValue(dict, appKeyPtr) else {
                decodeFailures += 1
                continue
            }
            let timeRef = Unmanaged<CFTypeRef>.fromOpaque(rawTime).takeUnretainedValue()
            let typeRef = Unmanaged<CFTypeRef>.fromOpaque(rawType).takeUnretainedValue()
            let ownerRef = Unmanaged<CFTypeRef>.fromOpaque(rawOwner).takeUnretainedValue()
            guard CFGetTypeID(timeRef) == CFDateGetTypeID(),
                  CFGetTypeID(typeRef) == CFStringGetTypeID(),
                  CFGetTypeID(ownerRef) == CFStringGetTypeID() else {
                decodeFailures += 1
                continue
            }
            let cfDate = unsafeBitCast(timeRef, to: CFDate.self)
            let epochDouble = CFDateGetAbsoluteTime(cfDate) + kCFAbsoluteTimeIntervalSince1970
            guard epochDouble.isFinite,
                  epochDouble >= Double(Int64.min / 2),
                  epochDouble <= Double(Int64.max / 2),
                  let typeStr = cfStringToSwiftString(unsafeBitCast(typeRef, to: CFString.self)),
                  let ownerStr = cfStringToSwiftString(unsafeBitCast(ownerRef, to: CFString.self)) else {
                decodeFailures += 1
                continue
            }
            out.append(OSScheduledPowerEvent(
                timeEpochSec: Int64(epochDouble.rounded()),
                type: typeStr,
                owner: ownerStr
            ))
        }
        return OSScheduledPowerEventsSnapshot(rawCount: count, events: out, decodeFailureCount: decodeFailures)
    }

    static func copyOSScheduledEventsSnapshot() -> OSScheduledPowerEventsSnapshot? {
        let raw = IOPMCopyScheduledPowerEvents()?.takeRetainedValue()
        return decodeScheduledPowerEventsSnapshot(cfValue: raw)
    }

    static func admitScheduleTransaction(
        targetEpochSec: Int64,
        owner: String,
        nowEpochSec: Int64,
        readSnapshot: () -> OSScheduledPowerEventsSnapshot?,
        scheduleOS: (Int64, String) -> Bool
    ) -> Result<Void, WakeSchedulerBackendError> {
        let (delta, overflow) = targetEpochSec.subtractingReportingOverflow(nowEpochSec)
        guard !overflow, (minHorizonSec...maxHorizonSec).contains(delta) else {
            return .failure(.invalidHorizon)
        }
        guard let snap = readSnapshot() else {
            return .failure(.failed("os_inventory_unavailable"))
        }
        guard snap.rawCount + 1 < maxTotalOSEvents else {
            return .failure(.osQuotaExceeded)
        }
        guard snap.decodeFailureCount == 0 else {
            return .failure(.failed("os_inventory_incomplete"))
        }
        if snap.events.contains(where: { matchesOSIdentity($0, epoch: targetEpochSec, owner: owner) }) {
            return .failure(.duplicateTarget)
        }
        guard snap.events.filter({ $0.owner == owner && $0.timeEpochSec >= nowEpochSec }).count < maxActivePerUID else {
            return .failure(.quotaExceeded)
        }
        return scheduleOS(targetEpochSec, owner) ? .success(()) : .failure(.failed("io_schedule_failed"))
    }

    /// Postcondition check after IOPMCancelScheduledPowerEvent (v1.5.0 spec B8.8).
    /// Returns `nil` when absence is confirmed (exit 0), or the exact failure exit code otherwise.
    static func evaluateCancelPostcondition(
        cancelSucceeded: Bool,
        snapshot: OSScheduledPowerEventsSnapshot?,
        targetEpochSec: Int64,
        owner: String
    ) -> WakeHelperExitCode? {
        guard let snap = snapshot else { return .osInventoryUnavailable }
        guard snap.decodeFailureCount == 0 else { return .osInventoryIncomplete }
        let stillPresent = snap.events.contains { matchesOSIdentity($0, epoch: targetEpochSec, owner: owner) }
        if !stillPresent { return nil }
        return cancelSucceeded ? .osAbsenceUnconfirmed : .ioCancelFailed
    }
}
