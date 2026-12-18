import XCTest
@testable import ThozhaCore

final class OCRGroundingTests: XCTestCase {
    let box = [100.0, 100, 150, 300]
    func testExactBeatsContainment() {
        let lines = [OCRGrounding.Line(text: "Save As…", box: box, confidence: 0.9),
                     OCRGrounding.Line(text: "Save", box: [200, 100, 250, 200], confidence: 0.9)]
        XCTAssertEqual(OCRGrounding.match("save", in: lines)?.box, [200, 100, 250, 200])
    }
    func testAmbiguousReturnsNil() {
        let lines = [OCRGrounding.Line(text: "OK", box: box, confidence: 0.9),
                     OCRGrounding.Line(text: "ok", box: [300, 1, 320, 40], confidence: 0.8)]
        XCTAssertNil(OCRGrounding.match("OK", in: lines))
    }
    func testLowConfidenceAndLongSentencesIgnored() {
        XCTAssertNil(OCRGrounding.match("Send", in: [.init(text: "Send", box: box, confidence: 0.1)]))
        XCTAssertNil(OCRGrounding.match("Send", in: [.init(text: "Please do not send this message to anyone else", box: box, confidence: 0.9)]))
        XCTAssertNotNil(OCRGrounding.match("Send", in: [.init(text: "Send now", box: box, confidence: 0.9)]))
    }
}
