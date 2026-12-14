import Foundation

/// Shared native-side browser exclusion policy used by desktop snapshots and
/// the browser-extension execution adapter before any page observation reaches a planner.
public enum BrowserPrivacyPolicy {
    public static let defaultSensitiveDomains = [
        "bank", "paypal", "stripe.com/dashboard", "1password", "bitwarden", "lastpass",
        "okta", "onelogin", "accounts.google", "login.", "signin", "auth.", "sso.", "vault",
        "mail.google", "outlook.office", "zoho", "slack.com", "atlassian", "jira", "confluence",
        "github.com/orgs", "gitlab", "sharepoint", "workday", "health", "patient", "localhost",
        "127.0.0.1", ".internal", ".corp", ".local", "intranet"
    ]
    public static var userExcludedDomains: [String] {
        UserDefaults.standard.stringArray(forKey: "privacy.excludedDomains") ?? []
    }

    public static func isSensitive(url: String, title: String) -> Bool {
        let value = url.lowercased()
        return (defaultSensitiveDomains + userExcludedDomains.map { $0.lowercased() }).contains { value.contains($0) }
            || ["password", "sign in", "log in", "bank"].contains { title.lowercased().contains($0) }
    }
}
