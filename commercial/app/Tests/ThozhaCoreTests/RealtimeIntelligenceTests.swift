import XCTest
@testable import ThozhaCore

final class RealtimeIntelligenceTests: XCTestCase {
    let e = ReflexEngine()

    func testMultilingualScrollDownMapsToOneCanonicalAction() {
        let phrases = ["scroll down", "Please scroll down.", "keezha po", "கீழே போ", "neeche jao", "नीचे जाओ",
                       "kindiki vellu", "താഴെ പോ", "ಕೆಳಗೆ ಹೋಗು", "নিচে যাও", "खाली जा", "baja", "descends",
                       "nach unten", "انزل", "向下滚动", "下にスクロール", "아래로", "Thozha konjam keezha po"]
        for p in phrases { XCTAssertEqual(e.match(p)?.action, .scroll(.down), p) }
    }

    func testCanonicalExecutionIsLanguageIndependent() {
        let fps = Set(["go back", "pinnadi po", "peeche jao", "atrás", "retour", "zurück", "返回", "戻る", "뒤로"].compactMap { e.match($0)?.action.fingerprint })
        XCTAssertEqual(fps, [CanonicalAction.back.fingerprint])
    }

    func testCompoundAndUnknownGoToModel() {
        XCTAssertNil(e.match("scroll down and open the first result"))
        XCTAssertNil(e.match("keezha po appuram first link open pannu"))
        XCTAssertNil(e.match("open the rose gold one"))
        XCTAssertNil(e.match("what is this page about"))
        XCTAssertNil(e.match(""))
    }

    func testUnicodeNormalizationAndFind() {
        XCTAssertEqual(e.match("ＳＣＲＯＬＬ　ＤＯＷＮ")?.action, .scroll(.down))   // full-width
        XCTAssertEqual(e.match("find rose gold")?.action, .find("rose gold"))
        XCTAssertEqual(TextNormalizer.detectScript("கீழே"), .tamil)
        XCTAssertTrue(TextNormalizer.isRightToLeft("انزل"))
        XCTAssertEqual(TextNormalizer.languageHint("नीचे"), "hi")
    }

    func testExtensibleDictionary() {
        var x = ReflexEngine()
        XCTAssertNil(x.match("descer"))
        x.extend(language: "pt", action: .scroll(.down), phrases: ["descer", "rolar para baixo"])
        XCTAssertEqual(x.match("rolar para baixo")?.action, .scroll(.down))
    }

    func testCloseTabIsNotSideEffectFree() {
        XCTAssertFalse(CanonicalAction.closeTab.isSideEffectFree)
        XCTAssertTrue(CanonicalAction.scroll(.down).isSideEffectFree)
    }

    func testStopLatch() {
        XCTAssertTrue(e.isStop("stop"))
        XCTAssertTrue(e.isStop("Thozha, நிறுத்து"))
        XCTAssertFalse(e.isStop("stop loading"))
        let a = ExecutionArbiter()
        a.latchStop()
        XCTAssertEqual(a.decide(toolID: "1", fingerprint: "scroll", source: .model), .stopped)
        a.userSpoke()
        XCTAssertEqual(a.decide(toolID: "1", fingerprint: "scroll", source: .model), .execute)
    }

    // MARK: predictor

    func testPredictionPreparedThenDiscardedWhenSpeechChanges() {
        let p = IntentPredictor()
        XCTAssertEqual(p.append("scroll down", now: 1)?.match.action, .scroll(.down))
        XCTAssertNil(p.append(" and open the second", now: 2))   // intent changed → no prepared reflex
        XCTAssertEqual(p.discardedPredictions, 1)
        XCTAssertNil(p.confirmIfStable(stableFor: 10, now: 1_000))
    }

    func testConfirmOnlyAfterStableAndOnlyOnce() {
        let p = IntentPredictor()
        p.append("go back", now: 100)
        XCTAssertNil(p.confirmIfStable(stableFor: 300, now: 200))     // not yet stable: no side effect
        XCTAssertNotNil(p.confirmIfStable(stableFor: 300, now: 500))
        XCTAssertNil(p.confirmIfStable(stableFor: 300, now: 900))     // exactly once
        p.reset()
        XCTAssertFalse(p.consumedThisTurn)
    }

