import Foundation
import Darwin

/// Per-user Unix socket transport for Chrome's native messaging host.
/// The server is constructed with app-owned pairing and operation closures;
/// it never opens browser APIs or provider credentials itself.
public final class NativeMessagingServer: @unchecked Sendable {
    private let path: URL
    private let protocolHandler: NativeBridgeProtocol
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var stopped = false

    public init(path: URL, protocolHandler: NativeBridgeProtocol) {
        self.path = path; self.protocolHandler = protocolHandler
    }

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard listener < 0 else { return }
        let parent = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var dirInfo = stat()
        guard lstat(parent.path, &dirInfo) == 0, (dirInfo.st_mode & S_IFMT) == S_IFDIR,
              dirInfo.st_uid == getuid(), (dirInfo.st_mode & 0o077) == 0 else {
            throw NSError(domain: "ThozhaNativeMessaging", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsafe native messaging directory"])
        }
        var existing = stat()
        if lstat(path.path, &existing) == 0 {
            guard (existing.st_mode & S_IFMT) == S_IFSOCK, existing.st_uid == getuid() else {
                throw NSError(domain: "ThozhaNativeMessaging", code: 2, userInfo: [NSLocalizedDescriptionKey: "Refusing to replace an unexpected socket path"])
            }
            // Never unlink a live listener. Only remove a stale socket whose
            // same-user endpoint actively refuses a connection.
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { throw posixError("socket probe") }
            var oldAddress = sockaddr_un(); oldAddress.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &oldAddress.sun_path) { $0.copyBytes(from: Array(path.path.utf8) + [0]) }
            let oldLength = socklen_t(MemoryLayout<sa_family_t>.size + path.path.utf8.count + 1)
            let probeResult = withUnsafePointer(to: &oldAddress) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, oldLength) }
            }
            let probeError = errno; close(probe)
            guard probeResult != 0, probeError == ECONNREFUSED, unlink(path.path) == 0 else {
                throw NSError(domain: "ThozhaNativeMessaging", code: 2, userInfo: [NSLocalizedDescriptionKey: "Native messaging socket is active or cannot be safely replaced"])
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError("socket") }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw posixError("socket path") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard bound == 0 else { close(fd); throw posixError("bind") }
        guard chmod(path.path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            var created = stat()
            if lstat(path.path, &created) == 0, (created.st_mode & S_IFMT) == S_IFSOCK, created.st_uid == getuid() { unlink(path.path) }
            throw posixError("listen")
        }
        listener = fd; stopped = false
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        lock.lock(); stopped = true; let fd = listener; listener = -1; lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
        var info = stat()
        if lstat(path.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK, info.st_uid == getuid() { unlink(path.path) }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            lock.lock(); let active = !stopped && listener == fd; lock.unlock()
            guard active else { return }
            let client = accept(fd, nil, nil)
            if client < 0 {
                // Avoid a hot spin on persistent errors (EMFILE/ENFILE); EINTR retries at once.
                if errno != EINTR { usleep(50_000) }
                continue
            }
            // Defense in depth beyond the 0600 socket mode: only the same user may connect.
            var peerUID: uid_t = 0, peerGID: gid_t = 0
            guard getpeereid(client, &peerUID, &peerGID) == 0, peerUID == getuid() else { close(client); continue }
            serve(client); close(client)
        }
    }

    private func serve(_ fd: Int32) {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let header = readExactly(fd, 4) else { return }
        let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...1_048_576).contains(length), let request = readExactly(fd, length) else { return }
        let response = protocolHandler.handle(request)
        guard (1...1_048_576).contains(response.count) else { return }
        var responseLength = UInt32(response.count).littleEndian
        var framed = Data(bytes: &responseLength, count: 4); framed.append(response)
        _ = writeAll(fd, framed)
    }

    private func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(); data.reserveCapacity(count)
        while data.count < count {
            var bytes = [UInt8](repeating: 0, count: count - data.count)
            let got = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard got > 0 else { return nil }
            data.append(contentsOf: bytes.prefix(got))
        }
        return data
    }
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
    private func posixError(_ operation: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Native messaging \(operation) failed"])
    }
}
