import Foundation

/// General-purpose, language-independent entity resolver for imperfect ASR
/// transcriptions, typos, and approximate entity names (people, chats, apps,
/// files, tabs, video titles, controls).
///
/// Combines Unicode-folded normalization, Damerau-Levenshtein edit similarity,
/// token alignment, and a consonant-class phonetic skeleton so speech errors
/// like "Serviz" -> "Sarvesh" or "Love Byte" -> "Love Bite" resolve cleanly
/// without any hardcoded name tables.
public enum EntityResolver {
    public enum MatchResult: Equatable, Sendable {
        case unique(candidate: String, score: Double)
        case ambiguous(candidates: [String])
        case none
    }

    public static func normalize(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let scalars = folded.unicodeScalars.map { s -> Character in
            CharacterSet.alphanumerics.contains(s) ? Character(s) : " "
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    /// Consonant-class phonetic skeleton for a single token or phrase.
    public static func phoneticKey(_ raw: String) -> String {
        let norm = normalize(raw)
        guard !norm.isEmpty else { return "" }
        let tokens = norm.split(separator: " ").map(String.init)
        return tokens.map(phoneticToken).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func phoneticToken(_ token: String) -> String {
        var s = token
        let digraphs: [(String, String)] = [
            ("ph", "f"), ("sh", "s"), ("ch", "s"), ("zh", "s"),
            ("th", "t"), ("dh", "d"), ("ck", "k"), ("qu", "k"), ("gh", "g"),
        ]
        for (a, b) in digraphs { s = s.replacingOccurrences(of: a, with: b) }
        let chars = Array(s)
        guard !chars.isEmpty else { return "" }
        var out: [Character] = []
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        for (idx, ch) in chars.enumerated() {
            if idx > 0 && vowels.contains(ch) { continue }
            let mapped: Character
            switch ch {
            case "z": mapped = "s"
            case "c", "q": mapped = "k"
            case "w": mapped = "v"
            case "x": mapped = "s"
            default: mapped = ch
            }
            if out.last != mapped { out.append(mapped) }
        }
        return String(out)
    }

    /// Damerau-Levenshtein distance (supports adjacent transpositions).
    public static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        let m = s.count, n = t.count
        if m == 0 { return n }
        if n == 0 { return m }
        var d = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { d[i][0] = i }
        for j in 0...n { d[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                var best = min(d[i - 1][j] + 1, min(d[i][j - 1] + 1, d[i - 1][j - 1] + cost))
                if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] {
                    best = min(best, d[i - 2][j - 2] + cost)
                }
                d[i][j] = best
            }
        }
        return d[m][n]
    }

    public static func editSimilarity(_ a: String, _ b: String) -> Double {
        let maxLen = max(a.count, b.count)
        guard maxLen > 0 else { return a == b ? 1.0 : 0.0 }
        return max(0.0, 1.0 - Double(editDistance(a, b)) / Double(maxLen))
    }

    /// Combined normalized edit + phonetic + token similarity in [0, 1].
    public static func similarity(_ query: String, _ candidate: String) -> Double {
        let q = normalize(query)
        let c = normalize(candidate)
        guard !q.isEmpty, !c.isEmpty else { return 0 }
        if q == c { return 1.0 }

        let direct = editSimilarity(q, c)
        let pq = phoneticKey(q).replacingOccurrences(of: " ", with: "")
        let pc = phoneticKey(c).replacingOccurrences(of: " ", with: "")
        let phonetic = (!pq.isEmpty && !pc.isEmpty) ? editSimilarity(pq, pc) : 0.0

        let qTokens = q.split(separator: " ").map(String.init)
        let cTokens = c.split(separator: " ").map(String.init)
        var tokenScore = 0.0
        if !qTokens.isEmpty && !cTokens.isEmpty {
            let sum = qTokens.reduce(0.0) { acc, qt in
                let pqt = phoneticToken(qt)
                let best = cTokens.map { ct -> Double in
                    let pct = phoneticToken(ct)
                    let e = editSimilarity(qt, ct)
                    let p = (!pqt.isEmpty && !pct.isEmpty) ? editSimilarity(pqt, pct) : 0.0
                    return max(e, p * 0.96)
                }.max() ?? 0.0
                return acc + best
            }
            tokenScore = sum / Double(qTokens.count)
            // Penalize extra unmatched candidate tokens slightly so "Save" beats "Save As"
            let coverage = Double(min(qTokens.count, cTokens.count)) / Double(max(qTokens.count, cTokens.count))
            tokenScore = tokenScore * (0.85 + 0.15 * coverage)
        }

        let containsBonus = (c.contains(q) || q.contains(c)) && min(q.count, c.count) >= 4 ? 0.85 : 0.0
        return max(direct, max(phonetic * 0.96, max(tokenScore, containsBonus)))
    }

    /// Resolves `query` against `candidates`. Refuses to guess when multiple
    /// distinct candidates score closely.
    public static func resolveBest(query: String, candidates: [String],
                                  threshold: Double = 0.72,
                                  ambiguityMargin: Double = 0.08) -> MatchResult {
        let unique = Array(Set(candidates.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
        guard !unique.isEmpty else { return .none }
        let scored = unique.map { ($0, similarity(query, $0)) }
            .filter { $0.1 >= threshold }
            .sorted { ($0.1, -$0.0.count) > ($1.1, -$1.0.count) }
        guard let top = scored.first else { return .none }
        if top.1 >= 0.999 { return .unique(candidate: top.0, score: top.1) }
        let tied = scored.filter { top.1 - $0.1 < ambiguityMargin }
        if tied.count > 1 {
            return .ambiguous(candidates: Array(tied.prefix(5).map(\.0)))
        }
        return .unique(candidate: top.0, score: top.1)
    }
}
