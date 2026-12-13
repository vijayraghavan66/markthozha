import Foundation
import XCTest
@testable import ThozhaCore

final class ExecutionDiagnosticsTests: XCTestCase {
    func testBasicTraceStoresMetadataButNoInstructionOrEventDetail() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExecutionTraceStore(paths: AppPaths(root: root), maxRecords: 2, maxEventsPerRecord: 2)
        let trace = ExecutionTraceRecord(id: "task-1", conversationID: "conversation-secret", capability: "computer",
                                         provider: "OpenAI", model: "test-model", targetApplication: "Private App",
                                         targetBundleID: "org.example.private", instruction: "private instruction",
                                         level: .basic)
        store.begin(trace)
        store.append(.init(stage: "observe", durationMs: 12, outcome: "success", detail: "page secret text"), to: trace.id)
        store.finish(trace.id, outcome: "done")

        let saved = try XCTUnwrap(store.all.first)
        XCTAssertNil(saved.capturedInstruction)
        XCTAssertNil(saved.events.first?.detail)
        XCTAssertEqual(saved.instructionLength, "private instruction".utf8.count)
        XCTAssertGreaterThanOrEqual(saved.durationMs ?? -1, 0)
        let export = String(decoding: store.sanitizedExport(), as: UTF8.self)
        for privateValue in ["conversation-secret", "private instruction", "page secret text", "Private App", "org.example.private"] {
            XCTAssertFalse(export.contains(privateValue), "sanitized export leaked \(privateValue)")
        }
        XCTAssertTrue(export.contains("task-1"))
        XCTAssertTrue(export.contains("observe"))
    }

    func testExplicitCaptureIsRedactedAndTraceHistoryIsBounded() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExecutionTraceStore(paths: AppPaths(root: root), maxRecords: 2, maxEventsPerRecord: 1)
        for index in 1...3 {
            let trace = ExecutionTraceRecord(id: "task-\(index)", conversationID: "c", capability: "computer",
                                             instruction: "api_key=sk-123456789012345678901234", level: .detailed, captureInstruction: true)
            store.begin(trace)
            store.append(.init(stage: "action", outcome: "failed", detail: "api_key=sk-123456789012345678901234"), to: trace.id)
            store.append(.init(stage: "verification", outcome: "unverified"), to: trace.id)
        }
        XCTAssertEqual(store.all.map(\.id), ["task-2", "task-3"])
        XCTAssertEqual(store.all.last?.events.count, 1)
        XCTAssertFalse(store.all.last?.capturedInstruction?.contains("sk-123456789012345678901234") ?? true)
        XCTAssertNil(store.all.last?.events.last?.detail)
    }

    func testRedactorMasksCredentialAssignmentsCookiesAndBearerTokens() {
        let raw = "api_key=sk-123456789012345678901234 password=hunter2 Cookie: session=abc123 Bearer abcdefghijklmnop"
        let redacted = Redactor.redact(raw)
        for secret in ["sk-123456789012345678901234", "hunter2", "session=abc123", "abcdefghijklmnop"] {
            XCTAssertFalse(redacted.contains(secret))
        }
    }

    func testOffLevelDoesNotPersistTrace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExecutionTraceStore(paths: AppPaths(root: root))
        store.begin(.init(id: "off", conversationID: "c", capability: "local", instruction: "x", level: .off))
        XCTAssertTrue(store.all.isEmpty)
    }
}
