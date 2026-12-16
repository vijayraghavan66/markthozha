import XCTest
@testable import ThozhaCore

private final class OffMainValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    private var assigned = false
    func set(_ value: T) { lock.lock(); self.value = value; assigned = true; lock.unlock() }
    func get() -> T { lock.lock(); defer { lock.unlock() }; precondition(assigned); return value! }
}

private func offMain<T>(_ work: @escaping () -> T) -> T {
    let done = DispatchSemaphore(value: 0)
    let result = OffMainValue<T>()
    DispatchQueue.global(qos: .utility).async { result.set(work()); done.signal() }
    done.wait()
    return result.get()
}

final class CredentialCacheTests: XCTestCase {
    func testDefaultKeychainServiceIsScopedToTheCommercialPreviewBundle() {
        XCTAssertEqual(KeychainStore().service, "\(AppPaths.bundleID).credentials")
    }

    func testKeychainInsertIfAbsentDoesNotOverwriteExistingItem() throws {
        let kc = KeychainStore(service: "com.vijayraghavan.thozha.preview.insert-test.\(UUID().uuidString)")
        defer { kc.delete("gemini") }
        try kc.set("existing-disposable-key", for: "gemini")
        XCTAssertFalse(try kc.insertIfAbsent("candidate-disposable-key", for: "gemini"))
        XCTAssertEqual(kc.get("gemini"), "existing-disposable-key")
        XCTAssertTrue(try kc.insertIfAbsent("new-disposable-key", for: "new-account"))
        XCTAssertEqual(kc.get("new-account"), "new-disposable-key")
        kc.delete("new-account")
    }

    func testReadsKeychainOncePerAccountAndInvalidatesOnChange() throws {
        let svc = "com.vijayraghavan.thozha.preview.tests.\(UUID().uuidString)"
        let kc = KeychainStore(service: svc)
        defer { kc.delete("a"); kc.delete("b") }
        try kc.set("disposable-1", for: "a")
        let s = CachedSecretStore(backing: kc)

        // Many concurrent readers (renders/timers/providers) → exactly one Keychain read.
        offMain {
            DispatchQueue.concurrentPerform(iterations: 64) { _ in XCTAssertEqual(s.get("a"), "disposable-1") }
        }
        XCTAssertEqual(s.keychainReads, 1)

        // Missing is cached too (no re-query every frame).
        for _ in 0..<20 { XCTAssertNil(offMain { s.get("b") }) }
        XCTAssertEqual(s.keychainReads, 2)
        XCTAssertEqual(s.status("b"), .missing)

        // Replacement and deletion invalidate without another read.
        try s.set("disposable-2", for: "a"); XCTAssertEqual(s.get("a"), "disposable-2")
        s.delete("a"); XCTAssertNil(s.get("a"))
        XCTAssertEqual(s.keychainReads, 2)

        // A fresh process-level store still finds persisted values (restart).
        try s.set("disposable-3", for: "a")
        let s2 = CachedSecretStore(backing: kc)
        XCTAssertEqual(offMain { s2.get("a") }, "disposable-3")
    }

    func testUnknownMainThreadReadReturnsImmediatelyAndResolvesInBackground() {
        let resolved = expectation(description: "background Keychain read resolved")
        let store = CachedSecretStore(read: { _ in
            Thread.sleep(forTimeInterval: 0.25)
            return .value("disposable-cache-test-value")
        })
        store.setStateChangeHandler { account, state in
            if account == "gemini", state == .present { resolved.fulfill() }
        }

        let start = Date()
        let first = Thread.isMainThread
            ? store.get("gemini")
            : DispatchQueue.main.sync { store.get("gemini") }
        XCTAssertNil(first, "A cold main-thread read returns pending instead of blocking SwiftUI")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)

        wait(for: [resolved], timeout: 2)
        XCTAssertEqual(store.get("gemini"), "disposable-cache-test-value")
        XCTAssertEqual(store.keychainReads, 1)
    }
}
