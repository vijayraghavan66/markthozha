import XCTest
@testable import ThozhaCore

final class BackupTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func testRoundTripAllowlistAndNoOverwrite() throws {
        let root = try fixture(), input = root.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let data = Data("{\"text\":\"private conversation\"}".utf8)
        try data.write(to: input.appendingPathComponent("conversations.json"))
        try Data("secret".utf8).write(to: input.appendingPathComponent("credentials.json"))
        try Data("[]".utf8).write(to: input.appendingPathComponent("tasks.json"))
        let backup = root.appendingPathComponent("snapshot.thozhabackup")
        let summary = try BackupArchive.export(from: input, to: backup)
        XCTAssertEqual(summary.files, ["conversations.json"])
        let permissions = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        XCTAssertThrowsError(try BackupArchive.export(from: input, to: backup))
        XCTAssertEqual(try BackupArchive.inspect(backup).files, ["conversations.json"])
        let restored = root.appendingPathComponent("restored")
        _ = try BackupArchive.restore(backup, to: restored)
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("conversations.json")), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.appendingPathComponent("credentials.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.appendingPathComponent("tasks.json").path))
        XCTAssertThrowsError(try BackupArchive.restore(backup, to: restored))
    }
    func testCorruptionAndUnknownOrDuplicateEntriesAreRejectedBeforeRestore() throws {
        let root = try fixture(), backup = root.appendingPathComponent("bad")
        let original = BackupArchive.Entry(name: "memory.json", data: Data("{}".utf8), sha256: String(repeating: "0", count: 64))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        for entries in [[original], [BackupArchive.Entry(name: "../evil", data: Data("{}".utf8), sha256: "")], [original, original]] {
            try encoder.encode(BackupArchive.Manifest(format: 1, created: Date(), entries: entries)).write(to: backup)
            let destination = root.appendingPathComponent("restored")
            XCTAssertThrowsError(try BackupArchive.restore(backup, to: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }
    func testRejectsSymlinkAndInvalidJSON() throws {
        let root = try fixture(), input = root.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("outside")
        try Data("{}".utf8).write(to: target)
        let file = input.appendingPathComponent("memory.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try BackupArchive.export(from: input, to: root.appendingPathComponent("archive")))
        try FileManager.default.removeItem(at: file)
        try Data("not json".utf8).write(to: file)
        XCTAssertThrowsError(try BackupArchive.export(from: input, to: root.appendingPathComponent("archive")))
    }
}
