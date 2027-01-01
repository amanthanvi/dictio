import Observation
import SwiftUI

/// The contents of an entry page, shared by the app and its action extension.
struct EntryView: View {
    let plan: EntryPlan
    var newSearch: (() -> Void)?
    var headingVisibility: ((Bool) -> Void)?
    /// Opens an exact headword. `stay` keeps a form such as "went" on its own page.
    var open: (_ word: String, _ stay: Bool) -> Void

    @State private var state: EntryState

    init(
        plan: EntryPlan, newSearch: (() -> Void)? = nil, headingVisibility: ((Bool) -> Void)? = nil,
        open: @escaping (String, Bool) -> Void
    ) {
        self.plan = plan
        self.newSearch = newSearch
        self.headingVisibility = headingVisibility
        self.open = open
        _state = State(initialValue: EntryState(plan: plan))
    }

    var body: some View {
        state.updateCallbacks(plan: plan, headingVisibility: headingVisibility, newSearch: newSearch, open: open)
        return EntryArticleView(plan: plan, state: state, showsReadingBar: newSearch != nil, toolbarMenu: newSearch == nil && headingVisibility != nil)
            .equatable()
    }
}

private struct EntryArticleView: View, Equatable {
    let plan: EntryPlan
    let state: EntryState
    let showsReadingBar: Bool
    let toolbarMenu: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plan === rhs.plan && lhs.state === rhs.state && lhs.showsReadingBar == rhs.showsReadingBar && lhs.toolbarMenu == rhs.toolbarMenu
    }

    var body: some View {
        Group {
            if toolbarMenu {
                IndexedArticle(plan: plan, state: state)
            } else {
                VStack(spacing: 0) {
                    ArticleArea(plan: plan, state: state, showsIndex: !showsReadingBar)
                    if showsReadingBar {
                        ReadingBar(plan: plan, jump: state.jump) { state.newSearch?() }
                    }
                }
            }
        }
        .id(ObjectIdentifier(plan))
    }
}

/// Beside a word list, the section index moves into the navigation bar.
private struct IndexedArticle: View {
    let plan: EntryPlan
    let state: EntryState

    var body: some View {
        ArticleArea(plan: plan, state: state, showsIndex: false)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SectionMenu(plan: plan, jump: state.jump) }
            }
    }
}

private struct ArticleArea: View {
    let plan: EntryPlan
    let state: EntryState
    let showsIndex: Bool

    var body: some View {
        Article(plan: plan, state: state, showsIndex: showsIndex)
            .overlay(alignment: .bottom) {
                ReadingNotice(notice: plan.notice)
            }
    }
}

@MainActor
final class EntryState {
    // Callbacks belong to the mounted view. The reading state belongs to
    // the route, even when rotation replaces the whole navigation stack.
    private var plan: EntryPlan
    var restoreAnchor: Int?
    var foldTarget: Int?
    weak var article: ArticleView?
    var preview: PreviewStore { plan.preview }

    init(plan: EntryPlan) {
        self.plan = plan
        // A shorter window may fit only part of the old viewport. Favor
        // the sentence being looked up, unless the reader scrolled past it.
        if let section = plan.sectionAnchor {
            restoreAnchor = section
        } else if let source = plan.preview.visibleSource,
           let owner = plan.blocks.first(where: { block in
               if case .sense(let item, _) = block.kind { return item.id == source.sense }
               return false
           }) {
            restoreAnchor = owner.id
        } else if plan.readingAnchor != EntryPlan.top {
            restoreAnchor = plan.readingAnchor
        }
    }
    private var headingVisibilityHandler: ((Bool) -> Void)?
    private(set) var newSearch: (() -> Void)?
    private var openHandler: ((_ word: String, _ stay: Bool) -> Void)?

    func updateCallbacks(
        plan: EntryPlan, headingVisibility: ((Bool) -> Void)?, newSearch: (() -> Void)?,
        open: @escaping (_ word: String, _ stay: Bool) -> Void
    ) {
        self.newSearch = newSearch
        self.plan = plan
        headingVisibilityHandler = headingVisibility
        openHandler = open
    }

    func reportHeadingVisibility(_ visible: Bool) {
        headingVisibilityHandler?(visible)
    }

    func jump(to id: Int) {
        plan.sectionAnchor = id
        article?.scroll(to: id)
    }

    func openExact(_ word: String, stay: Bool = false) {
        openHandler?(word, stay)
    }

