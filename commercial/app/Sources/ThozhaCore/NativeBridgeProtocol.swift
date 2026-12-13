import Foundation

/// Validated request passed from the local Native Messaging transport to the app.
public struct NativeBridgeRequest: @unchecked Sendable {
    public let id: String
    public let method: String
    public let payload: [String: Any]
}

public struct NativeBridgeReply: Codable, Sendable {
    public let version: Int
    public let id: String
    public let ok: Bool
    public let result: [String: String]?
    public let error: String?
    public init(id: String, result: [String: String]) {
        version = 1; self.id = id; ok = true; self.result = result; error = nil
    }
    public init(id: String, error: String) {
        version = 1; self.id = id; ok = false; result = nil; self.error = error
    }
}

/// App-owned authorization and dispatch boundary. Pairing never defaults to
/// true: callers supply an explicit pairing verifier and persisted state.
public final class NativeBridgeProtocol: @unchecked Sendable {
    public typealias PairingVerifier = @Sendable (_ oneTimeCode: String) -> Bool
    public typealias PairedState = @Sendable () -> Bool
    public typealias Unpair = @Sendable () -> Void
    public typealias Operation = @Sendable (_ request: NativeBridgeRequest) -> [String: String]?

    private let pairingVerifier: PairingVerifier
    private let pairedState: PairedState
    private let unpair: Unpair
    private let operation: Operation
    public init(pairingVerifier: @escaping PairingVerifier = { _ in false },
                pairedState: @escaping PairedState = { false },
                unpair: @escaping Unpair = {},
                operation: @escaping Operation = { _ in nil }) {
        self.pairingVerifier = pairingVerifier; self.pairedState = pairedState
        self.unpair = unpair; self.operation = operation
    }

    public func handle(_ data: Data) -> Data {
        let id = Self.requestID(data) ?? ""
        do {
            let request = try Self.decode(data)
            let reply: NativeBridgeReply
            switch request.method {
            case "hello":
                reply = NativeBridgeReply(id: request.id, result: ["protocol": "1", "paired": pairedState() ? "true" : "false"])
            case "status":
                reply = NativeBridgeReply(id: request.id, result: ["paired": pairedState() ? "true" : "false", "native": "ready"])
            case "pair":
                guard !pairedState(), let code = request.payload["code"] as? String, pairingVerifier(code) else {
                    reply = NativeBridgeReply(id: request.id, error: "pairing_rejected"); break
                }
                reply = NativeBridgeReply(id: request.id, result: ["paired": "true"])
            case "unpair":
                unpair(); reply = NativeBridgeReply(id: request.id, result: ["paired": "false"])
            default:
                guard pairedState() else { reply = NativeBridgeReply(id: request.id, error: "not_paired"); break }
                if let result = operation(request) { reply = NativeBridgeReply(id: request.id, result: result) }
                else { reply = NativeBridgeReply(id: request.id, error: "unsupported_operation") }
            }
            return (try? JSONEncoder().encode(reply)) ?? Data()
        } catch let error as BridgeValidationError {
            return (try? JSONEncoder().encode(NativeBridgeReply(id: id, error: error.code))) ?? Data()
        } catch {
            return (try? JSONEncoder().encode(NativeBridgeReply(id: id, error: "invalid_request"))) ?? Data()
        }
    }

    private enum BridgeValidationError: Error { case invalid
        var code: String { "invalid_request" }
    }
    private static let methods: Set<String> = ["hello", "status", "pair", "unpair", "listTabs", "activateTab", "observe", "act", "cancel"]

    private static func requestID(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["id"] as? String
    }
    private static func decode(_ data: Data) throws -> NativeBridgeRequest {
        guard data.count <= 1_048_576,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["version"] as? Int, version == 1,
              let id = obj["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let method = obj["method"] as? String, methods.contains(method),
              let payload = obj["payload"] as? [String: Any] else { throw BridgeValidationError.invalid }
        let allowed: Set<String>
        switch method {
        case "hello", "status", "unpair", "listTabs": allowed = []
        case "pair": allowed = ["code"]
        case "activateTab": allowed = ["tabId"]
        case "observe": allowed = Set(payload.keys).contains("query") ? ["tabId", "query"] : ["tabId"]
        case "act": allowed = ["tabId", "action", "targetId", "value"]
        case "cancel": allowed = ["taskId"]
        default: throw BridgeValidationError.invalid
        }
        guard Set(payload.keys) == allowed else { throw BridgeValidationError.invalid }
        func string(_ key: String, limit: Int) -> String? {
            guard let value = payload[key] as? String, value.utf8.count <= limit else { return nil }; return value
        }
        switch method {
        case "pair": guard let code = string("code", limit: 128), code.utf8.count >= 8 else { throw BridgeValidationError.invalid }
        case "activateTab": guard let tab = string("tabId", limit: 128), !tab.isEmpty else { throw BridgeValidationError.invalid }
        case "observe":
            guard let tab = string("tabId", limit: 128), !tab.isEmpty,
                  payload["query"] == nil || string("query", limit: 512) != nil else { throw BridgeValidationError.invalid }
        case "act":
            guard let tab = string("tabId", limit: 128), !tab.isEmpty,
                  let action = string("action", limit: 32), ["click", "scroll", "fill", "select", "navigate"].contains(action),
                  string("targetId", limit: 256) != nil, string("value", limit: 4096) != nil else { throw BridgeValidationError.invalid }
        case "cancel": guard let task = string("taskId", limit: 128), !task.isEmpty else { throw BridgeValidationError.invalid }
        default: break
        }
        return NativeBridgeRequest(id: id, method: method, payload: payload)
    }
}
