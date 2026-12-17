import XCTest
@testable import ThozhaCore

final class GeminiQuotaURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable { let status: Int; let headers: [String: String]; let body: Data }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> Reply)?

    static func install(_ value: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock(); handler = value; lock.unlock()
    }
    static func remove() { lock.lock(); handler = nil; lock.unlock() }
    private static func reply(for request: URLRequest) -> Reply? {
        lock.lock(); defer { lock.unlock() }; return handler?(request)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "generativelanguage.googleapis.com"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let value = Self.reply(for: request), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: value.status,
                                             httpVersion: "HTTP/1.1", headerFields: value.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: value.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class LockedQuotaState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPaths: [String] = []
    private var storedCalls = 0
    func record(_ path: String? = nil) { lock.lock(); if let path { storedPaths.append(path) }; storedCalls += 1; lock.unlock() }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return storedPaths }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return storedCalls }
}

final class GeminiFallbackTests: XCTestCase {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiQuotaURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func testSimulatedDailyQuotaFallsBackOnlyToAnotherGeminiModel() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("sim-rpd-primary") {
                return .init(status: 429, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"Daily quota exhausted (requests per day)"}}"#.utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"candidates":[{"content":{"parts":[{"text":"fixture fallback reply"}]}}]}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-rpd-primary", session: session(), allowModelFallback: true)
        let reply = try await provider.complete(system: "system", user: "fixture", effort: "low")
        XCTAssertEqual(reply.text, "fixture fallback reply")
        let requested = state.paths
        XCTAssertEqual(requested.count, 2, "daily quota must stop retrying the exhausted model immediately")
        XCTAssertTrue(requested[0].contains("sim-rpd-primary"))
        XCTAssertTrue(requested[1].contains("gemini-3.5-flash-lite"))
    }

    func testGeminiModelFallbackCanBeDisabledWithoutExternalProviderOrExtraRequest() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { _ in
            state.record()
            return .init(status: 429, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"error":{"message":"Daily quota exhausted (requests per day)"}}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-no-fallback", session: session(), allowModelFallback: false)
        do {
            _ = try await provider.complete(system: "system", user: "fixture", effort: "low")
            XCTFail("simulated daily exhaustion must be returned")
        } catch ProviderError.rateLimited {
            // Expected, with no paid-provider escalation.
        }
        XCTAssertEqual(state.calls, 1)
    }

    func testSimulatedServerOverloadFallsBackToCompatibleModel() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("sim-overload-primary") {
                return .init(status: 503, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"The model is overloaded. Please try again later."}}"#.utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"candidates":[{"content":{"parts":[{"text":"overload fallback reply"}]}}]}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-overload-primary", session: session(), allowModelFallback: true)
        let reply = try await provider.complete(system: "system", user: "fixture", effort: "low")
        XCTAssertEqual(reply.text, "overload fallback reply")
        let requested = state.paths
        XCTAssertEqual(requested.count, 3, "overloaded primary is retried once, then the compatible model is tried: \(requested)")
        XCTAssertTrue(requested[0].contains("sim-overload-primary"))
        XCTAssertTrue(requested[1].contains("sim-overload-primary"))
        XCTAssertTrue(requested[2].contains("gemini-3.5-flash-lite"))
    }

    func testClientErrorDoesNotFallBackOrRetry() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            state.record(request.url?.path ?? "")
            return .init(status: 400, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"error":{"message":"API key not valid"}}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-badrequest-primary", session: session(), allowModelFallback: true)
        do {
            _ = try await provider.complete(system: "system", user: "fixture", effort: "low")
            XCTFail("a 400 must be returned")
        } catch ProviderError.http(let code, _) {
            XCTAssertEqual(code, 400)
        }
        XCTAssertEqual(state.calls, 1, "a request error is not retried or masked by fallback")
    }

    func testRetiredGeminiModelFallsBackOnExplicitModelNotFound() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("gemini-2.5-flash") {
                return .init(status: 404, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"Model gemini-2.5-flash not found for API version v1beta"}}"#.utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"candidates":[{"content":{"parts":[{"text":"fallback reply"}]}}]}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "gemini-2.5-flash", session: session(), allowModelFallback: true)
        let reply = try await provider.complete(system: "system", user: "fixture", effort: "low")
        XCTAssertEqual(reply.text, "fallback reply")
        XCTAssertEqual(state.paths.count, 2)
        XCTAssertTrue(state.paths[0].contains("gemini-2.5-flash"))
        XCTAssertTrue(state.paths[1].contains("gemini-3.5-flash-lite"))
    }

    func testGenericNotFoundDoesNotFallBackAsModelFailure() async throws {
        let error = ProviderError.http(404, #"{"error":{"message":"Resource not found"}}"#)
        XCTAssertFalse(GeminiProvider.isUnavailableModel(error, candidate: "gemini-2.5-flash"))
        XCTAssertFalse(GeminiProvider.isUnavailableModel(.http(400, "API key not valid"), candidate: "gemini-2.5-flash"))
    }

    func testStreamingServerOverloadRetriesThenFallsBack() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("sim-stream-overload") {
                return .init(status: 503, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"The model is overloaded. Please try again later."}}"#.utf8))
            }
            let events = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"stream overload fallback\"}]}}]}\n\ndata: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(events.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-stream-overload", session: session(), allowModelFallback: true)
        let reply = try await provider.stream(system: "system", user: "fixture", effort: "low", onDelta: { _ in })
        XCTAssertEqual(reply.text, "stream overload fallback")
        let paths = state.paths
        XCTAssertEqual(paths.count, 3, "streamed overload retries once then falls back: \(paths)")
        XCTAssertTrue(paths[0].contains("sim-stream-overload"))
        XCTAssertTrue(paths[1].contains("sim-stream-overload"))
        XCTAssertTrue(paths[2].contains("gemini-3.5-flash-lite"))
    }

    func testStreamingQuotaFallbackUsesCompatibleGeminiModel() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("sim-stream-primary") {
                return .init(status: 429, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"Daily quota exhausted (requests per day)"}}"#.utf8))
            }
            let events = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"stream fallback reply\"}]}}]}\n\ndata: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(events.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-stream-primary", session: session(), allowModelFallback: true)
        let reply = try await provider.stream(system: "system", user: "fixture", effort: "low", onDelta: { _ in })
        XCTAssertEqual(reply.text, "stream fallback reply")
        XCTAssertEqual(state.paths.count, 2)
        XCTAssertTrue(state.paths[0].contains("sim-stream-primary"))
        XCTAssertTrue(state.paths[1].contains("gemini-3.5-flash-lite"))
    }

    func testVisualDescriptionAndControlGroundingShareQuotaFallbackPolicy() async throws {
        let state = LockedQuotaState()
        GeminiQuotaURLProtocol.install { request in
            let path = request.url?.path ?? ""
            state.record(path)
            if path.contains("sim-visual-primary") {
                return .init(status: 429, headers: ["Content-Type": "application/json"],
                             body: Data(#"{"error":{"message":"Daily quota exhausted (requests per day)"}}"#.utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"],
                         body: Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"found\":true,\"label\":\"Save\",\"box_2d\":[10,20,30,40]}"}]}}]}"#.utf8))
        }
        defer { GeminiQuotaURLProtocol.remove() }
        let secrets = MemorySecretStore(); try secrets.set("fixture-only-key", for: "gemini")
        let provider = GeminiProvider(secrets: secrets, model: "sim-visual-primary", session: session(), allowModelFallback: true)
        let image = Data([0x01, 0x02, 0x03])
        let description = try await provider.describe(image: image, question: "Describe the disposable fixture")
        let target = try await provider.locate(image: image, target: "Save")
        XCTAssertTrue(description.text.contains("found"))
        XCTAssertEqual(target?.label, "Save")
        XCTAssertEqual(target?.box, [10, 20, 30, 40])
        let paths = state.paths
        XCTAssertEqual(paths.count, 3, "visual quota failure should fall back once, then reuse the model cooldown for the next visual call: \(paths)")
        guard paths.count == 3 else { return }
        XCTAssertTrue(paths[0].contains("sim-visual-primary"))
        XCTAssertTrue(paths[1].contains("gemini-3.5-flash-lite"))
        XCTAssertTrue(paths[2].contains("gemini-3.5-flash-lite"))
    }
}