    func togglePart(_ fold: FoldState, button: Int) {
        plan.sectionAnchor = nil
        if fold.isExpanded {
            foldTarget = button
            fold.isExpanded = false
            preview.clearIfOwned(by: fold.foldedSenseIDs)
        } else {
            foldTarget = plan.blocks.first { $0.hiddenBy === fold }?.id
            fold.isExpanded = true
        }
    }

    func expandThesaurus(_ fold: FoldState) {
        fold.isExpanded = true
    }

    func tapWord(_ source: ProseID, _ text: String, _ sentenceStart: Bool, _ index: Int) {
        plan.sectionAnchor = nil
        if preview.current?.source == source, preview.current?.index == index {
            preview.clear()
            AccessibilityNotification.Announcement("Definition closed").post()
            return
        }
        // Only fetch the small index record. The full page, including its
        // thesaurus, is decoded only when the reader opens the headword.
        guard let word = resolve(text, sentenceStart), let hit = Lexicon.shared.rows([word]).first else { return }
        preview.show(InlineDefinition(source: source, index: index, hit: hit))
        AccessibilityNotification.Announcement("\(hit.word). \(hit.gloss)").post()
    }

    func tappedRelated(_ text: String) {
        if let word = resolve(text, false) {
            openExact(word, stay: false)
        }
    }

    private func resolve(_ text: String, _ sentenceStart: Bool) -> String? {
        let word = Lexicon.shared.resolve(text, maybeStart: sentenceStart)
        if let word, word != plan.page.word {
            plan.notice.message = nil
            return word
        }
        let message = word.map { "“\($0)” is already open" } ?? "No entry for “\(text)”"
        plan.notice.message = message
        AccessibilityNotification.Announcement(message).post()
        return nil
    }
}

@MainActor @Observable
final class FoldState {
    var isExpanded = false
    @ObservationIgnored var foldedSenseIDs: Set<Int> = []
}

@MainActor
final class EntryPlan {
    let notice = EntryNotice()
    let preview = PreviewStore()
    private(set) var readingAnchor = EntryPlan.top
    var sectionAnchor: Int?
    let expandedWords = ExpandedRelatedWords()
    let page: Page
    let blocks: [PlanBlock]

    nonisolated static let top = -1
    nonisolated static let neighbours = -2

    /// A jump near the end can leave several earlier blocks on screen.
    /// Keep the chosen heading through resizes until it leaves the viewport.
    func noteVisibleBlocks(_ ids: [Int]) {
        guard let first = ids.first else { return }
        readingAnchor = first
        if let sectionAnchor, !ids.contains(sectionAnchor) { self.sectionAnchor = nil }
    }

    struct Section: Identifiable {
        let id: Int
        let title: String
    }

    // Index the structural blocks, never a row offset. Expanding a part or
    // showing an inline definition cannot change where a shortcut lands.
    lazy var sections: [Section] = {
        var result: [Section] = []
        var number = 1
        var numberedHeading: Int?
        for block in blocks {
            let label: String
            switch block.kind {
            case .homographHeader(let next):
                number = next
                numberedHeading = block.id
                continue
            case .partHeader(let part, _): label = part.pos.capitalized
            case .origin: label = "Origin"
            case .thesaurusHeader:
                result.append(Section(id: block.id, title: "Thesaurus"))
                continue
            default: continue
            }
            // Show the numbered heading with the first part of each spelling.
            let title = page.entry.words.count > 1 ? "\(label) · \(number)" : label
            result.append(Section(id: numberedHeading ?? block.id, title: title))
            numberedHeading = nil
        }
        if !page.before.isEmpty || !page.after.isEmpty {
            result.append(Section(id: EntryPlan.neighbours, title: "Nearby words"))
        }
        return result
    }()

    // The block identities survive folding.
    var visibleBlocks: [PlanBlock] {
        blocks.filter { block in
            if case .moreThesaurus(let fold, _) = block.kind { return !fold.isExpanded }
            return block.hiddenBy?.isExpanded ?? true
        }
    }

    private init(page: Page, blocks: [PlanBlock]) {
        self.page = page
        self.blocks = blocks
    }

    private static let letters = Array("abcdefghijklmnopqrstuvwxyz")

    private static func mark(_ n: Int, depth: Int) -> String {
        depth % 2 == 0 ? "\(n + 1)" : String(letters[n % letters.count])
    }

