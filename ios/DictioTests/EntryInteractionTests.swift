import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Dictio

@MainActor
struct EntryInteractionTests {
    private let lexicon = Lexicon.shared

    @Test func firstPartOfEachHomographShowsItsNumberWhenJumping() throws {
        let page = try #require(lexicon.page("bank"))
        let plan = EntryPlan.build(for: page)
        let headers = plan.blocks.filter {
            if case .homographHeader = $0.kind { return true }
            return false
        }
        #expect(headers.count >= 2)
        for header in headers {
            guard case .homographHeader(let number) = header.kind else { continue }
            let sections = plan.sections.filter { $0.title.hasSuffix(" · \(number)") }
            #expect(sections.first?.id == header.id)
            for later in sections.dropFirst() {
                #expect(later.id > header.id)
            }
        }
    }

    @Test func remountingAPassageDoesNotRestoreClearedOrPrivateHistory() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let route = Route(word: "serene")
        route.recordVisit(in: library)
        library.finishVisits()
        #expect(library.recent == ["serene"])
        library.clearRecent()
        route.recordVisit(in: library)
        library.setRecordsRecent(false)
        let paused = Route(word: "calm")
        paused.recordVisit(in: library)
        library.setRecordsRecent(true)
        paused.recordVisit(in: library)
        library.finishVisits()
        #expect(library.recent.isEmpty)
        Route(word: "serene").recordVisit(in: library)
        library.finishVisits()
        #expect(library.recent == ["serene"])
    }

    @Test func libraryKeepsTheSpellingThatReopensEachMeaning() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        // "résumé" opens "resume" at the noun. "resume" itself opens at the verb.
        for (opened, title, kept) in [("résumé", "resume", "résumé"), ("resume", "resume", "resume"), ("went", "go", "go")] {
            let route = Route(word: opened)
            let page = try #require(route.plan?.page)
            #expect(page.word == title)
            #expect(page.libraryWord == kept)
            #expect(!library.isSaved(page.libraryWord), "Saving another spelling must not mark \(opened)")
            route.recordVisit(in: library)
            library.setSaved(page.libraryWord, true)
        }
        let reopened = Library(folder: folder)
        #expect(reopened.recent == ["go", "resume", "résumé"])
        #expect(reopened.saved == ["go", "resume", "résumé"])
        let openings = try reopened.saved.map { word in
            try #require(lexicon.page(word)?.entry.words.first?.parts.first)
        }
        #expect(openings.map(\.pos) == ["verb", "verb", "noun"])
        #expect(openings.last?.senses.first?.gloss.contains("employment") == true)
        reopened.setSaved("résumé", false)
        #expect(Library(folder: folder).saved == ["go", "resume"])
    }

    @Test(arguments: ["résumé", "resume"])
    func onlyThePageOfTheSavedSpellingIsHighlighted(saved: String) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        library.setSaved(saved, true)
        let window = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        func headwords(in view: UIView) -> [HeadwordView] {
            view.subviews.flatMap { child in (child as? HeadwordView).map { [$0] } ?? headwords(in: child) }
        }
        for opened in ["résumé", "resume"] {
            let plan = try #require(Route(word: opened).plan)
            let state = EntryState(plan: plan)
            let host = UIHostingController(rootView: Article(plan: plan, state: state, showsIndex: false).environment(library))
            host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
            window.addSubview(host.view)
            defer { host.view.removeFromSuperview() }
            host.view.layoutIfNeeded()
            let article = try #require(state.article)
            article.updatePropertiesIfNeeded()
            // The reader mounts only the visible passages. Check the heading
            // again after leaving it and returning from Nearby words.
            for section in [EntryPlan.top, EntryPlan.neighbours, EntryPlan.top] {
                state.jump(to: section)
                article.layoutIfNeeded()
                let label = section == EntryPlan.top ? "resume" : "Current word, resume"
                let word = try #require(headwords(in: article).first { $0.accessibilityLabel == label })
                #expect(word.convert(word.bounds, to: article).intersects(article.bounds))
                #expect(word.saved == (opened == saved))
                #expect(word.accessibilityValue == (opened == saved ? "Saved" : nil))
            }
        }
    }

    @Test func saveControlNamesTheSpellingOnlyWhenTheHeadingShowsAnother() throws {
        let accented = EntrySaveButton(page: try #require(lexicon.page("résumé")))
        #expect(accented.label(saved: false) == "Highlight and save résumé")
        #expect(accented.label(saved: true) == "Remove highlight from résumé")
        for word in ["resume", "went"] {
            let ordinary = EntrySaveButton(page: try #require(lexicon.page(word)))
            #expect(ordinary.label(saved: false) == "Highlight and save")
            #expect(ordinary.label(saved: true) == "Remove highlight")
        }
    }

    private struct FlatRow: Equatable {
        let kind: String
        let detail: String
        let depth: Int
        let topPadding: CGFloat
    }

    private func flattenReference(_ entry: Entry, expanded: Bool) -> [FlatRow] {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        func mark(_ n: Int, depth: Int) -> String {
            depth % 2 == 0 ? "\(n + 1)" : String(letters[n % letters.count])
        }

        var rows: [FlatRow] = []
        let homographCount = entry.words.count
        for (hIndex, homograph) in entry.words.enumerated() {
            let number = homographCount > 1 ? hIndex + 1 : nil
            if let number, number > 1 {
                rows.append(FlatRow(kind: "homograph", detail: "\(number)", depth: 0, topPadding: 40))
            }
            for (pIndex, part) in homograph.parts.enumerated() {
                let top: CGFloat = (number ?? 1) > 1 && pIndex == 0 ? 12 : 28
                rows.append(FlatRow(kind: "part", detail: part.pos, depth: 0, topPadding: top))
                var previousDepth: Int?
                func append(_ list: [Sense], depth: Int) {
                    var visibleIndex = 0
                    for sense in list {
                        if !expanded && sense.more { continue }
                        let pad: CGFloat = if let previousDepth, depth > previousDepth { 12 } else { 14 }
                        rows.append(FlatRow(kind: "sense", detail: "\(mark(visibleIndex, depth: depth))|\(sense.gloss)", depth: depth, topPadding: pad))
                        previousDepth = depth
                        visibleIndex += 1
                        if !sense.sub.isEmpty { append(sense.sub, depth: depth + 1) }
                    }
                }
                append(part.senses, depth: 0)
                let folded = part.senses.reduce(0) { $0 + $1.folded }
                if folded > 0 {
                    rows.append(FlatRow(kind: "more", detail: "\(folded)|\(expanded)", depth: 0, topPadding: 14))
                }
                for group in part.groups {
                    rows.append(FlatRow(kind: "group", detail: group.gloss, depth: 0, topPadding: 18))
                }
            }
            if !homograph.origin.isEmpty {
                rows.append(FlatRow(kind: "origin", detail: homograph.origin, depth: 0, topPadding: 28))
            }
        }
        if !entry.thesaurus.isEmpty {
            rows.append(FlatRow(kind: "thesaurus", detail: "", depth: 0, topPadding: 44))
            let shown = expanded ? entry.thesaurus.count : min(4, entry.thesaurus.count)
            for index in 0..<shown {
                rows.append(FlatRow(kind: "group", detail: entry.thesaurus[index].gloss, depth: 0, topPadding: 18))
            }
            if entry.thesaurus.count > 4 && !expanded {
                rows.append(FlatRow(kind: "moreThesaurus", detail: "\(entry.thesaurus.count - 4)", depth: 0, topPadding: 18))
            }
        }
        return rows
    }

    private func flattenPlan(_ plan: EntryPlan, expanded: Bool) -> [FlatRow] {
        var rows: [FlatRow] = []
        func emit(_ block: PlanBlock) {
            switch block.kind {
            case .homographHeader(let number):
                rows.append(FlatRow(kind: "homograph", detail: "\(number)", depth: 0, topPadding: 40))
            case .partHeader(let part, let topPadding):
                rows.append(FlatRow(kind: "part", detail: part.pos, depth: 0, topPadding: topPadding))
            case .sense(let item, let fold):
                let mark = expanded && fold != nil ? item.expandedMark : item.collapsedMark
                let pad = expanded && fold != nil ? item.expandedTopPadding : item.collapsedTopPadding
                rows.append(FlatRow(kind: "sense", detail: "\(mark)|\(item.sense.gloss)", depth: item.depth, topPadding: pad))
            case .moreMeanings(_, let folded):
                rows.append(FlatRow(kind: "more", detail: "\(folded)|\(expanded)", depth: 0, topPadding: 14))
            case .relatedGroup(let group):
                rows.append(FlatRow(kind: "group", detail: group.gloss, depth: 0, topPadding: 18))
            case .origin(let text):
                rows.append(FlatRow(kind: "origin", detail: text, depth: 0, topPadding: 28))
            case .thesaurusHeader:
                rows.append(FlatRow(kind: "thesaurus", detail: "", depth: 0, topPadding: 44))
            case .moreThesaurus(_, let remaining):
                if !expanded {
                    rows.append(FlatRow(kind: "moreThesaurus", detail: "\(remaining)", depth: 0, topPadding: 18))
                }
            }
        }
        for block in plan.blocks {
            switch block.kind {
            case .moreMeanings(let fold, _), .moreThesaurus(let fold, _):
                fold.isExpanded = expanded
            default: break
            }
        }
        for block in plan.visibleBlocks { emit(block) }
        return rows
    }

    @Test(arguments: ["serene", "bank", "run", "set", "take"])
    func entryPlanMatchesCollapsedAndExpandedLayout(word: String) throws {
        let page = try #require(lexicon.page(word))
        let plan = EntryPlan.build(for: page)
        #expect(flattenPlan(plan, expanded: false) == flattenReference(page.entry, expanded: false))
        #expect(flattenPlan(plan, expanded: true) == flattenReference(page.entry, expanded: true))

        #expect(Set(plan.blocks.map(\.id)).count == plan.blocks.count)
    }

    @Test func foldedSenseBeforeVisibleSenseTracksMarkAndSpacingChanges() {
        let foldedParent = Sense(
            label: "",
            gloss: "Folded first",
            to: "",
            examples: [],
            similar: [],
            opposite: [],
            sub: [
                Sense(label: "", gloss: "Child of folded", to: "", examples: [], similar: [], opposite: [], sub: [], more: false),
            ],
            more: true
        )
        let visibleParent = Sense(
            label: "",
            gloss: "Visible second",
            to: "",
            examples: ["Example sentence."],
            similar: (0..<12).map { "word \($0)" },
            opposite: [],
            sub: [
                Sense(label: "", gloss: "Folded sub", to: "", examples: [], similar: [], opposite: [], sub: [], more: true),
                Sense(label: "", gloss: "Visible sub", to: "", examples: [], similar: [], opposite: [], sub: [], more: false),
            ],
            more: false
        )
        let page = Page(
            word: "edge",
            via: nil,
            entry: Entry(
                also: [],
                ipa: [],
                words: [Homograph(origin: "old", parts: [Part(pos: "noun", forms: [], ipa: [], senses: [foldedParent, visibleParent], groups: [])])],
                thesaurus: []
            ),
            lookalikes: [],
            before: [],
            after: []
        )

        let plan = EntryPlan.build(for: page)
        #expect(flattenPlan(plan, expanded: false) == flattenReference(page.entry, expanded: false))
        let first = plan.visibleBlocks[1].id
        let expanded = ExpandedRelatedWords.Group(block: first, title: "Similar")
        plan.expandedWords.groups.insert(expanded)
        #expect(flattenPlan(plan, expanded: true) == flattenReference(page.entry, expanded: true))
        #expect(plan.visibleBlocks[3].id == first)
        #expect(plan.expandedWords.groups.contains(.init(block: plan.visibleBlocks[3].id, title: "Similar")))
        #expect(!plan.expandedWords.groups.contains(.init(block: first, title: "Opposite")))
        #expect(EntryPlan.build(for: page).expandedWords.groups.isEmpty)

        let shifting = plan.blocks.compactMap { block -> SenseItem? in
            if case .sense(let item, let fold) = block.kind, fold != nil { return item }
            return nil
        }
        #expect(shifting.count == 2)
        #expect(shifting.map(\.collapsedMark) == ["1", "a"])
        #expect(shifting.map(\.expandedMark) == ["2", "b"])
        #expect(shifting.map(\.collapsedTopPadding) == [14, 12])
        #expect(shifting.map(\.expandedTopPadding) == [14, 14])
    }

    @Test func previewStoreIsolatesSlotsCollapseRevealAndRouteOwnership() {
        let hitA = Hit(word: "calm", pos: "adjective", gloss: "Free from agitation.", form: false)
        let hitB = Hit(word: "flow", pos: "verb", gloss: "To move smoothly.", form: false)
        let sourceA = ProseID(sense: 1, example: -1)
        let sourceB = ProseID(sense: 2, example: 0)

        let routeOne = PreviewStore()
        let routeTwo = PreviewStore()
        let slotA = routeOne.slot(for: sourceA)
        var slotB: ProseSlot? = routeOne.slot(for: sourceB)
        let routeTwoSlotA = routeTwo.slot(for: sourceA)

        routeOne.show(InlineDefinition(source: sourceA, index: 0, hit: hitA))
        #expect(slotA.selectedIndex == 0)
        #expect(slotA.item?.hit.word == "calm")
        #expect(slotB?.selectedIndex == nil)
        #expect(slotB?.item == nil)
        #expect(routeTwoSlotA.item == nil)
        let initialReveal = routeOne.reveal
        #expect(initialReveal?.id == sourceA)
        routeOne.visibilityChanged(for: sourceA, visible: true)
        #expect(routeOne.visibleSource == sourceA)

        // Collapsing keeps reading position (no reveal bump) and keeps selection.
        routeOne.toggleCollapse()
        #expect(slotA.item?.collapsed == true)
        #expect(slotA.selectedIndex == 0)
        #expect(routeOne.reveal == initialReveal)

        // Expanding from collapsed bumps reveal so the tray can scroll into view.
        routeOne.toggleCollapse()
        #expect(slotA.item?.collapsed == false)
        #expect(routeOne.reveal != initialReveal)
        #expect(routeOne.reveal?.id == sourceA)

        // Switching to another sentence clears only the previous owner.
        routeOne.show(InlineDefinition(source: sourceB, index: 3, hit: hitB))
        #expect(routeOne.visibleSource == nil)
        routeOne.visibilityChanged(for: sourceB, visible: true)
        routeOne.visibilityChanged(for: sourceA, visible: false)
        #expect(routeOne.visibleSource == sourceB)
        #expect(slotA.item == nil)
        #expect(slotA.selectedIndex == nil)
        #expect(slotB?.item?.hit.word == "flow")
        #expect(slotB?.selectedIndex == 3)
        #expect(routeOne.reveal?.id == sourceB)

        // Remounting a passage restores the active preview and collapse state.
        routeOne.toggleCollapse()
        let previousSlot = { [weak slotB] in slotB }
        slotB = nil
        #expect(previousSlot() == nil)
        let recreatedSlotB = routeOne.slot(for: sourceB)
        #expect(recreatedSlotB.item?.collapsed == true)
        #expect(recreatedSlotB.selectedIndex == 3)

        // Collapsing a folded part clears only previews owned by folded senses.
        routeOne.clearIfOwned(by: [sourceA.sense])
        #expect(routeOne.current?.source == sourceB)
        routeOne.clearIfOwned(by: [sourceB.sense])
        #expect(routeOne.current == nil)
        #expect(routeOne.visibleSource == nil)
        #expect(recreatedSlotB.item == nil)
        #expect(recreatedSlotB.selectedIndex == nil)
    }
}
