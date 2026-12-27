import XCTest

@MainActor
final class DictioUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments.append("-isolatedLibrary")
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
        let remove = app.buttons["Remove highlight"]
        if !remove.exists {
            XCTAssertTrue(save.waitForExistence(timeout: 10))
            save.tap()
        }
        XCTAssertTrue(remove.waitForExistence(timeout: 10))

        if app.searchFields.firstMatch.exists {
            app.buttons["Clear text"].tap()
        } else {
            app.buttons["New search"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        }
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 10))
        app.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serendipity'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testKeyboardShortcutsSaveAndReturnToTyping() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("serenity\n")
        XCTAssertTrue(app.buttons["Highlight and save"].waitForExistence(timeout: 5))
        // Switch XCTest from software typing to hardware events with a
        // modifier alone. Each shortcut below must work on its first press.
        app.typeKey(.command, modifierFlags: [])
        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Remove highlight"].waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        app.typeText("went")
        XCTAssertTrue(app.buttons["Highlight and save went"].waitForExistence(timeout: 5))
    }

    func testAboutLinksToPrivacyAndSupport() {
        let about = app.buttons["About Dictio"]
        XCTAssertTrue(about.waitForExistence(timeout: 10))
        about.tap()
        let support = app.descendants(matching: .any)["Get support on GitHub"].firstMatch
        XCTAssertTrue(support.waitForExistence(timeout: 5))
        XCTAssertTrue(support.isHittable)
        XCTAssertFalse(app.switches["Keep recent words"].exists)
        app.buttons["Privacy & history"].tap()
        XCTAssertTrue(app.switches["Keep recent words"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Privacy policy"].firstMatch.isHittable)
    }

    func testClearFromRecentKeepsSavedAndOffersAnotherSearch() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        let clear = app.buttons["Clear recent words"].firstMatch
        XCTAssertFalse(clear.exists)
        app.typeText("serene\n")
        let save = app.buttons["Highlight and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        if app.searchFields.firstMatch.exists {
            app.buttons["Clear text"].tap()
        } else {
            app.buttons["New search"].tap()
        }
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let confirm = app.buttons["Clear history"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
            clear.tap()
        }
        confirm.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        app.buttons["Saved"].tap()
        let saved = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serene'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        app.buttons["Recent"].tap()
        app.searchFields.firstMatch.tap()
        app.typeText("zzzzqqqq")
        let pattern = app.buttons.containing(NSPredicate(format: "label CONTAINS '*ology'")).firstMatch
        XCTAssertTrue(pattern.waitForExistence(timeout: 5))
        pattern.tap()
        XCTAssertTrue(app.buttons["Highlight and save technology"].waitForExistence(timeout: 5))
    }

    func testSaveFirstAnswerWithoutNavigating() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("serenity")
        let save = app.buttons["Highlight and save serenity"]
        let remove = app.buttons["Remove highlight from serenity"]
        let wasSaved = !save.waitForExistence(timeout: 3)
        let action = wasSaved ? remove : save
        let undo = wasSaved ? save : remove
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "serenity")
        undo.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
    }

    func testUndoRestoresRemovedWordWithoutOpeningIt() {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        app.typeText("chrysalis")
        let highlight = app.buttons["Highlight and save chrysalis"]
        XCTAssertTrue(highlight.waitForExistence(timeout: 5))
        highlight.tap()
        app.buttons["Clear text"].tap()
        app.buttons["Saved"].tap()
        let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'chrysalis'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        let remove = app.buttons["Remove"]
        if remove.waitForExistence(timeout: 1) { remove.tap() }
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        app.buttons["Recent"].tap()
        XCTAssertFalse(app.buttons["Clear recent words"].exists)
    }

    func testLargeTextFormAnswerAndSavedMenu() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        app.launch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        app.typeText("went")
        let answer = app.buttons.containing(NSPredicate(format: "label CONTAINS 'simple past of go' AND label CONTAINS 'move or travel'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertTrue(answer.isHittable)
        let highlight = app.buttons["Highlight and save went"]
        XCTAssertTrue(highlight.isHittable)
        highlight.tap()
        app.buttons["Clear text"].tap()
        app.buttons["Saved"].tap()
        let options = app.buttons["Import or export saved words"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        XCTAssertTrue(app.buttons["Export saved words"].waitForExistence(timeout: 5))
    }

    func testInlineLookupFoldsAndSurvivesOpeningTheWord() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("serene\n")
        let meaning = app.scrollViews.staticTexts["Calm, peaceful, unruffled."].firstMatch
        XCTAssertTrue(meaning.waitForExistence(timeout: 10))
        // Tap the first word of this known, single-line definition.
        let firstWord = meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5))
        firstWord.tap()
        let open = app.buttons["Open calm"]
        let collapse = app.buttons["Collapse definition"]
        let expand = app.buttons["Expand definition"]
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        collapse.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(open.exists)
        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        firstWord.tap()
        XCTAssertTrue(open.waitForNonExistence(timeout: 5))
    }

    func testSubmitLeadingWildcardOpensTheBestMatch() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("*ology\n")
        XCTAssertTrue(app.scrollViews.staticTexts["technology"].firstMatch.waitForExistence(timeout: 10))
        if !app.searchFields.firstMatch.exists {
            app.buttons["New search"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            app.typeText("serene")
            XCTAssertTrue(app.buttons["Highlight and save serene"].waitForExistence(timeout: 5)
                          || app.buttons["Remove highlight from serene"].exists)
        }
    }

    func testTheBestMatchIsInFullView() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        for (letters, word) in [("run", "run, "), ("ning", "running, "), (" water", "running water, ")] {
            app.typeText(letters)
            let match = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", word)).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 10), word)
            let field = app.searchFields.firstMatch.frame
            XCTAssertTrue(match.isHittable)
            // The sidebar's field sits above the results, the phone's below.
            if field.midY < app.frame.midY / 2 {
                XCTAssertGreaterThanOrEqual(match.frame.minY, field.maxY - 1, word)
            } else {
                XCTAssertLessThanOrEqual(match.frame.maxY, field.minY, word)
            }
        }
    }

    func testRelatedWordOpensAndReturnsToTheSameDefinition() throws {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("serene\n")
        let related = app.buttons["Similar: calm"].firstMatch
        XCTAssertTrue(related.waitForExistence(timeout: 5))
        related.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(related.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Calm, peaceful, unruffled."].firstMatch.isHittable)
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
