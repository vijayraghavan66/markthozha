import XCTest
import Darwin
@testable import ThozhaCore

final class DevelopmentSecretStoreTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("devsec-\(UUID().uuidString)/Thozha Preview")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

    private func mode(_ path: String) -> mode_t { var st = stat(); lstat(path, &st); return st.st_mode & 0o777 }

    func testSaveRetrievePersistAndPermissions() throws {
        let s = try DevelopmentSecretStore(directory: dir)
        XCTAssertNil(s.get("gemini"))
        try s.set("test-value-1", for: "gemini")
        try s.set("test-value-2", for: "openai")
        XCTAssertEqual(s.get("gemini"), "test-value-1")
        XCTAssertEqual(mode(dir.path), 0o700)
        XCTAssertEqual(mode(s.fileURL.path), 0o600)
        // New instance = restart: reads from disk.
        let s2 = try DevelopmentSecretStore(directory: dir)
        XCTAssertEqual(s2.get("openai"), "test-value-2")
        s2.delete("openai")
        XCTAssertNil(try DevelopmentSecretStore(directory: dir).get("openai"))
        XCTAssertEqual(try DevelopmentSecretStore(directory: dir).accounts(), ["gemini"])
        // No temp files left behind (atomic rename).
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty)
        let rv = try s.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(rv.isExcludedFromBackup, true)
    }

    func testOnlyAPIKeyAccountsAreStored() throws {
        let s = try DevelopmentSecretStore(directory: dir)
        XCTAssertThrowsError(try s.set("x", for: "license"))
        XCTAssertNil(s.get("license"))
        let fb = MemorySecretStore()
        let s2 = try DevelopmentSecretStore(directory: dir, fallback: fb)
        try s2.set("tok", for: "license")
        XCTAssertEqual(fb.get("license"), "tok"); XCTAssertEqual(s2.get("license"), "tok")
        XCTAssertNil(try DevelopmentSecretStore(directory: dir).get("license"), "license never written to the JSON file")
    }

    func testRefusesSymlinkedFile() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.deletingLastPathComponent().appendingPathComponent("elsewhere.json")
        try #"{"credentials":{"gemini":"stolen"}}"#.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(DevelopmentSecretStore.fileName), withDestinationURL: target)
        let s = try DevelopmentSecretStore(directory: dir)
        XCTAssertNil(s.get("gemini"), "must not read through a symlink")
        XCTAssertThrowsError(try s.set("v", for: "gemini"))
        XCTAssertEqual(try String(contentsOf: target), #"{"credentials":{"gemini":"stolen"}}"#, "symlink target untouched")
    }

    func testRefusesRepositoryLocation() {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        XCTAssertThrowsError(try DevelopmentSecretStore(directory: repo))
    }

    func testConcurrentAccess() throws {
        let s = try DevelopmentSecretStore(directory: dir)
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let a = ["gemini", "openai", "anthropic"][i % 3]
            try? s.set("v\(i)", for: a); _ = s.get(a)
        }
        let reread = try DevelopmentSecretStore(directory: dir)
        XCTAssertEqual(reread.accounts().count, 3)
        for a in ["gemini", "openai", "anthropic"] { XCTAssertEqual(reread.get(a), s.get(a)) }
    }

    func testReleaseGate() {
        XCTAssertEqual(CredentialBackend.mode(edition: "preview", requested: false), .keychain)
        XCTAssertEqual(CredentialBackend.mode(edition: "preview", requested: true), .development)
        if case .rejected = CredentialBackend.mode(edition: "commercial", requested: true) {} else { XCTFail("commercial must reject") }
        let paths = AppPaths(root: dir)
        let (store, m) = CredentialBackend.make(paths: paths, edition: "commercial", requested: true)
        XCTAssertTrue(store is CachedSecretStore, "commercial falls back to Keychain, never plaintext")
        if case .rejected = m {} else { XCTFail() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(DevelopmentSecretStore.fileName).path))
    }

    func testGeminiInferenceRequiresFreeTierAndApprovedCredentialBackend() {
        XCTAssertTrue(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .development, developmentStoreActive: true,
            hasGeminiCredential: true, freeTierConfirmed: true))
        XCTAssertFalse(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .development, developmentStoreActive: true,
            hasGeminiCredential: true, freeTierConfirmed: false))
        XCTAssertFalse(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .development, developmentStoreActive: true,
            hasGeminiCredential: false, freeTierConfirmed: true))
        XCTAssertFalse(CredentialBackend.canAttemptGeminiInference(
            edition: "commercial", mode: .development, developmentStoreActive: true,
            hasGeminiCredential: true, freeTierConfirmed: true))
        XCTAssertFalse(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .keychain, developmentStoreActive: true,
            hasGeminiCredential: true, freeTierConfirmed: true))
    }

    func testKeychainFallbackStillRequiresFreeTierConfirmation() {
        XCTAssertTrue(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .keychain, developmentStoreActive: false,
            hasGeminiCredential: true, freeTierConfirmed: true))
        XCTAssertTrue(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .rejected("development path refused"), developmentStoreActive: false,
            hasGeminiCredential: true, freeTierConfirmed: true))
        XCTAssertFalse(CredentialBackend.canAttemptGeminiInference(
            edition: "preview", mode: .keychain, developmentStoreActive: false,
            hasGeminiCredential: true, freeTierConfirmed: false))
    }

    func testIsolatedPreviewCanReadAnExplicitPrivateCredentialDirectoryWithoutCopyingIt() throws {
        let credentialDir = dir.appendingPathComponent("authorized-credentials", isDirectory: true)
        let source = try DevelopmentSecretStore(directory: credentialDir)
        try source.set("disposable-runtime-key", for: "gemini")
        let isolatedData = dir.appendingPathComponent("acceptance-data", isDirectory: true)
        let (store, mode) = CredentialBackend.make(
            paths: AppPaths(root: isolatedData), edition: "preview", requested: true,
            env: [CredentialBackend.developmentDirectoryEnvKey: credentialDir.path]
        )
        XCTAssertEqual(mode, .development)
        XCTAssertTrue(store is DevelopmentSecretStore)
        XCTAssertEqual(store.get("gemini"), "disposable-runtime-key")
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolatedData.appendingPathComponent(DevelopmentSecretStore.fileName).path),
                       "the authorized credential file is read in place, never copied into fixture data")
    }

    func testCommercialEditionIgnoresDevelopmentCredentialDirectoryOverride() throws {
        let credentialDir = dir.appendingPathComponent("authorized-credentials", isDirectory: true)
        let source = try DevelopmentSecretStore(directory: credentialDir)
        try source.set("disposable-runtime-key", for: "gemini")
        let (store, mode) = CredentialBackend.make(
            paths: AppPaths(root: dir.appendingPathComponent("commercial-data")), edition: "commercial", requested: true,
            env: [CredentialBackend.developmentDirectoryEnvKey: credentialDir.path]
        )
        if case .rejected = mode {} else { XCTFail("commercial edition must refuse development credentials") }
        XCTAssertTrue(store is CachedSecretStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("commercial-data/credentials.dev.json").path))
    }

    func testPreviewCredentialDirectoryOverrideStillRequiresExplicitDevelopmentOptIn() throws {
        let credentialDir = dir.appendingPathComponent("authorized-credentials", isDirectory: true)
        _ = try DevelopmentSecretStore(directory: credentialDir)
        let (store, mode) = CredentialBackend.make(
            paths: AppPaths(root: dir.appendingPathComponent("acceptance-data")), edition: "preview", requested: false,
            env: [CredentialBackend.developmentDirectoryEnvKey: credentialDir.path]
        )
        XCTAssertEqual(mode, .keychain)
        XCTAssertTrue(store is CachedSecretStore)
    }

    func testPreviewDefaultsToKeychainEvenWhenADevelopmentFileExists() throws {
        let credentialDir = dir.appendingPathComponent("existing-development-credentials", isDirectory: true)
        let source = try DevelopmentSecretStore(directory: credentialDir)
        try source.set("fixture-only-key", for: "gemini")
        let dataRoot = dir.appendingPathComponent("fresh-preview-data", isDirectory: true)

        let (store, mode) = CredentialBackend.make(
            paths: AppPaths(root: dataRoot), edition: "preview", requested: false,
            env: [CredentialBackend.developmentDirectoryEnvKey: credentialDir.path]
        )

        XCTAssertEqual(mode, .keychain)
        XCTAssertTrue(store is CachedSecretStore)
        XCTAssertEqual(source.accounts(), ["gemini"])
        XCTAssertEqual(source.get("gemini"), "fixture-only-key", "default Keychain selection must not alter the development source")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(DevelopmentSecretStore.fileName).path))
    }

    func testNonOverwritingKeychainMigrationRetainsDevelopmentSource() throws {
        let source = try DevelopmentSecretStore(directory: dir.appendingPathComponent("migration-source", isDirectory: true))
        try source.set("source-fixture-key", for: "gemini")
        let keychain = KeychainStore(service: "com.vijayraghavan.thozha.preview.migration-test.\(UUID().uuidString)")
        defer { keychain.delete("gemini") }
        try keychain.set("existing-fixture-key", for: "gemini")

        let didInsert = try keychain.insertIfAbsent(try XCTUnwrap(source.get("gemini")), for: "gemini")

        XCTAssertFalse(didInsert)
        XCTAssertEqual(keychain.get("gemini"), "existing-fixture-key", "migration must not replace an existing Keychain item")
        XCTAssertEqual(source.get("gemini"), "source-fixture-key")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.fileURL.path))
    }

    func testNotInBackupAllowlist() {
        XCTAssertFalse(BackupArchive.allowedFiles.contains(DevelopmentSecretStore.fileName))
    }

    func testVerifierSandboxCannotReadCredentialFile() async throws {
        // Real file under the user's home (the verifier denies $HOME reads).
        let home = FileManager.default.homeDirectoryForCurrentUser
        let probeDir = home.appendingPathComponent("Library/Application Support/Thozha Preview Test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: probeDir) }
        let s = try DevelopmentSecretStore(directory: probeDir)
        try s.set("isolation-probe", for: "gemini")
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        let r = await CodingSandbox.run(["/bin/cat", s.fileURL.path], stage: stage, timeout: 10, handle: nil)
        XCTAssertNotEqual(r.code, 0)
        XCTAssertFalse(r.output.contains("isolation-probe"))
    }
}
