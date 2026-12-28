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
        let visible = plan.visibleBlocks
        // Keep the opening senses mounted during a Dynamic Type reflow.
        // The first screen of "run" includes its heading and eight senses.
        // A full-height iPad can show two parts of speech.
        let opening = visible.prefix(showsReadingBar ? 9 : 20)
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // Keep the top anchor reachable even when the opening is
                        // far offscreen. The unbounded part of the article is lazy.
                        VStack(alignment: .leading, spacing: 0) {
                            HeaderBlockView(plan: plan, state: state, menu: showsReadingBar || toolbarMenu ? nil : scroll)
                                .id(EntryPlan.top)
                            ForEach(opening) { block in
                                PlanBlockView(block: block, pageWord: plan.page.word, state: state)
                            }
                        }
                        .scrollTargetLayout()
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visible.dropFirst(opening.count)) { block in
                                PlanBlockView(block: block, pageWord: plan.page.word, state: state)
                            }
                            NeighboursBlockView(page: plan.page, state: state).id(EntryPlan.neighbours)
                            SourceBlockView(page: plan.page)
                        }
                        .scrollTargetLayout()
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.immediately)
                .scrollEdgeEffectHidden(true, for: .top)
                .clipped()
                .onChange(of: visible.count) {
                    // A newly revealed sub-meaning may precede several
                    // already visible senses. Wait for its row to exist.
                    if let target = state.foldTarget {
                        state.foldTarget = nil
                        scroll.scrollTo(target)
                    }
                }
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.05) { ids in
                    // A fresh navigation stack first reports the top of the
                    // article, before it applies the requested scroll.
                    if let target = state.restoreAnchor {
                        guard ids.contains(target) else { return }
                        state.restoreAnchor = nil
                    }
                    plan.noteVisibleBlocks(ids)
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        state.restoreAnchor = nil
                        plan.sectionAnchor = nil
                    }
                }
                .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { old, new in
                    guard new.height < old.height else { return }
                    if let target = state.restoreAnchor ?? plan.sectionAnchor {
                        scroll.scrollTo(target, anchor: .top)
                    } else if let source = plan.preview.visibleSource {
                        // Smaller phones keep the same stack through rotation.
                        scroll.scrollTo(source)
                    }
                }
                .onAppear {
                    if let target = state.restoreAnchor {
                        scroll.scrollTo(target, anchor: .top)
                    }
                }
                .background {
                    PreviewScroller(preview: state.preview, scroll: scroll)
                }
                .overlay(alignment: .bottom) {
                    ReadingNotice(notice: plan.notice)
                }
                if showsReadingBar {
                    ReadingBar(plan: plan, scroll: scroll) { state.newSearch?() }
                }
            }
            .toolbar {
                if toolbarMenu {
                    ToolbarItem(placement: .topBarTrailing) { SectionMenu(plan: plan, scroll: scroll) }
                }
            }
        }
        .environment(plan.expandedWords)
        .id(ObjectIdentifier(plan))
    }
}

@MainActor
private final class EntryState {
    // Callbacks belong to the mounted view. The reading state belongs to
    // the route, even when rotation replaces the whole navigation stack.
    private var plan: EntryPlan
    var restoreAnchor: Int?
    var foldTarget: Int?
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
        plan.notice.message = nil
        guard let word = Lexicon.shared.resolve(text, maybeStart: sentenceStart) else {
            plan.notice.message = "No entry for “\(text)”"
            AccessibilityNotification.Announcement("No entry for \(text)").post()
            return nil
        }
        return word == plan.page.word ? nil : word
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

    // Keep a constant number of views per ForEach element so LazyVStack can
    // skip the rest of a long entry. The block identities survive folding.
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

// MARK: Blocks

private struct PlanBlockView: View {
    let block: PlanBlock
    let pageWord: String
    let state: EntryState

