final class ScheduledWakeStore {
    static let minHorizonSec: Int64 = WakeHelperShared.minHorizonSec, maxHorizonSec: Int64 = WakeHelperShared.maxHorizonSec
    static let defaultHoldSec: Int = 300, minHoldSec: Int = 60, maxHoldSec: Int = 3600
    static let maxActivePerUID: Int = WakeHelperShared.maxActivePerUID, maxTotalOSEvents: Int = WakeHelperShared.maxTotalOSEvents, windowEarlySec: Int64 = 5, windowLateSec: Int64 = 90
    static let maxHistoryRecords: Int = 64, maxLoadedActiveRecords: Int = maxActivePerUID + 1
    static let maxReasonBytes: Int = 96, maxOwnerBytes: Int = 64
    static let persistedEpochRange: ClosedRange<Int64> = -86_400...WakeHelperShared.persistedEpochMax

    static var defaultStoreURL: URL { CLIProtocol.supportDir.appendingPathComponent("scheduled_wakes.json") }
    static func ownerForUID(_ uid: uid_t = getuid()) -> String { WakeHelperShared.ownerForUID(uid) }

    static func isValidWakeID(_ raw: String) -> Bool {
        let bytes = raw.utf8
        guard bytes.count >= 4 && bytes.count <= 48 else { return false }
        return bytes.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }

    @inline(__always)
    private static func parseStrictISO8601Bytes(_ buf: UnsafeBufferPointer<UInt8>) -> Int64? {
        var lo = 0, hi = buf.count
        while lo < hi && (buf[lo] == 0x20 || (buf[lo] >= 0x09 && buf[lo] <= 0x0D)) { lo &+= 1 }
        while hi > lo && (buf[hi &- 1] == 0x20 || (buf[hi &- 1] >= 0x09 && buf[hi &- 1] <= 0x0D)) { hi &-= 1 }
        let len = hi &- lo
        guard len >= 20 else { return nil }
        @inline(__always) func parse2(_ off: Int) -> Int? {
            let a = buf[lo &+ off], b = buf[lo &+ off &+ 1]
            guard a >= 48 && a <= 57 && b >= 48 && b <= 57 else { return nil }
            return Int(a &- 48) * 10 + Int(b &- 48)
        }
        guard buf[lo &+ 4] == 45, buf[lo &+ 7] == 45, (buf[lo &+ 10] == 84 || buf[lo &+ 10] == 116),
              buf[lo &+ 13] == 58, buf[lo &+ 16] == 58,
              let yHi = parse2(0), let yLo = parse2(2), let month = parse2(5), let day = parse2(8),
              let hour = parse2(11), let minute = parse2(14), let second = parse2(17) else { return nil }
        let year = yHi * 100 + yLo
        guard (1970...2100).contains(year), (1...12).contains(month),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        let maxDay: Int
        switch month {
        case 2: maxDay = ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: maxDay = 30
        default: maxDay = 31
        }
        guard day >= 1 && day <= maxDay else { return nil }
        var idx = 19
        if idx < len && buf[lo &+ idx] == 46 {
            idx &+= 1; var frac = 0
            while idx < len, buf[lo &+ idx] >= 48 && buf[lo &+ idx] <= 57 { frac &+= 1; idx &+= 1 }
            guard frac >= 1 && frac <= 9 else { return nil }
        }
        guard idx < len else { return nil }
        let tzOffsetSec: Int64
        let tzChar = buf[lo &+ idx]
        if tzChar == 90 || tzChar == 122 {
            guard idx &+ 1 == len else { return nil }
            tzOffsetSec = 0
        } else if tzChar == 43 || tzChar == 45 {
            let sign: Int64 = (tzChar == 43) ? 1 : -1, rem = len &- (idx &+ 1), tzH: Int, tzM: Int
            if rem == 5 && buf[lo &+ idx &+ 3] == 58 {
                guard let h = parse2(idx &+ 1), let m = parse2(idx &+ 4) else { return nil }; (tzH, tzM) = (h, m)
            } else if rem == 4 {
                guard let h = parse2(idx &+ 1), let m = parse2(idx &+ 3) else { return nil }; (tzH, tzM) = (h, m)
            } else { return nil }
            guard (0...23).contains(tzH), (0...59).contains(tzM) else { return nil }
            tzOffsetSec = sign * Int64(tzH * 3600 + tzM * 60)
        } else { return nil }
        let y = Int64(year) - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        let mp = Int64(month) + (month > 2 ? -3 : 9)
        let doy = (153 * mp + 2) / 5 + Int64(day) - 1
        let days = era * 146_097 + (yoe * 365 + yoe / 4 - yoe / 100 + doy) - 719_468
        return days * 86_400 + Int64(hour * 3600 + minute * 60 + second) - tzOffsetSec
    }

    static func parseStrictISO8601(_ raw: String) -> Int64? {
        if let result = raw.utf8.withContiguousStorageIfAvailable({ parseStrictISO8601Bytes($0) }) {
            if let epoch = result { return epoch }
            guard raw.utf8.contains(where: { $0 >= 0x80 }) else { return nil }
        }
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        return bytes.withUnsafeBufferPointer { parseStrictISO8601Bytes($0) }
    }

    static func isValidOwner(_ raw: String) -> Bool {
        let prefix = WakeHelperShared.ownerPrefix
        guard raw.utf8.count <= maxOwnerBytes, raw.hasPrefix(prefix) else { return false }
        let suffix = raw.dropFirst(prefix.count)
        return !suffix.isEmpty && UInt32(suffix) != nil
    }

    static func sanitizeReason(_ raw: String) -> String {
        var bytes: [UInt8] = []; bytes.reserveCapacity(min(raw.utf8.count, maxReasonBytes))
        for b in raw.utf8 where b >= 0x20 && b <= 0x7E {
            if bytes.count >= maxReasonBytes { break }; bytes.append(b)
        }
        return bytes.isEmpty ? "error" : String(decoding: bytes, as: UTF8.self)
    }

    static func isValidReason(_ raw: String) -> Bool {
        !raw.utf8.isEmpty && raw.utf8.count <= maxReasonBytes && raw.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
    }

    static func validPersistedRecord(_ r: ScheduledWakeRecord) -> Bool {
        isValidWakeID(r.id) && persistedEpochRange.contains(r.targetEpochSec) && persistedEpochRange.contains(r.createdAt)
            && (r.resolvedAt.map { persistedEpochRange.contains($0) } ?? true) && (minHoldSec...maxHoldSec).contains(r.holdSec)
            && r.label == StayLidCore.sanitizeLeaseLabel(r.label) && isValidOwner(r.owner) && (r.reason.map(isValidReason) ?? true)
    }

    static func matchesOSIdentity(_ event: OSScheduledPowerEvent, epoch: Int64, owner: String) -> Bool {
        WakeHelperShared.matchesOSIdentity(event, epoch: epoch, owner: owner)
    }

