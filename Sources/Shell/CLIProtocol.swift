/// Zero-ObjC-bridge UTF-8 byte-buffer JSON writer with RFC 8259 string escaping.
struct FastJSONWriter {
    private var buf: [UInt8] = []
    private var needsComma: [Bool] = []

    init(capacity: Int = 256) { buf.reserveCapacity(capacity); needsComma.reserveCapacity(8) }

    @inline(__always) private mutating func commaIfNeeded() {
        if let last = needsComma.last, last { buf.append(0x2C) }
        else if !needsComma.isEmpty { needsComma[needsComma.count - 1] = true }
    }
    @inline(__always) private mutating func writeASCII(_ s: StaticString) {
        s.withUTF8Buffer { buf.append(contentsOf: $0) }
    }
    @inline(__always) private mutating func writeEscapedString(_ s: String) {
        buf.append(0x22)
        let handled: Bool = s.utf8.withContiguousStorageIfAvailable { src in
            var runStart = 0
            let n = src.count
            for i in 0..<n {
                let b = src[i]
                if b >= 0x20 && b != 0x22 && b != 0x5C { continue }
                if i > runStart { buf.append(contentsOf: src[runStart..<i]) }
                appendEscapedByte(b)
                runStart = i &+ 1
            }
            if runStart < n { buf.append(contentsOf: src[runStart..<n]) }
            return true
        } ?? false
        if !handled {
            for b in s.utf8 {
                if b >= 0x20 && b != 0x22 && b != 0x5C { buf.append(b) }
                else { appendEscapedByte(b) }
            }
        }
        buf.append(0x22)
    }
    @inline(__always) private mutating func appendEscapedByte(_ b: UInt8) {
        switch b {
        case 0x22: buf.append(0x5C); buf.append(0x22)
        case 0x5C: buf.append(0x5C); buf.append(0x5C)
        case 0x08: buf.append(0x5C); buf.append(0x62)
        case 0x0C: buf.append(0x5C); buf.append(0x66)
        case 0x0A: buf.append(0x5C); buf.append(0x6E)
        case 0x0D: buf.append(0x5C); buf.append(0x72)
        case 0x09: buf.append(0x5C); buf.append(0x74)
        default:
            let hex: StaticString = "0123456789abcdef"
            writeASCII("\\u00")
            hex.withUTF8Buffer { hb in buf.append(hb[Int(b >> 4)]); buf.append(hb[Int(b & 0xF)]) }
        }
    }
    @inline(__always) mutating func rawQuotedASCIIBytes(_ bytes: UnsafeRawBufferPointer) {
        commaIfNeeded(); buf.append(0x22); buf.append(contentsOf: bytes); buf.append(0x22)
    }
    @inline(__always) private mutating func writeUInt64(_ v: UInt64) {
        var n = v
        var tmp: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        withUnsafeMutableBytes(of: &tmp) { p in
            var k = 0
            repeat { p[k] = 48 &+ UInt8(n % 10); n /= 10; k &+= 1 } while n > 0
            while k > 0 { k &-= 1; buf.append(p[k]) }
        }
    }
    @inline(__always) private mutating func writeInt64(_ v: Int64) {
        if v < 0 { buf.append(0x2D); writeUInt64(0 &- UInt64(bitPattern: v)) }
        else { writeUInt64(UInt64(bitPattern: v)) }
    }

    @inline(__always) mutating func beginObject() { commaIfNeeded(); buf.append(0x7B); needsComma.append(false) }
    @inline(__always) mutating func endObject() { buf.append(0x7D); _ = needsComma.popLast() }
    @inline(__always) mutating func beginArray() { commaIfNeeded(); buf.append(0x5B); needsComma.append(false) }
    @inline(__always) mutating func endArray() { buf.append(0x5D); _ = needsComma.popLast() }
    @inline(__always) mutating func key(_ k: StaticString) {
        commaIfNeeded(); buf.append(0x22); writeASCII(k); buf.append(0x22); buf.append(0x3A)
        if !needsComma.isEmpty { needsComma[needsComma.count - 1] = false }
    }
    @inline(__always) mutating func dynamicKey(_ k: String) {
        commaIfNeeded(); writeEscapedString(k); buf.append(0x3A)
        if !needsComma.isEmpty { needsComma[needsComma.count - 1] = false }
    }
    @inline(__always) mutating func string(_ s: String) { commaIfNeeded(); writeEscapedString(s) }
    @inline(__always) mutating func int(_ v: Int) { commaIfNeeded(); writeInt64(Int64(v)) }
    @inline(__always) mutating func int64(_ v: Int64) { commaIfNeeded(); writeInt64(v) }
    @inline(__always) mutating func uint64(_ v: UInt64) { commaIfNeeded(); writeUInt64(v) }
    @inline(__always) mutating func bool(_ v: Bool) { commaIfNeeded(); writeASCII(v ? "true" : "false") }
    @inline(__always) mutating func null() { commaIfNeeded(); writeASCII("null") }

