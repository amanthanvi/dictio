import Observation
import SwiftUI

/// The contents of an entry page, shared by the app and its action extension.
struct EntryView: View {
    let plan: EntryPlan
    var headingVisibility: ((Bool) -> Void)?
    /// Opens an exact headword. `stay` keeps a form such as "went" on its own page.
    var open: (_ word: String, _ stay: Bool) -> Void

    @State private var state = EntryState()

    var body: some View {
        state.updateCallbacks(word: plan.page.word, headingVisibility: headingVisibility, open: open)
        return EntryArticleView(plan: plan, state: state)
            .equatable()
    }
}

private struct EntryArticleView: View, Equatable {
    let plan: EntryPlan
    let state: EntryState

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plan === rhs.plan && lhs.state === rhs.state
    }

    var body: some View {
        let visible = plan.visibleBlocks
        let opening = visible.prefix(10)
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Keep the opening together during Dynamic Type changes. Even
                    // when a part expands, only this small prefix is eager.
                    VStack(alignment: .leading, spacing: 0) {
                        HeaderBlockView(page: plan.page, state: state)
                        ForEach(opening) { block in
                            PlanBlockView(block: block, pageWord: plan.page.word, state: state)
                        }
                    }
                    ForEach(visible.dropFirst(opening.count)) { block in
                        PlanBlockView(block: block, pageWord: plan.page.word, state: state)
                    }
                    NeighboursBlockView(page: plan.page, state: state)
                    SourceBlockView(page: plan.page)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            }
            .background {
                PreviewScroller(preview: state.preview, scroll: scroll)
            }
            .overlay(alignment: .bottom) {
                MissingNotice(notice: state.notice)
            }
        }
        .id(ObjectIdentifier(plan))
    }
}

@MainActor
private final class EntryState {
    let notice = Notice()
    let preview = PreviewStore()

    private var pageWord = ""
    private var headingVisibilityHandler: ((Bool) -> Void)?
    private var openHandler: ((_ word: String, _ stay: Bool) -> Void)?

    func updateCallbacks(word: String, headingVisibility: ((Bool) -> Void)?, open: @escaping (_ word: String, _ stay: Bool) -> Void) {
        pageWord = word
        headingVisibilityHandler = headingVisibility
        openHandler = open
    }

    func reportHeadingVisibility(_ visible: Bool) {
        headingVisibilityHandler?(visible)
    }

    func openExact(_ word: String, stay: Bool = false) {
        openHandler?(word, stay)
    }

    func togglePart(_ fold: FoldState) {
        if fold.isExpanded {
            fold.isExpanded = false
            preview.clearIfOwned(by: fold.foldedSenseIDs)
        } else {
            fold.isExpanded = true
        }
    }

    func expandThesaurus(_ fold: FoldState) {
        fold.isExpanded = true
    }

    func tapWord(_ source: ProseID, _ text: String, _ sentenceStart: Bool, _ index: Int) {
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
        if notice.word != nil { notice.word = nil }
        guard let word = Lexicon.shared.resolve(text, maybeStart: sentenceStart) else {
            notice.word = text
            AccessibilityNotification.Announcement("No entry for \(text)").post()
            return nil
        }
        return word == pageWord ? nil : word
    }
}

@MainActor @Observable
final class FoldState {
    var isExpanded = false
    @ObservationIgnored var foldedSenseIDs: Set<Int> = []
}

