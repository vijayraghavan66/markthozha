import Foundation

/// P0 privacy: the last filter before any data leaves the machine for an external provider.
/// Applied to every Gemini Live tool response and to observed-state prompt context.
/// - URLs lose query strings, fragments and credentials (tokens, session ids, search terms).
/// - Strings that look like secrets are redacted.
/// - Long free text is bounded.
public enum ProviderBoundary {
    public static let maxString = 4000

    /// `https://user:pw@host/path?q=x#frag` → `https://host/path`.
    public static func sanitizeURL(_ s: String) -> String {
        guard var c = URLComponents(string: s), c.scheme != nil, c.host != nil else { return s }
        c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
        return c.string ?? s
    }

    static let urlPattern = try! NSRegularExpression(pattern: #"\b[a-zA-Z][a-zA-Z0-9+.-]*://[^\s"'<>]+"#)
    static let secretPatterns = [#"\b(sk|pk|rk|ghp|gho|ghs|xox[abp]|AIza)[-_A-Za-z0-9]{16,}"#,
                                 #"(?i)bearer\s+[A-Za-z0-9._~+/=-]{12,}"#,
                                 #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"#,
                                 #"\b(?:\d[ -]?){13,19}\b"#,
                                 #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,}"#]

    /// Strip URL parameters inside free text and redact secret-looking substrings.
    public static func scrub(_ s: String) -> String {
        var out = s
        let ns = out as NSString
        for m in urlPattern.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let u = ns.substring(with: m.range)
            out = (out as NSString).replacingCharacters(in: m.range, with: sanitizeURL(u))
        }
        for p in secretPatterns {
            out = out.replacingOccurrences(of: p, with: "[redacted]", options: .regularExpression)
        }
        if out.count > maxString { out = String(out.prefix(maxString)) + "…[truncated]" }
        return out
    }

    /// Recursively scrub a JSON-like tool result.
    public static func scrub(_ v: Any) -> Any {
        switch v {
        case let s as String: return scrub(s)
        case let d as [String: Any]: return d.mapValues { scrub($0) }
        case let a as [Any]: return a.map { scrub($0) }
        default: return v
        }
    }

    public static func scrubResult(_ d: [String: Any]) -> [String: Any] { d.mapValues { scrub($0) } }
}
