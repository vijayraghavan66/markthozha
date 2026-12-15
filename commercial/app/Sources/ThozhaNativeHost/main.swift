import Foundation
import Darwin

private struct Request: Decodable {
    let version: Int
    let id: String
    let method: String
    let payload: [String: JSONValue]
}
private enum JSONValue: Codable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([String: JSONValue].self) { self = .object(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON") }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
    var string: String? { if case .string(let s) = self { return s }; return nil }
}

private struct Response: Encodable {
    struct Failure: Encodable { let code: String; let message: String }
    let version = 1
    let id: String
    let ok: Bool
    let result: [String: JSONValue]?
    let error: Failure?
    init(id: String, result: [String: JSONValue]) { self.id = id; ok = true; self.result = result; error = nil }
    init(id: String, error: String) { self.id = id; ok = false; result = nil; self.error = Failure(code: error, message: error) }
}

private enum HostError: Error { case invalid, unavailable, io }

private func readExact(_ handle: FileHandle, _ count: Int) throws -> Data {
    var result = Data(); result.reserveCapacity(count)
    while result.count < count {
        guard let chunk = try handle.read(upToCount: count - result.count), !chunk.isEmpty else { throw HostError.io }
        result.append(chunk)
    }
    return result
}

private func writeAll(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { throw HostError.io }
        var offset = 0
        while offset < raw.count {
            let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw HostError.io }
            offset += n
        }
    }
}

