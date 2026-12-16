import Foundation

/// Single source of truth for whether the assistant may use a browser tab.
/// Thozha owns its browser: after one onboarding consent, access is browser-wide, with optional per-site
/// exclusions. Private tabs are controlled separately and never shared. Page content can never change this
/// policy: it is only mutated by explicit user action in the native UI.
public struct BrowserAccessPolicy: Codable, Equatable, Sendable {
    public var browserWide: Bool = false          // set by the one-time onboarding consent
    public var consentedAt: Date? = nil
    public var onboardingAnswered: Bool = false    // the one-time consent question has been shown
    public var excludedHosts: Set<String> = []     // per-site exclusions (win over browser-wide)
    public var allowedHosts: Set<String> = []      // legacy per-site opt-ins, honoured when browser-wide is off
    public var privateTabsAllowed: Bool = false    // reserved: private browsing stays separately controlled (default off)

    public init() {}

    public static func normalize(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    public enum Owner: Sendable { case user, agent }

    /// Core decision. Private tabs are never shared unless the user separately enabled them.
    public func allows(host: String, isPrivate: Bool, owner: Owner) -> Bool {
        if isPrivate { return privateTabsAllowed && owner == .user && !isExcluded(host) }
        if owner == .agent { return true }
        let h = Self.normalize(host)
        if isExcluded(h) { return false }
        if browserWide { return true }
        return allowedHosts.map(Self.normalize).contains(h)
    }

    public func isExcluded(_ host: String) -> Bool {
        let h = Self.normalize(host)
        return excludedHosts.contains { let e = Self.normalize($0); return h == e || h.hasSuffix("." + e) }
    }

    public mutating func grantBrowserWide(now: Date = Date()) { browserWide = true; consentedAt = now }
    /// Immediate revocation of all access.
    public mutating func revokeBrowserWide() { browserWide = false }
    public mutating func setExcluded(_ host: String, _ excluded: Bool) {
        let h = Self.normalize(host); guard !h.isEmpty else { return }
        if excluded { excludedHosts.insert(h) } else { excludedHosts.remove(h) }
    }
    /// Legacy toggle used when browser-wide access is off.
    public mutating func toggleAllowed(_ host: String) {
        let h = Self.normalize(host); guard !h.isEmpty else { return }
        if allowedHosts.contains(h) { allowedHosts.remove(h) } else { allowedHosts.insert(h) }
    }

    /// Why access is unavailable, for an accurate (not "ask the user to tap the shield") message.
    public func denialReason(host: String, isPrivate: Bool) -> String {
        if isPrivate { return "Private tabs are never shared." }
        if isExcluded(host) { return "The user excluded \(host) from assistant access." }
        return "Browser access for the assistant is not enabled yet; the user can turn it on in Browser settings."
    }
}