    var body: some View {
        switch block.kind {
        case .homographHeader(let number):
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(pageWord).font(.headword(22, relativeTo: .title2))
                Text("\(number)").font(.footnote.weight(.semibold)).foregroundStyle(Color.quiet).baselineOffset(8)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 40)

        case .partHeader(let part, let topPadding):
            VStack(alignment: .leading, spacing: 4) {
                Divider().padding(.bottom, 8)
                Text("\(Text(part.pos).font(.headline.bold()))\(part.forms.isEmpty ? "" : "   ")\(Text(part.forms.joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.quiet))")
                    .accessibilityAddTraits(.isHeader)
                if !part.ipa.isEmpty { PronunciationLine(ipa: part.ipa) }
            }
            .padding(.top, min(20, topPadding))

        case .sense(let item, let foldState):
            SenseRowView(block: block.id, item: item, foldState: foldState, state: state)
                .equatable()

        case .moreMeanings(let fold, let folded):
            MoreMeaningsButton(fold: fold, folded: folded) {
                withTransaction(Transaction(animation: nil)) { state.togglePart(fold, button: block.id) }
            }

        case .relatedGroup(let group):
            RelatedGroupView(block: block.id, group: group, state: state)
                .padding(.top, 18)

        case .origin(let text):
            VStack(alignment: .leading, spacing: 6) {
                Divider().padding(.bottom, 8)
                Text("Origin").font(.headline).accessibilityAddTraits(.isHeader)
                Text(text).font(.callout).foregroundStyle(Color.quiet).textSelection(.enabled)
            }
            .padding(.top, 28)

        case .thesaurusHeader:
            VStack(alignment: .leading, spacing: 10) {
                Rectangle().frame(height: 1.5)
                Text("Thesaurus").font(.headword(26, relativeTo: .title2)).accessibilityAddTraits(.isHeader)
            }
            .padding(.top, 32)

        case .moreThesaurus(let fold, let remaining):
            MoreThesaurusButton(fold: fold, remaining: remaining) {
                withTransaction(Transaction(animation: nil)) { state.expandThesaurus(fold) }
            }
        }
    }
}

private struct MoreMeaningsButton: View {
    let fold: FoldState
    let folded: Int
    let action: () -> Void

    var body: some View {
        let isExpanded = fold.isExpanded
        Button(action: action) {
            HStack(spacing: 5) {
                Text(isExpanded ? "Fewer meanings" : "\(folded) more \(folded == 1 ? "meaning" : "meanings")")
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.leading, 30)
        .padding(.top, 14)
    }
}

private struct MoreThesaurusButton: View {
    let fold: FoldState
    let remaining: Int
    let action: () -> Void

    var body: some View {
        if !fold.isExpanded {
            Button(action: action) {
                Text("\(remaining) more").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
        }
    }
}

// MARK: Header

private struct HeaderBlockView: View {
    let plan: EntryPlan
    let state: EntryState
    let menu: ScrollViewProxy?
    private var page: Page { plan.page }

    var body: some View {
        let entry = page.entry
        VStack(alignment: .leading, spacing: 10) {
            if let via = page.via {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Text(via.word).bold()): \(via.see.first?.text ?? "")")
                    ForEach(via.see.dropFirst(), id: \.self) { link in
                        jump("Also \(link.text)", to: link.word)
                    }
                    if via.own {
                        jump("Other meanings of \(via.word)", to: via.word, stay: true)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.quiet)
            }
            HStack(alignment: .top, spacing: 8) {
                SavedHeadword(word: page.word)
                    .accessibilityAddTraits(.isHeader)
                    .onScrollVisibilityChange(threshold: 0.1) { visible in
                        state.reportHeadingVisibility(visible)
                    }
                if let menu {
                    Spacer(minLength: 0)
                    SectionMenu(plan: plan, scroll: menu)
                }
            }
            if !entry.ipa.isEmpty {
                PronunciationLine(ipa: entry.ipa)
            }
            if !page.lookalikes.isEmpty {
                RelatedWords(block: EntryPlan.top, title: "See also", words: page.lookalikes) { state.openExact($0) }
            }
            ForEach(entry.also, id: \.self) { link in
                jump("Also \(link.text)", to: link.word).font(.subheadline).foregroundStyle(Color.quiet)
            }
        }
        .padding(.top, 8)
    }