    @inline(__always) mutating func field(_ k: StaticString, _ v: String) { key(k); string(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: String?) { key(k); if let v = v { string(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int) { key(k); int(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int?) { key(k); if let v = v { int(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int64) { key(k); int64(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Int64?) { key(k); if let v = v { int64(v) } else { null() } }
    @inline(__always) mutating func field(_ k: StaticString, _ v: UInt64) { key(k); uint64(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Bool) { key(k); bool(v) }
    @inline(__always) mutating func field(_ k: StaticString, _ v: Bool?) { key(k); if let v = v { bool(v) } else { null() } }

    mutating func writeSerializedJSON(_ data: Data) {
        commaIfNeeded()
        buf.append(contentsOf: data)
    }

    func finish() -> String { String(decoding: buf, as: UTF8.self) }

    static func object(capacity: Int = 256, _ build: (inout FastJSONWriter) -> Void) -> String {
        var w = FastJSONWriter(capacity: capacity)
        w.beginObject(); build(&w); w.endObject()
        return w.finish()
    }
    static func array(capacity: Int = 512, _ build: (inout FastJSONWriter) -> Void) -> String {
        var w = FastJSONWriter(capacity: capacity)
        w.beginArray(); build(&w); w.endArray()
        return w.finish()
    }
}

enum CLIProtocol {
    static let knownSubcommands: Set<String> = ["run", "watch", "lease", "wake", "on", "off", "toggle", "status", "dim", "help", "--help", "-h", "version", "--version", "-v"]
    static let maxLineBytes = 1024
    static let maxReplyBytes = 65_536
    static let unplugCategoryID = "STAYLID_UNPLUG"
    static let actionTurnOffID = "STAYLID_TURN_OFF"
    static let actionKeepAwakeID = "STAYLID_KEEP_AWAKE"

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/StayLid", isDirectory: true)
    }
    static var defaultSocketPath: String { supportDir.appendingPathComponent("cli.sock").path }

    @discardableResult
    static func setCloexec(_ fd: Int32) -> Bool {
        let fl = fcntl(fd, F_GETFD)
        return fl >= 0 && fcntl(fd, F_SETFD, fl | FD_CLOEXEC) == 0
    }

    @discardableResult
    static func setNonblock(_ fd: Int32) -> Bool {
        let fl = fcntl(fd, F_GETFL)
        return fl >= 0 && fcntl(fd, F_SETFL, fl | O_NONBLOCK) == 0
    }

    static func keventEINTR(_ kq: Int32, _ change: inout Darwin.kevent) -> Int32 {
        var zero = timespec(tv_sec: 0, tv_nsec: 0)
        var rc: Int32
        repeat { rc = kevent(kq, &change, 1, nil, 0, &zero) } while rc < 0 && errno == EINTR
        return rc
    }

    static func randomHex(byteCount: Int, prefix: String = "") -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        arc4random_buf(&bytes, byteCount)
        let hex: StaticString = "0123456789abcdef"
        var out = Array(prefix.utf8)
        out.reserveCapacity(out.count + byteCount * 2)
        hex.withUTF8Buffer { hb in
            for b in bytes { out.append(hb[Int(b >> 4)]); out.append(hb[Int(b & 0x0F)]) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Zero-copy UTF-8 slice parser for wire commands of the form `<k1>=<v1> <k2>=<v2> [-- <label>]`.
    static func parseWireKV(
        _ raw: Substring,
        allowLabel: Bool = false,
        rejectDuplicates: Bool = false,
        each: (Substring, Substring) -> String?
    ) -> (label: Substring, error: String?) {
        let u = raw.utf8
        var start = u.startIndex, end = u.endIndex
        while start < end && (u[start] == 0x20 || u[start] == 0x09) { start = u.index(after: start) }
        while end > start {
            let prev = u.index(before: end)
            if u[prev] == 0x20 || u[prev] == 0x09 { end = prev } else { break }
        }
        if start < end && (u[start] >= 0x80 || u[u.index(before: end)] >= 0x80) {
            let edgeTrimmed = raw[start..<end].trimmingCharacters(in: .whitespaces)
            if edgeTrimmed.utf8.count < u.distance(from: start, to: end) {
                return parseWireKV(edgeTrimmed[...], allowLabel: allowLabel, rejectDuplicates: rejectDuplicates, each: each)
            }
        }
        var metaEnd = end
        var labelStart = end
        if allowLabel {
            var idx = start
            while idx < end {
                if u[idx] == 0x20 {
                    let i1 = u.index(after: idx)
                    if i1 < end && u[i1] == 0x2D {
                        let i2 = u.index(after: i1)
                        if i2 < end && u[i2] == 0x2D {
                            let i3 = u.index(after: i2)
                            if i3 < end && u[i3] == 0x20 {
                                metaEnd = idx; labelStart = u.index(after: i3); break
                            }
                        }
                    }
                }
                idx = u.index(after: idx)
            }
        }
        let labelPart = raw[labelStart..<end]
        var seen: [Substring] = []
        if rejectDuplicates { seen.reserveCapacity(6) }
        var i = start
        while i < metaEnd {
            while i < metaEnd && u[i] == 0x20 { i = u.index(after: i) }
            guard i < metaEnd else { break }
            let tokStart = i
            var eqIdx: String.Index? = nil
            while i < metaEnd && u[i] != 0x20 {
                if u[i] == 0x3D && eqIdx == nil { eqIdx = i }
                i = u.index(after: i)
            }
            guard let eq = eqIdx, eq > tokStart else { return (labelPart, "ERR usage") }
            let vStart = u.index(after: eq)
            guard vStart < i else { return (labelPart, "ERR usage") }
            let k = raw[tokStart..<eq], v = raw[vStart..<i]
            if rejectDuplicates {
                if seen.contains(k) { return (labelPart, "ERR usage") }
                seen.append(k)
            }
            if let err = each(k, v) { return (labelPart, err) }
        }
        return (labelPart, nil)
    }

    static func shouldRunAsCLI(arguments: [String] = CommandLine.arguments) -> Bool {
        guard !arguments.isEmpty else { return false }
        let exeName = URL(fileURLWithPath: arguments[0]).lastPathComponent
        if arguments.count >= 2 && (arguments[1] == CrashWatchdog.flag || arguments[1] == CLIClient.execHelperFlag) { return false }
        if arguments.count >= 2 && arguments[1].hasPrefix("-psn_") { return false }
        if arguments.count >= 2 && arguments[1] == "--lease-parent" { return true }
        if exeName == "staylid" { return true }
        return arguments.count >= 2 && knownSubcommands.contains(arguments[1].lowercased())
    }

    static func configureSocket(_ fd: Int32) -> Bool {
        var noSigPipe: Int32 = 1
        return setCloexec(fd) && setNonblock(fd)
            && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func makeSockAddr(path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count + 1)
        return (addr, len)
    }

    static func readLine(fd: Int32, maxBytes: Int = maxLineBytes, timeoutMs: Int32 = 2000) -> String? {
        guard maxBytes > 0, timeoutMs > 0 else { return nil }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        var bytes: [UInt8] = []
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var usePeek = true
        var chunk = [UInt8](repeating: 0, count: 256)

        while bytes.count <= maxBytes {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            let remaining = Int32((deadline - now + 999_999) / 1_000_000)
            let ready = Darwin.poll(&pfd, 1, remaining)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }

            if usePeek {
                let room = maxBytes - bytes.count
                let want = min(chunk.count - 1, room) + 1
                let n = chunk.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress!, want, MSG_PEEK) }
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    if errno == ENOTSOCK { usePeek = false; continue }
                    return nil
                }
                guard n > 0 else { return nil }
                var nl = -1
                for i in 0..<n { if chunk[i] == 10 { nl = i; break } }
                let toConsume = nl >= 0 ? nl + 1 : n
                var consumed = 0
                while consumed < toConsume {
                    let r = chunk.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress!.advanced(by: consumed), toConsume - consumed, 0) }
                    if r < 0 && errno == EINTR {
                        guard DispatchTime.now().uptimeNanoseconds < deadline else { return nil }
                        continue
                    }
                    guard r > 0 else { return nil }
                    consumed += r
                }
                if nl < 0 && n > room { return nil }
                if nl >= 0 {
                    bytes.append(contentsOf: chunk[0..<nl])
                    if bytes.last == 13 { bytes.removeLast() }
                    guard !bytes.isEmpty, !bytes.contains(13) else { return nil }
                    return String(bytes: bytes, encoding: .utf8)
                }
                bytes.append(contentsOf: chunk[0..<n])
            } else {
                var byte: UInt8 = 0
                let count = Darwin.read(fd, &byte, 1)
                if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                guard count == 1 else { return nil }
                if byte == 10 {
                    if bytes.last == 13 { bytes.removeLast() }
                    guard !bytes.isEmpty, !bytes.contains(13) else { return nil }
                    return String(bytes: bytes, encoding: .utf8)
                }
                guard bytes.count < maxBytes else { return nil }
                bytes.append(byte)
            }
        }
        return nil
    }

    @discardableResult
    static func writeLine(fd: Int32, _ text: String, timeoutMs: Int32 = 1000) -> Bool {
        let data = Array((text + "\n").utf8)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, timeoutMs)) * 1_000_000
        var sent = 0
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while sent < data.count {
            let n = data.withUnsafeBytes { ptr in Darwin.write(fd, ptr.baseAddress!.advanced(by: sent), data.count - sent) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { return false }
                    let rem = Int32((deadline - now + 999_999) / 1_000_000)
                    let pr = Darwin.poll(&pfd, 1, rem)
                    if pr < 0 && errno == EINTR { continue }
                    guard pr > 0 else { return false }
                    continue
                }
                return false
            }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    static func peerUIDMatches(fd: Int32, expectedUID: uid_t = getuid()) -> Bool {
        var euid: uid_t = 0, egid: gid_t = 0
        return getpeereid(fd, &euid, &egid) == 0 && euid == expectedUID
    }

    static func peerMatchesCurrentUID(fd: Int32) -> Bool {
        peerUIDMatches(fd: fd, expectedUID: getuid())
    }
}