    @MainActor
    static func build(for page: Page) -> EntryPlan {
        let entry = page.entry
        var blocks: [PlanBlock] = []
        var nextBlockID = 0
        var nextSenseID = 0

        func makeID() -> Int {
            defer { nextBlockID += 1 }
            return nextBlockID
        }

        let homographCount = entry.words.count
        for (hIndex, homograph) in entry.words.enumerated() {
            let number = homographCount > 1 ? hIndex + 1 : nil
            if let number, number > 1 {
                blocks.append(PlanBlock(id: makeID(), kind: .homographHeader(number)))
            }
            for (pIndex, part) in homograph.parts.enumerated() {
                let topPadding: CGFloat = (number ?? 1) > 1 && pIndex == 0 ? 12 : 28
                blocks.append(PlanBlock(id: makeID(), kind: .partHeader(part, topPadding)))

                let foldedCount = part.senses.reduce(0) { $0 + $1.folded }
                let foldState = foldedCount > 0 ? FoldState() : nil
                var foldedSenseIDs: Set<Int> = []
                var collapsedPrevDepth: Int?
                var expandedPrevDepth: Int?

                func appendSenses(_ list: [Sense], depth: Int, parentVisible: Bool) {
                    var collapsedVisibleIndex = 0
                    var expandedVisibleIndex = 0
                    for sense in list {
                        let senseID = nextSenseID
                        nextSenseID += 1
                        let isVisibleWhenCollapsed = parentVisible && !sense.more
                        let expandedMark = mark(expandedVisibleIndex, depth: depth)
                        let expandedTop: CGFloat = if let expandedPrevDepth, depth > expandedPrevDepth { 12 } else { 14 }
                        expandedPrevDepth = depth
                        expandedVisibleIndex += 1

                        if isVisibleWhenCollapsed {
                            let collapsedMark = mark(collapsedVisibleIndex, depth: depth)
                            let collapsedTop: CGFloat = if let collapsedPrevDepth, depth > collapsedPrevDepth { 12 } else { 14 }
                            collapsedPrevDepth = depth
                            collapsedVisibleIndex += 1
                            let changesOnExpand = collapsedMark != expandedMark || collapsedTop != expandedTop
                            let item = SenseItem(
                                id: senseID,
                                collapsedMark: collapsedMark,
                                expandedMark: expandedMark,
                                depth: depth,
                                collapsedTopPadding: collapsedTop,
                                expandedTopPadding: expandedTop,
                                sense: sense
                            )
                            blocks.append(PlanBlock(id: makeID(), kind: .sense(item, changesOnExpand ? foldState : nil)))
                        } else {
                            foldedSenseIDs.insert(senseID)
                            let item = SenseItem(
                                id: senseID,
                                collapsedMark: expandedMark,
                                expandedMark: expandedMark,
                                depth: depth,
                                collapsedTopPadding: expandedTop,
                                expandedTopPadding: expandedTop,
                                sense: sense
                            )
                            blocks.append(PlanBlock(id: makeID(), kind: .sense(item, nil), hiddenBy: foldState))
                        }

                        if !sense.sub.isEmpty {
                            appendSenses(sense.sub, depth: depth + 1, parentVisible: isVisibleWhenCollapsed)
                        }
                    }
                }

                appendSenses(part.senses, depth: 0, parentVisible: true)

                if let foldState {
                    foldState.foldedSenseIDs = foldedSenseIDs
                    blocks.append(PlanBlock(id: makeID(), kind: .moreMeanings(foldState, folded: foldedCount)))
                }

                for group in part.groups {
                    blocks.append(PlanBlock(id: makeID(), kind: .relatedGroup(group)))
                }
            }
            if !homograph.origin.isEmpty {
                blocks.append(PlanBlock(id: makeID(), kind: .origin(homograph.origin)))
            }
        }

        if !entry.thesaurus.isEmpty {
            blocks.append(PlanBlock(id: makeID(), kind: .thesaurusHeader))
            let headCount = min(4, entry.thesaurus.count)
            for index in 0..<headCount {
                blocks.append(PlanBlock(id: makeID(), kind: .relatedGroup(entry.thesaurus[index])))
            }
            if entry.thesaurus.count > 4 {
                let thesaurusFold = FoldState()
                let rest = entry.thesaurus.dropFirst(4)
                for group in rest {
                    blocks.append(PlanBlock(id: makeID(), kind: .relatedGroup(group), hiddenBy: thesaurusFold))
                }
                blocks.append(PlanBlock(id: makeID(), kind: .moreThesaurus(thesaurusFold, remaining: rest.count)))
            }
        }

        return EntryPlan(page: page, blocks: blocks)
    }
}

struct PlanBlock: Identifiable {
    enum Kind {
        case homographHeader(Int)
        case partHeader(Part, CGFloat)
        case sense(SenseItem, FoldState?)
        case moreMeanings(FoldState, folded: Int)
        case relatedGroup(Related)
        case origin(String)
        case thesaurusHeader
        case moreThesaurus(FoldState, remaining: Int)
    }