    private func jump(_ title: String, to word: String, stay: Bool = false) -> some View {
        Button { state.openExact(word, stay: stay) } label: {
            HStack(spacing: 4) {
                Text(title).multilineTextAlignment(.leading)
                Image(systemName: "chevron.forward").imageScale(.small).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Meanings

private struct SenseRowView: View, Equatable {
    let block: Int
    let item: SenseItem
    /// Only non-nil when expanding the part changes this sense's mark or top padding.
    let foldState: FoldState?
    let state: EntryState

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.item.id == rhs.item.id
            && lhs.foldState === rhs.foldState
            && lhs.state === rhs.state
    }

    var body: some View {
        let isExpanded = foldState?.isExpanded == true
        let mark = isExpanded ? item.expandedMark : item.collapsedMark
        let topPadding = isExpanded ? item.expandedTopPadding : item.collapsedTopPadding
        let sense = item.sense
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(mark)
                .font(.subheadline.monospacedDigit().weight(item.depth == 0 ? .bold : .medium))
                .fixedSize()
                .foregroundStyle(item.depth == 0 ? Color.primary : .quiet)
                .padding(.trailing, 8)
                .frame(minWidth: item.depth == 0 ? 30 : 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                prose(sense.gloss, exampleIndex: -1, label: sense.label, gloss: sense.gloss)
                ForEach(sense.examples.indices, id: \.self) { offset in
                    prose(sense.examples[offset], exampleIndex: offset, example: true, gloss: sense.gloss)
                }
                if !sense.similar.isEmpty {
                    RelatedWords(block: block, title: "Similar", words: sense.similar) { state.tappedRelated($0) }
                }
                if !sense.opposite.isEmpty {
                    RelatedWords(block: block, title: "Opposite", words: sense.opposite) { state.tappedRelated($0) }
                }
            }
        }
        .padding(.leading, item.depth == 0 ? 0 : 24 + CGFloat(min(item.depth - 1, 2)) * 18)
        .padding(.top, topPadding)
    }

    private func prose(_ text: String, exampleIndex: Int, label: String = "", example: Bool = false, gloss: String) -> some View {
        let id = ProseID(sense: item.id, example: exampleIndex)
        let preview = state.preview
        let copyActions: [ProseCopyAction] = example
            ? [
                ProseCopyAction(title: "Copy example", text: text, announcement: "Copied example"),
                ProseCopyAction(title: "Copy meaning", text: gloss, announcement: "Copied meaning"),
            ]
            : [
                ProseCopyAction(title: "Copy meaning", text: gloss, announcement: "Copied meaning"),
            ]
        return DefinitionText(
            id: id,
            label: label,
            text: text,
            example: example,
            copyActions: copyActions,
            slot: preview.slot(for: id),
            preview: preview,
            onTap: state.tapWord,
            onOpen: { state.openExact($0) }
        )
        .equatable()
    }
}

// MARK: Related words

private struct RelatedGroupView: View {
    let block: Int
    let group: Related
    let state: EntryState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !group.gloss.isEmpty {
                (group.pos.isEmpty ? Text(group.gloss) : Text("\(Text(group.pos).foregroundStyle(Color.quiet))  \(group.gloss)"))
                    .font(.callout)
                    .contextMenu {
                        Button("Copy meaning", systemImage: "doc.on.doc") {
                            CopySupport.copy(group.gloss, announcement: "Copied meaning")
                        }
                    }
                    .accessibilityAction(named: "Copy meaning") {
                        CopySupport.copy(group.gloss, announcement: "Copied meaning")
                    }
            }
            let general = group.gloss.isEmpty
            if !group.similar.isEmpty {
                RelatedWords(block: block, title: general ? "Also similar" : "Similar", words: group.similar) { state.tappedRelated($0) }
            }
            if !group.opposite.isEmpty {
                RelatedWords(block: block, title: general ? "Also opposite" : "Opposite", words: group.opposite) { state.tappedRelated($0) }
            }
        }
    }
}

private struct NeighboursBlockView: View {
    @Environment(Library.self) private var library
    let page: Page
    let state: EntryState

