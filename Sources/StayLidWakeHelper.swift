// StayLid — Standalone Root Wake Helper (`io.github.h4ha.staylid.wake-helper`)
// Non-setuid root-owned binary installed at /Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper.
// Imports strictly limited to Darwin, CoreFoundation, IOKit, IOKit.pwr_mgt (no Foundation, no process spawning).

import Darwin
import CoreFoundation
import IOKit
import IOKit.pwr_mgt

@main
enum StayLidWakeHelperMain {
    private static func writeStderr(_ text: String) {
        text.withCString { ptr in
            var remaining = strlen(ptr)
            var offset = 0
            while remaining > 0 {
                let n = Darwin.write(STDERR_FILENO, ptr.advanced(by: offset), remaining)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += n
                remaining -= n
            }
        }
    }

    private static func fail(_ code: WakeHelperExitCode) -> Never {
        writeStderr(code.token + "\n")
        Darwin._exit(code.rawValue)
    }

    private static func ensureStandardFDsOpen() {
        while true {
            let probe = Darwin.open("/dev/null", O_RDWR)
            if probe < 0 { break }
            if probe > 2 {
                _ = Darwin.close(probe)
                break
            }
        }
    }

    private static func acquireTransactionLock() -> Int32 {
        let fd = Darwin.open(
            WakeHelperShared.helperLockPath,
            O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
            0o600
        )
        guard fd >= 0 else { fail(.lockUnavailable) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == 0,
              (st.st_mode & 0o077) == 0 else {
            _ = Darwin.close(fd)
            fail(.lockUnavailable)
        }

        var startTime = timespec()
        clock_gettime(CLOCK_MONOTONIC, &startTime)
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                return fd
            }
            let err = errno
            if err == EINTR { continue }
            if err != EWOULDBLOCK && err != EAGAIN {
                _ = Darwin.close(fd)
                fail(.lockUnavailable)
            }
            var nowTime = timespec()
            clock_gettime(CLOCK_MONOTONIC, &nowTime)
            let elapsedNs = (Int64(nowTime.tv_sec) - Int64(startTime.tv_sec)) * 1_000_000_000
                + (Int64(nowTime.tv_nsec) - Int64(startTime.tv_nsec))
            if elapsedNs >= 5_000_000_000 {
                _ = Darwin.close(fd)
                fail(.lockBusy)
            }
            var req = timespec(tv_sec: 0, tv_nsec: 25_000_000)
            nanosleep(&req, nil)
        }
    }

    static func main() {
        // 1. Ignore SIGPIPE, ensure fds 0..2 are open, enforce hard 20s lifetime bound.
        signal(SIGPIPE, SIG_IGN)
        ensureStandardFDsOpen()
        Darwin.alarm(20)

        // 2. Require effective root (never use getuid() for decisions).
        guard Darwin.geteuid() == 0 else { fail(.helperNotRoot) }

        // 3-4. Exact 4-arg strict UTF-8 byte parsing.
        guard CommandLine.argc == 4,
              let parsed = WakeHelperShared.parseHelperArgs(CommandLine.arguments) else {
            fail(.invalidArgs)
        }

        // 5. SUDO_UID binding (absent -> root without sudo, present -> must equal targetUID).
        let sudoUIDEnv = Darwin.getenv("SUDO_UID").map { String(cString: $0) }
        guard WakeHelperShared.validateSudoUID(envValue: sudoUIDEnv, targetUID: parsed.uid) else {
            fail(.uidMismatch)
        }

        // 6. Lazy root-only transaction lock with 5s bounded wait.
        let lockFD = acquireTransactionLock()
        func releaseLock() {
            _ = flock(lockFD, LOCK_UN)
            _ = Darwin.close(lockFD)
        }

        let owner = WakeHelperShared.ownerForUID(parsed.uid)
        guard let cfDate = WakeHelperShared.makeCFDate(epochSec: parsed.epoch),
              let cfOwner = WakeHelperShared.makeCFString(owner),
              let cfType = WakeHelperShared.makeCFString(WakeHelperShared.wakeEventType) else {
            releaseLock()
            fail(.invalidArgs)
        }

        // 7-8. Execute bounded schedule or postcondition-verified cancel.
        switch parsed.op {
        case .schedule:
            let nowEpoch = Int64(Darwin.time(nil))
            let result = WakeHelperShared.admitScheduleTransaction(
                targetEpochSec: parsed.epoch,
                owner: owner,
                nowEpochSec: nowEpoch,
                readSnapshot: { WakeHelperShared.copyOSScheduledEventsSnapshot() },
                scheduleOS: { _, _ in
                    IOPMSchedulePowerEvent(cfDate, cfOwner, cfType) == kIOReturnSuccess
                }
            )
            releaseLock()
            switch result {
            case .success:
                Darwin._exit(0)
            case .failure(let err):
                fail(WakeHelperExitCode.fromBackendError(err))
            }

        case .cancel:
            let rc = IOPMCancelScheduledPowerEvent(cfDate, cfOwner, cfType)
            let postSnap = WakeHelperShared.copyOSScheduledEventsSnapshot()
            let failureCode = WakeHelperShared.evaluateCancelPostcondition(
                cancelSucceeded: rc == kIOReturnSuccess,
                snapshot: postSnap,
                targetEpochSec: parsed.epoch,
                owner: owner
            )
            releaseLock()
            if let code = failureCode {
                fail(code)
            }
            Darwin._exit(0)
        }
    }
}
