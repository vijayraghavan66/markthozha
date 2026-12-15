import Foundation

/// Bounded JSON value for the browser/native RPC boundary.
public indirect enum NativeBridgeJSON: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: NativeBridgeJSON]), array([NativeBridgeJSON]), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let o = try? c.decode([String: NativeBridgeJSON].self) { self = .object(o) }
        else if let a = try? c.decode([NativeBridgeJSON].self) { self = .array(a) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported native bridge JSON value") }
    }
    public func encode(to encoder: Encoder) throws {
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
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public static func parse(_ value: Any, depth: Int = 0) -> NativeBridgeJSON? {
        guard depth <= 8 else { return nil }
        if value is NSNull { return .null }
        if let s = value as? String, s.utf8.count <= 16_384 { return .string(s) }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            let x = n.doubleValue; return x.isFinite ? .number(x) : nil
        }
        if let a = value as? [Any], a.count <= 1000 {
            let parsed = a.compactMap { parse($0, depth: depth + 1) }
            return parsed.count == a.count ? .array(parsed) : nil
        }
        if let o = value as? [String: Any], o.count <= 1000 {
            var parsed: [String: NativeBridgeJSON] = [:]
            for (key, item) in o {
                guard key.utf8.count <= 256, let v = parse(item, depth: depth + 1) else { return nil }
                parsed[key] = v
            }
            return .object(parsed)
        }
        return nil
    }
}
import CoreFoundation

public struct NativeBridgeRequest: @unchecked Sendable {
    public let id: String
    public let clientID: String
    public let method: String
    public let payload: [String: Any]
}
public struct NativeBridgeError: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
}
public struct NativeBridgeReply: Codable, Sendable {
    public let version: Int
    public let id: String
    public let ok: Bool
    public let result: [String: NativeBridgeJSON]?
    public let error: NativeBridgeError?
    public init(id: String, result: [String: NativeBridgeJSON]) {
        version = 1; self.id = id; ok = true; self.result = result; error = nil
    }
    public init(id: String, errorCode: String, message: String) {
        version = 1; self.id = id; ok = false; result = nil; error = NativeBridgeError(code: errorCode, message: String(message.prefix(256)))
    }
}

/// App-owned authorization boundary. Pairing defaults to false. The operation
/// closure is the seam through which AppModel brokers browser commands to the
/// existing objective/task engine; no reasoning is performed in this layer.
public final class NativeBridgeProtocol: @unchecked Sendable {
    public typealias PairingVerifier = @Sendable (_ clientID: String, _ oneTimeCode: String) -> Bool
    public typealias PairedState = @Sendable (_ clientID: String) -> Bool
    public typealias Unpair = @Sendable (_ clientID: String) -> Void
    public typealias AcceptanceVerifier = @Sendable (_ clientID: String, _ token: String) -> Bool
    public typealias Operation = @Sendable (_ request: NativeBridgeRequest) -> [String: NativeBridgeJSON]?
    private let pairingVerifier: PairingVerifier
    private let pairedState: PairedState
    private let unpair: Unpair
    private let acceptanceVerifier: AcceptanceVerifier
    private let operation: Operation

    public init(pairingVerifier: @escaping PairingVerifier = { _, _ in false }, pairedState: @escaping PairedState = { _ in false },
                unpair: @escaping Unpair = { _ in }, acceptanceVerifier: @escaping AcceptanceVerifier = { _, _ in false },
                operation: @escaping Operation = { _ in nil }) {
        self.pairingVerifier = pairingVerifier; self.pairedState = pairedState; self.unpair = unpair
        self.acceptanceVerifier = acceptanceVerifier; self.operation = operation
    }