private func validate(_ request: Request) throws {
    guard request.version == 1, !request.id.isEmpty, request.id.utf8.count <= 128 else { throw HostError.invalid }
    var p = request.payload
    if let rawVersion = p.removeValue(forKey: "extensionVersion") {
        guard let extensionVersion = rawVersion.string, extensionVersion.utf8.count <= 16,
              extensionVersion.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { throw HostError.invalid }
    }
    func exact(_ keys: Set<String>) throws { guard Set(p.keys) == keys else { throw HostError.invalid } }
    switch request.method {
    case "hello": try exact(["clientID"])
    case "status", "unpair", "poll": try exact(["clientID"])
    case "listTabs": try exact(["clientID"])
    case "pair":
        try exact(["clientID", "code"])
        guard let client = p["clientID"]?.string, client.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil else { throw HostError.invalid }
        guard let code = p["code"]?.string, (8...128).contains(code.utf8.count) else { throw HostError.invalid }
    case "activateTab":
        try exact(["clientID", "tabId"])
        guard validTabID(p["tabId"]) else { throw HostError.invalid }
    case "observe":
        guard Set(p.keys).isSubset(of: ["clientID", "tabId", "query"]), p["tabId"] == nil || validTabID(p["tabId"]) else { throw HostError.invalid }
        if let query = p["query"], query.string?.utf8.count ?? 1_000_001 > 512 { throw HostError.invalid }
    case "act":
        guard Set(p.keys).isSubset(of: ["clientID", "tabId", "documentToken", "action"]),
              validTabID(p["tabId"]),
              let token = p["documentToken"]?.string, !token.isEmpty, token.utf8.count <= 80,
              case .object(let action)? = p["action"], Set(action.keys).isSubset(of: ["action", "targetId", "value"]),
              let verb = action["action"]?.string, ["click", "scroll", "fill", "select", "key"].contains(verb),
              let target = action["targetId"]?.string,
              (verb == "scroll" && target == "__page__" || verb == "key" && target == "__active__" || verb != "key" && target.range(of: #"^d\d{1,5}$"#, options: .regularExpression) != nil),
              action["value"] == nil || (action["value"]?.string?.utf8.count ?? 4097) <= 4096 else { throw HostError.invalid }
    case "cancel":
        try exact(["clientID", "taskId"])
        guard let id = p["taskId"]?.string, !id.isEmpty, id.utf8.count <= 128 else { throw HostError.invalid }
    case "taskControl":
        try exact(["clientID", "taskId", "action"])
        guard let id = p["taskId"]?.string, !id.isEmpty, id.utf8.count <= 128,
              let action = p["action"]?.string, ["cancel", "pause", "resume"].contains(action) else { throw HostError.invalid }
    case "complete":
        guard let success = p["ok"] else { throw HostError.invalid }
        switch success {
        case .bool(true): try exact(["clientID", "taskId", "commandId", "ok", "result"])
        case .bool(false): try exact(["clientID", "taskId", "commandId", "ok", "error"])
        default: throw HostError.invalid
        }
        guard let client = p["clientID"]?.string, client.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil else { throw HostError.invalid }
        guard let task = p["taskId"]?.string, !task.isEmpty, task.utf8.count <= 128,
              let command = p["commandId"]?.string, !command.isEmpty, command.utf8.count <= 128 else { throw HostError.invalid }
        guard let completion = p["result"] ?? p["error"] else { throw HostError.invalid }
        let encoded = try JSONEncoder().encode(completion)
        guard encoded.count <= 64_000 else { throw HostError.invalid }
    default: throw HostError.invalid
    }
    guard let client = p["clientID"]?.string, client.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil else { throw HostError.invalid }
}

private func validTabID(_ value: JSONValue?) -> Bool {
    guard case .number(let n)? = value else { return false }
    return n.isFinite && n.rounded(.towardZero) == n && n >= 0 && n <= Double(Int32.max)
}

private func bridgeURL() throws -> String {
    let app: URL
    if let override = ProcessInfo.processInfo.environment["THOZHA_PREVIEW_HOME"], !override.isEmpty {
        guard override.hasPrefix("/") else { throw HostError.unavailable }
        app = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        var directory = stat()
        guard lstat(app.path, &directory) == 0, (directory.st_mode & S_IFMT) == S_IFDIR,
              directory.st_uid == getuid(), (directory.st_mode & 0o022) == 0 else { throw HostError.unavailable }
    } else {
        app = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thozha Preview", isDirectory: true)
    }
    let socket = app.appendingPathComponent("native-messaging.sock")
    var info = stat()
    guard lstat(socket.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK,
          info.st_uid == getuid(), (info.st_mode & 0o022) == 0 else { throw HostError.unavailable }
    return socket.path
}

private func relay(_ body: Data, expectedID: String) throws -> Data {
    let path = try bridgeURL()
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw HostError.unavailable }
    defer { close(fd) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw HostError.unavailable }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in raw.copyBytes(from: bytes) }
    let addressLength = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
    let connected = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, addressLength) }
    }
    guard connected == 0 else { throw HostError.unavailable }
    var length = UInt32(body.count).littleEndian
    let requestData = Data(bytes: &length, count: 4) + body
    try writeAll(fd, requestData)
    var responseLength: UInt32 = 0
    guard withUnsafeMutableBytes(of: &responseLength, { read(fd, $0.baseAddress, 4) }) == 4 else { throw HostError.io }
    let count = Int(UInt32(littleEndian: responseLength))
    guard (1...1_048_576).contains(count) else { throw HostError.io }
    var result = Data(); result.reserveCapacity(count)
    while result.count < count {
        var chunk = [UInt8](repeating: 0, count: count - result.count)
        let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw HostError.io }
        result.append(contentsOf: chunk.prefix(n))
    }
    guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
          Set(object.keys) == Set(["version", "id", "ok", object["ok"] as? Bool == true ? "result" : "error"]),
          object["version"] as? Int == 1, object["id"] as? String == expectedID,
          let ok = object["ok"] as? Bool else { throw HostError.io }
    if ok { guard object["result"] is [String: Any] else { throw HostError.io } }
    else {
        guard let error = object["error"] as? [String: Any], Set(error.keys) == Set(["code", "message"]),
              (error["code"] as? String)?.utf8.count ?? 257 <= 64,
              (error["message"] as? String)?.utf8.count ?? 257 <= 256 else { throw HostError.io }
    }
    return result
}

let input = FileHandle.standardInput, output = FileHandle.standardOutput
while true {
    var requestID = ""
    do {
        let prefix = try input.read(upToCount: 4) ?? Data()
        if prefix.isEmpty { break }
        guard prefix.count == 4 else { throw HostError.io }
        let length = Int(UInt32(littleEndian: prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...1_048_576).contains(length) else { throw HostError.invalid }
        let message = try readExact(input, length)
        let decoder = JSONDecoder(); let request = try decoder.decode(Request.self, from: message)
        requestID = request.id
        try validate(request)
        let reply = try relay(message, expectedID: request.id)
        var outLength = UInt32(reply.count).littleEndian
        try output.write(contentsOf: Data(bytes: &outLength, count: 4) + reply)
    } catch {
        // Do not log requests, page content, pairing codes or provider data.
        let response: Response
        switch error {
        case HostError.unavailable: response = Response(id: requestID, error: "native_unavailable")
        case HostError.io: response = Response(id: requestID, error: "bridge_io_error")
        default: response = Response(id: requestID, error: "invalid_request")
        }
        guard let body = try? JSONEncoder().encode(response) else { break }
        var length = UInt32(body.count).littleEndian
        try? output.write(contentsOf: Data(bytes: &length, count: 4) + body)
        if error is HostError, case HostError.io = error { break }
    }
}
