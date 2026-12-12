import Foundation
import XCTest
@testable import ThozhaCore

final class CodexConfigurationTests: XCTestCase {
    func testModelUsesSelectedCodexHomeWithoutFallingBackAcrossProfiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultHome = root.appendingPathComponent(".codex")
        let isolated = root.appendingPathComponent("Team profile")
        for (dir, model) in [(defaultHome, "default-model"), (isolated, "team-model")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "model = \"\(model)\"\n".write(to: dir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(CLIReasoningProvider.userModel(environment: [:], home: root), "default-model")
        XCTAssertEqual(CLIReasoningProvider.userModel(environment: ["CODEX_HOME": isolated.path], home: root), "team-model")
        XCTAssertNil(CLIReasoningProvider.userModel(environment: ["CODEX_HOME": root.appendingPathComponent("missing").path], home: root))
        XCTAssertNil(CLIReasoningProvider.userModel(environment: ["CODEX_HOME": ".codex"], home: root))
    }
}