    public func handle(_ data: Data) -> Data {
        let id = Self.requestID(data) ?? ""
        do {
            let request = try Self.decode(data)
            let reply: NativeBridgeReply
            switch request.method {
            case "hello": reply = NativeBridgeReply(id: request.id, result: ["protocol": .string("1")])
            case "status":
                var result: [String: NativeBridgeJSON] = ["paired": .bool(pairedState(request.clientID)), "native": .string("ready")]
                if let version = request.payload["extensionVersion"] as? String { result["extensionVersion"] = .string(version) }
                reply = NativeBridgeReply(id: request.id, result: result)
            case "pair":
                guard !pairedState(request.clientID), let code = request.payload["code"] as? String, pairingVerifier(request.clientID, code) else {
                    reply = NativeBridgeReply(id: request.id, errorCode: "pairing_rejected", message: "Pairing was not approved by Thozha."); break
                }
                reply = NativeBridgeReply(id: request.id, result: ["paired": .bool(true)])
            case "unpair": unpair(request.clientID); reply = NativeBridgeReply(id: request.id, result: ["paired": .bool(false)])
            case "acceptanceSubmit", "acceptanceStatus", "acceptanceCancel", "acceptanceBridgeStatus", "acceptanceReconnect":
                let token = request.payload["token"] as? String ?? ""
                guard acceptanceVerifier(request.clientID, token) else {
                    reply = NativeBridgeReply(id: request.id, errorCode: "acceptance_auth_failed", message: "Local acceptance authorization was rejected.")
                    break
                }
                if let result = operation(request) { reply = NativeBridgeReply(id: request.id, result: result) }
                else { reply = NativeBridgeReply(id: request.id, errorCode: "unsupported_operation", message: "Local browser acceptance is unavailable.") }
            default:
                guard pairedState(request.clientID) else { reply = NativeBridgeReply(id: request.id, errorCode: "not_paired", message: "Pair this browser from Thozha first."); break }
                if let result = operation(request) { reply = NativeBridgeReply(id: request.id, result: result) }
                else { reply = NativeBridgeReply(id: request.id, errorCode: "unsupported_operation", message: "Thozha does not support this browser operation.") }
            }
            return (try? JSONEncoder().encode(reply)) ?? Data()
        } catch let validation as BridgeValidationError {
            return (try? JSONEncoder().encode(NativeBridgeReply(id: id, errorCode: validation.code, message: validation.message))) ?? Data()
        } catch { return (try? JSONEncoder().encode(NativeBridgeReply(id: id, errorCode: "invalid_request", message: "Invalid request."))) ?? Data() }
    }

