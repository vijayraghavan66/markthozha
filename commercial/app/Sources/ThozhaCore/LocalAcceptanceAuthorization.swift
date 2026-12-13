import Foundation
import Darwin

/// Per-run owner token for an explicitly enabled local browser-acceptance API.
/// The credential file is private to the current user and never included in logs.
public final class LocalAcceptanceAuthorization: @unchecked Sendable {
    private struct Document: Codable { let clientID: String; let token: String }
    public let fileURL: URL
    public let clientID: String
    public let token: String
    private let lock = NSLock()
    private var submissions: [Date] = []
    private let maxSubmissionsPerMinute: Int

    public init(paths: AppPaths, maxSubmissionsPerMinute: Int = 12) throws {
        fileURL = paths.file("browser-acceptance-auth.json")
        self.maxSubmissionsPerMinute = max(1, maxSubmissionsPerMinute)
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var directoryInfo = stat()
        guard lstat(paths.root.path, &directoryInfo) == 0, (directoryInfo.st_mode & S_IFMT) == S_IFDIR,
              directoryInfo.st_uid == getuid() else {
            throw NSError(domain: "ThozhaAcceptance", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Acceptance credential directory is not privately owned"])
        }
        if (directoryInfo.st_mode & 0o077) != 0, chmod(paths.root.path, 0o700) != 0 {
            throw NSError(domain: "ThozhaAcceptance", code: Int(errno), userInfo: nil)
        }
        var old = stat()
        if lstat(fileURL.path, &old) == 0 && ((old.st_mode & S_IFMT) != S_IFREG || old.st_uid != getuid()) {
            throw NSError(domain: "ThozhaAcceptance", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Refusing an unsafe acceptance credential path"])
        }
        clientID = Self.randomHex(byteCount: 16)
        token = Self.randomHex(byteCount: 32)
        try JSONStore<Document>(url: fileURL).save(Document(clientID: clientID, token: token))
        guard chmod(fileURL.path, 0o600) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
        }
    }

    public func verify(clientID candidateID: String, token candidateToken: String) -> Bool {
        Self.constantTimeEqual(clientID, candidateID) && Self.constantTimeEqual(token, candidateToken)
    }

    /// Sliding-window bound on submitted jobs; status and cancellation reads do not consume it.
    public func reserveSubmission(clientID: String, token: String, now: Date = Date()) -> Bool {
        guard verify(clientID: clientID, token: token) else { return false }
        lock.lock(); defer { lock.unlock() }
        submissions.removeAll { now.timeIntervalSince($0) >= 60 }
        guard submissions.count < maxSubmissionsPerMinute else { return false }
        submissions.append(now)
        return true
    }

    public func revoke() {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid() else { return }
        _ = unlink(fileURL.path)
    }

    private static func randomHex(byteCount: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<byteCount).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in a.indices { difference |= a[i] ^ b[i] }
        return difference == 0
    }
}
