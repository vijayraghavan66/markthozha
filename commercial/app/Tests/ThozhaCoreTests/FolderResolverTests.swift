import XCTest
@testable import ThozhaCore

final class FolderResolverTests: XCTestCase {
    var home: String!
    override func setUp() {
        home = NSTemporaryDirectory() + "fr-" + UUID().uuidString
        for d in ["Desktop/450-test-data", "Desktop/Client Files", "Desktop/கோப்பு-தமிழ்", "Downloads", "Documents/dup", "Desktop/dup"] {
            try! FileManager.default.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true)
        }
        FileManager.default.createFile(atPath: home + "/Desktop/notafolder", contents: Data())
        try! FileManager.default.createSymbolicLink(atPath: home + "/Desktop/linked", withDestinationPath: home + "/Desktop/Client Files")
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    func testParse() {
        XCTAssertEqual(FolderResolver.parseNamed("open the folder named 450-test-data on my Desktop")?.name, "450-test-data")
        XCTAssertEqual(FolderResolver.parseNamed("open the folder named 450-test-data on my Desktop")?.parent, "desktop")
        XCTAssertEqual(FolderResolver.parseNamed("open Client Files folder in downloads")?.name, "Client Files")
        XCTAssertEqual(FolderResolver.parseNamed("open folder “dup”")?.name, "dup")
        XCTAssertNil(FolderResolver.parseNamed("open safari"))
        XCTAssertNil(FolderResolver.parseNamed("open the downloads folder"))   // handled by standard folders
        XCTAssertNil(FolderResolver.parseNamed("open folder ../etc"))
    }

    func testResolve() {
        XCTAssertEqual(FolderResolver.resolve(name: "450-test-data", parent: "desktop", home: home), .found(home + "/Desktop/450-test-data"))
        XCTAssertEqual(FolderResolver.resolve(name: "client files", parent: nil, home: home), .found(home + "/Desktop/Client Files"))
        if case .found = FolderResolver.resolve(name: "கோப்பு-தமிழ்", parent: "desktop", home: home) {} else { XCTFail("unicode") }
        if case .missing = FolderResolver.resolve(name: "nope", parent: "desktop", home: home) {} else { XCTFail("missing") }
        if case .missing = FolderResolver.resolve(name: "notafolder", parent: "desktop", home: home) {} else { XCTFail("file is not a folder") }
        if case .ambiguous(let ps) = FolderResolver.resolve(name: "dup", parent: nil, home: home) { XCTAssertEqual(ps.count, 2) } else { XCTFail("ambiguous") }
        if case .found = FolderResolver.resolve(name: "linked", parent: "desktop", home: home) {} else { XCTFail("symlink to dir") }
    }

    func testLocalIntentRoutesNamedFolderNatively() {
        XCTAssertEqual(LocalIntent.parse("open the folder named 450-test-data on my Desktop", home: home), .openFolder(home + "/Desktop/450-test-data"))
        XCTAssertEqual(LocalIntent.parse("open the nope folder on my desktop", home: home), .openNamedFolder(name: "nope", parent: "desktop"))
        XCTAssertEqual(LocalIntent.parse("open downloads", home: home), .openFolder(home + "/Downloads"))
    }
}
