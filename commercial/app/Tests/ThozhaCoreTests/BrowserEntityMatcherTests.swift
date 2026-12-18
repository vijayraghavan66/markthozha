import XCTest
@testable import ThozhaCore

/// Reproduces the reported shopping failure ("open the rose gold one") and the generalized cases.
final class BrowserEntityMatcherTests: XCTestCase {
    typealias C = BrowserEntityMatcher.Candidate
    // Realistic Amazon-style result labels (from the reported session's page titles, anonymised).
    let kurtas = [
        C(id: "e1", label: "DIWAS by Manyavar Men's Viscose Embroidered Kurta Dark Blue ₹999"),
        C(id: "e2", label: "Men's Silk Blend Kurta Pink ₹699"),
        C(id: "e3", label: "Men's Jacquard Kurta Set Peach ₹629"),
        C(id: "e4", label: "Men's Festive Kurta Rose Gold Sequin ₹1,299"),
        C(id: "e5", label: "Men's Wedding Kurta Champagne Gold ₹1,499"),
        C(id: "e6", label: "Men's Kurta Beige ₹549"),
        C(id: "e7", label: "Men's Kurta Rose Pink ₹799"),
    ]

    func testRoseGoldResolvesExactlyOneAndNotNeighbouringColours() {
        XCTAssertEqual(BrowserEntityMatcher.resolve("open the rose gold one", among: kurtas), .match(kurtas[3], basis: "only item matching rose gold"))
    }
    func testGoldAloneIsAmbiguousNotRandom() {
        guard case .ambiguous(let cs) = BrowserEntityMatcher.resolve("the gold one", among: kurtas) else { return XCTFail() }
        XCTAssertEqual(Set(cs.map(\.id)), ["e4", "e5"])
    }
    func testMissingColourIsNoMatchNotFallback() {
        guard case .none = BrowserEntityMatcher.resolve("the maroon one", among: kurtas) else { return XCTFail() }
    }
    func testCheapest() {
        guard case .match(let c, _) = BrowserEntityMatcher.resolve("open the cheapest one", among: kurtas) else { return XCTFail() }
        XCTAssertEqual(c.id, "e6")
    }
    func testSpecWithUnits() {
        let laptops = [C(id: "a", label: "Laptop 8 GB RAM 512GB SSD $699"), C(id: "b", label: "Laptop 16GB RAM 1 TB SSD $999"), C(id: "c", label: "Black Laptop 32 GB RAM $1499")]
        guard case .match(let c, _) = BrowserEntityMatcher.resolve("the one with 16 GB RAM", among: laptops) else { return XCTFail() }
        XCTAssertEqual(c.id, "b")
        guard case .match(let k, _) = BrowserEntityMatcher.resolve("open the black one", among: laptops) else { return XCTFail() }
        XCTAssertEqual(k.id, "c")
    }
    func testDestinationVerification() {
        XCTAssertEqual(BrowserEntityMatcher.verifyDestination(title: "Buy Men's Festive Kurta (Rose Gold, L) at Amazon.in", descriptor: "rose gold"), .matches)
        XCTAssertEqual(BrowserEntityMatcher.verifyDestination(title: "Buy DIWAS Kurta (Dark Blue, M) at Amazon.in", descriptor: "rose gold"), .mismatch)
        XCTAssertEqual(BrowserEntityMatcher.verifyDestination(title: "Kurta Rose Pink", descriptor: "rose gold"), .mismatch)
    }
    func testDuplicateNavigationDropped() {
        let d = NavigationDeduper(window: 4); let t0 = Date()
        XCTAssertTrue(d.shouldNavigate("https://shop.example/p/1#x", now: t0))
        XCTAssertFalse(d.shouldNavigate("https://shop.example/p/1", now: t0.addingTimeInterval(1)))
        XCTAssertTrue(d.shouldNavigate("https://shop.example/p/2", now: t0.addingTimeInterval(1.5)))
        XCTAssertTrue(d.shouldNavigate("https://shop.example/p/1", now: t0.addingTimeInterval(9)))
    }
}
