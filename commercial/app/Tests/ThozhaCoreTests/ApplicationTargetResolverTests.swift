import XCTest
@testable import ThozhaCore

final class ApplicationTargetResolverTests: XCTestCase {
    private let installed = [
        ApplicationTargetResolver.InstalledApp(name: "Calculator", capability: .arithmetic),
        ApplicationTargetResolver.InstalledApp(name: "Notes", capability: .notes),
        ApplicationTargetResolver.InstalledApp(name: "TextEdit", capability: .textEditing),
        ApplicationTargetResolver.InstalledApp(name: "Safari", capability: .browsing),
        ApplicationTargetResolver.InstalledApp(name: "Camera", capability: .imageCapture),
    ]

    func testPreservesAnInstalledCompatibleAppName() {
        XCTAssertNil(ApplicationTargetResolver.clarification(
            requested: "Calculator", objective: "Calculate 24 times 17", installed: installed))
        XCTAssertEqual(ApplicationTargetResolver.capability(for: "com.apple.calculator"), .arithmetic)
    }

    func testExtractsOnlyAnExplicitAppMentionFromObjective() {
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Open the Camera app and say '24 times 17'"), "Camera")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Calculator open panni 25 into 16 calculate pannu"), "Calculator")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Please use Calculator to work out 26 times 17"), "Calculator")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Use Calculator to work out 21 times 14, verify the displayed result, and leave the app open."), "Calculator")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Can you calculate 36 times 19 in Calculator?"), "Calculator")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Open Notes and create a disposable test note"), "Notes")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Use Calculator to calculate 18 times 23, then use TextEdit to save the verified result and leave the document open."), "Calculator")
        XCTAssertNil(ApplicationTargetResolver.explicitApp(in: "Please calculate 18 times 23, then leave the document open."))
        XCTAssertNil(ApplicationTargetResolver.explicitApp(in: "Open the page and click Continue"))
        XCTAssertNil(ApplicationTargetResolver.explicitApp(in: "Translate this into Tamil, please"))
    }

    func testSentenceBreakBeforeAppNameIsNotPartOfTheName() {
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Thanks. Calculator open pani 24*24*24 calculate pannu."), "Calculator")
        XCTAssertEqual(ApplicationTargetResolver.explicitApp(in: "Ok, Calculator open panni 2 into 3"), "Calculator")
    }

    func testClarifiesWhenInstalledAppConflictsWithTheRequestedTask() {
        let message = ApplicationTargetResolver.clarification(
            requested: "Camera", objective: "Open Camera and calculate 24 times 17", installed: installed)
        XCTAssertEqual(message, "You named “Camera”, but this task needs calculation. Did you mean “Calculator”? I haven't started it.")
    }

    func testMissingAppCanSuggestOneCompatibleInstalledAppWithoutSubstitutingIt() {
        let message = ApplicationTargetResolver.clarification(
            requested: "Camara", objective: "Open Camara and calculate 24 time 17", installed: installed)
        XCTAssertEqual(message, "I heard “Camara”, but it isn't installed. This task appears to need calculation; did you mean “Calculator”? I haven't started it.")
    }

    func testAmbiguousCapabilityAsksWithoutChoosingAnApp() {
        let choices = installed + [ApplicationTargetResolver.InstalledApp(name: "Numbers", capability: .arithmetic)]
        let message = ApplicationTargetResolver.clarification(
            requested: "Other app", objective: "Compute 24 times 17", installed: choices)
        XCTAssertEqual(message, "I couldn't find an installed app named “Other app” for this calculation task. Which app did you mean? I haven't started it.")
    }

    func testUnclassifiedTaskOnlyReportsMissingTarget() {
        let message = ApplicationTargetResolver.clarification(
            requested: "Missing app", objective: "Open it and inspect", installed: installed)
        XCTAssertEqual(message, "I couldn't find an installed app named “Missing app”. Which app did you mean? I haven't started the task.")
    }
}
