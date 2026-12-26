import XCTest

@MainActor
final class DictioUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launch()
    }

    func testTypeOpenSaveAndReturn() {
        // Launching puts the cursor in the search field.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("serendip")
        let result = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serendipity'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()

        let save = app.buttons["Highlight and save"]
        if save.waitForExistence(timeout: 10) { save.tap() }
        XCTAssertTrue(app.buttons["Remove highlight"].waitForExistence(timeout: 10))

        app.buttons["New search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        app.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serendipity'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testAboutLinksToPrivacyAndSupport() {
        let about = app.buttons["About Dictio"]
        XCTAssertTrue(about.waitForExistence(timeout: 10))
        about.tap()
        for title in ["Privacy policy", "Get support on GitHub"] {
            let link = app.descendants(matching: .any)[title].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 5), title)
            XCTAssertTrue(link.isHittable, title)
        }
    }

    func testTheBestMatchIsInFullView() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        for (letters, word) in [("run", "run, "), ("ning", "running, "), (" water", "running water, ")] {
            app.typeText(letters)
            let match = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", word)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 10), word)
            XCTAssertGreaterThanOrEqual(match.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, word)
        }
    }

    func testAccessibilityAudit() throws {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("run\n")
        XCTAssertTrue(app.staticTexts["run"].firstMatch.waitForExistence(timeout: 10))
        try app.performAccessibilityAudit(for: [.contrast, .dynamicType, .elementDetection, .sufficientElementDescription, .trait]) { issue in
            let frame = issue.element?.frame ?? .zero
            print("Audit: \(issue.compactDescription) \(issue.element?.label ?? "") \(frame)")
            // iOS fades whatever scrolls behind its toolbars, on purpose.
            let faded = frame.maxY > self.app.frame.maxY - 150 || frame.minY < 120
            return issue.auditType == .contrast && faded
        }
    }
}
