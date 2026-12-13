import Foundation
import Darwin

private struct Request: Decodable {
    let version: Int
    let id: String
    let method: String
    let payload: [String: JSONValue]
}
private enum JSONValue: Decodable {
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
    var string: String? { if case .string(let s) = self { return s }; return nil }
}

private struct Response: Encodable {
    let version = 1
    let id: String
    let ok: Bool
    let result: [String: String]?
    let error: String?
    init(id: String, result: [String: String]) { self.id = id; ok = true; self.result = result; error = nil }
    init(id: String, error: String) { self.id = id; ok = false; result = nil; self.error = error }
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
            guard n > 0 else { throw HostError.io }
            offset += n
        }
    }
}

private func validate(_ request: Request) throws {
    guard request.version == 1, !request.id.isEmpty, request.id.utf8.count <= 128 else { throw HostError.invalid }
    let p = request.payload
    func exact(_ keys: Set<String>) throws { guard Set(p.keys) == keys else { throw HostError.invalid } }
    switch request.method {
    case "hello", "status", "unpair", "listTabs": try exact([])
    case "pair":
        try exact(["code"])
        guard let code = p["code"]?.string, (8...128).contains(code.utf8.count) else { throw HostError.invalid }
    case "activateTab":
        try exact(["tabId"])
        guard let id = p["tabId"]?.string, !id.isEmpty, id.utf8.count <= 128 else { throw HostError.invalid }
    case "observe":
        try exact(Set(p.keys).subtracting(["query"]).union(["tabId"]))
        guard let id = p["tabId"]?.string, !id.isEmpty, id.utf8.count <= 128 else { throw HostError.invalid }
        if let query = p["query"], query.string?.utf8.count ?? 1_000_001 > 512 { throw HostError.invalid }
    case "act":
        try exact(["tabId", "action", "targetId", "value"])
        guard let tab = p["tabId"]?.string, !tab.isEmpty, tab.utf8.count <= 128,
              let action = p["action"]?.string, ["click", "scroll", "fill", "select", "navigate"].contains(action),
              let target = p["targetId"]?.string, target.utf8.count <= 256,
              let value = p["value"]?.string, value.utf8.count <= 4096 else { throw HostError.invalid }
    case "cancel":
        try exact(["taskId"])
        guard let id = p["taskId"]?.string, !id.isEmpty, id.utf8.count <= 128 else { throw HostError.invalid }
    default: throw HostError.invalid
    }
}

private func bridgeURL() throws -> String {
    let app = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Thozha Preview", isDirectory: true)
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
        guard n > 0 else { throw HostError.io }
        result.append(contentsOf: chunk.prefix(n))
    }
    guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
          Set(object.keys) == Set(["version", "id", "ok", object["ok"] as? Bool == true ? "result" : "error"]),
          object["version"] as? Int == 1, object["id"] as? String == expectedID,
          let ok = object["ok"] as? Bool else { throw HostError.io }
    if ok { guard object["result"] is [String: Any] else { throw HostError.io } }
    else { guard let error = object["error"] as? String, error.utf8.count <= 256 else { throw HostError.io } }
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