    private struct BridgeValidationError: Error { let code: String; let message: String }
    private static let methods: Set<String> = ["hello", "status", "pair", "unpair", "listTabs", "activateTab", "observe", "act", "cancel", "poll", "complete", "taskControl", "acceptanceSubmit", "acceptanceStatus", "acceptanceCancel", "acceptanceBridgeStatus", "acceptanceReconnect"]
    private static func requestID(_ data: Data) -> String? { ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["id"] as? String }
    private static func decode(_ data: Data) throws -> NativeBridgeRequest {
        func bad() -> BridgeValidationError { .init(code: "invalid_request", message: "Invalid request schema.") }
        guard data.count <= 1_048_576, let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["version"] as? Int, version == 1, let id = obj["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let method = obj["method"] as? String, methods.contains(method), let payload = obj["payload"] as? [String: Any] else { throw bad() }
        var keys: Set<String>
        switch method {
        case "hello": keys = ["clientID"]
        case "status", "unpair", "poll", "listTabs": keys = ["clientID"]
        case "pair": keys = ["clientID", "code"]
        case "activateTab": keys = ["clientID", "tabId"]
        case "observe":
            let allowed: Set<String> = ["clientID", "tabId", "query", "extensionVersion"]
            guard Set(payload.keys).isSubset(of: allowed) else { throw bad() }
            keys = Set(payload.keys)
        case "act":
            let allowed: Set<String> = ["clientID", "tabId", "documentToken", "observationToken", "action", "extensionVersion"]
            guard Set(payload.keys).isSubset(of: allowed) else { throw bad() }
            keys = Set(payload.keys)
        case "cancel": keys = ["clientID", "taskId"]
        case "complete": keys = payload["ok"] as? Bool == true ? ["clientID", "taskId", "commandId", "ok", "result"] : ["clientID", "taskId", "commandId", "ok", "error"]
        case "taskControl": keys = ["clientID", "taskId", "action"]
        case "acceptanceSubmit":
            keys = ["clientID", "token", "origin", "objective", "startPaused"]
            if let cancel = payload["cancelAfterFirstAction"] {
                guard cancel as? Bool != nil else { throw bad() }
                keys.insert("cancelAfterFirstAction")
            }
        case "acceptanceStatus", "acceptanceCancel": keys = ["clientID", "token", "taskId"]
        case "acceptanceBridgeStatus", "acceptanceReconnect": keys = ["clientID", "token"]
        default: throw bad()
        }
        if let rawVersion = payload["extensionVersion"] {
            guard let extensionVersion = rawVersion as? String, extensionVersion.utf8.count <= 16,
                  extensionVersion.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { throw bad() }
            keys.insert("extensionVersion")
        }
        if method == "observe" { guard Set(payload.keys).isSubset(of: keys) else { throw bad() } }
        else { guard Set(payload.keys) == keys else { throw bad() } }
        func str(_ key: String, _ limit: Int) -> String? { guard let s = payload[key] as? String, s.utf8.count <= limit else { return nil }; return s }
        guard let client = str("clientID", 32), client.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil else { throw bad() }
        switch method {
        case "pair": guard let s = str("code", 128), s.utf8.count >= 8 else { throw bad() }
        case "activateTab": guard validTabID(payload["tabId"]) else { throw bad() }
        case "observe": guard payload["tabId"] == nil || validTabID(payload["tabId"]), payload["query"] == nil || str("query", 512) != nil else { throw bad() }
        case "act":
            guard validTabID(payload["tabId"]), let token = str("documentToken", 80), !token.isEmpty,
                  let observationToken = str("observationToken", 80), !observationToken.isEmpty,
                  let action = payload["action"] as? [String: Any],
                  Set(action.keys).isSubset(of: ["action", "targetId", "targetRole", "targetLabel", "value"]),
                  let verb = action["action"] as? String, ["click", "scroll", "fill", "select", "key"].contains(verb),
                  let target = action["targetId"] as? String,
                  let targetRole = action["targetRole"] as? String, !targetRole.isEmpty, targetRole.utf8.count <= 40,
                  let targetLabel = action["targetLabel"] as? String, targetLabel.utf8.count <= 180,
                  (verb == "scroll" && target == "__page__" || verb == "key" && target == "__active__" || verb != "key" && target.range(of: #"^d\d{1,5}$"#, options: .regularExpression) != nil),
                  action["value"] == nil || ((action["value"] as? String)?.utf8.count ?? 4097) <= 4096 else { throw bad() }
        case "cancel": guard let t = str("taskId", 128), !t.isEmpty else { throw bad() }
        case "complete":
            guard let t = str("taskId", 128), !t.isEmpty, let c = str("commandId", 128), !c.isEmpty,
                  payload["ok"] as? Bool != nil else { throw bad() }
            if payload["ok"] as? Bool == true {
                guard let result = payload["result"], NativeBridgeJSON.parse(result) != nil else { throw bad() }
            } else {
                guard let error = payload["error"], NativeBridgeJSON.parse(error) != nil else { throw bad() }
            }
        case "taskControl":
            guard let t = str("taskId", 128), !t.isEmpty, let a = str("action", 16), ["cancel", "pause", "resume"].contains(a) else { throw bad() }
        case "acceptanceSubmit":
            guard str("token", 64)?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
                  payload["origin"] as? String == "http://127.0.0.1:18766",
                  payload["startPaused"] as? Bool != nil,
                  let objective = str("objective", 1200), !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !objective.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !["\n", "\r", "\t"].contains(String($0)) }) else { throw bad() }
        case "acceptanceStatus", "acceptanceCancel":
            guard str("token", 64)?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
                  let taskID = str("taskId", 96), taskID.range(of: #"^task_[a-zA-Z0-9_-]{1,80}$"#, options: .regularExpression) != nil else { throw bad() }
        case "acceptanceBridgeStatus", "acceptanceReconnect":
            guard str("token", 64)?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else { throw bad() }
        default: break
        }
        let clientID = payload["clientID"] as? String ?? ""
        return NativeBridgeRequest(id: id, clientID: clientID, method: method, payload: payload)
    }

    private static func validTabID(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        let d = n.doubleValue
        return d.isFinite && d.rounded(.towardZero) == d && d >= 0 && d <= Double(Int32.max)
    }
}
