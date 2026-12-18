import Foundation

/// Unified, independent file-evidence verification used for completion and recovery decisions.
/// Planner confidence, dispatch success, OCR and screenshots are never inputs.
public struct FileExpectation: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case any
        case exactly(String)          // trimmed-whitespace equality
        case contains([String])
        case notContains([String])
        case endsWith(String)
    }
    public var path: String
    public var content: Content
    public var mustBeModifiedAfter: Date?
    public var mustBeAbsent: Bool
    public init(path: String, content: Content = .any, mustBeModifiedAfter: Date? = nil, mustBeAbsent: Bool = false) {
        self.path = path; self.content = content; self.mustBeModifiedAfter = mustBeModifiedAfter; self.mustBeAbsent = mustBeAbsent
    }
}

public struct FileEvidence: Equatable, Sendable {
    public var outcome: VerifiedOutcome
    /// Content-free audit note (size, mtime relation, match kind) — never file contents.
    public var note: String
}

public enum FileEvidenceVerifier {
    public static let maxBytes = 4_000_000

    public static func verify(_ e: FileExpectation, baseline: Data? = nil, fm: FileManager = .default) -> FileEvidence {
        let path = NSString(string: e.path).expandingTildeInPath
        let exists = fm.fileExists(atPath: path)
        if e.mustBeAbsent {
            return exists ? .init(outcome: .verifiedFailure, note: "still present") : .init(outcome: .verifiedSuccess, note: "absent")
        }
        guard exists, let attrs = try? fm.attributesOfItem(atPath: path) else {
            return .init(outcome: .verifiedFailure, note: "missing")
        }
        let size = (attrs[.size] as? Int) ?? 0
        if let since = e.mustBeModifiedAfter {
            guard let m = attrs[.modificationDate] as? Date, m >= since else {
                return .init(outcome: .contradicted, note: "exists but was not written during this task")
            }
        }
        if case .any = e.content, baseline == nil { return .init(outcome: .verifiedSuccess, note: "exists, \(size) bytes") }
        guard size <= maxBytes, let data = fm.contents(atPath: path) else {
            return .init(outcome: .unknown, note: "too large or unreadable (\(size) bytes)")
        }
        if let baseline, baseline == data { return .init(outcome: .contradicted, note: "bytes unchanged from before the task") }
        if case .any = e.content { return .init(outcome: .verifiedSuccess, note: "changed, \(size) bytes") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return .init(outcome: .unknown, note: "not plain text; content cannot be checked directly")
        }
        let ok: Bool
        let kind: String
        switch e.content {
        case .any: ok = true; kind = "any"
        case .exactly(let s): ok = text.trimmingCharacters(in: .whitespacesAndNewlines) == s.trimmingCharacters(in: .whitespacesAndNewlines); kind = "exact"
        case .contains(let xs): ok = xs.allSatisfy { text.contains($0) }; kind = "contains \(xs.count)"
        case .notContains(let xs): ok = !xs.contains { text.contains($0) }; kind = "excludes \(xs.count)"
        case .endsWith(let s): ok = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(s); kind = "suffix"
        }
        return .init(outcome: ok ? .verifiedSuccess : .verifiedFailure, note: "\(kind) \(ok ? "matched" : "did not match"), \(size) bytes")
    }

    /// All expectations must hold. Any contradiction or failure dominates; unknown blocks success.
    public static func verifyAll(_ es: [FileExpectation], baselines: [String: Data] = [:]) -> FileEvidence {
        var notes: [String] = []
        var worst: VerifiedOutcome = .verifiedSuccess
        for e in es {
            let r = verify(e, baseline: baselines[NSString(string: e.path).expandingTildeInPath])
            notes.append("\((e.path as NSString).lastPathComponent): \(r.note)")
            switch (worst, r.outcome) {
            case (_, .verifiedFailure): worst = .verifiedFailure
            case (.verifiedSuccess, .contradicted), (.unknown, .contradicted): worst = .contradicted
            case (.verifiedSuccess, .unknown): worst = .unknown
            default: break
            }
        }
        return .init(outcome: es.isEmpty ? .unknown : worst, note: notes.joined(separator: "; "))
    }

    /// Before re-attempting a possibly-delivered consequential file action, check whether its effect
    /// already exists. Returns true when retrying could duplicate an effect that already happened.
    public static func effectAlreadyPresent(_ e: FileExpectation) -> Bool {
        verify(e).outcome == .verifiedSuccess
    }
}
