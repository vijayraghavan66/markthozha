import Foundation

/// Resolves descriptive references ("the rose gold one", "the one with 16 GB RAM", "the cheapest one")
/// against candidate list items, and verifies that a destination page matches the requested descriptor.
/// Generic: no product category, site or colour is hardcoded beyond a list of multi-word colour names
/// that must match as whole phrases (so "rose gold" never matches "rose" or "gold" alone, nor pink/peach).
public enum BrowserEntityMatcher {
    public struct Candidate: Equatable { public let id: String; public let label: String
        public init(id: String, label: String) { self.id = id; self.label = label } }

    public enum Outcome: Equatable {
        case match(Candidate, basis: String)
        case ambiguous([Candidate])
        case none(String)
    }

    /// Words that carry no identifying meaning in a reference.
    static let filler: Set<String> = ["the", "a", "an", "one", "ones", "that", "this", "it", "open", "click", "show", "me", "please",
        "with", "in", "of", "for", "and", "i", "want", "need", "like", "colour", "color", "coloured", "colored", "product", "item",
        "result", "link", "video", "article", "option", "listing", "choose", "pick", "select", "go", "to", "on", "which", "has", "is", "thing"]
    /// Multi-word colours: must appear as a contiguous phrase; component words alone do not match.
    static let compoundColours = ["rose gold", "rose pink", "navy blue", "dark blue", "light blue", "sky blue", "royal blue", "dark green",
        "olive green", "bottle green", "sea green", "mint green", "off white", "dark grey", "light grey", "space grey", "space gray",
        "wine red", "dusty pink", "baby pink", "hot pink", "lemon yellow", "mustard yellow", "champagne gold", "antique gold"]

    public static func normalize(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Descriptor terms from the reference: compound phrases kept whole, numbers glued to units ("16 gb" → "16gb").
    public static func descriptor(_ phrase: String) -> [String] {
        var w = normalize(phrase)
        var out: [String] = []
        var i = 0
        while i < w.count {
            if i + 1 < w.count, compoundColours.contains("\(w[i]) \(w[i+1])") { out.append("\(w[i]) \(w[i+1])"); i += 2; continue }
            if i + 1 < w.count, w[i].allSatisfy(\.isNumber), w[i+1].count <= 3, w[i+1].allSatisfy(\.isLetter), !filler.contains(w[i+1]) {
                out.append(w[i] + w[i+1]); i += 2; continue }
            if !filler.contains(w[i]) { out.append(w[i]) }
            i += 1
        }
        w = out
        return w.filter { !["cheapest", "lowest", "costliest", "expensive", "priciest", "most", "least", "highest", "price", "priced"].contains($0) }
    }

    /// True when every descriptor term appears in the text (compound phrases contiguous, numbers+units glued or spaced).
    public static func matches(_ text: String, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return false }
        let words = normalize(text)
        let joined = " " + words.joined(separator: " ") + " "
        var glued = Set<String>()
        for i in words.indices where i + 1 < words.count && words[i].allSatisfy(\.isNumber) { glued.insert(words[i] + words[i+1]) }
        let wordSet = Set(words)
        return terms.allSatisfy { term in
            if term.contains(" ") { return joined.contains(" \(term) ") }
            if wordSet.contains(term) || glued.contains(term) { return true }
            // simple plural tolerance ("kurtas" ↔ "kurta")
            return wordSet.contains(term + "s") || (term.hasSuffix("s") && wordSet.contains(String(term.dropLast())))
        }
    }

    /// Price in a label (₹, Rs, $, €, £), first occurrence.
    public static func price(_ label: String) -> Double? {
        let pattern = #"(?:₹|rs\.?|inr|\$|€|£)\s*([0-9][0-9,]*(?:\.[0-9]+)?)"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
              let r = Range(m.range(at: 1), in: label) else { return nil }
        return Double(label[r].replacingOccurrences(of: ",", with: ""))
    }

    public static func resolve(_ phrase: String, among items: [Candidate]) -> Outcome {
        let words = Set(normalize(phrase))
        let terms = descriptor(phrase)
        var pool = items
        if !terms.isEmpty {
            pool = items.filter { matches($0.label, terms: terms) }
            if pool.isEmpty {
                return .none("No visible item matches \"\(terms.joined(separator: " "))\". Do not open other items; tell the user and offer to search for it.")
            }
        }
        let cheap = !words.isDisjoint(with: ["cheapest", "lowest", "least"]), dear = !words.isDisjoint(with: ["costliest", "priciest", "expensive", "highest"])
        if cheap || dear {
            let priced = pool.compactMap { c in price(c.label).map { (c, $0) } }
            guard !priced.isEmpty else { return .none("No prices are visible for these items.") }
            let best = cheap ? priced.min { $0.1 < $1.1 }!.1 : priced.max { $0.1 < $1.1 }!.1
            let top = priced.filter { $0.1 == best }.map(\.0)
            return top.count == 1 ? .match(top[0], basis: cheap ? "lowest visible price" : "highest visible price") : .ambiguous(top)
        }
        guard !terms.isEmpty else { return .none("No descriptive words to match.") }
        if pool.count == 1 { return .match(pool[0], basis: "only item matching \(terms.joined(separator: " "))") }
        // Several items share the descriptor: identical labels are the same product shown twice.
        if Set(pool.map { $0.label.lowercased() }).count == 1 { return .match(pool[0], basis: "matching item (\(terms.joined(separator: " ")))") }
        return .ambiguous(Array(pool.prefix(5)))
    }

    public enum Verdict: String { case matches, mismatch, unknown }
    /// Checks a destination page (title/heading text) against the requested descriptor.
    public static func verifyDestination(title: String, descriptor phrase: String) -> Verdict {
        let terms = descriptor(phrase).filter { !["cheapest", "second", "third", "first"].contains($0) }
        guard !terms.isEmpty, !title.isEmpty else { return .unknown }
        if matches(title, terms: terms) { return .matches }
        return .mismatch
    }
}

/// Prevents duplicate navigations (e.g. a voice provider re-issuing a withdrawn tool call).
public final class NavigationDeduper: @unchecked Sendable {
    private var last: (key: String, at: Date)?
    private let lock = NSLock()
    private let window: TimeInterval
    public init(window: TimeInterval = 4) { self.window = window }
    /// Returns true when this navigation should proceed; false if an identical one happened within the window.
    public func shouldNavigate(_ url: String, now: Date = Date()) -> Bool {
        var c = URLComponents(string: url); c?.fragment = nil
        let key = (c?.string ?? url).lowercased()
        return lock.withLock {
            if let l = last, l.key == key, now.timeIntervalSince(l.at) < window { return false }
            last = (key, now); return true
        }
    }
}
