import Foundation
import Darwin
import ThozhaCore

enum BrowserAcceptanceClient {
    private struct AuthFile: Decodable { let clientID: String; let token: String }
    private enum ClientError: Error { case unavailable, unauthorized, invalid, io }

    static func run(mode: String, arguments: [String]) throws -> [String: Any] {
        switch mode {
        case "acceptance-submit", "acceptance-submit-paused", "acceptance-run", "acceptance-run-cancel-after-first-action":
            let objective = arguments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !objective.isEmpty, objective.utf8.count <= 1200 else { throw ClientError.invalid }
            let auth = try readAuth()
            let result = try rpc(method: "acceptanceSubmit", auth: auth, extra: [
                "origin": "http://127.0.0.1:18766", "objective": objective,
                "startPaused": mode == "acceptance-submit-paused",
                "cancelAfterFirstAction": mode == "acceptance-run-cancel-after-first-action"
            ])
            guard let taskID = result["taskId"] as? String else { throw ClientError.invalid }
            if mode == "acceptance-submit" || mode == "acceptance-submit-paused" {
                return ["taskId": taskID, "state": result["state"] ?? (mode == "acceptance-submit-paused" ? "paused" : "queued")]
            }
            var lastEventCount = -1
            for _ in 0..<120 {
                let status = try rpc(method: "acceptanceStatus", auth: auth, extra: ["taskId": taskID])
                let eventCount = (status["eventCount"] as? NSNumber)?.intValue ?? 0
                if eventCount != lastEventCount {
                    let state = status["state"] as? String ?? "unknown"
                    FileHandle.standardError.write(Data("browser-task \(taskID) state=\(state) events=\(eventCount)\n".utf8))
                    lastEventCount = eventCount
                }
                if status["terminal"] as? Bool == true { return status }
                Thread.sleep(forTimeInterval: 1)
            }
            return try rpc(method: "acceptanceStatus", auth: auth, extra: ["taskId": taskID])
        case "acceptance-status", "acceptance-cancel", "acceptance-cancel-after-first-action":
            guard let taskID = arguments.first, taskID.range(of: #"^task_[a-zA-Z0-9_-]{1,80}$"#, options: .regularExpression) != nil else {
                throw ClientError.invalid
            }
            let auth = try readAuth()
            if mode == "acceptance-cancel-after-first-action" {
                for _ in 0..<600 {
                    let status = try rpc(method: "acceptanceStatus", auth: auth, extra: ["taskId": taskID])
                    if status["terminal"] as? Bool == true { return ["cancelled": status["state"] as? String == "cancelled", "status": status] }
                    let progress = status["progress"] as? [[String: Any]] ?? []
                    if progress.contains(where: { $0["kind"] as? String == "browser-step" }) {
                        _ = try rpc(method: "acceptanceCancel", auth: auth, extra: ["taskId": taskID])
                        for _ in 0..<40 {
                            let final = try rpc(method: "acceptanceStatus", auth: auth, extra: ["taskId": taskID])
                            if final["terminal"] as? Bool == true { return ["cancelled": final["state"] as? String == "cancelled", "status": final] }
                            Thread.sleep(forTimeInterval: 0.1)
                        }
                        return ["cancelled": false, "status": try rpc(method: "acceptanceStatus", auth: auth, extra: ["taskId": taskID])]
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                return ["cancelled": false, "reason": "no browser action reached its boundary"]
            }
            let method = mode == "acceptance-status" ? "acceptanceStatus" : "acceptanceCancel"
            return try rpc(method: method, auth: auth, extra: ["taskId": taskID])
        case "acceptance-bridge-status":
            return try rpc(method: "acceptanceBridgeStatus", auth: readAuth(), extra: [:])
        case "acceptance-reconnect":
            let auth = try readAuth()
            let before = try rpc(method: "acceptanceBridgeStatus", auth: auth, extra: [:])
            guard before["paired"] as? Bool == true, before["connected"] as? Bool == true else { throw ClientError.unavailable }
            let scheduled = try rpc(method: "acceptanceReconnect", auth: auth, extra: [:])
            let start = (scheduled["pollSequence"] as? NSNumber)?.uint64Value ?? 0
            // Let the server's scheduled close/rebind complete before looking for a newer poll.
            Thread.sleep(forTimeInterval: 1.25)
            for _ in 0..<40 {
                Thread.sleep(forTimeInterval: 0.5)
                if let status = try? rpc(method: "acceptanceBridgeStatus", auth: auth, extra: [:]),
                   let sequence = (status["pollSequence"] as? NSNumber)?.uint64Value,
                   sequence > start, status["connected"] as? Bool == true {
                    return ["reconnected": true, "pollsBefore": start, "pollsAfter": sequence]
                }
            }
            return ["reconnected": false, "pollsBefore": start]
        default: throw ClientError.invalid
        }
    }

    private static func readAuth() throws -> AuthFile {
        let path = AppPaths.default().file("browser-acceptance-auth.json")
        var info = stat()
        guard lstat(path.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), (info.st_mode & 0o077) == 0,
              let data = try? Data(contentsOf: path), let auth = try? JSONDecoder().decode(AuthFile.self, from: data),
              auth.clientID.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
              auth.token.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else { throw ClientError.unauthorized }
        return auth
    }

    private static func rpc(method: String, auth: AuthFile, extra: [String: Any]) throws -> [String: Any] {
        var payload: [String: Any] = ["clientID": auth.clientID, "token": auth.token]
        extra.forEach { payload[$0.key] = $0.value }
        let object: [String: Any] = ["version": 1, "id": UUID().uuidString.lowercased(), "method": method, "payload": payload]
        let request = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard request.count <= 4096 else { throw ClientError.invalid }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError.unavailable }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let socketPath = AppPaths.default().file("native-messaging.sock").path
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw ClientError.unavailable }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard connected == 0 else { throw ClientError.unavailable }
        var frameLength = UInt32(request.count).littleEndian
        var frame = Data(bytes: &frameLength, count: 4); frame.append(request)
        guard writeAll(fd, frame), let header = readExactly(fd, 4) else { throw ClientError.io }
        let lengthValue = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...8192).contains(lengthValue), let data = readExactly(fd, lengthValue),
              let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ClientError.io }
        guard response["ok"] as? Bool == true,
              let result = response["result"] as? [String: Any] else {
            let code = (response["error"] as? [String: Any])?["code"] as? String ?? "request_failed"
            throw NSError(domain: "ThozhaAcceptance", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Local acceptance request failed: \(code)"])
        }
        return result
    }

    private static func readExactly(_ fd: Int32, _ length: Int) -> Data? {
        var result = Data(); result.reserveCapacity(length)
        while result.count < length {
            var buffer = [UInt8](repeating: 0, count: length - result.count)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}
