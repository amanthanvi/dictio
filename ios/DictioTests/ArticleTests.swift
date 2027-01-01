import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Dictio

@MainActor
struct ArticleTests {
    private func withArticle(
        count: Int = 80, word: String = "still", folded: Int = 0, ipa: [Pronunciation] = [],
        _ run: @MainActor (ArticleView, EntryPlan) throws -> Void
    ) throws {
        let senses = (0..<count).map { number in
            Sense(label: "", gloss: "Calm meaning \(number).", to: "", examples: ["Still example \(number)."],
                  similar: [], opposite: [], sub: [], more: number >= count - folded)
        }
        let part = Part(pos: "adjective", forms: [], ipa: [], senses: senses, groups: [])
        var parts = [part]
        if folded > 1 {
            parts.append(Part(pos: "noun", forms: [], ipa: [], senses: Array(senses.prefix(count - folded)), groups: []))
        }
        let origin = Homograph(origin: "A short origin.", parts: parts)
        let entry = Entry(also: [], ipa: ipa, words: [origin], thesaurus: [])
        try withArticle(page: Page(word: word, entry: entry, lookalikes: [], before: [], after: ["stilly"]), run)
    }

    private func withArticle(
        page: Page, _ run: @MainActor (ArticleView, EntryPlan) throws -> Void
    ) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plan = EntryPlan.build(for: page)
        let (host, state) = try mountArticle(plan, library: Library(folder: folder))
        defer { host.view.removeFromSuperview() }
        let article = try #require(state.article)
        article.updatePropertiesIfNeeded()
        try run(article, plan)
    }

    private func mountArticle(_ plan: EntryPlan, library: Library) throws -> (UIViewController, EntryState) {
        let state = EntryState(plan: plan)
        let host = UIHostingController(rootView: Article(plan: plan, state: state, showsIndex: true).environment(library))
        let window = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        host.view.frame = CGRect(x: 0, y: 0, width: 340, height: 390)
        window.addSubview(host.view)
        host.view.layoutIfNeeded()
        return (host, state)
    }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func withResult(
        _ row: HitRow, width: CGFloat, scale: CGFloat = 3, disabled: Bool = false,
        size: DynamicTypeSize = .large, direction: LayoutDirection = .leftToRight,
        _ check: @MainActor (HeadwordView, UIView, [UILabel]) throws -> Void
    ) throws {
        let host = UIHostingController(rootView: row
            .disabled(disabled)
            .environment(\.displayScale, scale)
            .environment(\.layoutDirection, direction)
            .dynamicTypeSize(size))
        let window = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        // Labels adopt an overridden text size only once they are in the window.
        // The app never overrides it, so fit them again as if it were the phone's.
        window.addSubview(host.view)
        defer { host.view.removeFromSuperview() }
        for width in [width + 1, width] {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 820)
            host.view.layoutIfNeeded()
        }
        let word = try #require(descendants(HeadwordView.self, in: host.view).first)
        let container = try #require(word.superview)
        try check(word, container, container.subviews.compactMap { $0 as? UILabel })
    }

    @Test func resultLabelsLandOnPixelsAndLeaveRoomForTheMarker() throws {
        let hit = Hit(word: "serene", pos: "adjective", gloss: "Calm, peaceful, unruffled.", form: false)
        for scale: CGFloat in [2, 3] {
            for first in [false, true] {
                let row = HitRow(hit: hit, first: first, saved: true)
                try withResult(row, width: 340, scale: scale) { word, container, labels in
                    #expect(labels.count == 2)
                    for label in labels {
                        let y = label.frame.minY * scale
                        #expect(abs(y - y.rounded()) < 0.001)
                    }
                    let bleed: CGFloat = first ? 4 : 2
                    let line = word.bounds.insetBy(dx: word.alignmentRectInsets.left - bleed, dy: 0)
                    let stroke = Highlighter.path(in: line, width: line.width).boundingBoxOfPath
                    #expect(word.bounds.contains(stroke))
                    #expect(word.singleLine)
                    #expect(word.accessibilityValue == "Saved")
                    #expect(container.bounds.width == 340)
                }
            }
        }
    }

    @Test func largeSpellingSuggestionsKeepTheLastLettersTogether() throws {
        let hit = Hit(word: "accommodate", pos: "verb", gloss: "To provide sufficient space for.", form: false)
        for direction: LayoutDirection in [.leftToRight, .rightToLeft] {
            try withResult(HitRow(hit: hit, first: true, saved: true), width: 350, size: .accessibility3, direction: direction) { word, container, _ in
                let icon = try #require(container.subviews.compactMap { $0 as? UIImageView }.first)
                let line = try #require(word.layout?.lines.last)
                #expect(!word.singleLine)
                let arrow = icon.alignmentRect(forFrame: icon.frame)
                #expect(abs(arrow.midY - word.frame.minY - (line.top + line.bottom) / 2) < 1)
                #expect(container.bounds.contains(arrow))
                let width = CTLineGetTypographicBounds(line.line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line.line)
                let edge = word.frame.minX + word.alignmentRectInsets.left + line.originX
                let gap = direction == .leftToRight ? arrow.minX - edge - width : edge - arrow.maxX
                #expect(abs(gap - 8) < 1)
                let full = word.fit(1500)
                let size = word.fit(ceil(full.width * 0.94))
                let layout = try #require(word.layout)
                #expect(layout.lines.count == 2)
                #expect(layout.lines.allSatisfy { $0.utf16Range.count >= 3 })
                #expect(layout.lines.flatMap { $0.utf16Range } == Array(0..<hit.word.utf16.count))
                #expect(size.height >= full.height * 1.8)
                #expect(word.accessibilityLabel == hit.word)
            }
        }
    }

    @Test func recoveryRowsKeepLongRelationsInsideNarrowColumns() throws {
        let relation = "alternative spelling of resume (“a summary, especially of employment history”)"
        let hit = Hit(word: "résumé", pos: relation, gloss: "", form: true)
        for direction: LayoutDirection in [.leftToRight, .rightToLeft] {
            for size: DynamicTypeSize in [.large, .accessibility3] {
                let row = HitRow(hit: hit, first: false, saved: false, recovery: true)
                try withResult(row, width: 218, size: size, direction: direction) { word, container, labels in
                    let part = try #require(labels.first)
                    #expect(labels.count == 1)
                    #expect(part.text == relation)
                    // Large type has room for the base word at the end.
                    let whole = part.sizeThatFits(CGSize(width: 218, height: CGFloat.greatestFiniteMagnitude)).height
                    #expect(part.numberOfLines == (size.isAccessibilitySize ? 0 : 1))
                    #expect(part.frame.height >= whole - 0.5 && container.bounds.height >= part.frame.maxY - 0.5)
                    if size.isAccessibilitySize { #expect(whole > part.font.lineHeight * 1.5) }
                    // A 2x screen measures in half points, which this 3x layout can round past the edge.
                    #expect(part.frame.minX >= 0 && part.frame.maxX < container.bounds.width + 0.5)
                    #expect(part.frame.minY >= word.frame.maxY)
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func neighbourChangedBetweenAJumpAndItsLayoutUsesTheRightFace(saved: Bool) throws {
        try withArticle { article, _ in
            @MainActor func check(_ saved: Bool) throws {
                article.updatePropertiesIfNeeded()
                article.layoutIfNeeded()
                let word = try #require(descendants(HeadwordView.self, in: article).first { $0.accessibilityLabel == "stilly" })
                let fresh = HeadwordView("stilly", 17, .body, article.style, plain: article.style.body)
                fresh.saved = saved
                let size = fresh.fit(300)
                #expect(word.saved == saved)
                #expect(word.layout?.size == size)
                #expect(abs(word.frame.height - size.height) < 0.5)
            }
            article.library.setSaved("stilly", !saved)
            article.state.jump(to: EntryPlan.neighbours)
            // A reload can arrive before the frame that shows the jump.
            article.library.setSaved("stilly", saved)
            try check(saved)
            article.library.setSaved("stilly", !saved)
            try check(!saved)
        }
    }

    @Test func pronunciationsNameTheirRegions() throws {
        let ipa = [Pronunciation(region: "US", text: "/ˈskɛd͡ʒ.ʊl/"), Pronunciation(region: "UK", text: "/ˈʃɛd͡ʒuːl/"), Pronunciation(region: "", text: "/x/")]
        try withArticle(ipa: ipa) { article, _ in
            let line = try #require(descendants(UIView.self, in: article).first { $0.accessibilityLabel == "Pronunciation" })
            #expect(line.accessibilityAttributedValue?.string == "US /ˈskɛd͡ʒ.ʊl/, UK /ˈʃɛd͡ʒuːl/, /x/")
        }
    }

    @Test func unavailableWordsRemainReadableAndDistinguishable() throws {
        let hit = Hit(word: "test spelling", pos: "", gloss: "Not in this edition", form: false)
        let row = HitRow(hit: hit, first: false, saved: true)
        try withResult(row, width: 284, disabled: true) { word, _, labels in
            #expect(word.alpha > 0 && word.alpha < 1)
            #expect(labels.first?.text == hit.gloss)
            #expect(labels.first?.alpha == 1)
        }
    }

    @Test(arguments: [false, true])
    func draggingTakesPrecedenceOverAPendingDefinition(afterUpdate: Bool) throws {
        try withArticle { article, plan in
            let id = ProseID(sense: 45, example: -1)
            let hit = Hit(word: "calm", pos: "adjective", gloss: "Peaceful and quiet.", form: false)
            let preview = InlineDefinition(source: id, index: 0, hit: hit)
            plan.preview.show(preview)
            if afterUpdate { article.updatePropertiesIfNeeded() }
            article.scrollViewWillBeginDragging(article)
            article.contentOffset.y = 90
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            #expect(abs(article.contentOffset.y - 90) < 1)
            #expect(plan.preview.current == preview)
            #expect(plan.preview.visibleSource == nil)

            plan.preview.toggleCollapse()
            plan.preview.toggleCollapse()
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            #expect(plan.preview.visibleSource == id)
        }
    }

    @Test(arguments: [false, true])
    func draggingTakesPrecedenceOverAPendingFold(afterUpdate: Bool) throws {
        try withArticle(folded: 1) { article, plan in
            let button = try #require(plan.blocks.first {
                if case .moreMeanings = $0.kind { return true }
                return false
            })
            guard case .moreMeanings(let fold, _) = button.kind else { return }
            article.state.togglePart(fold, button: button.id)
            if afterUpdate { article.updatePropertiesIfNeeded() }
            article.scrollViewWillBeginDragging(article)
            article.contentOffset.y = 90
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            #expect(abs(article.contentOffset.y - 90) < 1)
            #expect(fold.isExpanded)
            #expect(article.state.foldTarget == nil)

            article.state.togglePart(fold, button: button.id)
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            let row = try #require(descendants(ArticleBlock.self, in: article).first { $0.id == button.id })
            #expect(article.bounds.intersects(row.frame))
        }
    }

    @Test(arguments: [false, true], [CGFloat(-18), 19])
    func collapsingDuringADragKeepsTheFirstSurvivingRow(afterUpdate: Bool, drag: CGFloat) throws {
        try withArticle(folded: 40) { article, plan in
            let button = try #require(plan.blocks.first {
                if case .moreMeanings = $0.kind { return true }
                return false
            })
            guard case .moreMeanings(let fold, _) = button.kind else { return }
            @MainActor func buttonPosition() throws -> CGFloat {
                let row = try #require(descendants(ArticleBlock.self, in: article).first { $0.id == button.id })
                return row.frame.minY - article.bounds.minY
            }
            article.state.togglePart(fold, button: button.id)
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            article.scroll(to: button.id)
            article.layoutIfNeeded()
            article.contentOffset.y -= 230
            article.layoutIfNeeded()
            let start = try buttonPosition()
            #expect(abs(start - 230) < 1)
            let original = article.bounds.minY

            // The first visible meaning will disappear. Keep the button in
            // place while allowing the finger to move it in either direction.
            article.state.togglePart(fold, button: button.id)
            if afterUpdate { article.updatePropertiesIfNeeded() }
            article.scrollViewWillBeginDragging(article)
            article.contentOffset.y += drag
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            #expect(!fold.isExpanded)
            #expect(article.bounds.minY < original - 2 * article.bounds.height)
            let end = try buttonPosition()
            #expect(abs(end - (start - drag)) < 1)

            article.state.jump(to: EntryPlan.top)
            article.layoutIfNeeded()
            #expect(article.bounds.minY == 0)
        }
    }

    @Test func replacingAnOffscreenPreviewKeepsTheNewPassageInPlace() throws {
        try withArticle { article, plan in
            @MainActor func gloss(_ sense: Int) -> ProseTextView? {
                descendants(ProseTextView.self, in: article).first { $0.accessibilityLabel?.hasSuffix("Calm meaning \(sense).") == true }
            }
            @MainActor func show(_ number: Int) {
                let id = ProseID(sense: number, example: -1)
                let hit = Hit(word: "calm", pos: "adjective", gloss: "Peaceful and quiet.", form: false)
                plan.preview.show(InlineDefinition(source: id, index: 0, hit: hit))
                article.updatePropertiesIfNeeded()
                article.layoutIfNeeded()
            }
            let target = try #require(plan.blocks.first { block in
                if case .sense(let item, _) = block.kind { return item.id == 45 }
                return false
            })
            #expect(gloss(45) == nil)
            show(0)
            #expect(plan.preview.visibleSource?.sense == 0)
            article.scroll(to: target.id)
            article.layoutIfNeeded()
            #expect(gloss(0) == nil)
            let passage = try #require(gloss(45))
            let before = passage.convert(passage.bounds, to: article).minY - article.bounds.minY
            let layout = passage.layoutGeneration
            show(45)
            #expect(gloss(45) === passage)
            #expect(passage.layoutGeneration == layout)
            #expect(plan.preview.visibleSource?.sense == 45)
            let after = passage.convert(passage.bounds, to: article).minY - article.bounds.minY
            #expect(abs(before - after) < 1)
            plan.preview.toggleCollapse()
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            #expect(descendants(UIButton.self, in: article).contains { $0.accessibilityLabel == "Expand definition" })
            article.bounds.size.width = 285
            article.layoutIfNeeded()
            #expect(gloss(45) === passage)
            #expect(plan.preview.visibleSource?.sense == 45)
            #expect(plan.preview.current?.collapsed == true)
            article.scroll(to: EntryPlan.top)
            article.layoutIfNeeded()
            #expect(gloss(0)?.underlineRects.isEmpty == true)
            #expect(plan.preview.visibleSource == nil)
        }
    }

    @Test func switchingFromAMeaningToItsExampleKeepsBothTheExampleAndTrayVisible() throws {
        try withArticle { article, plan in
            let target = try #require(plan.blocks.first {
                if case .sense(let item, _) = $0.kind { return item.id == 15 }
                return false
            })
            article.scroll(to: target.id)
            article.layoutIfNeeded()
            @MainActor func show(_ example: Int) {
                let source = ProseID(sense: 15, example: example)
                let hit = Hit(word: "calm", pos: "adjective", gloss: "Peaceful and quiet.", form: false)
                plan.preview.show(InlineDefinition(source: source, index: 0, hit: hit))
                article.updatePropertiesIfNeeded()
                article.layoutIfNeeded()
            }
            show(-1)
            let example = try #require(descendants(ProseTextView.self, in: article).first { $0.accessibilityLabel == "Still example 15." })
            article.contentOffset.y = example.convert(example.bounds, to: article).minY - 20
            article.layoutIfNeeded()
            show(0)
            let tray = try #require(descendants(InlineTray.self, in: article).first)
            #expect(example.convert(example.bounds, to: article).minY >= article.bounds.minY - 0.5)
            #expect(tray.convert(tray.bounds, to: article).maxY <= article.bounds.maxY + 0.5)
        }
    }

    @Test func lookingUpTheCurrentEntryKeepsTheOpenPreviewAndExplainsWhy() throws {
        try withArticle { article, plan in
            article.state.tapWord(ProseID(sense: 0, example: -1), "Calm", true, 0)
            let original = try #require(plan.preview.current)
            article.state.tapWord(ProseID(sense: 0, example: 0), "Still", true, 0)
            #expect(plan.notice.message == "“still” is already open")
            #expect(plan.preview.current?.source == original.source)
            #expect(plan.preview.current?.hit == original.hit)
        }
    }

    @Test func headingRotorCrossesUnmountedPassagesInBothDirections() throws {
        try withArticle { article, _ in
            let rotor = try #require(article.accessibilityCustomRotors?.first { $0.systemRotorType == .heading })
            let first = try #require(descendants(UILabel.self, in: article).first { $0.text == "adjective" })
            let request = UIAccessibilityCustomRotorSearchPredicate()
            request.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: first, targetRange: nil)
            request.searchDirection = .next
            let origin = try #require(rotor.itemSearchBlock(request))
            let heading = try #require(origin.targetElement as? UIView)
            #expect(heading.accessibilityLabel == "Origin")
            #expect(heading.convert(heading.bounds, to: article).intersects(article.bounds))
            #expect(first.window == nil)
            request.currentItem = origin
            request.searchDirection = .previous
            let previous = try #require(rotor.itemSearchBlock(request)?.targetElement as? UIView)
            #expect(previous.accessibilityLabel == "adjective")
            #expect(previous.convert(previous.bounds, to: article).intersects(article.bounds))
            #expect(descendants(ProseTextView.self, in: article).count < 30)
        }
    }

    @Test func headingRotorFollowsTheRedirectLabelAndPronunciationAroundTheHeadword() throws {
        let page = try #require(Lexicon.shared.page("went"))
        try withArticle(page: page) { article, plan in
            let rotor = try #require(article.accessibilityCustomRotors?.first { $0.systemRotorType == .heading })
            let block = try #require(descendants(ArticleBlock.self, in: article).first { $0.id == EntryPlan.top })
            let subtitle = try #require(block.subviews.compactMap { $0 as? UILabel }.first { $0.text == "went: simple past of go" })
            let headword = try #require(block.headword)
            let pronunciation = try #require(block.subviews.first { $0.accessibilityLabel == "Pronunciation" })
            let request = UIAccessibilityCustomRotorSearchPredicate()

            request.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: subtitle, targetRange: nil)
            request.searchDirection = .previous
            #expect(rotor.itemSearchBlock(request) == nil)
            request.searchDirection = .next
            #expect(rotor.itemSearchBlock(request)?.targetElement === headword)

            request.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: pronunciation, targetRange: nil)
            request.searchDirection = .previous
            #expect(rotor.itemSearchBlock(request)?.targetElement === headword)
            request.searchDirection = .next
            let next = try #require(rotor.itemSearchBlock(request)?.targetElement as? UIView)
            #expect((next.superview as? ArticleBlock)?.id == plan.blocks.first?.id)
        }
    }

    @Test func measuringTheAccessibilityNeighbourPublishesTheFullContentHeight() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sense = Sense(label: "", gloss: "A time of isolation.", to: "", examples: [],
                          similar: [], opposite: [], sub: [], more: false)
        let part = Part(pos: "noun", forms: [], ipa: [], senses: [sense], groups: [])
        let originText = String(repeating: "An explanation of the history of this word. ", count: 48)
        let entry = Entry(also: [], ipa: [], words: [Homograph(origin: originText, parts: [part])], thesaurus: [])
        let page = Page(word: "quarantine", entry: entry, lookalikes: [], before: [], after: [])
        let plan = EntryPlan.build(for: page)
        let (host, state) = try mountArticle(plan, library: Library(folder: folder))
        defer { host.view.removeFromSuperview() }
        let article = try #require(state.article)
        article.updatePropertiesIfNeeded()
        article.layoutIfNeeded()
        // The first layout schedules overscan on the next main-queue turn.
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { ready.resume() }
        }

        let origin = try #require(descendants(ArticleBlock.self, in: article).first { $0.heading?.accessibilityLabel == "Origin" })
        try #require(origin.frame.minY < article.bounds.maxY && origin.frame.maxY > article.bounds.maxY + article.bounds.height / 2)
        article.remeasure(origin)
        // Inspect the same pass that measures the source beyond overscan.
        article.layoutSubviews()
        let source = try #require(descendants(ArticleBlock.self, in: article).first { $0.id == ArticleView.Item.sourceID })
        #expect(abs(article.contentSize.height - source.frame.maxY) < 0.5)
    }

    @Test func meaningsAreReadWithTheirNumberInOneStop() throws {
        func sense(_ gloss: String, more: Bool = false, sub: [Sense] = []) -> Sense {
            Sense(label: gloss == "Second." ? "dated" : "", gloss: gloss, to: "", examples: ["Use of \(gloss)"],
                  similar: [], opposite: [], sub: sub, more: more)
        }
        let part = Part(pos: "noun", forms: [], ipa: [], senses: [
            sense("Hidden.", more: true), sense("First.", sub: [sense("Inner.")]), sense("Second."),
        ], groups: [])
        let entry = Entry(also: [], ipa: [], words: [Homograph(origin: "", parts: [part])], thesaurus: [])
        try withArticle(page: Page(word: "number", entry: entry, lookalikes: [], before: [], after: [])) { article, _ in
            func spoken() -> [String] {
                article.updatePropertiesIfNeeded()
                article.layoutIfNeeded()
                return article.subviews.compactMap { $0 as? ArticleBlock }.flatMap { block in
                    // The number itself must not be a second stop.
                    block.subviews.filter { $0 is ProseTextView || ($0 is UILabel && $0.isAccessibilityElement) }
                }.compactMap { $0.accessibilityLabel }.filter { !["number", "noun"].contains($0) }
            }
            #expect(spoken().prefix(6) == ["1, First.", "Use of First.", "a, Inner.", "Use of Inner.", "2, dated. Second.", "Use of Second."])
            let more = try #require(descendants(UIButton.self, in: article).first { $0.accessibilityLabel == "1 more meaning" })
            more.sendActions(for: .primaryActionTriggered)
            #expect(spoken().prefix(4) == ["1, Hidden.", "Use of Hidden.", "2, First.", "Use of First."])
        }
    }

    @Test func viewsStayInReadingOrder() throws {
        try withArticle { article, _ in
            for section in [EntryPlan.top, EntryPlan.neighbours, EntryPlan.top] {
                article.state.jump(to: section)
                article.layoutIfNeeded()
                let tops = article.subviews.filter { $0 is ArticleBlock }.map(\.frame.minY)
                #expect(tops.count > 1 && tops == tops.sorted())
            }
            // A definition opened from a meaning is read before its example.
            let meaning = try #require(descendants(ProseTextView.self, in: article).first { $0.accessibilityLabel?.hasSuffix("Calm meaning 0.") == true })
            let example = try #require(descendants(ProseTextView.self, in: article).first { $0.accessibilityLabel == "Still example 0." })
            try #require(meaning.tap(at: CGPoint(x: 4, y: meaning.bounds.midY)) == 0)
            article.updatePropertiesIfNeeded()
            article.layoutIfNeeded()
            let tray = try #require(descendants(InlineTray.self, in: article).first)
            let views = try #require(tray.superview).subviews
            let places = try [meaning, tray, example].map { try #require(views.firstIndex(of: $0)) }
            #expect(places == places.sorted())
        }
    }

    @Test func attributionLinksOpenThroughTheHost() throws {
        try withArticle(count: 1) { article, _ in
            article.state.jump(to: ArticleView.Item.sourceID)
            article.layoutIfNeeded()
            var opened: [URL] = []
            article.links.open = OpenURLAction { opened.append($0); return .handled }
            // The origin is the other passage of plain text.
            let note = try #require(descendants(UITextView.self, in: article).last)
            #expect(note.delegate === article.links)
            var links: [URL] = []
            note.attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: note.attributedText.length)) { value, _, _ in
                if let url = value as? URL { links.append(url) }
            }
            #expect(links.map(\.host) == ["en.wiktionary.org", "creativecommons.org"])
        }
    }

    @Test func attributionTreatsHeadwordsAsLiteralTextAndKeepsScrollToTopOnTheArticle() throws {
        let word = "a [rare](note) #1"
        try withArticle(count: 1, word: word) { article, plan in
            article.scroll(to: EntryPlan.neighbours)
            article.layoutIfNeeded()
            #expect(article.scrollsToTop)
            let notes = descendants(UITextView.self, in: article)
            #expect(notes.allSatisfy { !$0.scrollsToTop && !$0.isScrollEnabled })
            let source = try #require(notes.first { $0.text.contains(word) }?.attributedText)
            var links = [URL]()
            source.enumerateAttribute(.link, in: NSRange(location: 0, length: source.length)) { url, _, _ in
                if let url = url as? URL { links.append(url) }
            }
            #expect(links.count == 2)
            #expect(links.first == plan.page.wiktionary)
            #expect(links.last == URL(string: "https://creativecommons.org/licenses/by-sa/4.0/"))
        }
    }
}
