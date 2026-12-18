import Foundation

/// Deterministic, on-device text grounding used when no vision model is available
/// (no key, rate-limited, or the model declined). Pure matching: the caller supplies
/// Vision OCR lines; nothing here captures or transmits pixels.
public enum OCRGrounding {
    public struct Line: Equatable, Sendable {
        public var text: String
        /// [ymin, xmin, ymax, xmax] normalised 0-1000, origin top-left (same as the vision model's box_2d).
        public var box: [Double]
        public var confidence: Float
        public init(text: String, box: [Double], confidence: Float) { self.text = text; self.box = box; self.confidence = confidence }
    }

    static func norm(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined().split(separator: " ").joined(separator: " ")
    }

    /// Returns the single best matching line, or nil when absent or ambiguous.
    /// Exact text beats a whole-word containment; ties at the best rank are ambiguous.
    public static func match(_ target: String, in lines: [Line], minConfidence: Float = 0.4) -> Line? {
        let t = norm(target)
        guard !t.isEmpty else { return nil }
        func rank(_ l: Line) -> Int? {
            guard l.confidence >= minConfidence, l.box.count == 4 else { return nil }
            let n = norm(l.text)
            if n == t { return 2 }
            let words = " \(n) "
            if words.contains(" \(t) "), n.count <= t.count * 3 { return 1 }
            return nil
        }
        let ranked = lines.compactMap { l in rank(l).map { (l, $0) } }
        guard let best = ranked.map(\.1).max() else { return nil }
        let top = ranked.filter { $0.1 == best }
        return top.count == 1 ? top[0].0 : nil
    }
}