    let id: Int
    let kind: Kind
    var hiddenBy: FoldState? = nil
}

struct SenseItem: Identifiable {
    let id: Int
    let collapsedMark: String
    let expandedMark: String
    let depth: Int
    let collapsedTopPadding: CGFloat
    let expandedTopPadding: CGFloat
    let sense: Sense
}

// MARK: Controls

/// A lookup always starts at the same thumb position, outside the reading
/// viewport. The index remains available after scrolling a long article.
private struct ReadingBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let plan: EntryPlan
    let jump: (Int) -> Void
    let newSearch: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: newSearch) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    if !typeSize.isAccessibilitySize {
                        Text("Look up a word").foregroundStyle(Color.quiet).lineLimit(2)
                    } else if typeSize <= .accessibility2 {
                        Text("Search").foregroundStyle(Color.quiet)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .background(Color(.secondarySystemBackground), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New search")
            SectionMenu(plan: plan, jump: jump)
            EntrySaveButton(page: plan.page)
                .frame(width: 48, height: 48)
        }
        .padding(.vertical, 8)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .background(.background)
        .overlay(alignment: .top) { Divider() }
    }
}

/// The highlighter has no filled SF Symbol. Invert the tool while it is
/// active so the saved state stays visible after the heading scrolls away.
struct HighlightIcon: View {
    let saved: Bool

    var body: some View {
        Image(systemName: "highlighter")
            .font(.title3)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(saved ? Color(.systemBackground) : Color.primary)
            .frame(width: 36, height: 36)
            .background(saved ? Color.primary : Color.clear, in: .circle)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

struct EntrySaveButton: View {
    @Environment(Library.self) private var library
    let word: String
    /// The heading shows another spelling, so the label says which one is saved.
    private let named: Bool

    init(page: Page) {
        word = page.libraryWord
        named = page.libraryWord != page.word
    }

    var body: some View {
        let saved = library.isSaved(word)
        Button {
            library.setSavedInBackground(word, !saved)
        } label: {
            HighlightIcon(saved: saved)
        }
        .accessibilityLabel(label(saved: saved))
        .accessibilityAddTraits(saved ? .isSelected : [])
        .disabled(!library.savedReady)
        .keyboardShortcut("s")
    }

    func label(saved: Bool) -> String {
        if named { return saved ? "Remove highlight from \(word)" : "Highlight and save \(word)" }
        return saved ? "Remove highlight" : "Highlight and save"
    }
}

private struct SectionMenu: View {
    let plan: EntryPlan
    let jump: (Int) -> Void

    var body: some View {
        Menu {
            Button("Top of entry") { jump(EntryPlan.top) }
            ForEach(plan.sections) { section in
                Button(section.title) { jump(section.id) }
            }
        } label: {
            Image(systemName: "list.bullet")
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Jump to section")
    }
}

// MARK: Helpers

@MainActor @Observable
final class EntryNotice {
    var message: String?
}

private struct ReadingNotice: View {
    let notice: EntryNotice

    var body: some View {
        if let message = notice.message { NoticeLabel(message: message, notice: notice) }
    }
}

private struct NoticeLabel: View {
    let message: String
    let notice: EntryNotice

    var body: some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect()
            .padding(.bottom, 12)
            .transition(.opacity)
            .allowsHitTesting(false)
            .task(id: message) {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { notice.message = nil }
            }
    }
}

extension Page {
    var wiktionary: URL? { Self.wiktionary(word) }

    static func wiktionary(_ word: String) -> URL? {
        var url = URLComponents(string: "https://en.wiktionary.org")
        url?.path = "/wiki/" + word.replacingOccurrences(of: " ", with: "_")
        url?.fragment = "English"
        return url?.url
    }

    /// Everyday meanings as plain text, for sharing.
    var plainText: String {
        var lines = [word]
        for part in entry.words.flatMap(\.parts) {
            lines.append("\n" + part.pos)
            for (n, sense) in part.senses.filter({ !$0.more }).enumerated() {
                lines.append("\(n + 1). \(sense.label.isEmpty ? "" : "(\(sense.label)) ")\(sense.gloss)")
                lines += sense.sub.filter { !$0.more }.map { "   \($0.gloss)" }
            }
        }
        return (lines + ["\nWiktionary, CC BY-SA 4.0", wiktionary?.absoluteString ?? ""]).joined(separator: "\n")
    }
}
