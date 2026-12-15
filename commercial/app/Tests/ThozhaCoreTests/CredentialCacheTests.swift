import XCTest
@testable import ThozhaCore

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
        DispatchQueue.concurrentPerform(iterations: 64) { _ in XCTAssertEqual(s.get("a"), "disposable-1") }
        XCTAssertEqual(s.keychainReads, 1)

        // Missing is cached too (no re-query every frame).
        for _ in 0..<20 { XCTAssertNil(s.get("b")) }
        XCTAssertEqual(s.keychainReads, 2)
        XCTAssertEqual(s.status("b"), .missing)

        // Replacement and deletion invalidate without another read.
        try s.set("disposable-2", for: "a"); XCTAssertEqual(s.get("a"), "disposable-2")
        s.delete("a"); XCTAssertNil(s.get("a"))
        XCTAssertEqual(s.keychainReads, 2)

        // A fresh process-level store still finds persisted values (restart).
        try s.set("disposable-3", for: "a")
        let s2 = CachedSecretStore(backing: kc)
        XCTAssertEqual(s2.get("a"), "disposable-3")
    }
}