    var body: some View {
        if !page.before.isEmpty || !page.after.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nearby words").font(.title3.bold()).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                ForEach(page.before, id: \.self, content: neighbourButton)
                Headword(word: page.word, size: 18, style: .body, saved: library.isSaved(page.word))
                    .frame(minHeight: 44)
                    .accessibilityLabel("Current word, \(page.word)")
                ForEach(page.after, id: \.self, content: neighbourButton)
            }
            .padding(.top, 44)
        }
    }

    private func neighbourButton(_ word: String) -> some View {
        Button { state.openExact(word) } label: {
            Group {
                if library.isSaved(word) {
                    Headword(word: word, size: 17, style: .body, saved: true)
                } else {
                    Text(word)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct SourceBlockView: View {
    let page: Page

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = page.wiktionary {
                Text("From the [Wiktionary entry for “\(page.word)”](\(url.absoluteString)) and its contributors, abridged. [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).")
            }
            if !page.entry.thesaurus.isEmpty {
                Text("Thesaurus from [Open English WordNet](https://en-word.net). [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.quiet)
        // Links are told apart by weight, as there is no accent colour.
        .tint(.primary)
        .padding(.top, 36)
        .padding(.bottom, 32)
    }
}

/// A lookup always starts at the same thumb position, outside the reading
/// viewport. The index remains available after scrolling a long article.
private struct ReadingBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let plan: EntryPlan
    let scroll: ScrollViewProxy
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
            .keyboardShortcut("f")
            SectionMenu(plan: plan, scroll: scroll)
            EntrySaveButton(word: plan.page.word)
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

    var body: some View {
        let saved = library.isSaved(word)
        Button {
            library.setSavedInBackground(word, !saved)
        } label: {
            HighlightIcon(saved: saved)
        }
        .accessibilityLabel(saved ? "Remove highlight" : "Highlight and save")
        .accessibilityAddTraits(saved ? .isSelected : [])
        .disabled(!library.savedReady)
        .keyboardShortcut("s")
    }
}

private struct SectionMenu: View {
    let plan: EntryPlan
    let scroll: ScrollViewProxy

    var body: some View {
        Menu {
            Button("Top of entry") { jump(to: EntryPlan.top) }
            ForEach(plan.sections) { section in
                Button(section.title) { jump(to: section.id) }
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

    private func jump(to id: Int) {
        plan.sectionAnchor = id
        scroll.scrollTo(id, anchor: .top)
    }
}

// MARK: Helpers

private struct PreviewScroller: View {
    let preview: PreviewStore
    let scroll: ScrollViewProxy

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: preview.reveal) { _, reveal in
                // With no anchor SwiftUI scrolls only enough to reveal the tray.
                if let reveal { scroll.scrollTo(reveal.id) }
            }
    }
}

@MainActor @Observable
final class EntryNotice {
    var message: String?
}

private struct SavedHeadword: View {
    @Environment(Library.self) private var library
    let word: String

    var body: some View {
        Headword(word: word, size: 44, style: .largeTitle, saved: library.isSaved(word))
    }
}

private struct ReadingNotice: View {
    let notice: EntryNotice

    var body: some View {
        if let message = notice.message {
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
}

struct PronunciationLine: View {
    var ipa: [Pronunciation]

    var body: some View {
        let copyItems = PronunciationCopy.actions(for: ipa)
        Flow(spacing: 14) {
            ForEach(ipa, id: \.self) { p in
                if p.region.isEmpty { Text(p.text) } else { Text("\(Text(p.region).font(.footnote)) \(p.text)") }
            }
        }
        .foregroundStyle(Color.quiet)
        .contentShape(.rect)
        .contextMenu {
            ForEach(copyItems, id: \.title) { item in
                Button(item.title, systemImage: "doc.on.doc") {
                    CopySupport.copy(item.text, announcement: item.announcement)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pronunciation")
        .accessibilityValue(Text(ipa.map(\.text).joined(separator: ", ")).speechSpellsOutCharacters(false))
        .accessibilityActions {
            ForEach(copyItems, id: \.title) { item in
                Button(item.title) {
                    CopySupport.copy(item.text, announcement: item.announcement)
                }
            }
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
