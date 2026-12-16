import Foundation
import CThozhaCore

/// Bridge to the cross-platform Rust shared core (`commercial/core-rs`, protocol v1).
/// Authorization, privacy boundary, routing, path confinement and redaction decisions are made
/// there; Swift types are thin adapters so macOS and Windows share one source of truth.
public enum SharedCore {
    public static let expectedProtocol: UInt32 = 1
    public static var protocolVersion: UInt32 { thozha_core_protocol_version() }

    /// One JSON request/response round trip. Fails closed on any transport or decode error.
    @discardableResult public static func call(_ request: [String: Any]) -> [String: Any] {
        var req = request; req["v"] = Int(expectedProtocol)
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let text = String(data: data, encoding: .utf8) else { return ["ok": false, "error": "encode"] }
        guard let raw = text.withCString({ thozha_core_call($0) }) else { return ["ok": false, "error": "null"] }
        defer { thozha_core_free(raw) }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8))) as? [String: Any] else {
            return ["ok": false, "error": "decode"]
        }
        return obj
    }

    static func originKey(_ o: ActionDescriptor.Origin) -> String { o.rawValue }
    static func actionJSON(_ a: ActionDescriptor) -> [String: Any] {
        ["verb": a.verb, "targetLabel": a.targetLabel, "app": a.app, "origin": originKey(a.origin)]
    }
    static func decision(_ r: [String: Any]) -> Decision {
        guard r["ok"] as? Bool == true else { return .deny("Shared core unavailable: \(r["error"] ?? "unknown")") }
        switch r["verdict"] as? String {
        case "allow": return .allow
        case "needsApproval": return .needsApproval(r["why"] as? String ?? "needs approval")
        default: return .deny(r["why"] as? String ?? "denied")
        }
    }

    public static func decide(_ a: ActionDescriptor, approvedOnce: Bool) -> Decision {
        // `gate` with an on-device text payload and no stop is exactly the policy decision.
        gate(a, mode: .cloud, destination: .onDevice, payload: .text, stopped: false, approvedOnce: approvedOnce)
    }

    public static func gate(_ a: ActionDescriptor, mode: OperatingMode, destination: DataDestination, payload: PayloadKind,
                            stopped: Bool, approvedOnce: Bool) -> Decision {
        decision(call(["op": "gate", "action": actionJSON(a), "mode": mode.rawValue, "destination": destination.rawValue,
                       "payload": payload.rawValue, "stopped": stopped, "approvedOnce": approvedOnce]))
    }

    public static func permits(_ mode: OperatingMode, _ d: DataDestination, _ p: PayloadKind) -> Bool {
        call(["op": "permits", "mode": mode.rawValue, "destination": d.rawValue, "payload": p.rawValue])["permits"] as? Bool ?? false
    }

    /// Resolves symlinks and `..`; returns the real path only if it stays inside `roots`.
    public static func confine(_ path: String, roots: [URL]) -> Result<URL, ConfinementError> {
        let r = call(["op": "confine", "path": path, "roots": roots.map(\.path)])
        if r["allowed"] as? Bool == true, let p = r["path"] as? String { return .success(URL(fileURLWithPath: p)) }
        return .failure(ConfinementError(reason: r["why"] as? String ?? (r["error"] as? String ?? "refused")))
    }
    public struct ConfinementError: Error, Equatable { public let reason: String }

    public static func redact(_ s: String, forUser: Bool) -> String {
        call(["op": "redact", "text": s, "forUser": forUser])["text"] as? String ?? "[redacted]"
    }
    public static func scrub(_ s: String) -> String { call(["op": "scrub", "text": s])["text"] as? String ?? "[redacted]" }
    public static func looksLikeInjection(_ s: String) -> Bool { call(["op": "injection", "text": s])["suspicious"] as? Bool ?? true }

    public static func recommendedConcurrency(physicalGB: Double, freeGB: Double, thermal: Int) -> Int {
        call(["op": "concurrency", "physicalGB": physicalGB, "freeGB": freeGB, "thermal": thermal])["workers"] as? Int ?? 1
    }

    public static func route(_ intent: StepIntent, env: EngineEnvironment, history: [ExecutionEngine: EngineTrackRecord],
                             exclude: Set<ExecutionEngine>) -> RoutingDecision {
        let envJSON: [String: Any] = [
            "mode": env.mode.rawValue, "accessibilityGranted": env.accessibilityGranted,
            "screenRecordingGranted": env.screenRecordingGranted, "browserCompanionConnected": env.browserCompanionConnected,
            "localRuntimeAvailable": env.localRuntimeAvailable, "localGrounderAvailable": env.localGrounderAvailable,
            "cloudReasoningAvailable": env.cloudReasoningAvailable, "codexAvailable": env.codexAvailable,
            "mcpToolCount": env.mcpToolNames.count, "freeMemoryGB": env.freeMemoryGB]
        let r = call(["op": "route", "intent": ["kind": intent.kind.rawValue, "isWebPage": intent.isWebPage,
                                              "sensitive": intent.sensitivity == .sensitive],
                      "env": envJSON,
                      "history": Dictionary(uniqueKeysWithValues: history.map { ($0.key.coreName, ["successes": $0.value.successes, "failures": $0.value.failures]) }),
                      "exclude": exclude.map(\.coreName)])
        guard r["ok"] as? Bool == true else { return .blocked("Shared core routing failed: \(r["error"] ?? "unknown")") }
        if r["decision"] as? String == "blocked" { return .blocked(r["why"] as? String ?? "blocked") }
        let cands = (r["candidates"] as? [[String: Any]] ?? []).compactMap { c -> EngineCandidate? in
            guard let n = c["engine"] as? String, let e = ExecutionEngine(coreName: n) else { return nil }
            return EngineCandidate(engine: e, score: c["score"] as? Double ?? 0, reason: c["reason"] as? String ?? "")
        }
        return cands.isEmpty ? .blocked("No engine available.") : .plan(cands)
    }
}

extension ExecutionEngine {
    /// Core wire name (serde camelCase). Only `directAPI` differs from the Swift raw value.
    var coreName: String { self == .directAPI ? "directApi" : rawValue }
    init?(coreName: String) { self.init(rawValue: coreName == "directApi" ? "directAPI" : coreName) }
}
