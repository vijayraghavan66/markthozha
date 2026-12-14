import Foundation

/// Shared native-side browser exclusion policy used by desktop snapshots and
/// the browser-extension execution adapter before any page observation reaches a planner.
public enum BrowserPrivacyPolicy {
    public static let defaultSensitiveDomains = [
        "bank", "paypal", "stripe", "1password", "bitwarden", "lastpass", "okta", "onelogin",
        "accounts.google", "mail.google", "outlook.office", "login", "signin", "auth", "sso", "vault",
        "zoho", "slack", "atlassian", "jira", "confluence", "gitlab", "sharepoint", "workday",
        "health", "patient", "localhost", "127.0.0.1", "internal", "corp", "local", "intranet"
    ]
    private static let sensitiveHostPrefixes = [
        "bank", "paypal", "stripe", "1password", "bitwarden", "lastpass", "okta", "onelogin",
        "login", "signin", "auth", "sso", "vault", "zoho", "slack", "atlassian", "jira",
        "confluence", "gitlab", "sharepoint", "workday", "health", "patient", "intranet"
    ]
    private static let sensitiveHostSequences = ["accounts.google.com", "mail.google.com", "outlook.office.com", "outlook.office365.com"]
    private static let sensitiveHostSuffixes = ["internal", "corp", "local"]
    private static let sensitiveTitlePattern = #"\b(password|sign\s+in|log\s+in|bank)\b"#

    public static var userExcludedDomains: [String] {
        UserDefaults.standard.stringArray(forKey: "privacy.excludedDomains") ?? []
    }

    public static func isSensitive(url: String, title: String) -> Bool {
        isSensitive(url: url, title: title, excludedDomains: userExcludedDomains)
    }

    /// Match privacy exclusions against parsed host boundaries. Malformed and
    /// non-web URLs fail closed; URL path/title markers remain separate rules.
    public static func isSensitive(url: String, title: String, excludedDomains: [String]) -> Bool {
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let rawHost = components.host?.lowercased() else { return true }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        let labels = host.split(separator: ".").map(String.init)
        if labels.contains(where: { label in sensitiveHostPrefixes.contains(where: label.hasPrefix) }) { return true }
        if sensitiveHostSequences.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if sensitiveHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" { return true }
        if host == "github.com" && (components.path == "/orgs" || components.path.hasPrefix("/orgs/")) { return true }
        if title.range(of: sensitiveTitlePattern, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return excludedDomains.contains { domain in
            guard let excludedHost = normalizedDomain(domain) else { return false }
            return host == excludedHost || host.hasSuffix("." + excludedHost)
        }
    }

    private static func normalizedDomain(_ value: String) -> String? {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !candidate.isEmpty else { return nil }
        if candidate.hasPrefix("*.") { candidate.removeFirst(2) }
        else if candidate.hasPrefix(".") { candidate.removeFirst() }
        if candidate.contains("://"), let host = URLComponents(string: candidate)?.host { candidate = host.lowercased() }
        else {
            candidate = String(candidate.split(whereSeparator: { "/?#".contains($0) }).first ?? "")
            if let colon = candidate.lastIndex(of: ":"), !candidate.contains("]") { candidate = String(candidate[..<colon]) }
        }
        while candidate.hasSuffix(".") { candidate.removeLast() }
        return candidate.isEmpty ? nil : candidate
    }
}