    static func validateHorizon(targetEpochSec: Int64, nowEpochSec: Int64) -> WakeScheduleError? {
        guard persistedEpochRange.contains(targetEpochSec) else { return .invalidTimestamp }
        let (delta, overflow) = targetEpochSec.subtractingReportingOverflow(nowEpochSec)
        guard !overflow else { return .invalidTimestamp }
        if delta < minHorizonSec { return .horizonTooShort }
        if delta > maxHorizonSec { return .horizonTooLong }
        return nil
    }

    /// Zero-allocation stack-buffer RFC-3339 UTC formatter (`YYYY-MM-DDTHH:MM:SSZ`).
    @inline(__always)
    static func withISO8601UTCBytes<R>(_ epochSec: Int64, _ body: (UnsafeRawBufferPointer) -> R) -> R {
        let clamped = max(-62_135_596_800, min(253_402_300_799, epochSec))
        let days = clamped >= 0 ? (clamped / 86_400) : ((clamped - 86_399) / 86_400)
        let sod = Int(clamped - days * 86_400)
        let z = days + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365, y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let d = Int(doy - (153 * mp + 2) / 5 + 1), m = Int(mp + (mp < 10 ? 3 : -9)), year = Int(y + (m <= 2 ? 1 : 0))
        let hh = sod / 3600, mm = (sod % 3600) / 60, ss = sod % 60
        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            48 &+ UInt8((year / 1000) % 10), 48 &+ UInt8((year / 100) % 10), 48 &+ UInt8((year / 10) % 10), 48 &+ UInt8(year % 10), 45,
            48 &+ UInt8(m / 10), 48 &+ UInt8(m % 10), 45,
            48 &+ UInt8(d / 10), 48 &+ UInt8(d % 10), 84,
            48 &+ UInt8(hh / 10), 48 &+ UInt8(hh % 10), 58,
            48 &+ UInt8(mm / 10), 48 &+ UInt8(mm % 10), 58,
            48 &+ UInt8(ss / 10), 48 &+ UInt8(ss % 10), 90
        )
        return withUnsafeBytes(of: &buf, body)
    }

    @inline(__always)
    static func formatISO8601UTC(_ epochSec: Int64) -> String {
        withISO8601UTCBytes(epochSec) { String(decoding: $0, as: UTF8.self) }
    }

    static func parseWakeDurationSeconds(_ raw: String, maxSeconds: Int64 = ScheduledWakeStore.maxHorizonSec) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, maxSeconds >= 0 else { return nil }
        if let plain = Int64(s), plain > 0 { return plain <= maxSeconds ? plain : nil }
        var total: Int64 = 0, num: Int64 = 0, hasDigit = false, usedUnit = false
        for ch in s {
            if let d = ch.wholeNumberValue {
                let (m, ov1) = num.multipliedReportingOverflow(by: 10), (a, ov2) = m.addingReportingOverflow(Int64(d))
                guard !ov1 && !ov2 && a <= maxSeconds * 2 else { return nil }
                num = a; hasDigit = true
            } else if hasDigit {
                let mult: Int64
                switch ch { case "d": mult = 86_400; case "h": mult = 3_600; case "m": mult = 60; case "s": mult = 1; default: return nil }
                let (prod, ov1) = num.multipliedReportingOverflow(by: mult), (sum, ov2) = total.addingReportingOverflow(prod)
                guard !ov1 && !ov2 && sum <= maxSeconds else { return nil }
                total = sum; num = 0; hasDigit = false; usedUnit = true
            } else { return nil }
        }
        return (usedUnit && !hasDigit && total > 0 && total <= maxSeconds) ? total : nil
    }

    private let fileURL: URL, lock = NSLock()
    private var records: [ScheduledWakeRecord] = []
    var writeHookForTesting: ((Data) -> Bool)? = nil

    init(fileURL: URL = ScheduledWakeStore.defaultStoreURL) { self.fileURL = fileURL; load() }

    private static func isActiveLifecycleStatus(_ s: ScheduledWakeStatus) -> Bool {
        s == .pendingAdd || s == .scheduled || s == .pendingCancel || s == .reserved
    }
    private static func countsTowardQuota(_ s: ScheduledWakeStatus) -> Bool {
        s == .pendingAdd || s == .scheduled || s == .pendingCancel
    }

    func load() {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ScheduledWakeRecord].self, from: data) else { return }
        let active = decoded.filter { Self.isActiveLifecycleStatus($0.status) }
        guard active.count <= Self.maxLoadedActiveRecords, (decoded.count - active.count) <= Self.maxHistoryRecords,
              decoded.allSatisfy(Self.validPersistedRecord), Set(decoded.map(\.id)).count == decoded.count else { return }
        var seenOS: Set<String> = []
        guard active.allSatisfy({ seenOS.insert("\($0.owner)#\($0.targetEpochSec)").inserted }) else { return }
        records = decoded
    }

    @discardableResult
    private func saveLocked() -> Bool {
        let active = records.filter { Self.isActiveLifecycleStatus($0.status) }
        var history = records.filter { !Self.isActiveLifecycleStatus($0.status) }
        if history.count > Self.maxHistoryRecords {
            history.sort { ($0.resolvedAt ?? $0.createdAt) < ($1.resolvedAt ?? $1.createdAt) }
            history.removeFirst(history.count - Self.maxHistoryRecords)
        }
        records = (active + history).sorted { $0.targetEpochSec < $1.targetEpochSec }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }
        if let hook = writeHookForTesting { return hook(data) }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmpURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(arc4random())")
        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var ok = false
        defer { if !ok { _ = Darwin.unlink(tmpURL.path) } }
        let wrote: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, base.advanced(by: off), raw.count - off)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }; off += n
            }
            return true
        }
        let synced = wrote && Darwin.fsync(fd) == 0
        let closed = Darwin.close(fd) == 0
        guard synced && closed else { return false }
        ok = (Darwin.rename(tmpURL.path, fileURL.path) == 0)
        return ok
    }

    private func transactLocked<T>(_ body: () -> Result<(value: T, mutated: Bool), WakeScheduleError>) -> Result<T, WakeScheduleError> {
        lock.lock(); defer { lock.unlock() }
        let previous = records
        switch body() {
        case .failure(let err):
            records = previous; return .failure(err)
        case .success(let res):
            if res.mutated && !saveLocked() { records = previous; return .failure(.persistenceFailed) }
            return .success(res.value)
        }
    }

    private func validateAddLocked(targetEpochSec: Int64, holdSec: Int, owner: String, nowEpochSec: Int64) -> WakeScheduleError? {
        if let err = Self.validateHorizon(targetEpochSec: targetEpochSec, nowEpochSec: nowEpochSec) { return err }
        guard (Self.minHoldSec...Self.maxHoldSec).contains(holdSec) else { return .invalidHoldDuration }
        var totalActive = 0, ownerQuota = 0
        for r in records where Self.isActiveLifecycleStatus(r.status) {
            totalActive += 1
            if r.owner == owner {
                if r.targetEpochSec == targetEpochSec { return .duplicateTarget }
                if Self.countsTowardQuota(r.status) { ownerQuota += 1 }
            }
        }
        if ownerQuota >= Self.maxActivePerUID || totalActive >= Self.maxLoadedActiveRecords { return .quotaExceeded }
        return nil
    }

    private func insertRecord(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, status: ScheduledWakeStatus, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        transactLocked {
            if let err = validateAddLocked(targetEpochSec: targetEpochSec, holdSec: holdSec, owner: owner, nowEpochSec: nowEpochSec) { return .failure(err) }
            let rec = ScheduledWakeRecord(
                id: CLIProtocol.randomHex(byteCount: 6, prefix: "wake-"), targetEpochSec: targetEpochSec, holdSec: holdSec,
                label: StayLidCore.sanitizeLeaseLabel(label.isEmpty ? "wake" : label), owner: owner,
                status: status, reason: nil, createdAt: nowEpochSec, resolvedAt: nil
            )
            records.append(rec)
            return .success((rec, true))
        }
    }

    func allRecords() -> [ScheduledWakeRecord] { lock.lock(); defer { lock.unlock() }; return records }
    func record(id: String, owner: String) -> ScheduledWakeRecord? { lock.lock(); defer { lock.unlock() }; return records.first { $0.id == id && $0.owner == owner } }
    func activeScheduledRecords(forOwner owner: String) -> [ScheduledWakeRecord] { lock.lock(); defer { lock.unlock() }; return records.filter { $0.status == .scheduled && $0.owner == owner } }
    func cancellableRecords(forOwner owner: String) -> [ScheduledWakeRecord] {
        lock.lock(); defer { lock.unlock() }
        return records.filter { $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel) }
    }
    func earliestScheduledTarget(forOwner owner: String) -> Int64? {
        lock.lock(); defer { lock.unlock() }; return records.filter { $0.status == .scheduled && $0.owner == owner }.map(\.targetEpochSec).min()
    }
    func validateAdd(targetEpochSec: Int64, holdSec: Int, owner: String, nowEpochSec: Int64) -> WakeScheduleError? {
        lock.lock(); defer { lock.unlock() }; return validateAddLocked(targetEpochSec: targetEpochSec, holdSec: holdSec, owner: owner, nowEpochSec: nowEpochSec)
    }
    func createPendingAdd(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        insertRecord(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, status: .pendingAdd, nowEpochSec: nowEpochSec)
    }
    func addValidatedRecord(targetEpochSec: Int64, holdSec: Int, label: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        insertRecord(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, status: .scheduled, nowEpochSec: nowEpochSec)
    }

    private func updateSingleRecord(where pred: (ScheduledWakeRecord) -> Bool, mutate: (inout ScheduledWakeRecord) -> Void) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        transactLocked {
            guard let idx = records.firstIndex(where: pred) else { return .failure(.notFound) }
            mutate(&records[idx])
            return .success((records[idx], true))
        }
    }

    func promotePendingAdd(id: String, owner: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }) { $0.status = .scheduled; $0.reason = nil }
    }

    @discardableResult
    func removePendingAdd(id: String, owner: String) -> Bool {
        let res: Result<Void, WakeScheduleError> = transactLocked {
            guard records.contains(where: { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }) else { return .failure(.notFound) }
            records.removeAll { $0.id == id && $0.owner == owner && $0.status == .pendingAdd }
            return .success(((), true))
        }
        if case .success = res { return true }
        return false
    }

    @discardableResult
    func updatePendingReason(id: String, owner: String, reason: String) -> Bool {
        if case .success = updateSingleRecord(where: { $0.id == id && $0.owner == owner && ($0.status == .pendingAdd || $0.status == .pendingCancel) }, mutate: { $0.reason = Self.sanitizeReason(reason) }) { return true }
        return false
    }

    func markPendingCancel(id: String, owner: String, reason: String? = "cancelling") -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel) }) {
            $0.status = .pendingCancel; $0.reason = reason.map(Self.sanitizeReason)
        }
    }

    func markAllPendingCancel(owner: String) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        transactLocked {
            var marked: [ScheduledWakeRecord] = [], mutated = false
            for idx in records.indices where records[idx].owner == owner {
                if records[idx].status == .scheduled || records[idx].status == .pendingAdd {
                    records[idx].status = .pendingCancel; records[idx].reason = "cancelling"; mutated = true; marked.append(records[idx])
                } else if records[idx].status == .pendingCancel { marked.append(records[idx]) }
            }
            return .success((marked, mutated))
        }
    }

    func cancelReservedRecords(owner: String, id: String? = nil, reason: String = "user_cancelled", nowEpochSec: Int64) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        transactLocked {
            var cancelled: [ScheduledWakeRecord] = []; let sanitized = Self.sanitizeReason(reason)
            for idx in records.indices where records[idx].owner == owner && records[idx].status == .reserved && (id == nil || records[idx].id == id) {
                records[idx].status = .cancelled; records[idx].reason = sanitized; records[idx].resolvedAt = nowEpochSec
                cancelled.append(records[idx])
            }
            return .success((cancelled, !cancelled.isEmpty))
        }
    }

    func markCancelled(id: String, owner: String, reason: String = "user_cancelled", nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && Self.isActiveLifecycleStatus($0.status) }) {
            $0.status = .cancelled; $0.reason = Self.sanitizeReason(reason); $0.resolvedAt = nowEpochSec
        }
    }

    func reconcileWithOSInventory(owner: String, osEvents: [OSScheduledPowerEvent], inventoryComplete: Bool = true, nowEpochSec: Int64) -> (confirmedIDs: Set<String>, persisted: Bool) {
        lock.lock(); defer { lock.unlock() }
        let previous = records; var mutated = false; var confirmed: Set<String> = []
        for idx in records.indices where records[idx].owner == owner {
            let rec = records[idx]
            let present = osEvents.contains { Self.matchesOSIdentity($0, epoch: rec.targetEpochSec, owner: rec.owner) }
            switch rec.status {
            case .pendingAdd:
                if present { records[idx].status = .scheduled; records[idx].reason = nil; confirmed.insert(rec.id); mutated = true }
                else if inventoryComplete { records[idx].status = .cancelled; records[idx].reason = "interrupted_add"; records[idx].resolvedAt = nowEpochSec; mutated = true }
            case .pendingCancel:
                if !present && inventoryComplete { records[idx].status = .cancelled; records[idx].reason = "user_cancelled"; records[idx].resolvedAt = nowEpochSec; mutated = true }
            case .scheduled: if present { confirmed.insert(rec.id) }
            case .reserved, .fired, .missed, .declined, .cancelled: break
            }
        }
        if mutated && !saveLocked() {
            records = previous
            let fallback = Set(records.filter { r in r.owner == owner && r.status == .scheduled && osEvents.contains { Self.matchesOSIdentity($0, epoch: r.targetEpochSec, owner: r.owner) } }.map(\.id))
            return (fallback, false)
        }
        return (confirmed, true)
    }

    func partitionDueRecords(nowWallSec: TimeInterval, owner: String, excluding inFlight: Set<String>) -> Result<(missed: [ScheduledWakeRecord], eligible: [ScheduledWakeRecord]), WakeScheduleError> {
        transactLocked {
            let nowSec = Int64(floor(nowWallSec))
            var missed: [ScheduledWakeRecord] = [], eligible: [ScheduledWakeRecord] = [], mutated = false
            for idx in records.indices where records[idx].status == .scheduled && records[idx].owner == owner {
                let rec = records[idx]
                if inFlight.contains(rec.id) || !Self.persistedEpochRange.contains(rec.targetEpochSec) { continue }
                let earlyBound = Double(rec.targetEpochSec - Self.windowEarlySec), lateBound = Double(rec.targetEpochSec + Self.windowLateSec)
                if nowWallSec > lateBound {
                    records[idx].status = .missed; records[idx].reason = "missed_window"; records[idx].resolvedAt = nowSec
                    missed.append(records[idx]); mutated = true
                } else if nowWallSec >= earlyBound { eligible.append(rec) }
            }
            return .success(((missed, eligible), mutated))
        }
    }

    func reserveRecord(id: String, owner: String, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        updateSingleRecord(where: { $0.id == id && $0.owner == owner && $0.status == .scheduled }) {
            $0.status = .reserved; $0.reason = nil; $0.resolvedAt = nowEpochSec
        }
    }

    func finalizeRecord(id: String, owner: String, fromReservedOnly: Bool = true, status: ScheduledWakeStatus, reason: String?, nowEpochSec: Int64) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        guard status == .fired || status == .declined || status == .missed else { return .failure(.notFound) }
        return updateSingleRecord(where: { $0.id == id && $0.owner == owner && (fromReservedOnly ? $0.status == .reserved : ($0.status == .reserved || $0.status == .scheduled)) }) {
            $0.status = status; $0.reason = reason.map(Self.sanitizeReason); $0.resolvedAt = nowEpochSec
        }
    }
}

