import Foundation
import CryptoKit

/// Spec F-COM. Provider-independent sandbox commerce: configurable products, an
/// authenticated + replay-protected + idempotent webhook consumer, payment state
/// machine, license issuance/renewal/revocation, purchase restoration and device
/// limits. Sandbox only: `CommerceLedger` refuses non-sandbox events. This is a local
/// integration fixture, not acceptance against a real payment provider's sandbox.
public struct Product: Codable, Equatable, Sendable {
    public var id: String; public var plan: Entitlement.Plan
    public var priceMinor: Int; public var currency: String; public var periodDays: Int?; public var maxDevices: Int
    public init(id: String, plan: Entitlement.Plan, priceMinor: Int, currency: String, periodDays: Int?, maxDevices: Int) {
        self.id = id; self.plan = plan; self.priceMinor = priceMinor; self.currency = currency; self.periodDays = periodDays; self.maxDevices = maxDevices
    }
}

public struct PaymentEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case checkoutCompleted, renewed, cancelled, refunded }
    public var id: String; public var kind: Kind; public var customerEmail: String
    public var productID: String; public var subscriptionID: String; public var sandbox: Bool; public var created: Date
}

public enum CommerceError: Error, Equatable, Sendable {
    case badSignature, staleTimestamp, notSandbox, unknownProduct, unknownSubscription, invalidTransition, deviceLimit, noPurchase
}

public enum WebhookAuth {
    /// Header format: "t=<unix>,v1=<hex hmac-sha256(secret, "<t>.<body>")>".
    public static func sign(body: Data, secret: Data, at t: Int) -> String {
        var m = Data("\(t).".utf8); m.append(body)
        let mac = HMAC<SHA256>.authenticationCode(for: m, using: SymmetricKey(data: secret))
        return "t=\(t),v1=" + mac.map { String(format: "%02x", $0) }.joined()
    }
    public static func verify(body: Data, header: String, secret: Data, now: Int, tolerance: Int = 300) throws {
        var t: Int?, v: String?
        for part in header.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            if kv[0] == "t" { t = Int(kv[1]) } else if kv[0] == "v1" { v = kv[1] }
        }
        guard let ts = t, let sig = v, let given = Data(hexString: sig) else { throw CommerceError.badSignature }
        guard abs(now - ts) <= tolerance else { throw CommerceError.staleTimestamp }
        var m = Data("\(ts).".utf8); m.append(body)
        guard HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: m, using: SymmetricKey(data: secret)) else {
            throw CommerceError.badSignature
        }
    }
}

extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var d = Data(capacity: hexString.count / 2); var i = hexString.startIndex
        while i < hexString.endIndex {
            let j = hexString.index(i, offsetBy: 2)
            guard let b = UInt8(hexString[i..<j], radix: 16) else { return nil }
            d.append(b); i = j
        }
        self = d
    }
}

public struct Subscription: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case active, cancelled, refunded }
    public var id: String; public var email: String; public var productID: String
    public var state: State; public var licenseID: String; public var paidThrough: Date?
    public var devices: [String]
}

/// Durable, idempotent ledger (JSON file written atomically).
public final class CommerceLedger: @unchecked Sendable {
    struct Snapshot: Codable { var processed: [String] = []; var subs: [String: Subscription] = [:]; var revoked: [String] = [] }
    let url: URL; let products: [String: Product]; let key: Curve25519.Signing.PrivateKey
    let lock = NSLock(); var s: Snapshot

