import Foundation
import XCTest
@testable import ThozhaCore

private final class ReadinessRequestCapture: @unchecked Sendable {
    struct Snapshot: Sendable {
        var count = 0
        var method = ""
        var path = ""
        var query = ""
        var hasAuthHeader = false
        var hasBody = false
    }

    private let lock = NSLock()
    private var state = Snapshot()

    func record(_ request: URLRequest) {
        lock.lock(); defer { lock.unlock() }
        state.count += 1
        state.method = request.httpMethod ?? ""
        state.path = request.url?.path ?? ""
        state.query = request.url?.query ?? ""
        state.hasAuthHeader = !(request.value(forHTTPHeaderField: "x-goog-api-key") ?? "").isEmpty
        state.hasBody = !(request.httpBody ?? Data()).isEmpty
    }

    var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return state }
}

final class ProviderReadinessTests: XCTestCase {
    private func session(status: Int, capture: ReadinessRequestCapture? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GeminiQuotaURLProtocol.self]
        GeminiQuotaURLProtocol.install { request in
            capture?.record(request)
            return .init(status: status, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        return URLSession(configuration: config)
    }

    func testModelsListValidatesCredentialButLeavesInferenceAllowanceUnknown() async {
        let capture = ReadinessRequestCapture()
        let session = session(status: 200, capture: capture)
        defer { GeminiQuotaURLProtocol.remove(); session.invalidateAndCancel() }

        let readiness = await checkGeminiProviderReadiness(key: "fixture-only-key", session: session)
        XCTAssertEqual(readiness.credential, .validated)
        XCTAssertEqual(readiness.inferenceAllowance, .unknown)
        XCTAssertFalse(readiness.canAttemptInference, "a models-list response is not proof of quota or no-charge eligibility")
        XCTAssertTrue(readiness.detail?.contains("allowance remain unknown") ?? false)

        let request = capture.snapshot
        XCTAssertEqual(request.count, 1)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/v1beta/models")
        XCTAssertEqual(request.query, "pageSize=1")
        XCTAssertTrue(request.hasAuthHeader)
        XCTAssertFalse(request.hasBody, "credential verification must not generate content")
    }

    func testMissingCredentialDoesNotMakeNetworkRequest() async {
        let capture = ReadinessRequestCapture()
        let session = session(status: 200, capture: capture)
        defer { GeminiQuotaURLProtocol.remove(); session.invalidateAndCancel() }

        let readiness = await checkGeminiProviderReadiness(key: " \n ", session: session)
        XCTAssertEqual(readiness.credential, .missing)
        XCTAssertEqual(readiness.inferenceAllowance, .unknown)
        XCTAssertEqual(capture.snapshot.count, 0)
    }

    func testAccessDeniedKeychainIsActionRequiredAndNeverValidatesByNetwork() async throws {
        let keychain = KeychainStore(service: "com.vijayraghavan.thozha.preview.readiness-denied-\(UUID().uuidString)")
        defer { keychain.delete("gemini") }
        try keychain.set("fixture-only-key", for: "gemini")
        let secrets = CachedSecretStore(backing: keychain)
        _ = secrets.get("gemini")
        // A denied read is represented distinctly by CachedSecretStore. This test uses
        // a controlled mock store below because OS ACL denial is not portable to CI.
        let denied = DeniedCredentialStore()
        let capture = ReadinessRequestCapture()
        let session = session(status: 200, capture: capture)
        defer { GeminiQuotaURLProtocol.remove(); session.invalidateAndCancel() }
        let readiness = await checkGeminiProviderReadiness(secrets: denied, session: session)
        XCTAssertEqual(readiness.credential, .accessRequired)
        XCTAssertEqual(readiness.inferenceAllowance, .unknown)
        XCTAssertEqual(capture.snapshot.count, 0)
    }

    func testKeychainBackedCredentialIsValidatedWithoutExposingIt() async throws {
        let keychain = KeychainStore(service: "com.vijayraghavan.thozha.preview.readiness-\(UUID().uuidString)")
        defer { keychain.delete("gemini") }
        XCTAssertTrue(try keychain.insertIfAbsent("fixture-only-key", for: "gemini"))
        let capture = ReadinessRequestCapture()
        let session = session(status: 200, capture: capture)
        defer { GeminiQuotaURLProtocol.remove(); session.invalidateAndCancel() }

        let readiness = await checkGeminiProviderReadiness(secrets: CachedSecretStore(backing: keychain), session: session)
        XCTAssertEqual(readiness.credential, .validated)
        XCTAssertEqual(readiness.inferenceAllowance, .unknown)
        XCTAssertFalse(readiness.canAttemptInference)
        XCTAssertEqual(capture.snapshot.count, 1)
        XCTAssertTrue(capture.snapshot.hasAuthHeader)
        XCTAssertFalse(capture.snapshot.hasBody)
    }

    func testOnlyExplicitAllowanceMakesValidatedCredentialReadyForInference() {
        XCTAssertFalse(ProviderReadiness(credential: .validated).canAttemptInference)
        XCTAssertFalse(ProviderReadiness(credential: .missing, inferenceAllowance: .confirmedNoCharge).canAttemptInference)
        XCTAssertTrue(ProviderReadiness(credential: .validated, inferenceAllowance: .confirmedNoCharge).canAttemptInference)
        XCTAssertTrue(ProviderReadiness(credential: .validated, inferenceAllowance: .paidUsageAuthorized).canAttemptInference)
    }

    func testForbiddenAndRateLimitedModelListResponsesDoNotEstablishInferenceAllowance() async {
        for code in [403, 429] {
            let session = session(status: code)
            let readiness = await checkGeminiProviderReadiness(key: "fixture-only-key", session: session)
            XCTAssertEqual(readiness.credential, .unverified)
            XCTAssertEqual(readiness.inferenceAllowance, .unknown)
            XCTAssertFalse(readiness.canAttemptInference)
            session.invalidateAndCancel()
            GeminiQuotaURLProtocol.remove()
        }
    }
}

private struct DeniedCredentialStore: SecretStoreReadStatusProviding {
    func set(_ value: String, for account: String) throws {}
    func get(_ account: String) -> String? { nil }
    func delete(_ account: String) {}
    func readStatus(for account: String) -> CachedSecretStore.State { .denied }
}
