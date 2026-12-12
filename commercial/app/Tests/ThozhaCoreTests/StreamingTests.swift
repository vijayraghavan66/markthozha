import XCTest
@testable import ThozhaCore

final class StreamingTests: XCTestCase {
    func testPartialReplyOnlyForChat() {
        XCTAssertNil(PartialReply.extract(#"{"route":"computer","reply":"On it"#))
        XCTAssertNil(PartialReply.extract(#"{"route":"chat","#))
        XCTAssertEqual(PartialReply.extract(#"{"route":"chat","reply":"Hel"#), "Hel")
        XCTAssertEqual(PartialReply.extract(#"{"route":"chat","reply":"a\"b\nc\u00e9","objective":"#), "a\"b\nc\u{e9}")
    }
    func testOpenAIEvents() {
        XCTAssertEqual(SSEParse.openAI(["type": "response.output_text.delta", "delta": "Hi"]).delta, "Hi")
        let e = SSEParse.openAI(["type": "response.completed", "response": ["usage": ["input_tokens": 5, "output_tokens": 7]]])
        XCTAssertEqual(e.tokensIn, 5); XCTAssertEqual(e.tokensOut, 7)
    }
    func testGeminiSkipsThoughts() {
        let e = SSEParse.gemini(["candidates": [["content": ["parts": [["text": "x", "thought": true], ["text": "ok"]]]]]])
        XCTAssertEqual(e.delta, "ok")
    }
    func testAnthropicDelta() {
        XCTAssertEqual(SSEParse.anthropic(["type": "content_block_delta", "delta": ["type": "text_delta", "text": "yo"]]).delta, "yo")
    }
}
