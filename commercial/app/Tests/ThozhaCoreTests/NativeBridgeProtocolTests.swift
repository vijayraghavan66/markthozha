import Foundation
import XCTest
@testable import ThozhaCore

final class NativeBridgeProtocolTests: XCTestCase {
    private final class PairingState: @unchecked Sendable {
        private let lock = NSLock(); private var value = false
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
    }
    private func request(_ method: String, _ payload: [String: Any] = [:], id: String = "r1", version: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "id": id, "method": method, "payload": payload])
    }
    private func response(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRejectsUnknownMethodsExtraFieldsAndWrongVersions() throws {
        let protocolHandler = NativeBridgeProtocol()
        XCTAssertEqual(try response(protocolHandler.handle(request("shell")))["error"] as? String, "invalid_request")
        XCTAssertEqual(try response(protocolHandler.handle(request("status", ["secret": "x"])))["error"] as? String, "invalid_request")
        XCTAssertEqual(try response(protocolHandler.handle(request("status", version: 2)))["error"] as? String, "invalid_request")
    }

    func testPairingRequiresExplicitProviderApprovalAndUnpairRevokes() throws {
        let state = PairingState()
        let handler = NativeBridgeProtocol(pairingVerifier: { code in
            guard code == "approved-code" else { return false }
            state.set(true); return true
        }, pairedState: {
            state.get()
        }, unpair: {
            state.set(false)
        }, operation: { _ in ["ok": "executed"] })

        XCTAssertEqual(try response(handler.handle(request("status")))["result"] as? [String: String], ["paired": "false", "native": "ready"])
        XCTAssertEqual(try response(handler.handle(request("pair", ["code": "wrong-code"]))) ["error"] as? String, "pairing_rejected")
        XCTAssertEqual(try response(handler.handle(request("listTabs")))["error"] as? String, "not_paired")
        _ = handler.handle(try request("pair", ["code": "approved-code"]))
        XCTAssertEqual(try response(handler.handle(request("listTabs")))["result"] as? [String: String], ["ok": "executed"])
        _ = handler.handle(try request("unpair"))
        XCTAssertEqual(try response(handler.handle(request("listTabs")))["error"] as? String, "not_paired")
    }

    func testReplyAlwaysEchoesRequestID() throws {
        let handler = NativeBridgeProtocol()
        let reply = try response(handler.handle(request("status", id: "correlation-9")))
        XCTAssertEqual(reply["id"] as? String, "correlation-9")
        XCTAssertEqual(reply["version"] as? Int, 1)
    }
}