    public init(url: URL, products: [Product], signingKey: Curve25519.Signing.PrivateKey) {
        self.url = url; self.products = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) }); self.key = signingKey
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        s = (try? Data(contentsOf: url)).flatMap { try? d.decode(Snapshot.self, from: $0) } ?? Snapshot()
    }
    func save() throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]
        try e.encode(s).write(to: url, options: .atomic)
    }

    /// Returns a newly issued license token when the event grants one; nil for duplicates
    /// and non-granting transitions.
    @discardableResult
    public func apply(_ ev: PaymentEvent) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        guard ev.sandbox else { throw CommerceError.notSandbox }
        if s.processed.contains(ev.id) { return nil }                  // idempotent replay
        guard let p = products[ev.productID] else { throw CommerceError.unknownProduct }
        var token: String?
        switch ev.kind {
        case .checkoutCompleted:
            guard s.subs[ev.subscriptionID] == nil else { throw CommerceError.invalidTransition }
            let lid = "lic_" + UUID().uuidString.lowercased()
            let through = p.periodDays.map { ev.created.addingTimeInterval(Double($0) * 86_400) }
            s.subs[ev.subscriptionID] = Subscription(id: ev.subscriptionID, email: ev.customerEmail.lowercased(), productID: p.id,
                                                     state: .active, licenseID: lid, paidThrough: through, devices: [])
            token = try issue(s.subs[ev.subscriptionID]!, p, at: ev.created)
        case .renewed:
            guard var sub = s.subs[ev.subscriptionID] else { throw CommerceError.unknownSubscription }
            guard sub.state == .active, let days = p.periodDays else { throw CommerceError.invalidTransition }
            sub.paidThrough = max(sub.paidThrough ?? ev.created, ev.created).addingTimeInterval(Double(days) * 86_400)
            s.subs[sub.id] = sub; token = try issue(sub, p, at: ev.created)
        case .cancelled:
            guard var sub = s.subs[ev.subscriptionID] else { throw CommerceError.unknownSubscription }
            guard sub.state == .active else { throw CommerceError.invalidTransition }
            sub.state = .cancelled; s.subs[sub.id] = sub        // keeps access until paidThrough
        case .refunded:
            guard var sub = s.subs[ev.subscriptionID] else { throw CommerceError.unknownSubscription }
            guard sub.state != .refunded else { throw CommerceError.invalidTransition }
            sub.state = .refunded; s.subs[sub.id] = sub; s.revoked.append(sub.licenseID)
        }
        s.processed.append(ev.id)
        try save()
        return token
    }

    func issue(_ sub: Subscription, _ p: Product, at: Date) throws -> String {
        let exp: Date? = p.plan == .perpetual ? nil : (sub.paidThrough ?? at.addingTimeInterval(14 * 86_400))
        return try LicenseCodec.sign(Entitlement(licenseID: sub.licenseID, email: sub.email, plan: p.plan, issued: at,
                                                 expires: exp, maxDevices: p.maxDevices, sandbox: true), key: key)
    }

    /// Restore purchases by email; returns fresh tokens for non-refunded subscriptions.
    public func restore(email: String, now: Date) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let mine = s.subs.values.filter { $0.email == email.lowercased() && $0.state != .refunded }
        guard !mine.isEmpty else { throw CommerceError.noPurchase }
        return try mine.sorted { $0.id < $1.id }.compactMap { sub in
            guard let product = products[sub.productID] else { return nil }
            return try issue(sub, product, at: now)
        }
    }

    public func activate(licenseID: String, device: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let (k, sub) = s.subs.first(where: { $0.value.licenseID == licenseID }), sub.state != .refunded,
              let p = products[sub.productID] else { throw CommerceError.noPurchase }
        if sub.devices.contains(device) { return }
        guard sub.devices.count < p.maxDevices else { throw CommerceError.deviceLimit }
        s.subs[k]!.devices.append(device); try save()
    }
    public func deactivate(licenseID: String, device: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let k = s.subs.first(where: { $0.value.licenseID == licenseID })?.key else { throw CommerceError.noPurchase }
        s.subs[k]!.devices.removeAll { $0 == device }; try save()
    }
    public var revokedLicenseIDs: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(s.revoked) }
    public func subscription(_ id: String) -> Subscription? { lock.lock(); defer { lock.unlock() }; return s.subs[id] }
}

/// Client-side license decision. Never blocks access to the user's own data; an unusable
/// license only limits assistant features. Offline grace applies to revocation-list
/// freshness, not to expired licenses.
public enum LicenseGate {
    public enum Decision: Equatable, Sendable { case licensed, trial(daysLeft: Int), grace(daysLeft: Int), limited(String) }
    public static func decide(status: LicenseStatus, revoked: Set<String>, lastRevocationCheck: Date?, firstLaunch: Date,
                              now: Date, trialDays: Int = 14, graceDays: Int = 7) -> Decision {
        switch status {
        case .valid(let e):
            if revoked.contains(e.licenseID) { return .limited("License revoked") }
            if let c = lastRevocationCheck {
                let age = now.timeIntervalSince(c) / 86_400
                if age > Double(graceDays) { return .limited("Connect to the internet to confirm your license") }
                if age > 1 { return .grace(daysLeft: max(0, graceDays - Int(age))) }
            }
            return .licensed
        case .expired: return .limited("License expired — renew or restore purchase")
        case .invalidSignature, .malformed: return .limited("License could not be verified")
        case .noLicense:
            let used = Int(now.timeIntervalSince(firstLaunch) / 86_400)
            return used < trialDays ? .trial(daysLeft: trialDays - used) : .limited("Trial ended")
        }
    }
}