    func testPredictorDoesNotCommitExactPrefixWithConflictingContinuation() {
        let p = IntentPredictor()
        p.append("scroll", now: 1)
        XCTAssertNil(p.confirmIfStable(stableFor: 300, now: 500), "bare 'scroll' is also the start of scroll-up/top commands")
        p.append(" up", now: 600)
        XCTAssertEqual(p.confirmIfStable(stableFor: 300, now: 901)?.match.action, .scroll(.up))

        let back = IntentPredictor()
        back.append("back", now: 1)
        XCTAssertNil(back.confirmIfStable(stableFor: 300, now: 500), "bare 'back' is also the start of 'back to top'")
    }

    // MARK: arbiter

    func testModelDuplicateOfReflexIsSuppressed() {
        let a = ExecutionArbiter()
        let fp = CanonicalAction.scroll(.down).fingerprint
        XCTAssertEqual(a.decide(toolID: nil, fingerprint: fp, source: .reflex, now: 0), .execute)
        // Gemini issues the same scroll a moment later.
        XCTAssertEqual(a.decide(toolID: "g1", fingerprint: CanonicalAction.fingerprint(params: ["action": "scroll"]), source: .model, now: 500_000_000),
                       .duplicate(previousSource: "reflex"))
        XCTAssertEqual(a.suppressedDuplicates, 1)
        // Replay of the same provider ID never runs again.
        XCTAssertEqual(a.decide(toolID: "g1", fingerprint: "x", source: .model, now: 600_000_000), .replay)
        // After the window a deliberate repeat is allowed.
        XCTAssertEqual(a.decide(toolID: "g2", fingerprint: fp, source: .model, now: 9_000_000_000), .execute)
    }

    func testSameSourceRepeatsAreAllowed() {
        // "scroll down" twice from the user is two real requests.
        let a = ExecutionArbiter()
        XCTAssertEqual(a.decide(toolID: "a", fingerprint: "scroll|direction=down", source: .model, now: 0), .execute)
        XCTAssertEqual(a.decide(toolID: "b", fingerprint: "scroll|direction=down", source: .model, now: 1), .execute)
    }

    // MARK: latency, budget, frames

    func testLatencyPercentiles() {
        let t = LatencyTrace()
        for i in 1...10 { t.begin(now: 0); t.mark(.dispatch, now: UInt64(i) * 1_000_000) }
        let s = t.summary().first { $0.key == "transcriptFirst→dispatch" }!
        XCTAssertEqual(s.count, 10); XCTAssertEqual(s.max, 10); XCTAssertEqual(s.p50, 6, accuracy: 1)
    }

    func testProviderBudgetBackoffAndInflightDedupe() {
        let b = ProviderBudget(); b.perMinute[.agent] = 2
        XCTAssertEqual(b.request(.agent, key: "k", now: 1), .allow)
        XCTAssertEqual(b.request(.agent, key: "k", now: 2), .duplicateInFlight)
        b.finish(key: "k", rateLimited: true, now: 3)
        if case .backoff = b.request(.agent, now: 4) {} else { XCTFail("expected backoff") }
        XCTAssertFalse(ProviderBudget.mayRetry(attempt: 0, consequential: true))
        XCTAssertTrue(ProviderBudget.mayRetry(attempt: 0, consequential: false))
        XCTAssertFalse(ProviderBudget.mayRetry(attempt: 1, consequential: false))
    }

    func testVisualFrameBudget() {
        var v = VisualFrameBudget(minIntervalNanos: 1_000, maxFramesPerMinute: 2)
        XCTAssertFalse(v.admit(changed: false, now: 1))
        XCTAssertTrue(v.admit(changed: true, now: 1))
        XCTAssertFalse(v.admit(changed: true, now: 500))       // interval
        XCTAssertTrue(v.admit(changed: true, now: 2_000))
        XCTAssertFalse(v.admit(changed: true, now: 5_000))     // per-minute budget
    }

    func testBackgroundContextIsNotATurn() {
        let m = LiveSession.contextMessage("page changed")
        let c = m["clientContent"] as? [String: Any]
        XCTAssertEqual(c?["turnComplete"] as? Bool, false)
        XCTAssertNil(m["realtimeInput"])
    }
}