@MainActor
final class EntryPlan {
    let page: Page
    let blocks: [PlanBlock]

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
                Text("\(Text(part.pos).font(.headline))\(part.forms.isEmpty ? "" : "   ")\(Text(part.forms.joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.quiet))")
                    .accessibilityAddTraits(.isHeader)
                if !part.ipa.isEmpty { PronunciationLine(ipa: part.ipa) }
            }
            .padding(.top, topPadding)

        case .sense(let item, let foldState):
            SenseRowView(item: item, foldState: foldState, state: state)
                .equatable()

        case .moreMeanings(let fold, let folded):
            MoreMeaningsButton(fold: fold, folded: folded) {
                state.togglePart(fold)
            }

        case .relatedGroup(let group):
            RelatedGroupView(group: group, state: state)
                .padding(.top, 18)

        case .origin(let text):
            VStack(alignment: .leading, spacing: 6) {
                Text("Origin").font(.headline).accessibilityAddTraits(.isHeader)
                Text(text).font(.callout).foregroundStyle(Color.quiet).textSelection(.enabled)
            }
            .padding(.top, 28)

        case .thesaurusHeader:
            Text("Thesaurus").font(.title3.bold()).accessibilityAddTraits(.isHeader).padding(.top, 44)

        case .moreThesaurus(let fold, let remaining):
            MoreThesaurusButton(fold: fold, remaining: remaining) {
                state.expandThesaurus(fold)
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
    let page: Page
    let state: EntryState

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
            SavedHeadword(word: page.word)
                .accessibilityAddTraits(.isHeader)
                .onScrollVisibilityChange(threshold: 0.1) { visible in
                    state.reportHeadingVisibility(visible)
                }
            if !entry.ipa.isEmpty {
                PronunciationLine(ipa: entry.ipa)
            }
            if !page.lookalikes.isEmpty {
                RelatedWords(title: "See also", words: page.lookalikes) { state.openExact($0) }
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
            .frame(minHeight: 32)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Meanings

private struct SenseRowView: View, Equatable {
    let item: SenseItem
    /// Only non-nil when expanding the part changes this sense's mark or top padding.
    let foldState: FoldState?
    let state: EntryState

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id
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
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Color.quiet)
                .frame(minWidth: item.depth == 0 ? 30 : 24, alignment: .leading)
            if sense.similar.isEmpty && sense.opposite.isEmpty {
                passage(sense)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    passage(sense)
                    if !sense.similar.isEmpty {
                        RelatedWords(title: "Similar", words: sense.similar) { state.tappedRelated($0) }
                    }
                    if !sense.opposite.isEmpty {
                        RelatedWords(title: "Opposite", words: sense.opposite) { state.tappedRelated($0) }
                    }
                }
            }
        }
        .padding(.leading, item.depth == 0 ? 0 : 30 + CGFloat(item.depth - 1) * 24)
        .padding(.top, topPadding)
    }

    private func passage(_ sense: Sense) -> some View {
        glossAndExamples(sense)
    }

    @ViewBuilder
    private func glossAndExamples(_ sense: Sense) -> some View {
        if sense.examples.isEmpty {
            prose(sense.gloss, exampleIndex: -1, label: sense.label, gloss: sense.gloss)
        } else if sense.examples.count == 1 {
            VStack(alignment: .leading, spacing: 6) {
                prose(sense.gloss, exampleIndex: -1, label: sense.label, gloss: sense.gloss)
                prose(sense.examples[0], exampleIndex: 0, example: true, gloss: sense.gloss)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                prose(sense.gloss, exampleIndex: -1, label: sense.label, gloss: sense.gloss)
                ForEach(sense.examples.indices, id: \.self) { offset in
                    prose(sense.examples[offset], exampleIndex: offset, example: true, gloss: sense.gloss)
                }
            }
        }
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
            slot: preview.slot(for: id),
            preview: preview,
            onTap: state.tapWord,
            onOpen: { state.openExact($0) }
        )
        .equatable()
        .environment(\.proseCopyActions, copyActions)
    }
}

// MARK: Related words

private struct RelatedGroupView: View {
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
                RelatedWords(title: general ? "Also similar" : "Similar", words: group.similar) { state.tappedRelated($0) }
            }
            if !group.opposite.isEmpty {
                RelatedWords(title: general ? "Also opposite" : "Opposite", words: group.opposite) { state.tappedRelated($0) }
            }
        }
    }
}

private struct NeighboursBlockView: View {
    let page: Page
    let state: EntryState

    var body: some View {
        if !page.before.isEmpty || !page.after.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nearby words").font(.title3.bold()).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                ForEach(page.before, id: \.self, content: neighbourButton)
                Text(page.word).fontWeight(.bold).frame(minHeight: 44).accessibilityHidden(true)
                ForEach(page.after, id: \.self, content: neighbourButton)
            }
            .padding(.top, 44)
        }
    }

    private func neighbourButton(_ word: String) -> some View {
        Button { state.openExact(word) } label: {
            Text(word).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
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
private final class Notice {
    var word: String?
}

private struct SavedHeadword: View {
    @Environment(Library.self) private var library
    let word: String

    var body: some View {
        Headword(word: word, size: 40, style: .largeTitle, saved: library.isSaved(word))
    }
}

private struct MissingNotice: View {
    let notice: Notice

    var body: some View {
        if let missing = notice.word {
            Text("No entry for “\(missing)”")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect()
                .padding(.bottom, 12)
                .transition(.opacity)
                .task(id: missing) {
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled { notice.word = nil }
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