final class ScheduledWakeCoordinator {
    enum WakeAdmissionResult: Equatable { case accepted, declined(String), missed(String) }
    enum EvaluationOutcome: Equatable {
        case reserved(ScheduledWakeRecord), fired(ScheduledWakeRecord), declined(ScheduledWakeRecord, reason: String)
        case missed(ScheduledWakeRecord), persistenceFailed(String)
    }

    static func declineToken(
        for verdict: StayLidState.WakePowerVerdict,
        providing: String?,
        battery: BatteryReading?,
        lostPhase: String? = nil
    ) -> String? {
        switch verdict {
        case .ac, .battery: return nil
        case .notAllowedOnBattery:
            if let lostPhase = lostPhase { return lostPhase }
            if providing == (kIOPSBatteryPowerValue as String) || battery?.onBattery == true { return "on_battery" }
            return "unknown_power_source"
        case .unknownPowerSource: return "unknown_power_source"
        case .batteryUnavailable: return "battery_unavailable"
        case .acOnlyLimit: return "on_battery_ac_only"
        case .lowBattery: return "low_battery"
        }
    }

    let store: ScheduledWakeStore, backend: WakeSchedulerBackend, bridge: DarkWakeBridgeAssertion, owner: String
    var nowWallSec: () -> TimeInterval
    var nowEpochSec: () -> Int64 { { Int64(floor(self.nowWallSec())) } }
    var isConfirmedOnAC: () -> Bool, providingPowerSource: () -> String?, batteryReading: () -> BatteryReading?
    var batteryThreshold: () -> Int, minWakeBattery: () -> Int, allowWakeOnBattery: () -> Bool, stopOnSeriousThermal: () -> Bool
    var powerSnapshotProvider: (() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?))?
    var thermalLevel: () -> ThermalLevel, ruleAvailable: () -> Bool
    var armWatchdog: () -> Bool, isAppBusyOrPaused: () -> Bool, dispatchMain: (@escaping () -> Void) -> Void
    var onWakeHoldAdmitted: ((ScheduledWakeRecord, @escaping (WakeAdmissionResult) -> Void) -> Void)?
    var onWakeHoldExpired: ((ScheduledWakeRecord) -> Void)?, onWakeHoldRevoked: ((String, String) -> Void)?

    private let lock = NSLock(), timerQueue = DispatchQueue(label: "staylid.wake.coordinator")
    private var inFlightIDs: Set<String> = [], trustedRecordIDs: Set<String> = []
    private var wakeWallTimer: DispatchSourceTimer?, holdTimer: DispatchSourceTimer?
    private var reservingRecordID: String?, activeHoldRecordID: String?, evaluationGeneration: UInt64 = 0
    private var _lastArmedHoldSeconds: Int?
    private var cancelAllInProgress = false, evaluationPermitted: Bool, isStopped = false

    init(
        store: ScheduledWakeStore = ScheduledWakeStore(),
        backend: WakeSchedulerBackend = DualModeWakeSchedulerBackend(),
        bridge: DarkWakeBridgeAssertion? = nil,
        owner: String = ScheduledWakeStore.ownerForUID(),
        evaluationPermitted: Bool = true,
        nowWallSec: (() -> TimeInterval)? = nil, nowEpochSec: (() -> Int64)? = nil,
        isConfirmedOnAC: @escaping () -> Bool = { Power.isConfirmedOnAC },
        providingPowerSource: @escaping () -> String? = { Power.providingPowerSource },
        batteryReading: @escaping () -> BatteryReading? = { Power.battery() },
        batteryThreshold: @escaping () -> Int = { 20 },
        minWakeBattery: @escaping () -> Int = { StayLidState.defaultScheduledWakeMinBattery },
        allowWakeOnBattery: @escaping () -> Bool = { false },
        stopOnSeriousThermal: @escaping () -> Bool = { true },
        powerSnapshotProvider: (() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?))? = nil,
        thermalLevel: @escaping () -> ThermalLevel = { Power.wakeThermalLevel },
        ruleAvailable: @escaping () -> Bool = { Privileged.anyRuleAvailable },
        armWatchdog: @escaping () -> Bool = { false },
        isAppBusyOrPaused: @escaping () -> Bool = { false },
        dispatchMain: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    ) {
        let resolvedBridge = bridge ?? DarkWakeBridgeAssertion()
        self.store = store; self.backend = backend; self.bridge = resolvedBridge; self.owner = owner; self.evaluationPermitted = evaluationPermitted
        self.nowWallSec = nowWallSec ?? (nowEpochSec.map { fn in { TimeInterval(fn()) } } ?? { Date().timeIntervalSince1970 })
        self.isConfirmedOnAC = isConfirmedOnAC; self.providingPowerSource = providingPowerSource
        self.batteryReading = batteryReading; self.batteryThreshold = batteryThreshold; self.minWakeBattery = minWakeBattery
        self.allowWakeOnBattery = allowWakeOnBattery; self.stopOnSeriousThermal = stopOnSeriousThermal; self.powerSnapshotProvider = powerSnapshotProvider
        self.thermalLevel = thermalLevel
        self.ruleAvailable = ruleAvailable; self.armWatchdog = armWatchdog; self.isAppBusyOrPaused = isAppBusyOrPaused; self.dispatchMain = dispatchMain
        if bridge == nil {
            resolvedBridge.isConfirmedOnAC = { [weak self] in self?.isPowerPermittedForWake() ?? false }
        }
    }

    var lastArmedHoldSeconds: Int? { lock.lock(); defer { lock.unlock() }; return _lastArmedHoldSeconds }

    private func takePowerSnapshot() -> (battery: BatteryReading?, confirmedAC: Bool, providing: String?) {
        if let provider = powerSnapshotProvider { return provider() }
        let ac = isConfirmedOnAC()
        let bat = batteryReading()
        let prov = providingPowerSource()
        return (bat, ac, prov)
    }

    func isPowerPermittedForWake() -> Bool {
        let snap = takePowerSnapshot()
        return StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: batteryThreshold(),
            minWakeBattery: minWakeBattery(),
            battery: snap.battery
        ).permitted
    }

    var currentActiveHoldRecordID: String? { lock.lock(); defer { lock.unlock() }; return activeHoldRecordID }
    var isEvaluationPermitted: Bool { lock.lock(); defer { lock.unlock() }; return evaluationPermitted && !isStopped }
    func isCurrentActiveWake(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return !isStopped && evaluationPermitted && activeHoldRecordID == id }

    func setSingleInstanceLockAcquired(_ acquired: Bool) {
        lock.lock(); evaluationPermitted = acquired
        if !acquired { evaluationGeneration &+= 1; wakeWallTimer?.cancel(); wakeWallTimer = nil }
        lock.unlock()
    }

    private static func osPresence(in snap: OSScheduledPowerEventsSnapshot?, epoch: Int64, owner: String) -> Bool? {
        guard let s = snap else { return nil }
        if s.events.contains(where: { ScheduledWakeStore.matchesOSIdentity($0, epoch: epoch, owner: owner) }) { return true }
        return s.decodeFailureCount == 0 ? false : nil
    }

    private static func mapBackendError(_ err: WakeSchedulerBackendError) -> WakeScheduleError {
        switch err {
        case .cancelled: return .backendCancelled; case .quotaExceeded: return .quotaExceeded
        case .osQuotaExceeded: return .osQuotaExceeded; case .duplicateTarget: return .duplicateTarget
        case .invalidHorizon: return .invalidTimestamp; case .failed(let msg): return .backendFailed(msg)
        }
    }

    private static func partialOrDirectError(cancelled: [ScheduledWakeRecord], failedIDs: [String], error: WakeScheduleError) -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        cancelled.isEmpty ? .failure(error) : .failure(.partialCancelFailed(cancelledIDs: cancelled.map(\.id), failedIDs: failedIDs, reason: error.wireCode))
    }

    @discardableResult
    func reconcileWithOSInventory() -> Bool {
        guard let snap = backend.copyScheduledPowerEventsSnapshot(), snap.decodeFailureCount == 0 else { return false }
        let res = store.reconcileWithOSInventory(owner: owner, osEvents: snap.events, inventoryComplete: true, nowEpochSec: nowEpochSec())
        lock.lock()
        trustedRecordIDs.formUnion(res.confirmedIDs)
        trustedRecordIDs.formIntersection(Set(store.activeScheduledRecords(forOwner: owner).map(\.id)))
        lock.unlock()
        return res.persisted
    }

    func scheduleWake(targetEpochSec: Int64, holdSec: Int, label: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        let now = nowEpochSec()
        guard let preSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        if preSnap.rawCount + 1 >= ScheduledWakeStore.maxTotalOSEvents { return .failure(.osQuotaExceeded) }
        if preSnap.decodeFailureCount > 0 { return .failure(.backendFailed("os_inventory_incomplete")) }
        if Self.osPresence(in: preSnap, epoch: targetEpochSec, owner: owner) == true { return .failure(.duplicateTarget) }
        let pendingRec: ScheduledWakeRecord
        switch store.createPendingAdd(targetEpochSec: targetEpochSec, holdSec: holdSec, label: label, owner: owner, nowEpochSec: now) {
        case .failure(let err): return .failure(err)
        case .success(let rec): pendingRec = rec
        }
        if case .failure(let bErr) = backend.scheduleWake(targetEpochSec: targetEpochSec, owner: owner) {
            let mapped = Self.mapBackendError(bErr)
            if Self.osPresence(in: backend.copyScheduledPowerEventsSnapshot(), epoch: targetEpochSec, owner: owner) == false {
                _ = store.removePendingAdd(id: pendingRec.id, owner: owner)
            } else {
                _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: mapped.wireCode)
            }
            return .failure(mapped)
        }
        guard let confirmSnap = backend.copyScheduledPowerEventsSnapshot() else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_inventory_unavailable"); return .failure(.osInventoryUnavailable)
        }
        guard confirmSnap.decodeFailureCount == 0 else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_inventory_incomplete"); return .failure(.backendFailed("os_inventory_incomplete"))
        }
        guard Self.osPresence(in: confirmSnap, epoch: targetEpochSec, owner: owner) == true else {
            _ = store.updatePendingReason(id: pendingRec.id, owner: owner, reason: "os_confirmation_missing"); return .failure(.backendFailed("os_confirmation_missing"))
        }
        switch store.promotePendingAdd(id: pendingRec.id, owner: owner) {
        case .failure(let err): return .failure(err)
        case .success(let scheduled):
            lock.lock(); trustedRecordIDs.insert(scheduled.id); lock.unlock()
            rearmWallTimer(); return .success(scheduled)
        }
    }

    func cancelWake(id: String) -> Result<ScheduledWakeRecord, WakeScheduleError> {
        lock.lock()
        let isActiveHold = (activeHoldRecordID == id), isReserving = (reservingRecordID == id)
        if isActiveHold {
            holdTimer?.cancel()
            holdTimer = nil
            activeHoldRecordID = nil
        }
        if isReserving { reservingRecordID = nil }
        lock.unlock()
        if isActiveHold {
            bridge.release(forWakeID: id)
            if store.record(id: id, owner: owner)?.status == .reserved,
               case .failure(let err) = store.cancelReservedRecords(owner: owner, id: id, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
                dispatchMain { [weak self] in self?.onWakeHoldRevoked?(id, "user_cancelled") }; return .failure(err)
            }
            dispatchMain { [weak self] in self?.onWakeHoldRevoked?(id, "user_cancelled") }
            return store.record(id: id, owner: owner).map(Result.success) ?? .failure(.notFound)
        }
        if isReserving || store.record(id: id, owner: owner)?.status == .reserved {
            bridge.release(forWakeID: id)
            switch store.cancelReservedRecords(owner: owner, id: id, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
            case .failure(let err): return .failure(err)
            case .success(let list): return (list.first ?? store.record(id: id, owner: owner)).map(Result.success) ?? .failure(.notFound)
            }
        }
        let pendingTarget: ScheduledWakeRecord
        switch store.markPendingCancel(id: id, owner: owner, reason: "cancelling") {
        case .failure(let err): return .failure(err)
        case .success(let rec): pendingTarget = rec
        }
        lock.lock(); trustedRecordIDs.remove(id); lock.unlock()
        if Self.osPresence(in: backend.copyScheduledPowerEventsSnapshot(), epoch: pendingTarget.targetEpochSec, owner: owner) != false,
           case .failure(let bErr) = backend.cancelWake(targetEpochSec: pendingTarget.targetEpochSec, owner: owner) {
            let mapped = Self.mapBackendError(bErr)
            _ = store.updatePendingReason(id: id, owner: owner, reason: mapped.wireCode); return .failure(mapped)
        }
        switch store.markCancelled(id: id, owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
        case .failure(let err): return .failure(err)
        case .success(let updated): rearmWallTimer(); return .success(updated)
        }
    }

    func hasOwnedWakesToCancel() -> Bool {
        let hasLocal = store.allRecords().contains {
            $0.owner == owner && ($0.status == .scheduled || $0.status == .pendingAdd || $0.status == .pendingCancel || $0.status == .reserved)
        }
        if hasLocal { return true }
        if let snap = backend.copyScheduledPowerEventsSnapshot() {
            if snap.events.contains(where: { $0.owner == owner && $0.type == WakeHelperShared.wakeEventType }) {
                return true
            }
        }
        return false
    }

    func cancelAllWakes() -> Result<[ScheduledWakeRecord], WakeScheduleError> {
        lock.lock()
        guard !cancelAllInProgress else { lock.unlock(); return .failure(.backendFailed("cancel_all_in_progress")) }
        cancelAllInProgress = true
        defer { lock.lock(); cancelAllInProgress = false; lock.unlock(); rearmWallTimer() }
        let activeID = activeHoldRecordID, reservingID = reservingRecordID
        if activeID != nil { holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil }
        reservingRecordID = nil
        lock.unlock()
        if let aid = activeID { bridge.release(forWakeID: aid); dispatchMain { [weak self] in self?.onWakeHoldRevoked?(aid, "user_cancelled") } }
        if let rid = reservingID { bridge.release(forWakeID: rid) }

        var cancelledRecords: [ScheduledWakeRecord] = []
        switch store.cancelReservedRecords(owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
        case .failure(let err): return .failure(err)
        case .success(let list): cancelledRecords.append(contentsOf: list)
        }
        guard let initialSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        let localPending: [ScheduledWakeRecord]
        switch store.markAllPendingCancel(owner: owner) {
        case .failure(let err): return .failure(err)
        case .success(let list): localPending = list
        }
        lock.lock(); for r in localPending { trustedRecordIDs.remove(r.id) }; lock.unlock()

        var processedEpochs: Set<Int64> = []; let ownedType = WakeHelperShared.wakeEventType
        for (idx, rec) in localPending.enumerated() {
            if Self.osPresence(in: initialSnap, epoch: rec.targetEpochSec, owner: owner) != false && !processedEpochs.contains(rec.targetEpochSec) {
                if case .failure(let bErr) = backend.cancelWake(targetEpochSec: rec.targetEpochSec, owner: owner) {
                    let mapped = Self.mapBackendError(bErr)
                    _ = store.updatePendingReason(id: rec.id, owner: owner, reason: mapped.wireCode)
                    return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: localPending[idx...].map(\.id), error: mapped)
                }
                processedEpochs.insert(rec.targetEpochSec)
            }
            switch store.markCancelled(id: rec.id, owner: owner, reason: "user_cancelled", nowEpochSec: nowEpochSec()) {
            case .failure(let err): return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: localPending[idx...].map(\.id), error: err)
            case .success(let updated): cancelledRecords.append(updated)
            }
        }
        for epoch in Set(initialSnap.events.filter { $0.owner == owner && $0.type == ownedType }.map(\.timeEpochSec)).subtracting(processedEpochs).sorted() {
            if case .failure(let bErr) = backend.cancelWake(targetEpochSec: epoch, owner: owner) {
                return Self.partialOrDirectError(cancelled: cancelledRecords, failedIDs: ["os-\(epoch)"], error: Self.mapBackendError(bErr))
            }
            processedEpochs.insert(epoch)
        }
        guard let postSnap = backend.copyScheduledPowerEventsSnapshot() else { return .failure(.osInventoryUnavailable) }
        if postSnap.decodeFailureCount > 0 { return .failure(.backendFailed("os_inventory_incomplete")) }
        if postSnap.events.contains(where: { $0.owner == owner && $0.type == ownedType }) { return .failure(.backendFailed("os_absence_unconfirmed")) }
        return .success(cancelledRecords)
    }

    func reconciledRecords() -> [(record: ScheduledWakeRecord, osPresent: Bool?)] {
        let snap = backend.copyScheduledPowerEventsSnapshot()
        return store.allRecords().filter { $0.owner == owner }.map { ($0, Self.osPresence(in: snap, epoch: $0.targetEpochSec, owner: $0.owner)) }
    }

    func reconciledJSONObjects() -> [[String: Any]] {
        reconciledRecords().map { $0.record.toJSONObject(osPresent: $0.osPresent) }
    }

    func listJSON() -> String {
        let items = reconciledRecords()
        return FastJSONWriter.array(capacity: max(64, items.count * 220)) { w in
            for item in items { item.record.writeJSON(to: &w, osPresent: item.osPresent) }
        }
    }

    func listPlainText() -> String {
        let items = reconciledRecords()
        if items.isEmpty { return "OK wakes=0" }
        let body = items.map { item -> String in
            let r = item.record, iso = ScheduledWakeStore.formatISO8601UTC(r.targetEpochSec)
            let osTag = item.osPresent.map { $0 ? ",os=1" : ",os=0" } ?? ""
            let reasonTag = r.reason.map { ",reason=\($0)" } ?? ""
            return "\(r.id)(\(r.label),at=\(iso),hold=\(r.holdSec)s,status=\(r.status.rawValue)\(reasonTag)\(osTag))"
        }.joined(separator: ",")
        return "OK wakes=\(items.count) \(body)"
    }

    @discardableResult
    func evaluateDueWakes() -> [EvaluationOutcome] {
        lock.lock()
        guard !isStopped, evaluationPermitted else { lock.unlock(); return [] }
        let currentInFlight = inFlightIDs
        lock.unlock()
        guard case .success(let partitioned) = store.partitionDueRecords(nowWallSec: nowWallSec(), owner: owner, excluding: currentInFlight) else {
            Log.write("⚠️ Scheduled wake evaluation skipped: journal persistence failure"); return []
        }
        var claimed: [ScheduledWakeRecord] = []
        lock.lock()
        guard !isStopped, evaluationPermitted else { lock.unlock(); return [] }
        for r in partitioned.eligible where inFlightIDs.insert(r.id).inserted { claimed.append(r) }
        lock.unlock()
        var outcomes: [EvaluationOutcome] = partitioned.missed.map { Log.write("⏰ Scheduled wake \($0.id) (\($0.label)) missed evaluation window"); return .missed($0) }
        for rec in claimed {
            let outcome = processClaimedWake(rec)
            lock.lock(); inFlightIDs.remove(rec.id); lock.unlock()
            if let outcome = outcome { outcomes.append(outcome) }
        }
        rearmWallTimer()
        return outcomes
    }

    private func isRecordTrusted(_ rec: ScheduledWakeRecord) -> Bool {
        lock.lock(); let known = trustedRecordIDs.contains(rec.id); lock.unlock()
        if known { return true }
        guard let snap = backend.copyScheduledPowerEventsSnapshot(), snap.decodeFailureCount == 0,
              Self.osPresence(in: snap, epoch: rec.targetEpochSec, owner: rec.owner) == true else { return false }
        lock.lock(); trustedRecordIDs.insert(rec.id); lock.unlock()
        return true
    }

    private func checkPreEnableGates(_ rec: ScheduledWakeRecord) -> String? {
        let snap = takePowerSnapshot()
        let threshold = batteryThreshold()
        let minBat = minWakeBattery()
        let stopSerious = stopOnSeriousThermal()
        let verdict = StayLidState.wakePowerVerdict(
            confirmedAC: snap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: threshold,
            minWakeBattery: minBat,
            battery: snap.battery
        )
        if let token = Self.declineToken(for: verdict, providing: snap.providing, battery: snap.battery) { return token }
        if threshold > 0 && snap.battery == nil { return "battery_unavailable" }
        let therm = thermalLevel()
        if StayLidState.wakeThermalBlocks(therm, onBatteryPower: verdict == .battery, holding: false, stopOnSerious: stopSerious) { return "thermal_\(therm)" }
        guard ruleAvailable() else { return "missing_rule" }
        guard !isAppBusyOrPaused() else { return "app_busy_or_paused" }
        guard armWatchdog() else { return "watchdog_unavailable" }
        guard bridge.acquire(forWakeID: rec.id, timeoutSeconds: DarkWakeBridgeAssertion.defaultTimeoutSeconds) else {
            let postSnap = takePowerSnapshot()
            let postVerdict = StayLidState.wakePowerVerdict(
                confirmedAC: postSnap.confirmedAC,
                allowOnBattery: allowWakeOnBattery(),
                batteryThreshold: batteryThreshold(),
                minWakeBattery: minWakeBattery(),
                battery: postSnap.battery
            )
            return Self.declineToken(for: postVerdict, providing: postSnap.providing, battery: postSnap.battery) ?? "bridge_assertion_failed"
        }
        return nil
    }

    private func processClaimedWake(_ rec: ScheduledWakeRecord) -> EvaluationOutcome? {
        lock.lock(); let stoppedOrLocked = isStopped || !evaluationPermitted; lock.unlock()
        guard !stoppedOrLocked else { return nil }
        let claimWall = nowWallSec(), claimNow = Int64(floor(claimWall))
        let earlyBound = Double(rec.targetEpochSec - ScheduledWakeStore.windowEarlySec), lateBound = Double(rec.targetEpochSec + ScheduledWakeStore.windowLateSec)
        guard claimWall >= earlyBound, claimWall <= lateBound else {
            guard claimWall > lateBound,
                  case .success(let missed) = store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: false, status: .missed, reason: "missed_window", nowEpochSec: claimNow) else { return nil }
            return .missed(missed)
        }
        guard isRecordTrusted(rec) else {
            if case .success(let declined) = store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: false, status: .declined, reason: "unverified_record", nowEpochSec: claimNow) {
                Log.write("🛡️ Declined unverified scheduled wake \(rec.id) (\(rec.label))"); return .declined(declined, reason: "unverified_record")
            }
            return nil
        }
        lock.lock()
        guard !isStopped, evaluationPermitted, !cancelAllInProgress,
              case .success(let reserved) = store.reserveRecord(id: rec.id, owner: owner, nowEpochSec: claimNow) else { lock.unlock(); return nil }
        trustedRecordIDs.remove(rec.id)
        let stillActiveForReserve = reservingRecordID == nil && activeHoldRecordID == nil
        if stillActiveForReserve { reservingRecordID = rec.id }
        lock.unlock()
        defer { lock.lock(); if reservingRecordID == rec.id { reservingRecordID = nil }; lock.unlock() }

        func resolutionEpoch(_ wallSec: TimeInterval) -> Int64 {
            Int64(exactly: floor(wallSec)).flatMap {
                ScheduledWakeStore.persistedEpochRange.contains($0) ? $0 : nil
            } ?? claimNow
        }
        func finalizeOutcome(status: ScheduledWakeStatus, reason: String?) -> EvaluationOutcome {
            switch store.finalizeRecord(id: rec.id, owner: owner, fromReservedOnly: true, status: status, reason: reason, nowEpochSec: resolutionEpoch(nowWallSec())) {
            case .success(let u):
                return status == .fired ? .fired(u) : (status == .missed ? .missed(u) : .declined(u, reason: reason ?? "declined"))
            case .failure:
                if let cur = store.record(id: rec.id, owner: owner), cur.status == .cancelled { return .declined(cur, reason: cur.reason ?? "user_cancelled") }
                Log.write("⚠️ Failed to persist terminal wake status \(status.rawValue) for \(rec.id); durable .reserved claim retained")
                return .persistenceFailed(rec.id)
            }
        }
        if !stillActiveForReserve || (bridge.isHeld && bridge.currentOwnerWakeID != rec.id) { return finalizeOutcome(status: .declined, reason: "app_busy_or_paused") }
        if let reason = checkPreEnableGates(rec) {
            if reason != "app_busy_or_paused" { Log.write("🛡️ Declined scheduled wake \(rec.id) (\(rec.label)): \(reason)") }
            return finalizeOutcome(status: .declined, reason: reason)
        }
        let preAdmitWall = nowWallSec()
        guard preAdmitWall <= lateBound else {
            bridge.release(forWakeID: rec.id)
            return finalizeOutcome(status: .missed, reason: "missed_window")
        }
        guard preAdmitWall >= earlyBound else {
            bridge.release(forWakeID: rec.id)
            return finalizeOutcome(status: .declined, reason: "before_window")
        }
        let preSnap = takePowerSnapshot()
        let preVerdict = StayLidState.wakePowerVerdict(
            confirmedAC: preSnap.confirmedAC,
            allowOnBattery: allowWakeOnBattery(),
            batteryThreshold: batteryThreshold(),
            minWakeBattery: minWakeBattery(),
            battery: preSnap.battery
        )
        if let r = Self.declineToken(for: preVerdict, providing: preSnap.providing, battery: preSnap.battery) {
            bridge.release(forWakeID: rec.id)
            Log.write("🔌 Declined scheduled wake \(rec.id) (\(rec.label)) before enable: \(r)"); return finalizeOutcome(status: .declined, reason: r)
        }
        guard let admit = onWakeHoldAdmitted else { bridge.release(forWakeID: rec.id); return finalizeOutcome(status: .declined, reason: "no_admission_handler") }

        lock.lock()
        let stillReservedOnDisk = !isStopped && evaluationPermitted && reservingRecordID == rec.id && activeHoldRecordID == nil
            && (store.record(id: rec.id, owner: owner)?.status == .reserved)
        if stillReservedOnDisk { reservingRecordID = nil; activeHoldRecordID = rec.id }
        else if reservingRecordID == rec.id { reservingRecordID = nil }
        lock.unlock()
        guard stillReservedOnDisk else {
            bridge.release(forWakeID: rec.id)
            if let cur = store.record(id: rec.id, owner: owner), cur.status == .cancelled { return .declined(cur, reason: cur.reason ?? "user_cancelled") }
            return finalizeOutcome(status: .declined, reason: "cancelled_before_admission")
        }

        var syncOutcome: EvaluationOutcome = .reserved(reserved)
        admit(reserved) { [weak self] result in
            guard let self = self else { return }
            self.bridge.release(forWakeID: rec.id)
            switch result {
            case .accepted:
                self.lock.lock(); let stillCurrent = !self.isStopped && self.evaluationPermitted && self.activeHoldRecordID == rec.id; self.lock.unlock()
                guard stillCurrent else {
                    _ = self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: "cancelled_during_enable", nowEpochSec: resolutionEpoch(self.nowWallSec()))
                    syncOutcome = .declined(reserved, reason: "cancelled_during_enable"); return
                }
                let postSnap = self.takePowerSnapshot()
                let postThreshold = self.batteryThreshold()
                let postMinBat = self.minWakeBattery()
                let postStopSerious = self.stopOnSeriousThermal()
                let postVerdict = StayLidState.wakePowerVerdict(
                    confirmedAC: postSnap.confirmedAC,
                    allowOnBattery: self.allowWakeOnBattery(),
                    batteryThreshold: postThreshold,
                    minWakeBattery: postMinBat,
                    battery: postSnap.battery
                )
                let postDecline: String? = {
                    if let token = Self.declineToken(for: postVerdict, providing: postSnap.providing, battery: postSnap.battery, lostPhase: "ac_lost_during_enable") { return token }
                    if postThreshold > 0 && postSnap.battery == nil { return "battery_unavailable" }
                    let therm = self.thermalLevel()
                    if StayLidState.wakeThermalBlocks(therm, onBatteryPower: postVerdict == .battery, holding: true, stopOnSerious: postStopSerious) { return "thermal_\(therm)" }
                    return nil
                }()
                if let declineReason = postDecline {
                    self.invalidateActiveHold(forID: rec.id)
                    if case .success(let d) = self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: declineReason, nowEpochSec: resolutionEpoch(self.nowWallSec())) {
                        syncOutcome = .declined(d, reason: declineReason)
                    }
                    self.dispatchMain { [weak self] in self?.onWakeHoldRevoked?(rec.id, declineReason) }; return
                }
                switch self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .fired, reason: nil, nowEpochSec: resolutionEpoch(self.nowWallSec())) {
                case .success(let fired):
                    let onBattery = (postVerdict == .battery)
                    Log.write("⏰ Fired scheduled wake \(fired.id) (\(fired.label), hold=\(fired.holdSec)s\(onBattery ? " [battery]" : ""))")
                    self.armHoldTimer(for: fired); syncOutcome = .fired(fired)
                case .failure:
                    Log.write("⚠️ Failed to persist .fired outcome for \(rec.id); retaining durable .reserved claim and revoking hold")
                    self.invalidateActiveHold(forID: rec.id)
                    self.dispatchMain { [weak self] in self?.onWakeHoldRevoked?(rec.id, "persistence_failed") }
                    syncOutcome = .persistenceFailed(rec.id)
                }
            case .missed(let reason):
                self.invalidateActiveHold(forID: rec.id)
                syncOutcome = (try? self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .missed, reason: reason, nowEpochSec: resolutionEpoch(self.nowWallSec())).get()).map(EvaluationOutcome.missed) ?? .persistenceFailed(rec.id)
            case .declined(let reason):
                self.invalidateActiveHold(forID: rec.id)
                syncOutcome = (try? self.store.finalizeRecord(id: rec.id, owner: self.owner, fromReservedOnly: true, status: .declined, reason: reason, nowEpochSec: resolutionEpoch(self.nowWallSec())).get()).map { .declined($0, reason: reason) } ?? .persistenceFailed(rec.id)
            }
        }
        return syncOutcome
    }

    private func armHoldTimer(for record: ScheduledWakeRecord) {
        lock.lock()
        guard !isStopped, activeHoldRecordID == record.id else { lock.unlock(); return }
        holdTimer?.cancel(); holdTimer = nil
        _lastArmedHoldSeconds = record.holdSec
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + .seconds(record.holdSec), leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.dispatchMain { [weak self] in self?.handleHoldTimerExpiredOnMain(record: record) } }
        holdTimer = t; lock.unlock(); t.resume()
    }

    func handleHoldTimerExpiredOnMain(record: ScheduledWakeRecord) {
        lock.lock()
        guard !isStopped, activeHoldRecordID == record.id else { lock.unlock(); return }
        holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil
        lock.unlock()
        onWakeHoldExpired?(record)
    }

    func invalidateActiveHold(forID id: String? = nil) {
        lock.lock()
        if let id = id, activeHoldRecordID != id { lock.unlock(); return }
        let prev = activeHoldRecordID; holdTimer?.cancel(); holdTimer = nil; activeHoldRecordID = nil
        lock.unlock()
        if let prev = prev { bridge.release(forWakeID: prev) }
    }

    func cancelActiveHoldTimer() { invalidateActiveHold(forID: nil) }

    func rearmWallTimer() {
        lock.lock()
        wakeWallTimer?.cancel(); wakeWallTimer = nil
        guard !isStopped, evaluationPermitted, !cancelAllInProgress, let earliest = store.earliestScheduledTarget(forOwner: owner) else { lock.unlock(); return }
        let gen = evaluationGeneration
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(wallDeadline: .now() + max(0.05, Double(earliest) - nowWallSec()), leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in
            self?.dispatchMain { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let valid = !self.isStopped && self.evaluationPermitted && !self.cancelAllInProgress && self.evaluationGeneration == gen
                self.lock.unlock()
                if valid { _ = self.evaluateDueWakes() }
            }
        }
        wakeWallTimer = t; lock.unlock(); t.resume()
    }

    func stop() {
        lock.lock()
        isStopped = true; evaluationPermitted = false; evaluationGeneration &+= 1
        wakeWallTimer?.cancel(); wakeWallTimer = nil
        holdTimer?.cancel(); holdTimer = nil
        reservingRecordID = nil; activeHoldRecordID = nil
        lock.unlock()
        bridge.release()
    }
    deinit { stop() }
}

