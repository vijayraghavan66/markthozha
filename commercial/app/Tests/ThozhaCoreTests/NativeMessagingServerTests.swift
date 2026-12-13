import Foundation
import Darwin
import XCTest
@testable import ThozhaCore

final class NativeMessagingServerTests: XCTestCase {
    private func exchange(socket path: URL, id: String) throws -> [String: Any] {
        try exchange(socket: path, request: ["version": 1, "id": id, "method": "status", "payload": ["clientID": "0123456789abcdef0123456789abcdef"]])
    }
    private func exchange(socket path: URL, request object: [String: Any]) throws -> [String: Any] {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0); defer { Darwin.close(fd) }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.path.utf8) + [0]
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        XCTAssertEqual(connected, 0)
        let request = try JSONSerialization.data(withJSONObject: object)
        var frameLength = UInt32(request.count).littleEndian
        let frame = Data(bytes: &frameLength, count: 4) + request
        try writeAll(fd, frame)
        let head = try readExactly(fd, 4)
        let size = Int(UInt32(littleEndian: head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        let body = try readExactly(fd, size)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
    private func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw POSIXError(.EIO) }
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                guard count > 0 else { throw POSIXError(.EIO) }; offset += count
            }
        }
    }
    private func readExactly(_ fd: Int32, _ size: Int) throws -> Data {
        var out = Data(); out.reserveCapacity(size)
        while out.count < size {
            var chunk = [UInt8](repeating: 0, count: size - out.count)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { throw POSIXError(.EIO) }; out.append(contentsOf: chunk.prefix(count))
        }
        return out
    }
    private func handler() -> NativeBridgeProtocol {
        NativeBridgeProtocol(pairedState: { _ in true }, operation: { _ in ["paired": .bool(true)] })
    }
    func testServerFramesResponsesAndDoesNotReplaceLiveListener() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let socket = root.appendingPathComponent("bridge.sock")
        let first = NativeMessagingServer(path: socket, protocolHandler: handler())
        let second = NativeMessagingServer(path: socket, protocolHandler: handler())
        try first.start(); defer { first.stop() }
        XCTAssertThrowsError(try second.start())
        let attrs = try FileManager.default.attributesOfItem(atPath: socket.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let response = try exchange(socket: socket, id: "server-test")
        XCTAssertEqual(response["id"] as? String, "server-test")
        XCTAssertEqual((response["result"] as? [String: Any])?["paired"] as? Bool, true)
        second.stop()
    }

    func testOwnerAcceptanceRequestUsesTheSamePrivateUnixTransport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let clientID = String(repeating: "a", count: 32), token = String(repeating: "b", count: 64)
        let protocolHandler = NativeBridgeProtocol(
            acceptanceVerifier: { $0 == clientID && $1 == token },
            operation: { _ in ["taskId": .string("task_acceptance1"), "state": .string("queued")] }
        )
        let socket = root.appendingPathComponent("bridge.sock")
        let server = NativeMessagingServer(path: socket, protocolHandler: protocolHandler)
        try server.start(); defer { server.stop() }
        let request: [String: Any] = ["version": 1, "id": "acceptance-submit-1", "method": "acceptanceSubmit",
            "payload": ["clientID": clientID, "token": token, "origin": "http://127.0.0.1:18766",
                        "objective": "Click Toggle fixture", "startPaused": true]]
        let response = try exchange(socket: socket, request: request)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual((response["result"] as? [String: Any])?["taskId"] as? String, "task_acceptance1")
    }
}
