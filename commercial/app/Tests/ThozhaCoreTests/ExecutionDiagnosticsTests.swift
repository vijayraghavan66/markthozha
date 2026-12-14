import Foundation
import XCTest
@testable import ThozhaCore

final class ExecutionDiagnosticsTests: XCTestCase {
    private func waitForPersistedRecords(at url: URL, until predicate: ([ExecutionTraceRecord]) -> Bool) -> Bool {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url),
               let records = try? decoder.decode([ExecutionTraceRecord].self, from: data), predicate(records) { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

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
        XCTAssertTrue(waitForPersistedRecords(at: AppPaths(root: root).file("execution-traces.json")) {
            $0.first(where: { $0.id == trace.id })?.outcome == "done"
        })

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

    func testSanitizedExportOmitsArbitraryDetailedTaskAndWindowText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExecutionTraceStore(paths: AppPaths(root: root))
        let privateText = "violet-orbit personal phrase 74/19"
        let trace = ExecutionTraceRecord(id: "opaque-task", conversationID: "private-conversation",
                                         capability: "computer", targetApplication: privateText,
                                         targetBundleID: "org.example.private", instruction: privateText,
                                         level: .detailed, captureInstruction: true)
        store.begin(trace)
        store.updateContext(trace.id, targetWindow: privateText)
        store.append(.init(stage: "observation", outcome: "success", targetWindow: privateText,
                           detail: privateText), to: trace.id)

        let local = try XCTUnwrap(store.all.first)
        XCTAssertEqual(local.capturedInstruction, privateText, "detailed capture is an explicit local-only opt-in")
        XCTAssertEqual(local.events.first?.detail, privateText)
        let exported = String(decoding: store.sanitizedExport(), as: UTF8.self)
        XCTAssertFalse(exported.contains(privateText))
        XCTAssertFalse(exported.contains("private-conversation"))
        XCTAssertFalse(exported.contains("org.example.private"))
        XCTAssertTrue(exported.contains("opaque-task"))
        XCTAssertTrue(exported.contains("observation"))
    }

    func testTraceMutationsPersistInOrderAsynchronously() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let store = ExecutionTraceStore(paths: paths)
        let trace = ExecutionTraceRecord(id: "ordered", conversationID: "c", capability: "computer",
                                         instruction: "x", level: .basic)
        store.begin(trace)
        store.finish(trace.id, outcome: "done")

        let deadline = Date().addingTimeInterval(2)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        while Date() < deadline {
            if let data = try? Data(contentsOf: paths.file("execution-traces.json")),
               let saved = try? decoder.decode([ExecutionTraceRecord].self, from: data),
               saved.first(where: { $0.id == trace.id })?.outcome == "done" { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTFail("Queued trace snapshots did not persist the terminal state")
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
        XCTAssertTrue(waitForPersistedRecords(at: AppPaths(root: root).file("execution-traces.json")) {
            $0.last?.id == "task-3" && $0.last?.events.count == 1
        })
    }

    func testRedactorMasksCredentialAssignmentsCookiesAndBearerTokens() {
        let raw = "api_key=sk-123456789012345678901234 password=hunter2 Cookie: session=abc123 Bearer abcdefghijklmnop"
        let redacted = Redactor.redact(raw)
        for secret in ["sk-123456789012345678901234", "hunter2", "session=abc123", "abcdefghijklmnop"] {
            XCTAssertFalse(redacted.contains(secret))
        }
    }

    func testUserVisibleRedactionPreservesOrdinaryIdentifiersButStillMasksCredentials() {
        let raw = "Order 1234567890123 for alex@example.com; api_key=sk-123456789012345678901234"
        let result = Redactor.redactForUser(raw)
        XCTAssertTrue(result.contains("1234567890123"))
        XCTAssertTrue(result.contains("alex@example.com"))
        XCTAssertFalse(result.contains("sk-123456789012345678901234"))
        XCTAssertFalse(Redactor.redact(raw).contains("alex@example.com"), "diagnostic redaction remains stricter")
    }

    func testOffLevelDoesNotPersistTrace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExecutionTraceStore(paths: AppPaths(root: root))
        store.begin(.init(id: "off", conversationID: "c", capability: "local", instruction: "x", level: .off))
        XCTAssertTrue(store.all.isEmpty)
        XCTAssertTrue(waitForPersistedRecords(at: AppPaths(root: root).file("execution-traces.json"), until: { $0.isEmpty }))
    }
}
