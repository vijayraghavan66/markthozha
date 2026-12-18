import Foundation

/// Production perception layer: decorates any DesktopEnvironment so that when the
/// Accessibility tree is sparse or truncated (canvas apps, custom-drawn controls,
/// Electron/game UIs), on-device OCR text is added to the observation.
///
/// Safety contract:
/// - OCR elements use role "ocrtext". They are visible to the planner as context but are
///   deliberately excluded from `value:` facts, so OCR can never satisfy a postcondition
///   (no false success from a misread).
/// - OCR elements cannot be pressed through Accessibility; `perform` throws so the engine's
///   existing visual-recovery path (fresh capture + grounding + hit-test) handles them.
/// - The OCR source is injected; the core never captures pixels itself.
public final class OCRAugmentedEnvironment: DesktopEnvironment, @unchecked Sendable {
    public typealias OCRSource = @Sendable (_ app: String) async -> [OCRGrounding.Line]
    public static let role = "ocrtext"

    let base: DesktopEnvironment
    let ocr: OCRSource
    let sparseThreshold: Int
    let maxLines: Int
    private let lock = NSLock()
    private var _ocrCalls = 0
    public var ocrCalls: Int { lock.lock(); defer { lock.unlock() }; return _ocrCalls }

    public init(base: DesktopEnvironment, sparseThreshold: Int = 4, maxLines: Int = 60, ocr: @escaping OCRSource) {
        self.base = base; self.ocr = ocr; self.sparseThreshold = sparseThreshold; self.maxLines = maxLines
    }

    /// Sparse = few labelled, actionable elements, or the AX walk hit its budget.
    public static func isSparse(_ obs: Observation, threshold: Int) -> Bool {
        if obs.truncated { return true }
        let labelled = obs.elements.filter { !$0.label.trimmingCharacters(in: .whitespaces).isEmpty && $0.role != role }
        return labelled.count < threshold
    }

    /// Merge OCR lines that AX does not already expose; deterministic ids; bounded.
    public static func merge(_ obs: Observation, lines: [OCRGrounding.Line], maxLines: Int) -> Observation {
        let known = Set(obs.elements.map { OCRGrounding.norm($0.label) })
        var seen = Set<String>()
        var added: [UIElement] = []
        for l in lines where l.confidence >= 0.5 && l.box.count == 4 {
            let n = OCRGrounding.norm(l.text)
            guard n.count >= 2, !known.contains(n), seen.insert(n).inserted else { continue }
            added.append(UIElement(id: "ocr-\(added.count)", role: role, label: String(l.text.prefix(120)),
                                   enabled: false, frame: [l.box[1], l.box[0], l.box[3] - l.box[1], l.box[2] - l.box[0]]))
            if added.count >= maxLines { break }
        }
        guard !added.isEmpty else { return obs }
        var o = obs
        o.elements += added
        return o
    }

    private func countCall() { lock.withLock { _ocrCalls += 1 } }

    public func activate(app: String) async -> Bool { await base.activate(app: app) }

    public func observe(app: String?) async throws -> Observation {
        let obs = try await base.observe(app: app)
        guard !obs.ownedByAssistant, obs.appTerminated != true, !obs.app.isEmpty,
              Self.isSparse(obs, threshold: sparseThreshold) else { return obs }
        countCall()
        let lines = await ocr(obs.app)
        return Self.merge(obs, lines: lines, maxLines: maxLines)
    }

    public func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        if element?.role == Self.role {
            throw NSError(domain: "ThozhaOCR", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "OCR text is not an Accessibility control; use visual grounding to act on it."])
        }
        return try await base.perform(step, on: element, in: obs)
    }
}
