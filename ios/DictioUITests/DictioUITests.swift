import UIKit
import XCTest

@MainActor
final class DictioUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }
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
        XCTAssertTrue(remove.isSelected)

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

    func testPausingHistoryKeepsTheSearchExamplesAndRemembersTheirFold() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY > app.frame.midY / 2, "Needs the compact title page")
        app.buttons["About Dictio"].tap()
        app.buttons["Privacy & history"].tap()
        let history = app.switches["Keep recent words"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.navigationBars["Privacy & history"].buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Recent words are paused."].waitForExistence(timeout: 5))
        let example = app.buttons.containing(NSPredicate(format: "label CONTAINS 'cr?ss'")).firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 3))
        let patterns = app.buttons["Search patterns"]
        patterns.tap()
        XCTAssertTrue(example.waitForNonExistence(timeout: 3))
        field.tap()
        app.typeText("serene")
        XCTAssertTrue(app.buttons["Highlight and save serene"].waitForExistence(timeout: 5))
        app.buttons["Clear text"].tap()
        XCTAssertTrue(patterns.waitForExistence(timeout: 4))
        XCTAssertFalse(example.exists)
        patterns.tap()
        example.tap()
        XCTAssertEqual(field.value as? String, "cr?ss")
        XCTAssertFalse(app.buttons["Clear recent words"].exists)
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

    func testSavedKeepsTheVisibleWordsAcrossShelvesAndTyping() throws {
        app.launchArguments.append("-populateSaved")
        app.launch()
        let saved = app.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        let first = list.buttons.firstMatch.label
        for _ in 0..<2 { list.swipeUp(velocity: .slow) }
        let visible = list.buttons.allElementsBoundByIndex.filter(\.isHittable)
        let label = try XCTUnwrap(visible.dropFirst().first).label
        XCTAssertNotEqual(first, label)
        let row = list.buttons[label].firstMatch
        XCTAssertTrue(row.isHittable)
        app.buttons["Recent"].tap()
        saved.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable)
        app.searchFields.firstMatch.tap()
        app.typeText("serene")
        XCTAssertTrue(app.buttons["Highlight and save serene"].waitForExistence(timeout: 5))
        app.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable)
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
        XCTAssertEqual(undo.isSelected, !wasSaved)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "serenity")
        undo.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertEqual(action.isSelected, wasSaved)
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
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        // A misspelled launch argument silently leaves the default size.
        XCTAssertGreaterThan(field.frame.height, 60)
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
        let meaning = self.meaning("Calm, peaceful, unruffled.")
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

    func testRotationKeepsTheInlineDefinitionAndTheCurrentSection() {
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15))
        app.typeText("serene\n")
        let meaning = self.meaning("Calm, peaceful, unruffled.")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        app.buttons["Collapse definition"].tap()
        let expand = app.buttons["Expand definition"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        device.orientation = .landscapeLeft
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(expand.isHittable)
        XCTAssertTrue(app.buttons["Open calm"].isHittable)
        app.buttons["Jump to section"].firstMatch.tap()
        app.buttons["Nearby words"].firstMatch.tap()
        let nearby = app.scrollViews.staticTexts["Nearby words"].firstMatch
        XCTAssertTrue(nearby.waitForExistence(timeout: 5) && nearby.isHittable)
        device.orientation = .portrait
        XCTAssertTrue(nearby.waitForExistence(timeout: 5) && nearby.isHittable)
        // The taller window can fit some earlier meanings above the heading.
        // They must not replace the section the reader asked for.
        device.orientation = .landscapeLeft
        XCTAssertTrue(nearby.waitForExistence(timeout: 5) && nearby.isHittable)
    }

    func testRotationKeepsALowerInlineDefinitionInReach() {
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15))
        app.typeText("serene\n")
        let example = app.scrollViews.staticTexts["Her Serene Highness"].firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 5))
        // On a shorter phone the example can start just below the fold.
        if !example.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(example.isHittable)
        example.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.5)).tap()
        let open = app.buttons["Open Highness"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5) && open.isHittable)
        device.orientation = .landscapeLeft
        XCTAssertTrue(open.waitForExistence(timeout: 5) && open.isHittable)
        app.buttons["Jump to section"].firstMatch.tap()
        app.buttons["Nearby words"].firstMatch.tap()
        device.orientation = .portrait
        let nearby = app.scrollViews.staticTexts["Nearby words"].firstMatch
        XCTAssertTrue(nearby.waitForExistence(timeout: 5) && nearby.isHittable)
    }

    func testDiscardedWidePreviewDoesNotReturnInAFreshLookup() throws {
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY > app.frame.midY / 2, "Needs a compact portrait layout")
        app.typeText("serene")
        let result = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serene,'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        device.orientation = .landscapeLeft
        if field.waitForExistence(timeout: 3) {
            try XCTSkipIf(field.frame.midY > app.frame.midY / 2, "Needs a wide landscape layout")
        }
        let meaning = self.meaning("Calm, peaceful, unruffled.")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let open = app.buttons["Open calm"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))

        device.orientation = .portrait
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        app.buttons["Clear text"].firstMatch.tap()
        field.tap()
        app.typeText("serene\n")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        XCTAssertFalse(open.exists)
    }

    func testPreviewFollowsTypingAgainAfterReturningInPortrait() throws {
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original }
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY > app.frame.midY / 2, "Needs a compact portrait layout")
        app.typeText("serene")
        XCTAssertTrue(app.buttons["Highlight and save serene"].waitForExistence(timeout: 5))
        device.orientation = .landscapeLeft
        if field.waitForExistence(timeout: 3) {
            try XCTSkipIf(field.frame.midY > app.frame.midY / 2, "Needs a wide landscape layout")
        }
        let meaning = self.meaning("Calm, peaceful, unruffled.")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let open = app.buttons["Open calm"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        device.orientation = .portrait
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        device.orientation = .landscapeLeft
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.buttons["Clear text"].firstMatch.tap()
        app.typeText("serenity")
        XCTAssertEqual(field.value as? String, "serenity")
        XCTAssertTrue(app.scrollViews.staticTexts["serenity"].firstMatch.waitForExistence(timeout: 5))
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

    func testDeletingLettersKeepsTheNewBestAnswerAtTheTop() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("said")
        XCTAssertTrue(app.buttons["Highlight and save said"].waitForExistence(timeout: 5))
        // "said" moves down the list when the search broadens to "s".
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        let best = app.buttons["Highlight and save S"].firstMatch
        XCTAssertTrue(best.waitForExistence(timeout: 5))
        XCTAssertTrue(best.isHittable)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "s")
    }

    func testSpellingSuggestionKeepsTheTypedWordAndItsOwnSaveButton() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("acommodate")
        let suggestion = app.buttons.containing(NSPredicate(
            format: "label BEGINSWITH 'Did you mean' AND label CONTAINS 'accommodate, verb'"
        )).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        let save = app.buttons["Highlight and save accommodate"].firstMatch
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertTrue(app.buttons["Remove highlight from accommodate"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "acommodate")
        XCTAssertTrue(suggestion.isHittable)
        suggestion.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["accommodate"].firstMatch.waitForExistence(timeout: 5))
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
        let more = app.buttons["16 more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let revealed = app.buttons["Similar: equanimitable"].firstMatch
        XCTAssertTrue(revealed.waitForExistence(timeout: 5))
        let related = app.buttons["Similar: calm"].firstMatch
        XCTAssertTrue(related.waitForExistence(timeout: 5))
        related.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(related.waitForExistence(timeout: 5))
        XCTAssertTrue(revealed.isHittable)
        XCTAssertTrue(meaning("Calm, peaceful, unruffled.").isHittable)
    }

    func testAccentedSpellingIsSavedAndReopensAsItself() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        // Follow a link to the accented word, so nothing has to type an accent.
        app.typeText("curriculum vitae\n")
        let link = app.buttons["Similar: résumé"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let save = app.buttons["Highlight and save résumé"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(app.scrollViews.staticTexts["resume"].firstMatch.exists)
        save.tap()
        let remove = app.buttons["Remove highlight from résumé"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isSelected)
        if app.searchFields.firstMatch.exists {
            app.buttons["Clear text"].tap()
        } else {
            app.buttons["New search"].tap()
        }
        let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "résumé, alternative spelling of resume")).firstMatch
        let base = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "resume,")).firstMatch
        for shelf in ["Recent", "Saved"] {
            XCTAssertTrue(app.buttons[shelf].waitForExistence(timeout: 5))
            app.buttons[shelf].tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5), shelf)
            XCTAssertFalse(base.exists, shelf)
        }
        row.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        let meaning = app.scrollViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "education and employment")).firstMatch
        XCTAssertTrue(meaning.waitForExistence(timeout: 5) && meaning.isHittable)
    }

    func testNearbyWordReturnsToTheSamePlace() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("run\n")
        let menu = app.buttons["Jump to section"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Nearby words"].firstMatch.tap()
        let current = app.scrollViews.staticTexts["Current word, run"].firstMatch
        let next = app.scrollViews.buttons["runaway"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isHittable)
        let position = current.frame.midY
        next.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["runaway"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isHittable)
        XCTAssertEqual(current.frame.midY, position, accuracy: 2)
    }

    func testSourceLinksOpenInTheBrowser() {
        let licence = findLicence()
        licence.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        safari.terminate()
    }

    /// The system's menu for a link loads the page as a preview. This app
    /// goes online only when a link is opened.
    func testHoldingASourceLinkLoadsNothing() throws {
        // XCTest waits a full minute for any link menu to settle.
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "The same view on iPad")
        findLicence().press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Open Link"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy Link"].firstMatch.exists)
        // The system's menu, with its preview, also offers this.
        XCTAssertFalse(app.buttons["Add to Reading List"].exists)
        XCTAssertEqual(app.webViews.count, 0)
    }

    /// Meanings are read with their number in front.
    private func meaning(_ text: String) -> XCUIElement {
        app.scrollViews.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", text)).firstMatch
    }

    private func findLicence() -> XCUIElement {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        app.typeText("serene\n")
        XCTAssertTrue(app.scrollViews.staticTexts["serene"].firstMatch.waitForExistence(timeout: 5))
        let licence = app.links["CC BY-SA 4.0"].firstMatch
        for _ in 0..<12 where !(licence.exists && licence.isHittable) { app.swipeUp() }
        XCTAssertTrue(licence.isHittable)
        return licence
    }

    func testSectionJumpsAfterExpandingLongEntry() throws {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("run\n")
        let menu = app.buttons["Jump to section"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))

        func jump(_ title: String, expecting text: String) {
            menu.tap()
            let item = app.buttons[title].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            item.tap()
            let target = meaning(text)
            XCTAssertTrue(target.waitForExistence(timeout: 5))
            XCTAssertTrue(target.isHittable)
        }

        jump("Thesaurus", expecting: "Thesaurus")
        let save = app.buttons["Highlight and save"]
        XCTAssertTrue(save.isHittable)
        save.tap()
        let remove = app.buttons["Remove highlight"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isSelected)
        XCTAssertTrue(app.scrollViews.staticTexts["Thesaurus"].firstMatch.isHittable)
        remove.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isSelected)
        jump("Top of entry", expecting: "To move swiftly.")
        let expand = app.buttons["54 more meanings"].firstMatch
        for _ in 0..<4 {
            if expand.exists && expand.isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.32))
            start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(expand.isHittable)
        // Bring the control well above the lower edge. The first newly
        // revealed sub-meaning belongs to sense 1, several rows earlier.
        let window = app.frame
        let position = (expand.frame.midY - window.minY) / window.height
        if position > 0.34 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: position))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.29))
            start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertTrue(expand.isHittable)
        expand.tap()
        let firstNewMeaning = app.scrollViews.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "To cover (a course or a distance) by running.")
        ).firstMatch
        XCTAssertTrue(firstNewMeaning.waitForExistence(timeout: 5) && firstNewMeaning.isHittable)
        jump("Origin", expecting: "Origin")
        jump("Nearby words", expecting: "Nearby words")
        jump("Top of entry", expecting: "To move swiftly.")
    }

    func testWideBackRestoresThePassageEvenWhenASavedWordMovesToTheFront() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY < app.frame.midY / 2)
        field.tap()
        app.typeText("serene")
        let save = app.buttons["Highlight and save serene"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        app.buttons["Clear text"].firstMatch.tap()
        app.buttons["Saved"].tap()
        let meaning = self.meaning("Calm, peaceful, unruffled.")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let open = app.buttons["Open calm"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let highlight = app.buttons["Highlight and save"]
        XCTAssertTrue(highlight.waitForExistence(timeout: 5))
        highlight.tap()
        XCTAssertTrue(app.buttons["Remove highlight"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.isHittable)
        app.buttons["Recent"].tap()
        XCTAssertTrue(app.scrollViews.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'serene,'")).firstMatch.exists)
    }

    func testWidePreviewDoesNotRecordTyping() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY < app.frame.midY / 2)
        field.tap()
        app.typeText("serene")
        let article = app.scrollViews.staticTexts["Her Serene Highness"].firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        app.typeKey(.command, modifierFlags: [])
        app.typeKey("f", modifierFlags: .command)
        XCTAssertEqual(field.value as? String, "serene")
        app.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(article.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Clear recent words"].exists)
        app.typeText("serene\n")
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        app.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Clear recent words"].waitForExistence(timeout: 5))
    }

    func testWideBackReturnsToTheSourceAfterEditingTheSidebar() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY < app.frame.midY / 2)
        field.tap()
        app.typeText("serene")
        let meaning = self.meaning("Calm, peaceful, unruffled.")
        XCTAssertTrue(meaning.waitForExistence(timeout: 5))
        meaning.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let open = app.buttons["Open calm"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.scrollViews.staticTexts["calm"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Clear text"].firstMatch.tap()
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.isHittable)
        field.tap()
        app.typeText("serenity")
        XCTAssertTrue(app.scrollViews.staticTexts["serenity"].firstMatch.waitForExistence(timeout: 5))
    }

    func testWidePatternExampleKeepsTheKeyboardReady() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try XCTSkipUnless(field.frame.midY < app.frame.midY / 2)
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'cr?ss'")).firstMatch.tap()
        XCTAssertEqual(field.value as? String, "cr?ss")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("ing")
        XCTAssertEqual(field.value as? String, "cr?ssing")
    }

    func testAccessibilityAudit() throws {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        app.typeText("run\n")
        XCTAssertTrue(app.staticTexts["run"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(meaning("To move swiftly.").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Highlight and save"].waitForExistence(timeout: 5))
        let viewport = app.scrollViews.containing(NSPredicate(format: "label ENDSWITH %@", "To move swiftly.")).firstMatch.frame
        try app.performAccessibilityAudit(for: [.contrast]) { issue in
            // The audit also checks preloaded rows behind the reading bar.
            // Only exclude nodes that have no visible area to sample.
            guard let element = issue.element, !element.frame.isEmpty else { return false }
            return !element.isHittable && !viewport.intersects(element.frame)
        }
        try app.performAccessibilityAudit(for: [.dynamicType, .elementDetection, .sufficientElementDescription, .trait])
    }
}
