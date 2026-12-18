import Foundation

// Computer capability discovery: what is actually available right now (permissions, providers,
// interaction methods per app) learned from real evidence. Planning consults it so unavailable
// functionality is not retried, and blocked capabilities produce an honest explanation.

public enum ComputerPermission: String, Codable, Sendable, CaseIterable {
    case accessibility, screenRecording, automation, microphone
}

public struct ComputerCapabilitySnapshot: Equatable, Sendable {
    public var permissions: [ComputerPermission: Bool]
    public var providers: [String]               // configured planning providers, in failover order
    public var installedApps: Set<String>
    public init(permissions: [ComputerPermission: Bool], providers: [String], installedApps: Set<String> = []) {
        self.permissions = permissions; self.providers = providers; self.installedApps = installedApps
    }
    public func granted(_ p: ComputerPermission) -> Bool { permissions[p] == true }
}

/// Thread-safe registry. Per-app method knowledge is discovered from observations and failures,
/// never assumed from a hardcoded app list.
public final class ComputerCapabilityRegistry: @unchecked Sendable {
    public struct AppProfile: Equatable, Sendable {
        public var hasMenus = false
        public var axControls = 0
        public var sparseAX = false
        /// Methods proven unavailable in this app this session (e.g. menu missing, AX rejected).
        public var unavailable: Set<InteractionMethod> = []
        public var lastSeen = Date.distantPast
    }

    private let lock = NSLock()
    private var snapshot: ComputerCapabilitySnapshot
    private var apps: [String: AppProfile] = [:]

    public init(_ s: ComputerCapabilitySnapshot) { snapshot = s }

    public func update(_ s: ComputerCapabilitySnapshot) { lock.withLock { snapshot = s } }
    public var current: ComputerCapabilitySnapshot { lock.withLock { snapshot } }

    public func learn(from o: Observation) {
        guard !o.app.isEmpty, !o.ownedByAssistant else { return }
        lock.withLock {
            var p = apps[o.app.lowercased()] ?? AppProfile()
            p.hasMenus = p.hasMenus || !o.menus.isEmpty
            p.axControls = o.elements.filter { $0.role != OCRAugmentedEnvironment.role && !$0.label.isEmpty }.count
            p.sparseAX = OCRAugmentedEnvironment.isSparse(o, threshold: 4)
            p.lastSeen = Date()
            apps[o.app.lowercased()] = p
        }
    }

    public func markUnavailable(_ m: InteractionMethod, app: String) {
        lock.withLock { var p = apps[app.lowercased()] ?? AppProfile(); p.unavailable.insert(m); apps[app.lowercased()] = p }
    }

    public func profile(_ app: String) -> AppProfile? { lock.withLock { apps[app.lowercased()] } }

    /// Ordered interaction methods worth trying for `app`, given permissions and discovered evidence.
    public func methods(for app: String) -> [InteractionMethod] {
        lock.withLock {
            guard snapshot.granted(.accessibility) else { return [] }
            let p = apps[app.lowercased()] ?? AppProfile()
            var out: [InteractionMethod] = [.accessibility, .rebind]
            if p.hasMenus { out.append(.menu) }
            if snapshot.granted(.screenRecording) { out.append(.visual) }
            return out.filter { !p.unavailable.contains($0) }
        }
    }

    /// nil when native control can proceed; otherwise a user-facing reason with the legitimate alternative.
    public func blocker(for app: String?) -> String? {
        let s = current
        if !s.granted(.accessibility) {
            return "Accessibility permission is not granted, so I can't operate apps. Open System Settings › Privacy & Security › Accessibility to allow Thozha."
        }
        if let app, !s.installedApps.isEmpty,
           !s.installedApps.contains(where: { FailureDiagnoser.sameApp($0, app) }) {
            return "I couldn't find an app named \(app) on this Mac."
        }
        if s.providers.isEmpty {
            return "No planning provider is configured, so I can only run reviewed workflows and local commands."
        }
        return nil
    }

    /// Short planner context so the model chooses only methods that exist here.
    public func plannerContext(for app: String) -> String {
        let m = methods(for: app).map(\.rawValue)
        let p = profile(app)
        var line = "Available interaction methods in \(app): \(m.isEmpty ? "none" : m.joined(separator: ", "))."
        if p?.hasMenus == true { line += " The app has a menu bar; menu commands and keyboard shortcuts are valid alternatives." }
        if p?.sparseAX == true { line += " Its Accessibility tree is sparse; on-device OCR text is context only." }
        return line
    }
}
